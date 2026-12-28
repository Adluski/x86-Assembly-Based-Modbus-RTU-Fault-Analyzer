;============================================================================
; MODBUS.ASM - Modbus RTU Communication Fault Analyzer (8086 assembly)
; ADLD & CO Lab, Experiential Learning project, RVCE
;
; Reads recorded Modbus RTU traffic (test traces stored in the data segment),
; splits it into frames using the gap before each byte, checks each frame
; (length, timing, CRC-16, function code, request/reply match), prints one
; line per frame and then the totals for each fault type.
;
; Runs in EMU8086. Also assembles with MASM / TASM / JWasm as a DOS .EXE.
; Pure 8086 code: no 186/286/386 instructions.
;
; Serial line assumed: 9600 baud, 8E1 = 11 bits per character.
; 1 tick = half a character time = about 0.573 ms.
;============================================================================
.8086
.MODEL SMALL
.STACK 200h

;----------------------------------------------------------------------------
; Classification codes. Lower number = higher priority (OK is checked last).
;----------------------------------------------------------------------------
CLS_OK          EQU 0
CLS_TIMING      EQU 1
CLS_MALFORMED   EQU 2
CLS_CRC         EQU 3
CLS_TIMEOUT     EQU 4
CLS_EXCEPTION   EQU 5
CLS_UNMATCHED   EQU 6
CLS_LATE        EQU 7

.DATA
;----------------------------------------------------------------------------
; Named timing constants (in ticks of 0.573 ms)
;----------------------------------------------------------------------------
LATE_TICKS      DW 175          ; reply gap > 175 ticks  (~100 ms)  = late
TIMEOUT_TICKS   DW 1745         ; reply gap > 1745 ticks (~1000 ms) = timeout

;----------------------------------------------------------------------------
; Current trace record (filled by READ_EVENT)
;----------------------------------------------------------------------------
trace_ptr       DW 0            ; offset of the next record to read
ev_dir          DB 0            ; 0 = master, 1 = slave
ev_byte         DB 0            ; the data byte
ev_gap          DW 0            ; gap in ticks before this byte

;----------------------------------------------------------------------------
; Frame parser state (reset at the start of every test)
;----------------------------------------------------------------------------
p_mode          DB 0            ; 0 = normal, 1 = ignore bytes until a 7+ gap
frame_len       DW 0            ; bytes in the current frame
frame_dir       DB 0            ; direction of the frame's first byte
first_gap       DW 0            ; gap before the frame's first byte
bad_gap         DB 0            ; 1 = frame was cut by a 4-6 tick gap
frame_no        DW 0            ; frame counter (1, 2, 3 ...)
parse_res       DB 0            ; last result of FRAME_PARSER
end_flag        DB 0            ; 1 = end of trace reached

; pending request (a valid master frame waiting for its reply)
pend_flag       DB 0            ; 1 = a request is waiting
pend_no         DW 0            ; its frame number
pend_addr       DB 0            ; its slave address
pend_func       DB 0            ; its function code

; results of the checks on the current frame (0 = no, 1 = yes)
f_malformed     DB 0
f_crc           DB 0
f_timeout       DB 0
f_late          DB 0
f_exception     DB 0
f_unmatched     DB 0

; counters, one word per classification code 0..7, and the total
counts          DW 8 DUP(0)
total_frames    DW 0

; menu state
test_no         DB 1            ; test being run (1..8)
run_count       DB 1            ; how many tests are still to run
color_on        DB 0            ; 1 = print the class names in colour (key C)
show_bytes      DB 0            ; 1 = print each frame's bytes and CRC (keys 1-8)
calc_crc        DW 0            ; CRC we computed for the current frame

frame_buf       DB 256 DUP(0)   ; the frame being built
file_buf        DB 4096 DUP(0)  ; external TRACE.BIN buffer (max 1023 records)

;----------------------------------------------------------------------------
; Text. Lists of strings are '$'-terminated one after another;
; PRINT_NTH picks the n-th one.
;----------------------------------------------------------------------------
msg_title       DB 'Modbus RTU Fault Analyzer (8086)', 13, 10, '$'
msg_crc_ok      DB 'CRC16 self-test (01 03 00 00 00 0A -> C5 CD): PASS', 13, 10, '$'
msg_crc_bad     DB 'CRC16 self-test (01 03 00 00 00 0A -> C5 CD): FAIL', 13, 10, '$'
msg_menu        DB 13, 10, 'Menu: 1=OK  2=CRC error  3=Timing error  4=Timeout  5=Exception  6=Unmatched'
                DB 13, 10, '      7=Malformed  8=Late reply  A=All tests  F=Factory data  C=Colour  Q=Quit'
                DB 13, 10, 'Choice: $'
msg_crlf        DB 13, 10, '$'
msg_bye         DB 'Bye.', 13, 10, '$'
msg_col_on      DB 'Colour on', 13, 10, '$'
msg_col_off     DB 'Colour off', 13, 10, '$'
msg_head1       DB 13, 10, '=== T$'
msg_head2       DB ': $'
msg_head3       DB ' ===', 13, 10, '$'
msg_head_file   DB 13, 10, '=== File: TRACE.BIN ===', 13, 10, '$'
msg_file_err    DB 'Could not open/read TRACE.BIN', 13, 10, '$'
trace_fname     DB 'TRACE.BIN', 0
msg_frame       DB 'Frame $'
msg_master      DB ' (M): $'
msg_slave       DB ' (S): $'
msg_bytes_m     DB 'M: $'
msg_bytes_s     DB 'S: $'
msg_crc_exp     DB ' CRC expected $'
msg_crc_got     DB ' got $'
msg_gap         DB '  gap $'
msg_pause       DB '  pause inside $'
msg_totals      DB '--- Totals ---', 13, 10, '$'
msg_total       DB 'Total frames    : $'

