/* SPDX-License-Identifier: Apache-2.0 */

#include "events.h"
#include "protocols.h"
#include "terminal.h"

extern UINT32 adapx_read_process_clock(void);

typedef struct BootEvent {
  struct BootEvent *next;
  struct BootEvent *notification_next;
  EFI_EVENT_NOTIFY notify;
  VOID *context;
  UINT64 remaining;
  UINT64 period;
  UINT32 type;
  EFI_TPL tpl;
  BOOLEAN signaled;
  BOOLEAN queued;
} BootEvent;

static VOID EFIAPI notify_key(EFI_EVENT event, VOID *context) {
  (void)context;
  if (terminal_key_ready())
    uefi_signal_event(event);
}

static BootEvent key = {
    .type = EVT_NOTIFY_WAIT, .tpl = TPL_NOTIFY, .notify = notify_key};
static BootEvent *events = &key;
static BootEvent *notifications;
static BootEvent **last_notification = &notifications;
static EFI_TPL current_tpl = TPL_APPLICATION;
static UINT32 timer_clock;
static UINTN armed_timers;
static BOOLEAN timers_stopped;
static BOOLEAN exited;

EFI_EVENT uefi_key_event = &key;

void uefi_clear_key_event(void) { key.signaled = FALSE; }

static BootEvent **find_event(EFI_EVENT handle) {
  BootEvent **link = &events;
  while (*link && *link != handle)
    link = &(*link)->next;
  return link;
}

BOOLEAN uefi_is_event(EFI_EVENT handle) { return *find_event(handle) != NULL; }

static void queue(BootEvent *event) {
  if (event->queued)
    return;
  event->queued = TRUE;
  *last_notification = event;
  last_notification = &event->notification_next;
}

static BootEvent *unqueue(BootEvent **link) {
  BootEvent *event = *link;
  *link = event->notification_next;
  if (!*link)
    last_notification = link;
  event->notification_next = NULL;
  event->queued = FALSE;
  return event;
}

static void signal(BootEvent *event) {
  if (event->signaled)
    return;
  event->signaled = TRUE;
  if (event->type & EVT_NOTIFY_SIGNAL)
    queue(event);
}

static void dispatch(void) {
  for (;;) {
    BootEvent **selected = NULL;
    EFI_TPL highest = current_tpl;
    for (BootEvent **link = &notifications; *link;
         link = &(*link)->notification_next) {
      if ((*link)->tpl > highest) {
        highest = (*link)->tpl;
        selected = link;
      }
    }
    if (!selected)
      return;
    BootEvent *event = unqueue(selected);
    if (event->type & EVT_NOTIFY_SIGNAL)
      event->signaled = FALSE;
    EFI_TPL previous = current_tpl;
    current_tpl = highest;
    event->notify(event, event->context);
    current_tpl = previous;
  }
}

static void update_timers(void) {
  if (timers_stopped || !armed_timers)
    return;
  UINT32 now = adapx_read_process_clock();
  UINT32 elapsed = now - timer_clock;
  timer_clock = now;
  if (!elapsed)
    return;
  for (BootEvent *event = events; event; event = event->next) {
    if (!event->remaining)
      continue;
    if (event->remaining > elapsed) {
      event->remaining -= elapsed;
      continue;
    }
    if (event->period) {
      UINT32 overdue = elapsed - (UINT32)event->remaining;
      UINT32 remainder = overdue;
      if (overdue >= event->period)
        remainder %= (UINT32)event->period;
      event->remaining = event->period - remainder;
    } else {
      event->remaining = 0;
      --armed_timers;
    }
    signal(event);
  }
}

/* Timer deadlines use the hardware clock. Notification delivery is cooperative
 * in this boot context, at EFI service polling points. */
void uefi_poll_events(void) {
  if (exited)
    return;
  update_timers();
  dispatch();
}

EFI_TPL EFIAPI uefi_raise_tpl(EFI_TPL new_tpl) {
  EFI_TPL old = current_tpl;
  if (!exited && new_tpl >= old && new_tpl <= TPL_HIGH_LEVEL)
    current_tpl = new_tpl;
  return old;
}

VOID EFIAPI uefi_restore_tpl(EFI_TPL old_tpl) {
  if (exited || old_tpl < TPL_APPLICATION || old_tpl > current_tpl)
    return;
  current_tpl = old_tpl;
  uefi_poll_events();
}

