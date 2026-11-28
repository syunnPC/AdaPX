; SPDX-License-Identifier: Apache-2.0

bits 16
cpu 8086

entry:
    incbin "build/boot.bin"
    times PAYLOAD_START - ($ - $$) db 0

; Space for the boot firmware volume.
payload:
    times 0x3ff0 - ($ - $$) db 0

; The reset address FFFF:0000 aliases FC00:3FF0.
    jmp 0xfc00:entry
    dw payload
    times 0x4000 - ($ - $$) db 0