class_names     DB 'OK$', 'timing error$', 'malformed$', 'CRC error$'
                DB 'timeout$', 'exception$', 'unmatched reply$', 'late reply$'

; screen attribute for each class 0..7: 0Ah green, 0Ch red, 0Eh yellow
class_colors    DB 0Ah, 0Ch, 0Ch, 0Ch, 0Ch, 0Eh, 0Ch, 0Eh

total_names     DB 'OK              : $', 'Timing error    : $'
                DB 'Malformed       : $', 'CRC error       : $'
                DB 'Timeout         : $', 'Exception       : $'
                DB 'Unmatched reply : $', 'Late reply      : $'

test_titles     DB 'normal 03 and 06 request + reply$'
                DB 'one data bit flipped in the reply$'
                DB '4-6 tick gap inside a frame$'
                DB 'no reply from slave$'
                DB 'exception reply 83h$'
                DB 'reply from wrong slave address$'
                DB '03 reply byte count does not match length$'
                DB 'valid reply after 300 ticks$'

; known CRC example: 01 03 00 00 00 0A -> CRC bytes C5 CD (word 0CDC5h)
crc_example     DB 01h, 03h, 00h, 00h, 00h, 0Ah

;----------------------------------------------------------------------------
; Test traces T1..T8, stored one after another. Each ends with an 0FFh
; record. Record = direction (DB), data byte (DB), gap before it (DW).
;----------------------------------------------------------------------------
; ---- generated by tools/reference.py - do not edit by hand ----
; record = direction (0 master, 1 slave, 0FFh end), data byte, gap word
; T1: normal 03 and 06 request + reply
trace_t1    DB 0, 001h
            DW 20
            DB 0, 003h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 002h
            DW 0
            DB 0, 0C4h
            DW 0
            DB 0, 00Bh
            DW 0
            DB 1, 001h
            DW 30
            DB 1, 003h
            DW 0
            DB 1, 004h
            DW 0
            DB 1, 000h
            DW 0
            DB 1, 00Ah
            DW 0
            DB 1, 000h
            DW 0
            DB 1, 014h
            DW 0
            DB 1, 0DAh
            DW 0
            DB 1, 03Eh
            DW 0
            DB 0, 001h
            DW 60
            DB 0, 006h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 001h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 064h
            DW 0
            DB 0, 0D9h
            DW 0
            DB 0, 0E1h
            DW 0
            DB 1, 001h
            DW 25
            DB 1, 006h
            DW 0
            DB 1, 000h
            DW 0
            DB 1, 001h
            DW 0
            DB 1, 000h
            DW 0
            DB 1, 064h
            DW 0
            DB 1, 0D9h
            DW 0
            DB 1, 0E1h
            DW 0
            DB 0FFh, 0
            DW 0
; T2: one data bit flipped in the reply
trace_t2    DB 0, 001h
            DW 20
            DB 0, 003h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 002h
            DW 0
            DB 0, 0C4h
            DW 0
            DB 0, 00Bh
            DW 0
            DB 1, 001h
            DW 30
            DB 1, 003h
            DW 0
            DB 1, 004h
            DW 0
            DB 1, 000h
            DW 0
            DB 1, 00Bh
            DW 0
            DB 1, 000h
            DW 0
            DB 1, 014h
            DW 0
            DB 1, 0DAh
            DW 0
            DB 1, 03Eh
            DW 0
            DB 0FFh, 0
            DW 0
; T3: 4-6 tick gap inside a frame
trace_t3    DB 0, 001h
            DW 20
            DB 0, 003h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 5
            DB 0, 002h
            DW 0
            DB 0, 0C4h
            DW 0
            DB 0, 00Bh
            DW 0
            DB 0, 001h
            DW 40
            DB 0, 003h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 002h
            DW 0
            DB 0, 0C4h
            DW 0
            DB 0, 00Bh
            DW 0
            DB 1, 001h
            DW 30
            DB 1, 003h
            DW 0
            DB 1, 004h
            DW 0
            DB 1, 000h
            DW 0
            DB 1, 00Ah
            DW 0
            DB 1, 000h
            DW 0
            DB 1, 014h
            DW 0
            DB 1, 0DAh
            DW 0
            DB 1, 03Eh
            DW 0
            DB 0FFh, 0
            DW 0
