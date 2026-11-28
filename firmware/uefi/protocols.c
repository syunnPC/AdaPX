/* SPDX-License-Identifier: Apache-2.0 */

#include "protocols.h"
#include "events.h"
#include <Protocol/DevicePath.h>
#include <stdarg.h>

typedef struct OPEN_RECORD OPEN_RECORD;
struct OPEN_RECORD {
  EFI_OPEN_PROTOCOL_INFORMATION_ENTRY info;
  OPEN_RECORD *next;
};

enum {
  BUILTIN_HANDLES = 3,
  HANDLE_COUNT = 12,
  PROTOCOL_COUNT = 16,
  NOTIFY_COUNT = 8
};

typedef struct {
  EFI_HANDLE handle;
  EFI_GUID guid;
  VOID *interface;
  OPEN_RECORD *open;
  UINTN generation;
  BOOLEAN builtin;
} BINDING;

typedef struct {
  EFI_EVENT event;
  VOID *key;
  EFI_GUID guid;
  UINTN seen;
} REGISTRATION;

static BINDING bindings[PROTOCOL_COUNT];
static EFI_HANDLE handles[HANDLE_COUNT];
static REGISTRATION registrations[NOTIFY_COUNT];
static UINTN next_token = MAX_UINTN;
static UINTN generation;
static const BOOLEAN *boot_exited;

static BOOLEAN equal_guid(const EFI_GUID *left, const EFI_GUID *right) {
  const UINT8 *a = (const UINT8 *)left, *b = (const UINT8 *)right;
  for (UINTN i = 0; i < sizeof(*left); ++i)
    if (a[i] != b[i])
      return FALSE;
  return TRUE;
}

static BOOLEAN valid_handle(EFI_HANDLE handle) {
  if (!handle)
    return FALSE;
  for (UINTN i = 0; i < HANDLE_COUNT; ++i)
    if (handles[i] == handle)
      return TRUE;
  return FALSE;
}

static BINDING *find_binding(EFI_HANDLE handle, EFI_GUID *guid) {
  for (UINTN i = 0; i < PROTOCOL_COUNT; ++i)
    if (bindings[i].handle && (!handle || handle == bindings[i].handle) &&
        equal_guid(guid, &bindings[i].guid))
      return &bindings[i];
  return NULL;
}

static REGISTRATION *registration(VOID *key) {
  if (key)
    for (UINTN i = 0; i < NOTIFY_COUNT; ++i)
      if (registrations[i].key == key)
        return &registrations[i];
  return NULL;
}

static BINDING *next_binding(REGISTRATION *notify) {
  BINDING *first = NULL;
  for (UINTN i = 0; i < PROTOCOL_COUNT; ++i) {
    BINDING *binding = &bindings[i];
    if (binding->handle && binding->generation > notify->seen &&
        (!first || binding->generation < first->generation) &&
        equal_guid(&binding->guid, &notify->guid))
      first = binding;
  }
  return first;
}

static VOID *new_token(void) {
  // Tokens are never dereferenced or reused during the boot.
  if (next_token < 0x80000000U)
    return NULL;
  return (VOID *)next_token--;
}

typedef struct {
  EFI_GUID *guid;
  VOID *interface;
} PROTOCOL_PAIR;

EFI_GUID gEfiDevicePathProtocolGuid = EFI_DEVICE_PATH_PROTOCOL_GUID;

static void signal_protocol(const EFI_GUID *guid) {
  for (UINTN i = 0; i < NOTIFY_COUNT; ++i)
    if (registrations[i].key && equal_guid(guid, &registrations[i].guid))
      uefi_signal_event(registrations[i].event);
}

