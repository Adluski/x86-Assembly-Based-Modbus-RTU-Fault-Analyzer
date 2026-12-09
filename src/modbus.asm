; MODBUS.ASM - CRC16 bring-up (work in progress)
.8086
.MODEL SMALL
.STACK 200h
.DATA
crc_ex      DB 01h, 03h, 00h, 00h, 00h, 0Ah
msg_crc_ok  DB 'CRC16 self-test (01 03 00 00 00 0A -> C5 CD): PASS', 13, 10, '$'
msg_crc_bad DB 'CRC16 self-test (01 03 00 00 00 0A -> C5 CD): FAIL', 13, 10, '$'
.CODE
MAIN PROC
        CALL INIT
        MOV AX, 4C00h
        INT 21h
MAIN ENDP

INIT PROC
        MOV AX, @DATA
        MOV DS, AX
        MOV ES, AX
        MOV SI, OFFSET crc_ex
        MOV CX, 6
        CALL CRC16
        MOV DX, OFFSET msg_crc_ok
        CMP AX, 0CDC5h
        JE INIT_SHOW
        MOV DX, OFFSET msg_crc_bad
INIT_SHOW:
        MOV AH, 09h
        INT 21h
        RET
INIT ENDP

CRC16 PROC
        PUSH BX
        PUSH CX
        PUSH SI
        MOV AX, 0FFFFh
CRC_BYTE:
        XOR AL, [SI]
        INC SI
        MOV BL, 8
CRC_BIT:
        SHR AX, 1
        JNC CRC_NOXOR
        XOR AX, 0A001h
CRC_NOXOR:
        DEC BL
        JNZ CRC_BIT
        LOOP CRC_BYTE
        POP SI
        POP CX
        POP BX
        RET
CRC16 ENDP

END MAIN