; T4: no reply from slave
trace_t4    DB 0, 001h
            DW 20
            DB 0, 003h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 002h
            DW 0
            DB 0, 0C4h
            DW 0
            DB 0, 00Bh
            DW 0
            DB 0, 001h
            DW 2000
            DB 0, 003h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 002h
            DW 0
            DB 0, 0C4h
            DW 0
            DB 0, 00Bh
            DW 0
            DB 1, 001h
            DW 1800
            DB 1, 003h
            DW 0
            DB 1, 004h
            DW 0
            DB 1, 000h
            DW 0
            DB 1, 00Ah
            DW 0
            DB 1, 000h
            DW 0
            DB 1, 014h
            DW 0
            DB 1, 0DAh
            DW 0
            DB 1, 03Eh
            DW 0
            DB 0, 001h
            DW 50
            DB 0, 006h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 001h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 064h
            DW 0
            DB 0, 0D9h
            DW 0
            DB 0, 0E1h
            DW 0
            DB 0FFh, 0
            DW 0
; T5: exception reply 83h
trace_t5    DB 0, 001h
            DW 20
            DB 0, 003h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 002h
            DW 0
            DB 0, 0C4h
            DW 0
            DB 0, 00Bh
            DW 0
            DB 1, 001h
            DW 30
            DB 1, 083h
            DW 0
            DB 1, 002h
            DW 0
            DB 1, 0C0h
            DW 0
            DB 1, 0F1h
            DW 0
            DB 0FFh, 0
            DW 0
; T6: reply from wrong slave address
trace_t6    DB 0, 001h
            DW 20
            DB 0, 003h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 002h
            DW 0
            DB 0, 0C4h
            DW 0
            DB 0, 00Bh
            DW 0
            DB 1, 002h
            DW 30
            DB 1, 003h
            DW 0
            DB 1, 004h
            DW 0
            DB 1, 000h
            DW 0
            DB 1, 00Ah
            DW 0
            DB 1, 000h
            DW 0
            DB 1, 014h
            DW 0
            DB 1, 0E9h
            DW 0
            DB 1, 03Eh
            DW 0
            DB 0FFh, 0
            DW 0
; T7: 03 reply byte count does not match length
trace_t7    DB 0, 001h
            DW 20
            DB 0, 003h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 002h
            DW 0
            DB 0, 0C4h
            DW 0
            DB 0, 00Bh
            DW 0
            DB 1, 001h
            DW 30
            DB 1, 003h
            DW 0
            DB 1, 004h
            DW 0
            DB 1, 000h
            DW 0
            DB 1, 00Ah
            DW 0
            DB 1, 000h
            DW 0
            DB 1, 042h
            DW 0
            DB 1, 05Ah
            DW 0
            DB 0FFh, 0
            DW 0
; T8: valid reply after 300 ticks
trace_t8    DB 0, 001h
            DW 20
            DB 0, 003h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 000h
            DW 0
            DB 0, 002h
            DW 0
            DB 0, 0C4h
            DW 0
            DB 0, 00Bh
            DW 0
            DB 1, 001h
            DW 300
            DB 1, 003h
            DW 0
            DB 1, 004h
            DW 0
            DB 1, 000h
            DW 0
            DB 1, 00Ah
            DW 0
            DB 1, 000h
            DW 0
            DB 1, 014h
            DW 0
            DB 1, 0DAh
            DW 0
            DB 1, 03Eh
            DW 0
            DB 0FFh, 0
            DW 0
; ---- end of generated block ----

.CODE
;============================================================================
; MAIN - menu loop. For each record: READ_EVENT, FRAME_PARSER. When a frame
; closes it runs the checks, classifies the frame and prints one line.
; At the end of a trace: final timeout check, then PRINT_REPORT.
;============================================================================
MAIN PROC
        CALL INIT

MENU_LOOP:
        MOV DX, OFFSET msg_menu
        CALL PRINT_STR
        MOV AH, 01h                     ; read one key (with echo) into AL
        INT 21h
        MOV BL, AL
        MOV DX, OFFSET msg_crlf
        CALL PRINT_STR
        MOV AL, BL
        CMP AL, 'Q'
        JE GO_QUIT                      ; QUIT is too far for a short jump
        CMP AL, 'q'
        JE GO_QUIT
        CMP AL, 'C'
        JE TOGGLE_COLOR
        CMP AL, 'c'
        JE TOGGLE_COLOR
        CMP AL, 'A'
        JE RUN_ALL
        CMP AL, 'a'
        JE RUN_ALL
        CMP AL, 'F'
        JE LOAD_FILE
        CMP AL, 'f'
        JE LOAD_FILE
        CMP AL, '1'
        JB MENU_LOOP
        CMP AL, '8'
        JA MENU_LOOP
        SUB AL, '0'                     ; '1'..'8' -> 1..8
        MOV test_no, AL
        MOV run_count, 1
        MOV show_bytes, 1               ; one test fits on the screen with its bytes
        JMP START_TEST

GO_QUIT:
        JMP QUIT

TOGGLE_COLOR:
        XOR color_on, 1                 ; 0 <-> 1
        MOV DX, OFFSET msg_col_on
        JNZ TC_SHOW                     ; ZF is from the XOR
        MOV DX, OFFSET msg_col_off
TC_SHOW:
        CALL PRINT_STR
        JMP MENU_LOOP