static UINTN path_size(const VOID *path) {
  const UINT8 *bytes = path;
  if (!bytes)
    return 0;
  for (UINTN offset = 0; offset <= MAX_UINT16 - 4;) {
    const UINT8 *node = bytes + offset;
    UINTN size = node[2] | (UINTN)node[3] << 8;
    if (size < 4 || size > MAX_UINT16 - offset)
      break;
    offset += size;
    if (node[0] == END_DEVICE_PATH_TYPE &&
        node[1] == END_ENTIRE_DEVICE_PATH_SUBTYPE)
      return size == 4 ? offset : 0;
  }
  return 0;
}

static EFI_STATUS validate_device_path(EFI_HANDLE handle, VOID *path) {
  UINTN size = path_size(path);
  if (!size)
    return EFI_INVALID_PARAMETER;
  for (UINTN i = 0; i < PROTOCOL_COUNT; ++i) {
    BINDING *binding = &bindings[i];
    if (!binding->handle || binding->handle == handle ||
        !equal_guid(&binding->guid, &gEfiDevicePathProtocolGuid) ||
        path_size(binding->interface) != size)
      continue;
    if (!__builtin_memcmp(path, binding->interface, size))
      return EFI_ALREADY_STARTED;
  }
  return EFI_SUCCESS;
}

static EFI_STATUS read_pairs(va_list arguments, PROTOCOL_PAIR *pairs,
                             UINTN *count, EFI_STATUS too_many) {
  *count = 0;
  for (;;) {
    EFI_GUID *guid = va_arg(arguments, EFI_GUID *);
    if (!guid)
      return EFI_SUCCESS;
    if (*count == PROTOCOL_COUNT)
      return too_many;
    pairs[(*count)++] = (PROTOCOL_PAIR){guid, va_arg(arguments, VOID *)};
  }
}

static EFI_STATUS install_set(EFI_HANDLE *handle, PROTOCOL_PAIR *pairs,
                              UINTN count, BOOLEAN check_paths) {
  if (!handle || (*handle && !valid_handle(*handle)))
    return EFI_INVALID_PARAMETER;
  for (UINTN i = 0; i < count; ++i) {
    if (*handle && find_binding(*handle, pairs[i].guid))
      return EFI_INVALID_PARAMETER;
    for (UINTN j = 0; j < i; ++j)
      if (equal_guid(pairs[i].guid, pairs[j].guid))
        return EFI_INVALID_PARAMETER;
    if (check_paths && equal_guid(pairs[i].guid, &gEfiDevicePathProtocolGuid)) {
      EFI_STATUS status = validate_device_path(*handle, pairs[i].interface);
      if (EFI_ERROR(status))
        return status;
    }
  }
  if (!count)
    return EFI_SUCCESS;
  BINDING *free_slots[PROTOCOL_COUNT];
  UINTN found = 0;
  for (UINTN i = 0; i < PROTOCOL_COUNT && found < count; ++i)
    if (!bindings[i].handle)
      free_slots[found++] = &bindings[i];
  if (found < count || count > MAX_UINTN - generation)
    return EFI_OUT_OF_RESOURCES;
  if (!*handle) {
    UINTN i = BUILTIN_HANDLES;
    while (i < HANDLE_COUNT && handles[i])
      ++i;
    if (i == HANDLE_COUNT || !(handles[i] = new_token()))
      return EFI_OUT_OF_RESOURCES;
    *handle = handles[i];
  }

  // Publish the entire set before an observer can run.
  EFI_TPL previous = uefi_raise_tpl(TPL_HIGH_LEVEL);
  for (UINTN i = 0; i < count; ++i) {
    BINDING *binding = free_slots[i];
    *binding = (BINDING){.handle = *handle,
                         .guid = *pairs[i].guid,
                         .interface = pairs[i].interface,
                         .generation = ++generation};
    signal_protocol(&binding->guid);
  }
  uefi_restore_tpl(previous);
  return EFI_SUCCESS;
}

