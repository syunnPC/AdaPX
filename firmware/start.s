! SPDX-License-Identifier: Apache-2.0

.text
export _start
extern _Boot

_start:
    cli
    cld
    ! Stack and scratch are in local RAM. Near data reads select ROM.
    xor ax,ax
    mov ss,ax
    mov sp,#0x8000
    mov ax,cs
    mov ds,ax
    seg ss
    mov [0x000a],ax
    mov ax,#power_fail_nmi
    seg ss
    mov [0x0008],ax
    mov ax,#0x8000
    mov es,ax
    call _Boot
halt:
    hlt
    jmp halt

! Keep servicing the board until the separate front-panel INIT arrives.
power_fail_nmi:
    iret

export _TestProcLink
_TestProcLink:
    push bx
    ! Configure both diagnostic PPIs before selecting a turnaround.
    mov ax,#0xc2c2
    out 0xf6,ax
    mov al,#7          ! REQUEST, PASS, ECHO
    out 0xf4,al
    mov cx,#0x45       ! E: IP ECHO failed
    call test_link_patterns
    jnz link_done
    ! Leave PASS asserted and switch from local ECHO to remote LOOPBACK.
    mov al,#3
    out 0xf4,al
    mov al,#2
    out 0xf5,al
    mov cx,#0x58       ! X: IPL LOOPBACK failed
    call test_link_patterns
    jnz link_done
    xor cx,cx
link_done:
    xor ax,ax
    out 0xf4,al
    out 0xf5,al
    mov ax,cx
    pop bx
    ret

test_link_patterns:
    mov bx,#0xa55a
    call test_link_pair
    jnz test_link_return
    not bx
test_link_pair:
    ! The high-byte port clocks the two-byte transfer.
    mov ax,bx
    out 0xf0,al
    mov al,ah
    out 0xf1,al
    in al,0xf0
    mov ah,al
    in al,0xf1
    xchg al,ah
    cmp ax,bx
test_link_return:
    ret

export _IoWrite8
_IoWrite8:
    mov bx,sp
    seg ss
    mov dx,2[bx]
    seg ss
    mov ax,4[bx]
    out dx,al
    ret

export _IoWrite16
_IoWrite16:
    mov bx,sp
    seg ss
    mov dx,2[bx]
    seg ss
    mov ax,4[bx]
    out dx,ax
    ret

export _IoRead8
_IoRead8:
    mov bx,sp
    seg ss
    mov dx,2[bx]
    xor ax,ax
    in al,dx
    ret

! Raw ProcLink read or write of the aligned POST word at 000200h.
! A successful read returns its two halves in AP scratch words EC/EE.
export _TransferEccWord
_TransferEccWord:
    mov bx,sp
    mov al,#3          ! REQUEST | PASS
    out 0xf4,al
    mov ax,#0x0800     ! Read four bytes, low address 00h.
    seg ss
    cmp word 2[bx],#0
    je ecc_address
    mov ah,#0x48      ! Write four bytes instead.
ecc_address:
    out 0xf0,ax
    mov al,#2          ! PASS
    out 0xf4,al
    mov ax,#2          ! Address bits 23:8.
    out 0xf0,ax
    in al,0xf3
    test al,#2         ! BUS.ERR- deasserted.
    jz ecc_done
    seg ss
    cmp word 2[bx],#0
    jne ecc_write
    test al,#0x80      ! DATA.RDY- asserted for read data.
    jnz ecc_failed
    in ax,0xf0
    seg ss
    mov [0x00ec],ax
    in ax,0xf0
    seg ss
    mov [0x00ee],ax
    jmp ecc_result
ecc_write:
    seg ss
    mov ax,4[bx]
    out 0xf0,ax
    seg ss
    mov ax,6[bx]
    out 0xf0,ax
ecc_result:
    in al,0xf3
ecc_done:
    and ax,#2
    jmp ecc_restore
ecc_failed:
    xor ax,ax
ecc_restore:
    xchg ax,dx
    xor ax,ax
    out 0xf4,al
    xchg ax,dx
    ret

export _IoDelay
_IoDelay:
    mov cx,#3
delay:
    loop delay
    ret

export _WriteScratchWord
_WriteScratchWord:
    mov bx,sp
    seg ss
    mov ax,4[bx]
    seg ss
    mov bx,2[bx]
    seg ss
    mov [bx],ax
    ret

export _ReadScratchWord
_ReadScratchWord:
    mov bx,sp
    seg ss
    mov bx,2[bx]
    seg ss
    mov ax,[bx]
    ret

! DS points to the boot source. ES:7e00 selects Window 0.
export _WriteWindowLiterals
_WriteWindowLiterals:
    push si
    mov bx,sp
    seg ss
    mov si,4[bx]
    seg ss
    mov cx,6[bx]
literal_word:
    lodsw
    seg es
    mov [0x7e00],ax
    loop literal_word
    pop si
    ret

export _WriteWindowZeros
_WriteWindowZeros:
    mov bx,sp
    seg ss
    mov cx,2[bx]
    xor ax,ax
zero_word:
    seg es
    mov [0x7e00],ax
    loop zero_word
    ret

export _ReadPayloadWord
_ReadPayloadWord:
    mov bx,sp
    seg ss
    mov bx,2[bx]
    mov ax,[bx]
    ret