LOAD_FILE:
        MOV AX, 3D00h                   ; DOS open existing file, read-only
        MOV DX, OFFSET trace_fname
        INT 21h
        JC LF_ERR
        MOV BX, AX                      ; BX = file handle
        MOV AH, 3Fh                     ; DOS read from file
        MOV CX, 4092                    ; leave 4 bytes for safety 0FFh sentinel
        MOV DX, OFFSET file_buf
        INT 21h
        PUSHF
        PUSH AX
        MOV AH, 3Eh                     ; DOS close file
        INT 21h
        POP AX
        POPF
        JC LF_ERR
        AND AX, 0FFFCh                  ; keep whole 4-byte records
        MOV DI, OFFSET file_buf
        ADD DI, AX
        MOV BYTE PTR [DI], 0FFh         ; guarantee end-of-trace marker
        MOV trace_ptr, OFFSET file_buf
        MOV run_count, 1
        MOV show_bytes, 0
        MOV DX, OFFSET msg_head_file
        CALL PRINT_STR
        JMP RESET_STATE
LF_ERR:
        MOV DX, OFFSET msg_file_err
        CALL PRINT_STR
        JMP MENU_LOOP

RUN_ALL:
        MOV test_no, 1
        MOV run_count, 8
        MOV show_bytes, 0

START_TEST:
        ; find the trace of test number test_no: skip (test_no - 1) traces
        MOV SI, OFFSET trace_t1
        MOV CL, test_no
        DEC CL
FIND_TRACE:
        CMP CL, 0
        JE FOUND_TRACE
SKIP_REC:
        MOV AL, [SI]                    ; direction byte of this record
        ADD SI, 4                       ; each record is 4 bytes
        CMP AL, 0FFh                    ; end-of-trace record?
        JNE SKIP_REC
        DEC CL
        JMP FIND_TRACE
FOUND_TRACE:
        MOV trace_ptr, SI

        ; heading: "=== Tn: title ==="
        MOV DX, OFFSET msg_head1
        CALL PRINT_STR
        MOV DL, test_no
        ADD DL, '0'
        MOV AH, 02h
        INT 21h
        MOV DX, OFFSET msg_head2
        CALL PRINT_STR
        MOV SI, OFFSET test_titles
        MOV CL, test_no
        DEC CL
        CALL PRINT_NTH
        MOV DX, OFFSET msg_head3
        CALL PRINT_STR

RESET_STATE:
        ; reset the parser state and the counters for this test
        MOV p_mode, 0
        MOV frame_len, 0
        MOV bad_gap, 0
        MOV frame_no, 0
        MOV pend_flag, 0
        MOV end_flag, 0
        MOV total_frames, 0
        MOV DI, OFFSET counts
        MOV CX, 8
CLEAR_COUNTS:
        MOV WORD PTR [DI], 0
        ADD DI, 2
        LOOP CLEAR_COUNTS

NEXT_REC:
        CALL READ_EVENT                 ; CF = 1 at end of trace
        JNC HAVE_REC
        MOV end_flag, 1                 ; end of trace closes the last frame
        CMP frame_len, 0
        JNE CHECK_FRAME
        JMP TRACE_DONE
HAVE_REC:
        CALL FRAME_PARSER               ; AL = 0 / 1 / 2
        CMP AL, 0
        JE NEXT_REC                     ; byte used, frame still open
        MOV parse_res, AL               ; 1 or 2: a frame has closed

CHECK_FRAME:
        INC frame_no
        CALL CHECK_LENGTH               ; f_malformed (too short / too long)
        CALL CHECK_TIMING               ; f_timeout, f_late (slave frames)

        ; CRC: skipped for malformed (too short) frames
        MOV f_crc, 0
        CMP f_malformed, 0
        JNE CRC_DONE
        MOV SI, OFFSET frame_buf
        MOV CX, frame_len
        SUB CX, 2                       ; CRC covers all but the last 2 bytes
        CALL CRC16                      ; AX = computed CRC
        MOV calc_crc, AX
        MOV DI, OFFSET frame_buf
        ADD DI, frame_len
        CMP AX, [DI-2]                  ; received CRC, low byte first
        JE CRC_SHOW
        MOV f_crc, 1
CRC_SHOW:
        CMP show_bytes, 0
        JE CRC_DONE
        CALL PRINT_BYTES                ; the bytes, expected CRC and received CRC
CRC_DONE:
        CALL DECODE_FUNC                ; f_malformed (bad length), f_exception
        CALL MATCH_REPLY                ; f_unmatched, resolves pending request
        CALL CLASSIFY_ERROR             ; AL = classification code

        ; a valid master request is held as "pending" until we know whether
        ; it gets a reply; its line is printed when that is decided
        CMP frame_dir, 0
        JNE REPORT_FRAME
        CMP AL, CLS_OK
        JNE REPORT_FRAME
        MOV pend_flag, 1
        MOV AX, frame_no
        MOV pend_no, AX
        MOV AL, frame_buf
        MOV pend_addr, AL
        MOV AL, frame_buf+1
        MOV pend_func, AL
        JMP FRAME_DONE
REPORT_FRAME:
        MOV BL, AL                      ; class
        MOV BH, frame_dir               ; direction
        MOV CX, frame_no                ; frame number
        CALL UPDATE_COUNT               ; count it and print its line

FRAME_DONE:
        MOV frame_len, 0                ; start with an empty frame
        MOV bad_gap, 0
        CMP end_flag, 1
        JE TRACE_DONE
        CMP parse_res, 1                ; 1 = the new byte is not used yet
        JNE GO_NEXT
        JMP HAVE_REC                    ; give the same byte to the parser