static EFI_STATUS EFIAPI install_protocol(EFI_HANDLE *handle, EFI_GUID *guid,
                                          EFI_INTERFACE_TYPE type,
                                          VOID *interface) {
  if (*boot_exited)
    return EFI_UNSUPPORTED;
  if (!guid || type != EFI_NATIVE_INTERFACE)
    return EFI_INVALID_PARAMETER;
  PROTOCOL_PAIR pair = {guid, interface};
  return install_set(handle, &pair, 1, FALSE);
}

static EFI_STATUS EFIAPI install_multiple(EFI_HANDLE *handle, ...) {
  if (*boot_exited)
    return EFI_UNSUPPORTED;
  if (!handle || (*handle && !valid_handle(*handle)))
    return EFI_INVALID_PARAMETER;
  PROTOCOL_PAIR pairs[PROTOCOL_COUNT];
  UINTN count;
  va_list arguments;
  va_start(arguments, handle);
  EFI_STATUS status =
      read_pairs(arguments, pairs, &count, EFI_OUT_OF_RESOURCES);
  va_end(arguments);
  return EFI_ERROR(status) ? status : install_set(handle, pairs, count, TRUE);
}

static BOOLEAN releasable(const BINDING *binding) {
  if (binding->builtin)
    return FALSE;
  for (OPEN_RECORD *r = binding->open; r; r = r->next) {
    UINT32 flags = r->info.Attributes;
    if (flags != EFI_OPEN_PROTOCOL_BY_HANDLE_PROTOCOL &&
        flags != EFI_OPEN_PROTOCOL_GET_PROTOCOL &&
        flags != EFI_OPEN_PROTOCOL_TEST_PROTOCOL)
      return FALSE;
  }
  return TRUE;
}

static void release_consumers(BINDING *binding) {
  while (binding->open) {
    OPEN_RECORD *current = binding->open;
    binding->open = current->next;
    uefi_free_pool(current);
  }
}

static EFI_STATUS EFIAPI reinstall_protocol(EFI_HANDLE handle, EFI_GUID *guid,
                                            VOID *old, VOID *replacement) {
  if (*boot_exited)
    return EFI_UNSUPPORTED;
  if (!valid_handle(handle) || !guid)
    return EFI_INVALID_PARAMETER;
  BINDING *binding = find_binding(handle, guid);
  if (!binding || binding->interface != old)
    return EFI_NOT_FOUND;
  if (generation == MAX_UINTN)
    return EFI_OUT_OF_RESOURCES;
  if (!releasable(binding))
    return EFI_ACCESS_DENIED;
  release_consumers(binding);
  binding->interface = replacement;
  binding->generation = ++generation;
  EFI_TPL previous = uefi_raise_tpl(TPL_HIGH_LEVEL);
  signal_protocol(&binding->guid);
  uefi_restore_tpl(previous);
  return EFI_SUCCESS;
}

static EFI_STATUS uninstall_set(EFI_HANDLE handle, PROTOCOL_PAIR *pairs,
                                UINTN count) {
  if (!valid_handle(handle))
    return EFI_INVALID_PARAMETER;
  if (!count)
    return EFI_SUCCESS;
  UINT32 removal = 0;
  for (UINTN i = 0; i < count; ++i) {
    BINDING *binding = find_binding(handle, pairs[i].guid);
    if (!binding || binding->interface != pairs[i].interface)
      return EFI_NOT_FOUND;
    UINT32 bit = 1U << (binding - bindings);
    if (removal & bit)
      return EFI_INVALID_PARAMETER;
    if (!releasable(binding))
      return EFI_ACCESS_DENIED;
    removal |= bit;
  }

  UINTN slot = BUILTIN_HANDLES;
  while (slot < HANDLE_COUNT && handles[slot] != handle)
    ++slot;
  BOOLEAN remove_handle = slot < HANDLE_COUNT;
  for (UINTN i = 0; i < PROTOCOL_COUNT; ++i)
    if (!(removal & (1U << i)) && bindings[i].handle == handle)
      remove_handle = FALSE;
  if (remove_handle)
    for (UINTN i = 0; i < PROTOCOL_COUNT; ++i)
      if (!(removal & (1U << i)) && bindings[i].handle)
        for (OPEN_RECORD *r = bindings[i].open; r; r = r->next)
          if (r->info.AgentHandle == handle ||
              r->info.ControllerHandle == handle)
            return EFI_ACCESS_DENIED;

  // A failed preflight leaves open records and notification cursors intact.
  for (UINTN i = 0; i < PROTOCOL_COUNT; ++i)
    if (removal & (1U << i)) {
      release_consumers(&bindings[i]);
      bindings[i] = (BINDING){0};
    }
  if (remove_handle)
    handles[slot] = NULL;
  return EFI_SUCCESS;
}

