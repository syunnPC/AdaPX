/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_UEFI_PROTOCOLS_H
#define ADAPX_UEFI_PROTOCOLS_H

#include <Uefi.h>

#include <Protocol/SerialIo.h>

EFI_STATUS EFIAPI uefi_allocate_pool(EFI_MEMORY_TYPE type, UINTN size,
                                     VOID **buffer);
EFI_STATUS EFIAPI uefi_free_pool(VOID *buffer);

void uefi_remove_protocol_notifies(EFI_EVENT event);

void uefi_init_protocols(EFI_SYSTEM_TABLE *system, EFI_HANDLE image,
                         EFI_SERIAL_IO_PROTOCOL *serial, const BOOLEAN *exited);

#endif