EFI_STATUS EFIAPI uefi_create_event(UINT32 type, EFI_TPL tpl,
                                    EFI_EVENT_NOTIFY notify, VOID *context,
                                    EFI_EVENT *handle) {
  if (exited)
    return EFI_UNSUPPORTED;
  UINT32 notification = type & (EVT_NOTIFY_WAIT | EVT_NOTIFY_SIGNAL);
  if (!handle ||
      (type != EVT_SIGNAL_EXIT_BOOT_SERVICES &&
       (type & ~(EVT_TIMER | EVT_NOTIFY_WAIT | EVT_NOTIFY_SIGNAL))) ||
      notification == (EVT_NOTIFY_WAIT | EVT_NOTIFY_SIGNAL) ||
      (notification && (!notify || tpl < TPL_CALLBACK || tpl > TPL_NOTIFY)))
    return EFI_INVALID_PARAMETER;
  VOID *allocation;
  EFI_STATUS status =
      uefi_allocate_pool(EfiBootServicesData, sizeof(BootEvent), &allocation);
  if (EFI_ERROR(status))
    return status;
  BootEvent *event = allocation;
  *event = (BootEvent){.next = events,
                       .type = type,
                       .tpl = tpl,
                       .notify = notify,
                       .context = context};
  events = event;
  *handle = event;
  return EFI_SUCCESS;
}

EFI_STATUS EFIAPI uefi_set_timer(EFI_EVENT handle, EFI_TIMER_DELAY type,
                                 UINT64 trigger) {
  if (exited || timers_stopped)
    return EFI_UNSUPPORTED;
  BootEvent *event = *find_event(handle);
  if (!event || !(event->type & EVT_TIMER) ||
      (type != TimerCancel && type != TimerPeriodic && type != TimerRelative))
    return EFI_INVALID_PARAMETER;
  UINT64 ticks = 0;
  if (type != TimerCancel) {
    /* A clock tick is 10 microseconds, or 100 UEFI timer units. */
    if (trigger <= MAX_UINT32) {
      UINT32 units = (UINT32)trigger;
      ticks = units / 100 + (units % 100 != 0);
    } else {
      ticks = trigger / 100 + (trigger % 100 != 0);
    }
    if (!ticks)
      ticks = 1;
  }
  update_timers();
  if (event->remaining)
    --armed_timers;
  if (ticks) {
    if (!armed_timers)
      timer_clock = adapx_read_process_clock();
    ++armed_timers;
  }
  event->remaining = ticks;
  event->period = type == TimerPeriodic ? ticks : 0;
  dispatch();
  return EFI_SUCCESS;
}

EFI_STATUS EFIAPI uefi_signal_event(EFI_EVENT handle) {
  if (exited)
    return EFI_UNSUPPORTED;
  BootEvent *event = *find_event(handle);
  if (!event)
    return EFI_INVALID_PARAMETER;
  signal(event);
  dispatch();
  return EFI_SUCCESS;
}

EFI_STATUS EFIAPI uefi_close_event(EFI_EVENT handle) {
  if (exited)
    return EFI_UNSUPPORTED;
  BootEvent **link = find_event(handle);
  BootEvent *event = *link;
  if (!event || event == &key)
    return EFI_INVALID_PARAMETER;
  *link = event->next;
  uefi_remove_protocol_notifies(handle);
  if (event->remaining)
    --armed_timers;
  if (event->queued) {
    BootEvent **queued = &notifications;
    while (*queued != event)
      queued = &(*queued)->notification_next;
    unqueue(queued);
  }
  return uefi_free_pool(event);
}

static EFI_STATUS check(EFI_EVENT handle) {
  BootEvent *event = *find_event(handle);
  if (!event || (event->type & EVT_NOTIFY_SIGNAL))
    return EFI_INVALID_PARAMETER;
  if (!event->signaled && (event->type & EVT_NOTIFY_WAIT)) {
    queue(event);
    dispatch();
    event = *find_event(handle);
    if (!event)
      return EFI_INVALID_PARAMETER;
  }
  if (!event->signaled)
    return EFI_NOT_READY;
  event->signaled = FALSE;
  return EFI_SUCCESS;
}

EFI_STATUS EFIAPI uefi_check_event(EFI_EVENT handle) {
  if (exited)
    return EFI_UNSUPPORTED;
  uefi_poll_events();
  return check(handle);
}

EFI_STATUS EFIAPI uefi_wait_for_event(UINTN count, EFI_EVENT *handles,
                                      UINTN *index) {
  if (exited || current_tpl != TPL_APPLICATION)
    return EFI_UNSUPPORTED;
  if (!count || !handles || !index)
    return EFI_INVALID_PARAMETER;
  for (;;) {
    uefi_poll_events();
    for (UINTN i = 0; i < count; ++i) {
      EFI_STATUS status = check(handles[i]);
      if (status != EFI_NOT_READY) {
        *index = i;
        return status;
      }
    }
  }
}

void uefi_events_exit(void) {
  timers_stopped = TRUE;
  for (BootEvent *event = events; event; event = event->next)
    if (event->type == EVT_SIGNAL_EXIT_BOOT_SERVICES)
      signal(event);
  dispatch();
  exited = TRUE;
}