static EFI_STATUS EFIAPI uninstall_protocol(EFI_HANDLE handle, EFI_GUID *guid,
                                            VOID *interface) {
  if (*boot_exited)
    return EFI_UNSUPPORTED;
  if (!guid)
    return EFI_INVALID_PARAMETER;
  PROTOCOL_PAIR pair = {guid, interface};
  return uninstall_set(handle, &pair, 1);
}

static EFI_STATUS EFIAPI uninstall_multiple(EFI_HANDLE handle, ...) {
  if (*boot_exited)
    return EFI_UNSUPPORTED;
  if (!valid_handle(handle))
    return EFI_INVALID_PARAMETER;
  PROTOCOL_PAIR pairs[PROTOCOL_COUNT];
  UINTN count;
  va_list arguments;
  va_start(arguments, handle);
  EFI_STATUS status =
      read_pairs(arguments, pairs, &count, EFI_INVALID_PARAMETER);
  va_end(arguments);
  if (!EFI_ERROR(status))
    status = uninstall_set(handle, pairs, count);
  return EFI_ERROR(status) ? EFI_INVALID_PARAMETER : EFI_SUCCESS;
}

static EFI_STATUS EFIAPI register_notify(EFI_GUID *guid, EFI_EVENT event,
                                         VOID **key) {
  if (*boot_exited)
    return EFI_UNSUPPORTED;
  if (!guid || !key || !uefi_is_event(event))
    return EFI_INVALID_PARAMETER;
  for (UINTN i = 0; i < NOTIFY_COUNT; ++i)
    if (!registrations[i].key) {
      VOID *token = new_token();
      if (!token)
        return EFI_OUT_OF_RESOURCES;
      registrations[i] =
          (REGISTRATION){.event = event, .key = token, .guid = *guid};
      *key = token;
      return EFI_SUCCESS;
    }
  return EFI_OUT_OF_RESOURCES;
}

void uefi_remove_protocol_notifies(EFI_EVENT event) {
  for (UINTN i = 0; i < NOTIFY_COUNT; ++i)
    if (registrations[i].event == event)
      registrations[i].key = NULL;
}

static EFI_STATUS EFIAPI handle_protocol(EFI_HANDLE handle, EFI_GUID *guid,
                                         VOID **interface) {
  if (*boot_exited)
    return EFI_UNSUPPORTED;
  if (!valid_handle(handle) || !guid || !interface)
    return EFI_INVALID_PARAMETER;
  BINDING *binding = find_binding(handle, guid);
  *interface = binding ? binding->interface : NULL;
  return binding ? EFI_SUCCESS : EFI_UNSUPPORTED;
}

static EFI_STATUS EFIAPI locate_protocol(EFI_GUID *guid, VOID *registration_key,
                                         VOID **interface) {
  if (*boot_exited)
    return EFI_UNSUPPORTED;
  if (!guid || !interface)
    return EFI_INVALID_PARAMETER;
  REGISTRATION *notify =
      registration_key ? registration(registration_key) : NULL;
  if (registration_key && (!notify || !equal_guid(guid, &notify->guid)))
    return EFI_INVALID_PARAMETER;
  BINDING *binding = notify ? next_binding(notify) : find_binding(NULL, guid);
  if (notify && binding)
    notify->seen = binding->generation;
  *interface = binding ? binding->interface : NULL;
  return binding ? EFI_SUCCESS : EFI_NOT_FOUND;
}