GO_NEXT:
        JMP NEXT_REC

TRACE_DONE:
        ; final timeout check: a request still pending never got a reply
        CMP pend_flag, 0
        JE SHOW_TOTALS
        MOV BL, CLS_TIMEOUT
        MOV BH, 0
        MOV CX, pend_no
        CALL UPDATE_COUNT
        MOV pend_flag, 0
SHOW_TOTALS:
        CALL PRINT_REPORT

        INC test_no                     ; next test (for "run all")
        DEC run_count
        JZ BACK_TO_MENU
        JMP START_TEST
BACK_TO_MENU:
        JMP MENU_LOOP

QUIT:
        MOV DX, OFFSET msg_bye
        CALL PRINT_STR
        MOV AX, 4C00h                   ; exit to DOS
        INT 21h
MAIN ENDP

;============================================================================
; INIT - sets DS to the data segment, prints the title and runs a CRC16
;        self-test on the known example 01 03 00 00 00 0A (CRC = C5 CD).
; Input : none
; Output: DS = data segment; PASS/FAIL line printed
; Changes: AX, CX, DX, SI, DS
;============================================================================
INIT PROC
        MOV AX, @DATA
        MOV DS, AX
        MOV DX, OFFSET msg_title
        CALL PRINT_STR
        MOV SI, OFFSET crc_example
        MOV CX, 6
        CALL CRC16                      ; AX = CRC of the 6 bytes
        MOV DX, OFFSET msg_crc_ok
        CMP AX, 0CDC5h                  ; low byte C5 sent first, then CD
        JE INIT_SHOW
        MOV DX, OFFSET msg_crc_bad
INIT_SHOW:
        CALL PRINT_STR
        RET
INIT ENDP

;============================================================================
; READ_EVENT - reads the next 4-byte trace record and moves trace_ptr on.
; Input : trace_ptr
; Output: CF = 1 at the end record (0FFh); else CF = 0, AL = direction,
;         AH = data byte, DX = gap (also saved in ev_dir, ev_byte, ev_gap)
; Changes: AX, DX
;============================================================================
READ_EVENT PROC
        PUSH SI
        MOV SI, trace_ptr
        MOV AL, [SI]                    ; direction
        CMP AL, 0FFh
        JNE RE_DATA
        STC                             ; end of trace
        JMP RE_RET
RE_DATA:
        MOV AH, [SI+1]                  ; data byte
        MOV DX, [SI+2]                  ; gap before the byte
        MOV ev_dir, AL
        MOV ev_byte, AH
        MOV ev_gap, DX
        ADD SI, 4
        MOV trace_ptr, SI
        CLC
RE_RET:
        POP SI
        RET
READ_EVENT ENDP

;============================================================================
; FRAME_PARSER - decides from the gap where frames start and end.
; Input : ev_dir, ev_byte, ev_gap and the parser state
; Output: AL = 0 byte used/ignored, 1 frame closed (byte not used yet,
;         call again), 2 frame closed by a bad gap (byte ignored)
; Changes: AL
;============================================================================
FRAME_PARSER PROC
        PUSH DI
        PUSH DX
        ; gap 0-3 : same frame
        ; gap 4-6 : bad gap - close the frame as a timing error, then ignore
        ;           bytes until a gap of 7 or more
        ; gap 7+  : close the frame; this byte starts the next one
        MOV DX, ev_gap
        CMP p_mode, 1                   ; ignoring bytes after a bad gap?
        JNE FP_NORMAL
        CMP DX, 7
        JB FP_NOTHING                   ; still ignoring
        MOV p_mode, 0                   ; a 7+ gap: start a fresh frame
        JMP FP_START
FP_NORMAL:
        CMP frame_len, 0
        JE FP_START                     ; empty frame: this byte starts it
        CMP DX, 3
        JBE FP_ADD                      ; 0-3 ticks: same frame
        CMP DX, 6
        JBE FP_BAD                      ; 4-6 ticks: bad gap
        MOV AL, 1                       ; 7+ ticks: close the frame
        JMP FP_RET
FP_BAD:
        MOV bad_gap, 1
        MOV p_mode, 1
        MOV AL, 2
        JMP FP_RET
FP_START:
        MOV AL, ev_dir                  ; remember who sent the frame
        MOV frame_dir, AL
        MOV first_gap, DX               ; and the gap before it
FP_ADD:
        MOV DI, frame_len
        CMP DI, 256                     ; buffer full: count but do not store
        JAE FP_COUNT
        MOV AL, ev_byte
        MOV frame_buf[DI], AL           ; DI fills the frame buffer
FP_COUNT:
        INC frame_len
FP_NOTHING:
        MOV AL, 0
FP_RET:
        POP DX
        POP DI
        RET
FRAME_PARSER ENDP

;============================================================================
; CHECK_LENGTH - a frame must have 4..256 bytes (address, function, 2 CRC).
; Input : frame_len
; Output: f_malformed = 1 if the length is outside 4..256, else 0
; Changes: nothing else
;============================================================================
CHECK_LENGTH PROC
        MOV f_malformed, 0
        CMP frame_len, 4
        JB CL_BAD
        CMP frame_len, 256
        JBE CL_RET
CL_BAD:
        MOV f_malformed, 1
CL_RET:
        RET
CHECK_LENGTH ENDP

