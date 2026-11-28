/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_UEFI_TERMINAL_H
#define ADAPX_UEFI_TERMINAL_H

#include <Uefi.h>

void terminal_reset(void);
BOOLEAN terminal_bytes_ready(void);
BOOLEAN terminal_read_byte(UINT8 *value);
BOOLEAN terminal_key_ready(void);
EFI_STATUS terminal_read_key(EFI_INPUT_KEY *key);

#endif