static EFI_STATUS EFIAPI locate_handles(EFI_LOCATE_SEARCH_TYPE type,
                                        EFI_GUID *guid, VOID *key, UINTN *size,
                                        EFI_HANDLE *buffer) {
  if (*boot_exited)
    return EFI_UNSUPPORTED;
  if (!size ||
      (type != AllHandles && type != ByProtocol && type != ByRegisterNotify) ||
      (type == ByProtocol && !guid) || (type == ByRegisterNotify && !key))
    return EFI_INVALID_PARAMETER;
  UINTN capacity = *size;
  *size = 0;
  if (type == ByRegisterNotify) {
    REGISTRATION *notify = registration(key);
    if (!notify)
      return EFI_INVALID_PARAMETER;
    BINDING *binding = next_binding(notify);
    if (!binding)
      return EFI_NOT_FOUND;
    *size = sizeof(*buffer);
    if (capacity < *size)
      return EFI_BUFFER_TOO_SMALL;
    if (!buffer)
      return EFI_INVALID_PARAMETER;
    *buffer = binding->handle;
    notify->seen = binding->generation;
    return EFI_SUCCESS;
  }
  EFI_HANDLE found[HANDLE_COUNT];
  UINTN count = 0;
  for (UINTN i = 0; i < HANDLE_COUNT; ++i)
    if (handles[i] && (type == AllHandles || find_binding(handles[i], guid)))
      found[count++] = handles[i];
  if (!count)
    return EFI_NOT_FOUND;
  *size = count * sizeof(*buffer);
  if (capacity < *size)
    return EFI_BUFFER_TOO_SMALL;
  if (!buffer)
    return EFI_INVALID_PARAMETER;
  __builtin_memcpy(buffer, found, *size);
  return EFI_SUCCESS;
}

static EFI_STATUS EFIAPI locate_handle_buffer(EFI_LOCATE_SEARCH_TYPE type,
                                              EFI_GUID *guid, VOID *key,
                                              UINTN *count, EFI_HANDLE **list) {
  if (*boot_exited)
    return EFI_UNSUPPORTED;
  if (!count || !list)
    return EFI_INVALID_PARAMETER;
  *count = 0;
  *list = NULL;
  if (type == ByRegisterNotify) {
    REGISTRATION *notify = registration(key);
    if (!notify)
      return EFI_INVALID_PARAMETER;
    BINDING *binding = next_binding(notify);
    if (!binding)
      return EFI_NOT_FOUND;
    EFI_STATUS status =
        uefi_allocate_pool(EfiBootServicesData, sizeof(**list), (VOID **)list);
    if (!EFI_ERROR(status)) {
      **list = binding->handle;
      *count = 1;
      notify->seen = binding->generation;
    }
    return status;
  }
  EFI_HANDLE found[HANDLE_COUNT];
  UINTN size = sizeof(found);
  EFI_STATUS status = locate_handles(type, guid, key, &size, found);
  if (EFI_ERROR(status))
    return status;
  status = uefi_allocate_pool(EfiBootServicesData, size, (VOID **)list);
  if (!EFI_ERROR(status)) {
    __builtin_memcpy(*list, found, size);
    *count = size / sizeof(*found);
  }
  return status;
}

static EFI_STATUS EFIAPI protocols_per_handle(EFI_HANDLE handle,
                                              EFI_GUID ***list, UINTN *count) {
  if (*boot_exited)
    return EFI_UNSUPPORTED;
  if (!valid_handle(handle) || !list || !count)
    return EFI_INVALID_PARAMETER;
  *list = NULL;
  *count = 0;
  EFI_GUID *found[PROTOCOL_COUNT];
  UINTN used = 0;
  for (UINTN i = 0; i < PROTOCOL_COUNT; ++i)
    if (bindings[i].handle == handle)
      found[used++] = &bindings[i].guid;
  if (!used)
    return EFI_SUCCESS;
  UINTN bytes = used * sizeof(*found);
  EFI_STATUS status =
      uefi_allocate_pool(EfiBootServicesData, bytes, (VOID **)list);
  if (!EFI_ERROR(status)) {
    __builtin_memcpy(*list, found, bytes);
    *count = used;
  }
  return status;
}