;============================================================================
; CHECK_TIMING - for a slave frame, the gap before its first byte is the
;   response time. > TIMEOUT_TICKS = timeout, > LATE_TICKS = late reply.
; Input : frame_dir, first_gap
; Output: f_timeout, f_late (0 or 1)
; Changes: nothing else
;============================================================================
CHECK_TIMING PROC
        PUSH DX
        MOV f_timeout, 0
        MOV f_late, 0
        CMP frame_dir, 1                ; only replies have a response time
        JNE CT_RET
        MOV DX, first_gap
        CMP DX, TIMEOUT_TICKS
        JA CT_TIMEOUT
        CMP DX, LATE_TICKS
        JBE CT_RET
        MOV f_late, 1
        JMP CT_RET
CT_TIMEOUT:
        MOV f_timeout, 1
CT_RET:
        POP DX
        RET
CHECK_TIMING ENDP

;============================================================================
; CRC16 - computes the Modbus CRC-16 (start FFFFh, polynomial A001h).
; Input : SI = offset of the data, CX = number of bytes (1 or more)
; Output: AX = CRC (AL is sent first, then AH)
; Changes: AX
;============================================================================
CRC16 PROC
        PUSH BX
        PUSH CX
        PUSH SI
        ; for each byte: XOR it into the low byte, then 8 times shift right
        ; and, if the bit shifted out (CF) was 1, XOR with A001h
        MOV AX, 0FFFFh                  ; CRC starts at FFFFh
CRC_BYTE:
        XOR AL, [SI]                    ; mix the next byte into the low byte
        INC SI
        MOV BL, 8                       ; 8 bits per byte
CRC_BIT:
        SHR AX, 1                       ; bit 0 goes into CF
        JNC CRC_NOXOR
        XOR AX, 0A001h                  ; CF was 1: apply the polynomial
CRC_NOXOR:
        DEC BL
        JNZ CRC_BIT
        LOOP CRC_BYTE
        POP SI
        POP CX
        POP BX
        RET
CRC16 ENDP

;============================================================================
; DECODE_FUNC - decodes the function code and checks the expected length.
; Input : frame_buf, frame_len, frame_dir, f_malformed
; Output: f_malformed = 1 if unsupported or wrong length,
;         f_exception = 1 for an exception reply (83h / 86h)
; Changes: nothing else
;============================================================================
DECODE_FUNC PROC
        PUSH AX
        PUSH BX
        PUSH SI
        ; expected length: 03 request 8, 03 reply 5 + byte count,
        ; 06 request and reply 8, exception reply 5. Others: malformed.
        MOV f_exception, 0
        CMP f_malformed, 0              ; too short: nothing to decode
        JNE DF_RET
        MOV BX, OFFSET frame_buf
        MOV SI, 1
        MOV AL, [BX+SI]                 ; function code (based-indexed)
        TEST AL, 80h                    ; bit 7 set = exception reply
        JZ DF_NORMAL
        CMP frame_dir, 1                ; only a slave may send an exception
        JNE DF_BAD
        AND AL, 7Fh
        CMP AL, 03h
        JE DF_EXC
        CMP AL, 06h
        JNE DF_BAD
DF_EXC:
        MOV f_exception, 1
        MOV BX, 5
        JMP DF_CMP
DF_NORMAL:
        CMP AL, 06h
        JE DF_LEN8
        CMP AL, 03h
        JNE DF_BAD
        CMP frame_dir, 0
        JE DF_LEN8
        MOV SI, 2
        MOV BL, [BX+SI]                 ; 03 reply: 5 + byte count
        MOV BH, 0
        ADD BX, 5
        JMP DF_CMP
DF_LEN8:
        MOV BX, 8                       ; 03 request, 06 request/reply
DF_CMP:
        CMP BX, frame_len
        JE DF_RET
DF_BAD:
        MOV f_malformed, 1
DF_RET:
        POP SI
        POP BX
        POP AX
        RET
DECODE_FUNC ENDP

;============================================================================
; MATCH_REPLY - pairs a reply with the pending request and prints that
;               request's line once its fate is known.
; Input : frame_dir, frame_buf, pend_flag, pend_no, pend_addr, pend_func
; Output: f_unmatched (0 or 1), pend_flag = 0
; Changes: nothing else
;============================================================================
MATCH_REPLY PROC
        PUSH AX
        PUSH BX
        PUSH CX
        ; master frame: a request still pending got no reply -> timeout
        ; slave frame : the pending request was answered -> OK; the reply
        ;   must have the same address and function (bit 7 masked off),
        ;   else it is unmatched. No pending request = unmatched.
        MOV f_unmatched, 0
        CMP frame_dir, 0
        JNE MR_SLAVE
        CMP pend_flag, 0                ; master frame, nothing pending
        JE MR_RET
        MOV BL, CLS_TIMEOUT             ; previous request: no reply
        JMP MR_RESOLVE
MR_SLAVE:
        CMP pend_flag, 0
        JNE MR_COMPARE
        MOV f_unmatched, 1              ; a reply nobody asked for
        JMP MR_RET
MR_COMPARE:
        MOV AL, frame_buf               ; slave address
        CMP AL, pend_addr
        JNE MR_MISMATCH
        MOV AL, frame_buf+1             ; function, bit 7 masked off
        AND AL, 7Fh
        CMP AL, pend_func
        JE MR_REQ_OK
