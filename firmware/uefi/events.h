/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_UEFI_EVENTS_H
#define ADAPX_UEFI_EVENTS_H

#include <Uefi.h>

extern EFI_EVENT uefi_key_event;
BOOLEAN uefi_is_event(EFI_EVENT event);
void uefi_clear_key_event(void);
void uefi_poll_events(void);
void uefi_events_exit(void);

EFI_TPL EFIAPI uefi_raise_tpl(EFI_TPL new_tpl);
VOID EFIAPI uefi_restore_tpl(EFI_TPL old_tpl);
EFI_STATUS EFIAPI uefi_create_event(UINT32 type, EFI_TPL tpl,
                                    EFI_EVENT_NOTIFY notify, VOID *context,
                                    EFI_EVENT *event);
EFI_STATUS EFIAPI uefi_set_timer(EFI_EVENT event, EFI_TIMER_DELAY type,
                                 UINT64 trigger);
EFI_STATUS EFIAPI uefi_wait_for_event(UINTN count, EFI_EVENT *events,
                                      UINTN *index);
EFI_STATUS EFIAPI uefi_signal_event(EFI_EVENT event);
EFI_STATUS EFIAPI uefi_close_event(EFI_EVENT event);
EFI_STATUS EFIAPI uefi_check_event(EFI_EVENT event);

#endif