static EFI_STATUS EFIAPI open_protocol(EFI_HANDLE handle, EFI_GUID *guid,
                                       VOID **interface, EFI_HANDLE agent,
                                       EFI_HANDLE controller, UINT32 flags) {
  if (*boot_exited)
    return EFI_UNSUPPORTED;
  if (!guid || !valid_handle(handle) ||
      (!interface && flags != EFI_OPEN_PROTOCOL_TEST_PROTOCOL))
    return EFI_INVALID_PARAMETER;
  switch (flags) {
  case EFI_OPEN_PROTOCOL_BY_HANDLE_PROTOCOL:
  case EFI_OPEN_PROTOCOL_GET_PROTOCOL:
  case EFI_OPEN_PROTOCOL_TEST_PROTOCOL:
    break;
  case EFI_OPEN_PROTOCOL_BY_CHILD_CONTROLLER:
    if (controller == handle)
      return EFI_INVALID_PARAMETER;
    // Fall through.
  case EFI_OPEN_PROTOCOL_BY_DRIVER:
  case EFI_OPEN_PROTOCOL_BY_DRIVER | EFI_OPEN_PROTOCOL_EXCLUSIVE:
    if (!valid_handle(controller))
      return EFI_INVALID_PARAMETER;
    // Fall through.
  case EFI_OPEN_PROTOCOL_EXCLUSIVE:
    if (!valid_handle(agent))
      return EFI_INVALID_PARAMETER;
    break;
  default:
    return EFI_INVALID_PARAMETER;
  }
  BINDING *binding = find_binding(handle, guid);
  if (!binding) {
    if (interface)
      *interface = NULL;
    return EFI_UNSUPPORTED;
  }
  BOOLEAN managed = FALSE, exclusive = FALSE;
  EFI_STATUS status = EFI_SUCCESS;
  for (OPEN_RECORD *r = binding->open; r; r = r->next) {
    managed |= (r->info.Attributes & EFI_OPEN_PROTOCOL_BY_DRIVER) != 0;
    exclusive |= (r->info.Attributes & EFI_OPEN_PROTOCOL_EXCLUSIVE) != 0;
    if (r->info.AgentHandle != agent ||
        r->info.ControllerHandle != controller || r->info.Attributes != flags)
      continue;
    if (flags & EFI_OPEN_PROTOCOL_BY_DRIVER)
      status = EFI_ALREADY_STARTED;
    else if (flags & EFI_OPEN_PROTOCOL_EXCLUSIVE)
      return EFI_ACCESS_DENIED;
    else if (r->info.OpenCount == MAX_UINT32)
      return EFI_OUT_OF_RESOURCES;
    else
      ++r->info.OpenCount;
    if (interface && flags != EFI_OPEN_PROTOCOL_TEST_PROTOCOL)
      *interface = binding->interface;
    return status;
  }
  if ((flags & (EFI_OPEN_PROTOCOL_BY_DRIVER | EFI_OPEN_PROTOCOL_EXCLUSIVE)) &&
      (managed || exclusive))
    return EFI_ACCESS_DENIED;
  if (agent) {
    OPEN_RECORD *r;
    status = uefi_allocate_pool(EfiBootServicesData, sizeof(*r), (VOID **)&r);
    if (EFI_ERROR(status))
      return status;
    r->info =
        (EFI_OPEN_PROTOCOL_INFORMATION_ENTRY){agent, controller, flags, 1};
    r->next = binding->open;
    binding->open = r;
  }
  if (interface && flags != EFI_OPEN_PROTOCOL_TEST_PROTOCOL)
    *interface = binding->interface;
  return EFI_SUCCESS;
}