MR_MISMATCH:
        MOV f_unmatched, 1
MR_REQ_OK:
        MOV BL, CLS_OK                  ; the request itself was answered
MR_RESOLVE:
        MOV BH, 0                       ; requests come from the master
        MOV CX, pend_no
        CALL UPDATE_COUNT
        MOV pend_flag, 0
MR_RET:
        POP CX
        POP BX
        POP AX
        RET
MATCH_REPLY ENDP

;============================================================================
; CLASSIFY_ERROR - gives the frame exactly one class, highest priority first.
; Input : bad_gap, f_malformed, f_crc, f_timeout, f_exception, f_unmatched, f_late
; Output: AL = classification code (CLS_...)
; Changes: AL
;============================================================================
CLASSIFY_ERROR PROC
        ; order: timing error, malformed, CRC error, timeout, exception,
        ;        unmatched reply, late reply, OK - the first flag set wins
        MOV AL, CLS_TIMING
        CMP bad_gap, 1
        JE CE_RET
        MOV AL, CLS_MALFORMED
        CMP f_malformed, 1
        JE CE_RET
        MOV AL, CLS_CRC
        CMP f_crc, 1
        JE CE_RET
        MOV AL, CLS_TIMEOUT
        CMP f_timeout, 1
        JE CE_RET
        MOV AL, CLS_EXCEPTION
        CMP f_exception, 1
        JE CE_RET
        MOV AL, CLS_UNMATCHED
        CMP f_unmatched, 1
        JE CE_RET
        MOV AL, CLS_LATE
        CMP f_late, 1
        JE CE_RET
        MOV AL, CLS_OK
CE_RET:
        RET
CLASSIFY_ERROR ENDP

;============================================================================
; UPDATE_COUNT - adds 1 to this class's counter and the total, then prints
;                the frame's line, e.g. "Frame 3 (S): CRC error".
; Input : BL = class code, BH = direction (0 M, 1 S), CX = frame number
; Output: counts[], total_frames updated; one line printed
; Changes: nothing
;============================================================================
UPDATE_COUNT PROC
        PUSH AX
        PUSH CX
        PUSH DX
        PUSH SI
        PUSH DI
        MOV AL, BL
        MOV AH, 0
        SHL AX, 1                       ; word counters: index * 2
        MOV DI, OFFSET counts
        ADD DI, AX
        INC WORD PTR [DI]
        INC total_frames

        MOV DX, OFFSET msg_frame        ; "Frame "
        CALL PRINT_STR
        MOV AX, CX                      ; frame number
        CALL PRINT_NUM
        MOV DX, OFFSET msg_master       ; " (M): " or " (S): "
        CMP BH, 0
        JE UC_DIR
        MOV DX, OFFSET msg_slave
UC_DIR:
        CALL PRINT_STR
        CMP color_on, 0
        JE UC_PLAIN
        CALL PRINT_COLOR                ; class name number BL, in colour
        JMP UC_EOL
UC_PLAIN:
        MOV SI, OFFSET class_names      ; class name number BL
        MOV CL, BL
        CALL PRINT_NTH
UC_EOL:
        MOV DX, OFFSET msg_crlf
        CALL PRINT_STR
        POP DI
        POP SI
        POP DX
        POP CX
        POP AX
        RET
UPDATE_COUNT ENDP

;============================================================================
; PRINT_REPORT - prints the totals for each fault type and the total
;   number of frames, in decimal.
; Input : counts[], total_frames
; Output: totals on screen
; Changes: nothing (all registers saved)
;============================================================================
PRINT_REPORT PROC
        PUSH AX
        PUSH BX
        PUSH CX
        PUSH DX
        PUSH SI
        MOV DX, OFFSET msg_totals
        CALL PRINT_STR
        MOV BX, OFFSET counts
        MOV CL, 0                       ; classification 0..7
PR_LOOP:
        MOV SI, OFFSET total_names
        CALL PRINT_NTH                  ; label number CL
        MOV AX, [BX]
        CALL PRINT_NUM
        MOV DX, OFFSET msg_crlf
        CALL PRINT_STR
        ADD BX, 2
        INC CL
        CMP CL, 8
        JB PR_LOOP
        MOV DX, OFFSET msg_total
        CALL PRINT_STR
        MOV AX, total_frames
        CALL PRINT_NUM
        MOV DX, OFFSET msg_crlf
        CALL PRINT_STR
        POP SI
        POP DX
        POP CX
        POP BX
        POP AX
        RET
PRINT_REPORT ENDP

;----------------------------------------------------------------------------
; Small helpers
;----------------------------------------------------------------------------
; PRINT_STR - prints the '$'-terminated string at DS:DX. Keeps all registers.
PRINT_STR PROC
        PUSH AX
        MOV AH, 09h
        INT 21h
        POP AX
        RET
PRINT_STR ENDP

; PRINT_NTH - prints string number CL (0 = first) from a list of
;   '$'-terminated strings starting at SI. Keeps all registers.
PRINT_NTH PROC
        PUSH AX
        PUSH CX
        PUSH DX
        PUSH SI
PN_FIND:
        CMP CL, 0
        JE PN_PRINT