export _RomByteSum
_RomByteSum:
    push si
    mov bx,sp
    seg ss
    mov si,4[bx]
    seg ss
    mov cx,6[bx]
    xor dx,dx
    shr cx,#1
    jnc sum_pairs
    lodsb
    mov dl,al
sum_pairs:
    jcxz sum_done
sum_pair:
    lodsw
    add dl,al
    add dl,ah
    loop sum_pair
sum_done:
    mov ax,dx
    pop si
    ret

! ES:7f00 selects the Window 4 command block.
export _WriteControlWord
_WriteControlWord:
    mov bx,sp
    seg ss
    mov ax,4[bx]
    seg ss
    mov bx,2[bx]
    seg es
    mov 0x7f00[bx],ax
    ret

export _IssueControlCommand
_IssueControlCommand:
    mov bx,sp
    seg ss
    mov ax,2[bx]
    seg es
    mov [0x7f10],al
    ret

export _ReadControlStatus
_ReadControlStatus:
    mov bx,sp
    seg ss
    mov bx,2[bx]
    xor ax,ax
    seg es
    mov al,0x7f00[bx]
    ret

! Poll the USART for each direction independently. Publish the data before its flag.
export _ServiceConsole
_ServiceConsole:
    in al,#0xda
    test al,#1
    jz receive
    seg es
    cmp byte ptr [0x7d00],#1
    jne receive
    seg es
    mov al,[0x7d01]
    out #0xd8,al
    seg es
    mov byte ptr [0x7d00],#0
receive:
    in al,#0xda
    test al,#2
    jz _ServiceConsole
    seg es
    cmp byte ptr [0x7d02],#0
    jne _ServiceConsole
    in al,#0xd8
    seg es
    mov [0x7d03],al
    seg es
    mov byte ptr [0x7d02],#1
    jmp _ServiceConsole

! Receive length, CRC-16/CCITT-FALSE, and payload into local RAM.
! A successful read switches DS to scratch RAM for the shared payload parser.
export _ReceiveSerialPayload
_ReceiveSerialPayload:
    push si
    push di
    mov bx,sp
    seg ss
    mov di,6[bx]
    seg ss
    mov si,8[bx]
    call receive_word
    jc receive_failure
    ! A prefixed boot image is also accepted on the initial legacy path.
    cmp ax,#0x5041
    jne receive_length
    call receive_word
    jc receive_failure
    cmp ax,#0x2158
    jne receive_failure
    call receive_word
    jc receive_failure
receive_length:
    cmp ax,#2
    jb receive_failure
    cmp ax,si
    ja receive_failure
    test al,#1
    jnz receive_failure
    mov si,ax
    mov cx,ax
    call receive_word
    jc receive_failure
    push ax
    mov bx,#0xffff
receive_payload_byte:
    call receive_byte
    jc receive_incomplete
    seg ss
    mov [di],al
    inc di
    xor bh,al
    mov dx,#8
crc_bit:
    shl bx,#1
    jnc crc_next
    xor bx,#0x1021
crc_next:
    dec dx
    jnz crc_bit
    loop receive_payload_byte
    pop ax
    cmp bx,ax
    jne receive_failure
    mov ax,ss
    mov ds,ax
    mov ax,si
    jmp receive_done
receive_incomplete:
    pop ax
receive_failure:
    xor ax,ax
receive_done:
    pop di
    pop si
    ret

receive_word:
    call receive_byte
    jc word_done
    mov ah,al
    call receive_byte
    mov dl,al
    mov al,ah
    mov ah,dl
word_done:
    ret

receive_byte:
    mov dx,#0x0400
wait_receiver:
    in al,#0xda
    test al,#2
    jnz uart_byte_ready
    dec dx
    jnz wait_receiver
    stc
    ret
uart_byte_ready:
    in al,#0xd8
    clc
    ret

! Jumper the USART RXRDY line to IR0 on the iSBC's local 8259A.
export _ArmSerialWake
_ArmSerialWake:
    mov ax,#serial_wakeup
    seg ss
    mov [0x00a0],ax
    mov ax,cs
    seg ss
    mov [0x00a2],ax
    mov al,#0x13
    out #0xc0,al
    mov al,#0x28
    out #0xc2,al
    mov al,#1
    out #0xc2,al
    mov al,#0xfe
    out #0xc2,al
    ret

export _WaitForSerialByte
_WaitForSerialByte:
    in al,#0xda
    test al,#2
    jnz recovery_byte
    sti
    hlt
    cli
    jmp _WaitForSerialByte
recovery_byte:
    in al,#0xd8
    xor ah,ah
    ret

serial_wakeup:
    push ax
    mov al,#0x20
    out #0xc0,al
    pop ax
    iret

! Read or write the selected AP aperture relative to the IP board page.
export _ReadAperture
_ReadAperture:
    mov bx,sp
    seg ss
    mov bx,2[bx]
    xor ax,ax
    seg es
    mov al,[bx]
    ret

export _WriteAperture
_WriteAperture:
    mov bx,sp
    seg ss
    mov ax,4[bx]
    seg ss
    mov bx,2[bx]
    seg es
    mov [bx],al
    ret