static EFI_STATUS EFIAPI close_protocol(EFI_HANDLE handle, EFI_GUID *guid,
                                        EFI_HANDLE agent,
                                        EFI_HANDLE controller) {
  if (*boot_exited)
    return EFI_UNSUPPORTED;
  if (!guid || !valid_handle(handle) || !valid_handle(agent) ||
      (controller && !valid_handle(controller)))
    return EFI_INVALID_PARAMETER;
  BINDING *binding = find_binding(handle, guid);
  if (!binding)
    return EFI_NOT_FOUND;
  OPEN_RECORD **link = &binding->open;
  BOOLEAN closed = FALSE;
  while (*link) {
    OPEN_RECORD *r = *link;
    if (r->info.AgentHandle == agent &&
        r->info.ControllerHandle == controller) {
      *link = r->next;
      uefi_free_pool(r);
      closed = TRUE;
    } else {
      link = &r->next;
    }
  }
  return closed ? EFI_SUCCESS : EFI_NOT_FOUND;
}

static EFI_STATUS EFIAPI
open_information(EFI_HANDLE handle, EFI_GUID *guid,
                 EFI_OPEN_PROTOCOL_INFORMATION_ENTRY **list, UINTN *count) {
  if (*boot_exited)
    return EFI_UNSUPPORTED;
  if (!guid || !valid_handle(handle) || !list || !count)
    return EFI_INVALID_PARAMETER;
  *list = NULL;
  *count = 0;
  BINDING *binding = find_binding(handle, guid);
  if (!binding)
    return EFI_NOT_FOUND;
  UINTN used = 0;
  for (OPEN_RECORD *r = binding->open; r; r = r->next)
    ++used;
  if (!used)
    return EFI_SUCCESS;
  EFI_STATUS status = uefi_allocate_pool(EfiBootServicesData,
                                         used * sizeof(**list), (VOID **)list);
  if (!EFI_ERROR(status)) {
    for (OPEN_RECORD *r = binding->open; r; r = r->next)
      (*list)[(*count)++] = r->info;
  }
  return status;
}

void uefi_init_protocols(EFI_SYSTEM_TABLE *system, EFI_HANDLE image,
                         EFI_SERIAL_IO_PROTOCOL *serial,
                         const BOOLEAN *exited) {
  boot_exited = exited;
  EFI_BOOT_SERVICES *services = system->BootServices;
  handles[0] = image;
  handles[1] = system->ConsoleInHandle;
  handles[2] = system->ConsoleOutHandle;
  bindings[0] = (BINDING){handles[1],    gEfiSimpleTextInProtocolGuid,
                          system->ConIn, NULL,
                          ++generation,  TRUE};
  bindings[1] = (BINDING){
      handles[1], gEfiSerialIoProtocolGuid, serial, NULL, ++generation, TRUE};
  bindings[2] = (BINDING){handles[2],     gEfiSimpleTextOutProtocolGuid,
                          system->ConOut, NULL,
                          ++generation,   TRUE};
  services->InstallProtocolInterface = install_protocol;
  services->ReinstallProtocolInterface = reinstall_protocol;
  services->UninstallProtocolInterface = uninstall_protocol;
  services->InstallMultipleProtocolInterfaces = install_multiple;
  services->UninstallMultipleProtocolInterfaces = uninstall_multiple;
  services->RegisterProtocolNotify = register_notify;
  services->HandleProtocol = handle_protocol;
  services->LocateProtocol = locate_protocol;
  services->LocateHandle = locate_handles;
  services->LocateHandleBuffer = locate_handle_buffer;
  services->ProtocolsPerHandle = protocols_per_handle;
  services->OpenProtocol = open_protocol;
  services->CloseProtocol = close_protocol;
  services->OpenProtocolInformation = open_information;
}