PN_SKIP:
        MOV AL, [SI]                    ; skip to just after the next '$'
        INC SI
        CMP AL, '$'
        JNE PN_SKIP
        DEC CL
        JMP PN_FIND
PN_PRINT:
        MOV DX, SI
        MOV AH, 09h
        INT 21h
        POP SI
        POP DX
        POP CX
        POP AX
        RET
PRINT_NTH ENDP

; PRINT_COLOR - prints the name of class BL (0..7) in its colour.
;   INT 10h AH=09h sets the character and its colour but does not move the
;   cursor; INT 21h AH=02h then prints the same character and moves on.
;   Keeps all registers.
PRINT_COLOR PROC
        PUSH AX
        PUSH BX
        PUSH CX
        PUSH DX
        PUSH SI
        MOV CL, BL                      ; names to skip
        MOV BH, 0
        MOV BL, class_colors[BX]        ; BL = colour, BH = 0 = screen page
        MOV SI, OFFSET class_names
PC_FIND:
        CMP CL, 0
        JE PC_CHAR
PC_SKIP:
        MOV AL, [SI]                    ; skip to just after the next '$'
        INC SI
        CMP AL, '$'
        JNE PC_SKIP
        DEC CL
        JMP PC_FIND
PC_CHAR:
        MOV AL, [SI]
        CMP AL, '$'
        JE PC_RET
        INC SI
        MOV DL, AL
        MOV CX, 1                       ; one copy of the character
        MOV AH, 09h
        INT 10h
        MOV AH, 02h                     ; DL = the same character
        INT 21h
        JMP PC_CHAR
PC_RET:
        POP SI
        POP DX
        POP CX
        POP BX
        POP AX
        RET
PRINT_COLOR ENDP

; PRINT_HEX - prints AL as two hex digits. Keeps all registers.
PRINT_HEX PROC
        PUSH AX
        PUSH CX
        PUSH DX
        MOV CH, AL                      ; keep the byte
        MOV CL, 4
        SHR AL, CL                      ; high digit first
        MOV CL, 2                       ; two digits
PH_DIGIT:
        MOV DL, AL
        ADD DL, '0'
        CMP DL, '9'
        JBE PH_OUT
        ADD DL, 7                       ; 'A'..'F' come 7 places after '9'
PH_OUT:
        MOV AH, 02h
        INT 21h
        MOV AL, CH
        AND AL, 0Fh                     ; then the low digit
        DEC CL
        JNZ PH_DIGIT
        POP DX
        POP CX
        POP AX
        RET
PRINT_HEX ENDP

; PRINT_BYTES - prints the current frame's bytes, the CRC we computed, the
;   CRC in the frame, and the gap, e.g.
;   "S: 01 83 02 C0 F1  CRC expected C0F1 got C0F1  gap 30".
;   CRC bytes are shown in the order they are sent. Keeps all registers.
PRINT_BYTES PROC
        PUSH AX
        PUSH CX
        PUSH DX
        PUSH SI
        MOV DX, OFFSET msg_bytes_m
        CMP frame_dir, 0
        JE PB_DIR
        MOV DX, OFFSET msg_bytes_s
PB_DIR:
        CALL PRINT_STR
        MOV SI, OFFSET frame_buf
        MOV CX, frame_len
PB_LOOP:
        MOV AL, [SI]
        INC SI
        CALL PRINT_HEX
        MOV DL, ' '
        MOV AH, 02h
        INT 21h
        LOOP PB_LOOP
        MOV DX, OFFSET msg_crc_exp
        CALL PRINT_STR
        MOV AX, calc_crc                ; low byte is sent first
        CALL PRINT_HEX
        MOV AL, AH
        CALL PRINT_HEX
        MOV DX, OFFSET msg_crc_got
        CALL PRINT_STR
        MOV AL, [SI-2]                  ; the last two bytes of the frame
        CALL PRINT_HEX
        MOV AL, [SI-1]
        CALL PRINT_HEX
        MOV DX, OFFSET msg_gap
        MOV AX, first_gap
        CMP bad_gap, 0
        JE PB_GAP
        MOV DX, OFFSET msg_pause        ; the pause that cut the frame
        MOV AX, ev_gap
PB_GAP:
        CALL PRINT_STR
        CALL PRINT_NUM
        MOV DX, OFFSET msg_crlf
        CALL PRINT_STR
        POP SI
        POP DX
        POP CX
        POP AX
        RET
PRINT_BYTES ENDP

; PRINT_NUM - prints AX as an unsigned decimal number (0..65535).
;   Divides by 10 repeatedly, pushes the digits, then pops them in order.
;   Keeps all registers.
PRINT_NUM PROC
        PUSH AX
        PUSH BX
        PUSH CX
        PUSH DX
        MOV BX, 10
        MOV CX, 0                       ; digit count
PNUM_DIV:
        MOV DX, 0
        DIV BX                          ; AX = AX / 10, DX = remainder
        PUSH DX
        INC CX
        CMP AX, 0
        JNE PNUM_DIV                    ; so 0 still prints one digit
PNUM_OUT:
        POP DX
        ADD DL, '0'
        MOV AH, 02h
        INT 21h
        LOOP PNUM_OUT
        POP DX
        POP CX
        POP BX
        POP AX
        RET
PRINT_NUM ENDP

END MAIN
