; =========================================================================
; SKYBOUND -- a complete three-stage platformer for SEMU / 6502.
;
; Run:   bin\semu.exe platformer.s
; Check: bin\semu.exe platformer.s --check
; Arrows move, X / Up jump (release for a short hop), Enter pauses/confirms.
; Right Shift returns to the title while paused. Collect three coins, then
; touch the flag on the ground. Land on beetles to defeat them. Three lives.
;
; Coordinates ALWAYS mean sprite top-left; the player is 8x12, beetle 8x8.
; Collision and drawing share the same platform tables. Movement is swept
; one pixel at a time on each axis, so edges and ceilings cannot be tunneled.
; Rendering saves/restores the pixels under actors in reverse drawing order.
; Code/data stay below $4000; save-under buffers use $0200 and $0280.
;
; SEMU maps devices inside video memory! All drawing skips $4016,
; $5D00-$5D03 and $5E00-$5E07. $5F00-$5FFF is the readable/writable disk
; transfer buffer: safe as pixels while this game issues NO disk commands.
; The few read-only device pixels at the left edge are a machine limitation.
; =========================================================================
SCREEN = $4000
PAD = $4016
; Writing here tells the emulator that the current picture is finished, so it
; shows a complete frame instead of whatever happens to be on screen mid-draw.
SYNC = $E000
BTN_A = 1
BTN_START = 8
BTN_SELECT = 4
BTN_LEFT = 64
BTN_RIGHT = 128
BTN_JUMP = 17
BTN_CONFIRM = 9
STATE_MENU = 0
STATE_PLAY = 1
STATE_DEAD = 2
STATE_WIN = 3
STATE_PAUSE = 4
STATE_CLEAR = 5
SKY = $37
NIGHT = $05
WHITE = $FF
GOLD = $FC
GRASS = $7C
EARTH = $90
INK = $25

STATE = $00
PLAYER_X = $01
PLAYER_Y = $02
PLAYER_VY = $03
GROUNDED = $04
COINS = $05
ENEMY_X = $06
ENEMY_DIR = $07
FRAME = $08
INPUT = $09
PRESSED = $0A
PREV_INPUT = $0B
OLD_Y = $0C
LEVEL = $0D
LIVES = $0E
COIN_COUNT = $0F
FACING = $10
COYOTE = $11
JUMP_BUFFER = $12
ENEMY_ALIVE = $13
ENEMY_Y = $14
PREV_X = $15
PREV_Y = $16
PREV_ENEMY = $17
SAVED_PLAYER = $18
SAVED_ENEMY = $19
MOVE_DIR = $1A
STEPS = $1B
INDEX = $1C
TEMP = $1D
HUD_DIRTY = $1E
SPIKE_X = $1F
RECT_X = $20
RECT_Y = $21
RECT_W = $22
RECT_H = $23
RECT_COLOR = $24
PTR_LO = $25
PTR_HI = $26
ROWS = $27
SKIP = $28
SOURCE_LO = $29
SOURCE_HI = $2A
SAVE_LO = $2B
SAVE_HI = $2C
FLIP = $2D
COL = $2E
PIXEL = $2F
TEXT_X = $30
TEXT_Y = $31
TEXT_COLOR = $32
TEXT_PTR_LO = $33
TEXT_PTR_HI = $34
GLYPH_LO = $35
GLYPH_HI = $36
TEXT_ROW = $37
TEXT_MASK = $38
TEXT_CHAR = $39
TEXT_OFFSET = $3A
TABLE_OFFSET = $3B
COPY_MODE = $3C
PLAT_X = $40
PLAT_Y = $43
PLAT_W = $46
PLAT_RIGHT = $49
PLAT_BOTTOM = $4C
COIN_X = $50
COIN_Y = $53
PLAYER_SAVE = $0200
ENEMY_SAVE = $0280

.org $1000
start:
        JMP boot
; Define indexed/absolute data before use: this SEMU assembler otherwise
; sizes unresolved forward data labels as zero page during its first pass.
level_spike: .byte 0,58,20
coin_bits: .byte 1,2,4
hud_text: .byte 76,86,32,49,32,32,67,79,73,78,48,47,51,32,32,72,80,51 ; "LV 1  COIN0/3  HP3"
        .byte 0
boot:
        SEI
        CLD
        LDX #$FF
        TXS
        LDA #0
        STA PREV_INPUT
        JSR reset_game
main_loop:
        JSR wait
        JSR main_tick
        JMP main_loop

; Only rising button edges change screens; holding jump cannot skip a screen.
main_tick:
        JSR read_input
        LDA STATE
        CMP #STATE_PLAY
        BEQ tick_play
        CMP #STATE_PAUSE
        BEQ tick_pause
        LDA PRESSED
        AND #BTN_CONFIRM
        BEQ tick_done
        LDA STATE
        BEQ tick_new_game
        CMP #STATE_WIN
        BEQ tick_title
        CMP #STATE_CLEAR
        BEQ tick_next_level
        LDA LIVES
        BEQ tick_title
        JMP reset_level
tick_next_level:
        INC LEVEL
        JMP reset_level
tick_new_game:
        LDA #0
        STA LEVEL
        LDA #3
        STA LIVES
        JMP reset_level
tick_title:
        JMP reset_game
tick_play:
        LDA PRESSED
        AND #BTN_START
        BEQ tick_simulate
        JSR restore_actors
        LDA #STATE_PAUSE
        STA STATE
        JMP draw_pause
tick_simulate:
        JMP play_tick
tick_pause:
        LDA PRESSED
        AND #BTN_SELECT
        BNE tick_title
        LDA PRESSED
        AND #BTN_CONFIRM
        BEQ tick_done
        LDA #STATE_PLAY
        STA STATE
        JSR draw_level
        JMP draw_actors
tick_done:
        RTS

read_input:
        LDA PAD
        STA INPUT
        LDA PREV_INPUT
        EOR #$FF
        AND INPUT
        STA PRESSED
        LDA INPUT
        STA PREV_INPUT
        RTS

reset_game:
        LDA #STATE_MENU
        STA STATE
        LDA #0
        STA LEVEL
        STA FRAME
        STA SAVED_PLAYER
        STA SAVED_ENEMY
        LDA #3
        STA LIVES
        JMP draw_menu

reset_level:
        LDA #STATE_PLAY
        STA STATE
        LDA #8
        STA PLAYER_X
        LDA #108
        STA PLAYER_Y
        LDA #112
        STA ENEMY_Y
        LDA #96
        STA ENEMY_X
        LDA #0
        STA PLAYER_VY
        STA COINS
        STA COIN_COUNT
        STA ENEMY_DIR
        STA FACING
        STA JUMP_BUFFER
        STA FRAME
        STA SAVED_PLAYER
        STA SAVED_ENEMY
        LDA #1
        STA GROUNDED
        STA ENEMY_ALIVE
        LDA #3
        STA COYOTE
        JSR load_level
        JSR draw_level
        JMP draw_actors

load_level:
        LDA LEVEL
        ASL A
        CLC
        ADC LEVEL
        TAY
        LDX #0
load_platform:
        LDA level_x,Y
        STA PLAT_X,X
        LDA level_y,Y
        STA PLAT_Y,X
        CLC
        ADC #6
        STA PLAT_BOTTOM,X
        LDA level_w,Y
        STA PLAT_W,X
        CLC
        ADC PLAT_X,X
        STA PLAT_RIGHT,X
        LDA level_coin_x,Y
        STA COIN_X,X
        LDA level_coin_y,Y
        STA COIN_Y,X
        INY
        INX
        CPX #3
        BNE load_platform
        LDX LEVEL
        LDA level_spike,X
        STA SPIKE_X
        RTS

play_tick:
        INC FRAME
        JSR update_player
        JSR update_enemy
        JSR check_coins
        JSR check_enemy
        JSR check_spikes
        JSR check_exit
        LDA STATE
        CMP #STATE_PLAY
        BNE play_transition
        LDA HUD_DIRTY
        BEQ play_draw
        JSR draw_hud
play_draw:
        ; Erase the old sprites immediately before repainting them, so the
        ; frame never sits on screen with its actors missing.
        JSR restore_actors
        JMP draw_actors
play_transition:
        CMP #STATE_DEAD
        BEQ play_dead
        CMP #STATE_WIN
        BEQ play_win
        JMP draw_clear
play_dead:
        JMP draw_dead
play_win:
        JMP draw_win

; Returns carry set for any solid intersection at the candidate position.
; Strict AABB overlap means touching an edge is legal, penetration is not.
collide_player:
        LDA PLAYER_Y
        CMP #12
        BCC collision_yes
        CMP #109
        BCS collision_yes
        LDX #0
collision_platform:
        LDA PLAYER_X
        CMP PLAT_RIGHT,X
        BCS collision_next
        CLC
        ADC #8
        CMP PLAT_X,X
        BCC collision_next
        BEQ collision_next
        LDA PLAYER_Y
        CMP PLAT_BOTTOM,X
        BCS collision_next
        CLC
        ADC #12
        CMP PLAT_Y,X
        BCC collision_next
        BEQ collision_next
collision_yes:
        SEC
        RTS
collision_next:
        INX
        CPX #3
        BNE collision_platform
        CLC
        RTS

update_player:
        LDA PLAYER_Y
        STA OLD_Y
        LDA #0
        STA MOVE_DIR
        LDA INPUT
        AND #$C0
        CMP #BTN_LEFT
        BNE move_check_right
        LDA #$FF
        STA MOVE_DIR
        LDA #1
        STA FACING
        JMP move_horizontal
move_check_right:
        CMP #BTN_RIGHT
        BNE move_support
        LDA #1
        STA MOVE_DIR
        LDA #0
        STA FACING
move_horizontal:
        LDA #2
        STA STEPS
move_x_step:
        LDA PLAYER_X
        CLC
        ADC MOVE_DIR
        CMP #121
        BCS move_support
        STA PLAYER_X
        JSR collide_player
        BCC move_x_clear
        LDA PLAYER_X
        SEC
        SBC MOVE_DIR
        STA PLAYER_X
        JMP move_support
move_x_clear:
        DEC STEPS
        BNE move_x_step
move_support:
        LDA #0
        STA GROUNDED
        INC PLAYER_Y
        JSR collide_player
        BCC support_air
        LDA PLAYER_VY
        BMI support_air
        LDA #1
        STA GROUNDED
support_air:
        DEC PLAYER_Y
        LDA GROUNDED
        BEQ coyote_decay
        LDA #3
        STA COYOTE
        LDA #0
        STA PLAYER_VY
        JMP buffer_input
coyote_decay:
        LDA COYOTE
        BEQ buffer_input
        DEC COYOTE
buffer_input:
        LDA PRESSED
        AND #BTN_JUMP
        BEQ buffer_decay
        LDA #4
        STA JUMP_BUFFER
        JMP try_jump
buffer_decay:
        LDA JUMP_BUFFER
        BEQ try_jump
        DEC JUMP_BUFFER
try_jump:
        LDA JUMP_BUFFER
        BEQ jump_release
        LDA COYOTE
        BEQ jump_release
        LDA #$F7
        STA PLAYER_VY
        LDA #0
        STA GROUNDED
        STA COYOTE
        STA JUMP_BUFFER
jump_release:
        LDA INPUT
        AND #BTN_JUMP
        BNE vertical_prepare
        LDA PLAYER_VY
        BPL vertical_prepare
        CMP #$FD
        BCS vertical_prepare
        LDA #$FD
        STA PLAYER_VY
vertical_prepare:
        LDA PLAYER_VY
        BEQ vertical_gravity
        BMI vertical_up
        STA STEPS
        LDA #1
        STA MOVE_DIR
        JMP vertical_step
vertical_up:
        EOR #$FF
        CLC
        ADC #1
        STA STEPS
        LDA #$FF
        STA MOVE_DIR
vertical_step:
        LDA PLAYER_Y
        CLC
        ADC MOVE_DIR
        STA PLAYER_Y
        JSR collide_player
        BCC vertical_clear
        LDA PLAYER_Y
        SEC
        SBC MOVE_DIR
        STA PLAYER_Y
        LDA #0
        STA PLAYER_VY
        LDA MOVE_DIR
        BMI vertical_gravity
        LDA #1
        STA GROUNDED
        LDA #3
        STA COYOTE
        RTS
vertical_clear:
        DEC STEPS
        BNE vertical_step
vertical_gravity:
        LDA GROUNDED
        BNE vertical_done
        LDA PLAYER_VY
        BMI gravity_add
        CMP #6
        BCS vertical_done
gravity_add:
        INC PLAYER_VY
vertical_done:
        RTS

update_enemy:
        LDA ENEMY_ALIVE
        BEQ enemy_done
        LDA ENEMY_DIR
        BEQ enemy_left
        INC ENEMY_X
        LDA ENEMY_X
        CMP #116
        BCC enemy_done
        LDA #0
        STA ENEMY_DIR
        RTS
enemy_left:
        DEC ENEMY_X
        LDA ENEMY_X
        CMP #70
        BCS enemy_done
        LDA #1
        STA ENEMY_DIR
enemy_done:
        RTS

check_coins:
        LDA #0
        STA INDEX
coin_check_loop:
        LDX INDEX
        LDA COINS
        AND coin_bits,X
        BNE coin_check_next
        LDA COIN_X,X
        CLC
        ADC #6
        CMP PLAYER_X
        BCC coin_check_next
        BEQ coin_check_next
        LDA PLAYER_X
        CLC
        ADC #8
        CMP COIN_X,X
        BCC coin_check_next
        BEQ coin_check_next
        LDA COIN_Y,X
        CLC
        ADC #8
        CMP PLAYER_Y
        BCC coin_check_next
        BEQ coin_check_next
        LDA PLAYER_Y
        CLC
        ADC #12
        CMP COIN_Y,X
        BCC coin_check_next
        BEQ coin_check_next
        LDA COINS
        ORA coin_bits,X
        STA COINS
        INC COIN_COUNT
        LDA #1
        STA HUD_DIRTY
        ; Coins occupy clear sky. Actors were restored before this erase.
        LDA COIN_X,X
        STA RECT_X
        LDA COIN_Y,X
        STA RECT_Y
        LDA #6
        STA RECT_W
        LDA #8
        STA RECT_H
        LDA #SKY
        STA RECT_COLOR
        JSR draw_rect
coin_check_next:
        INC INDEX
        LDA INDEX
        CMP #3
        BEQ coin_check_done
        JMP coin_check_loop
coin_check_done:
        RTS

check_enemy:
        LDA ENEMY_ALIVE
        BEQ enemy_safe
        LDA PLAYER_X
        CLC
        ADC #8
        CMP ENEMY_X
        BCC enemy_safe
        BEQ enemy_safe
        LDA ENEMY_X
        CLC
        ADC #8
        CMP PLAYER_X
        BCC enemy_safe
        BEQ enemy_safe
        LDA PLAYER_Y
        CLC
        ADC #12
        CMP ENEMY_Y
        BCC enemy_safe
        BEQ enemy_safe
        LDA ENEMY_Y
        CLC
        ADC #8
        CMP PLAYER_Y
        BCC enemy_safe
        BEQ enemy_safe
        LDA PLAYER_VY
        BMI enemy_hurt
        LDA OLD_Y
        CLC
        ADC #12
        CMP ENEMY_Y
        BCC enemy_stomp
        BEQ enemy_stomp
enemy_hurt:
        JMP lose_life
enemy_stomp:
        LDA #0
        STA ENEMY_ALIVE
        STA GROUNDED
        STA COYOTE
        LDA ENEMY_Y
        SEC
        SBC #12
        STA PLAYER_Y
        LDA #$FA
        STA PLAYER_VY
enemy_safe:
        RTS

check_spikes:
        LDA STATE
        CMP #STATE_PLAY
        BNE spikes_safe
        LDA SPIKE_X
        BEQ spikes_safe
        CLC
        ADC #8
        CMP PLAYER_X
        BCC spikes_safe
        BEQ spikes_safe
        LDA PLAYER_X
        CLC
        ADC #8
        CMP SPIKE_X
        BCC spikes_safe
        BEQ spikes_safe
        LDA PLAYER_Y
        CMP #104
        BCC spikes_safe
        JMP lose_life
spikes_safe:
        RTS

lose_life:
        LDA STATE
        CMP #STATE_PLAY
        BNE life_done
        LDA LIVES
        BEQ life_empty
        DEC LIVES
life_empty:
        LDA #STATE_DEAD
        STA STATE
life_done:
        RTS

check_exit:
        LDA STATE
        CMP #STATE_PLAY
        BNE exit_done
        LDA COINS
        CMP #7
        BNE exit_done
        LDA PLAYER_X
        CMP #108
        BCC exit_done
        LDA PLAYER_Y
        CMP #101
        BCC exit_done
        LDA LEVEL
        CMP #2
        BEQ exit_win
        LDA #STATE_CLEAR
        STA STATE
        RTS
exit_win:
        LDA #STATE_WIN
        STA STATE
exit_done:
        RTS

; -------------------------------------------------------------------------
; Safe drawing primitives. Every row computes a small left-edge I/O guard.
; Rectangles clip to 128x128, reject zero sizes, and never wrap screen memory.
; -------------------------------------------------------------------------
row_pointer:
        LDA RECT_Y
        LSR A
        CLC
        ADC #$40
        STA PTR_HI
        LDA RECT_Y
        AND #1
        BEQ row_even
        LDA #$80
row_even:
        CLC
        ADC RECT_X
        STA PTR_LO
        JMP row_guard
row_guard:
        LDA #0
        STA SKIP
        LDA PTR_HI
        CMP #$40
        BEQ guard_input
        CMP #$5D
        BEQ guard_mapper
        CMP #$5E
        BEQ guard_disk
        RTS
guard_input:
        LDA #23
        JMP guard_limit
guard_mapper:
        LDA #4
        JMP guard_limit
guard_disk:
        LDA #8
guard_limit:
        SEC
        SBC PTR_LO
        BCC guard_done
        STA SKIP
guard_done:
        RTS
next_row:
        CLC
        LDA PTR_LO
        ADC #$80
        STA PTR_LO
        BCC next_row_guard
        INC PTR_HI
next_row_guard:
        JMP row_guard

clip_rect:
        LDA RECT_X
        CMP #128
        BCS clip_empty
        LDA RECT_Y
        CMP #128
        BCS clip_empty
        LDA RECT_W
        BEQ clip_empty
        LDA RECT_H
        BEQ clip_empty
        LDA #128
        SEC
        SBC RECT_X
        CMP RECT_W
        BCS clip_height
        STA RECT_W
clip_height:
        LDA #128
        SEC
        SBC RECT_Y
        CMP RECT_H
        BCS clip_ok
        STA RECT_H
clip_ok:
        CLC
        RTS
clip_empty:
        SEC
        RTS
draw_rect:
        JSR clip_rect
        BCS rect_done
        JSR row_pointer
        LDA RECT_H
        STA ROWS
rect_row:
        LDY SKIP
        CPY RECT_W
        BCS rect_advance
        LDA RECT_COLOR
rect_pixel:
        STA (PTR_LO),Y
        INY
        CPY RECT_W
        BNE rect_pixel
rect_advance:
        JSR next_row
        DEC ROWS
        BNE rect_row
rect_done:
        RTS

; Fill only on screen transitions. Keep the controller and disk commands intact.
fill_screen:
        STA RECT_COLOR
        LDA #0
        STA PTR_LO
        LDA #$40
        STA PTR_HI
fill_page:
        JSR row_guard
        LDY SKIP
        LDA RECT_COLOR
fill_pixel:
        STA (PTR_LO),Y
        INY
        BNE fill_pixel
        INC PTR_HI
        LDA PTR_HI
        CMP #$80
        BNE fill_page
        RTS

; Copy rows between framebuffer and an actor's save-under buffer.
; COPY_MODE=0 captures, 1 restores. Both operands use the same row offset.
copy_background:
        JSR row_pointer
        LDA RECT_H
        STA ROWS
copy_row:
        LDY SKIP
        CPY RECT_W
        BCS copy_advance
        LDA COPY_MODE
        BNE restore_pixel
capture_pixel:
        LDA (PTR_LO),Y
        STA (SAVE_LO),Y
        INY
        CPY RECT_W
        BNE capture_pixel
        JMP copy_advance
restore_pixel:
        LDA (SAVE_LO),Y
        STA (PTR_LO),Y
        INY
        CPY RECT_W
        BNE restore_pixel
copy_advance:
        CLC
        LDA SAVE_LO
        ADC RECT_W
        STA SAVE_LO
        BCC copy_no_carry
        INC SAVE_HI
copy_no_carry:
        JSR next_row
        DEC ROWS
        BNE copy_row
        RTS

; Transparent RGB332 sprites, optional horizontal flip. In-bounds callers only.
draw_sprite:
        JSR row_pointer
        LDA RECT_H
        STA ROWS
sprite_row:
        LDA SKIP
        STA COL
sprite_pixel:
        LDY COL
        CPY RECT_W
        BCS sprite_advance
        LDA FLIP
        BEQ sprite_source
        LDA RECT_W
        SEC
        SBC #1
        SEC
        SBC COL
        TAY
sprite_source:
        LDA (SOURCE_LO),Y
        BEQ sprite_transparent
        LDY COL
        STA (PTR_LO),Y
sprite_transparent:
        INC COL
        JMP sprite_pixel
sprite_advance:
        CLC
        LDA SOURCE_LO
        ADC RECT_W
        STA SOURCE_LO
        BCC sprite_no_carry
        INC SOURCE_HI
sprite_no_carry:
        JSR next_row
        DEC ROWS
        BNE sprite_row
        RTS

player_rect:
        LDA #8
        STA RECT_W
        LDA #12
        STA RECT_H
        LDA #<PLAYER_SAVE
        STA SAVE_LO
        LDA #>PLAYER_SAVE
        STA SAVE_HI
        RTS
enemy_rect:
        LDA #8
        STA RECT_W
        STA RECT_H
        LDA ENEMY_Y
        STA RECT_Y
        LDA #<ENEMY_SAVE
        STA SAVE_LO
        LDA #>ENEMY_SAVE
        STA SAVE_HI
        RTS
restore_actors:
        LDA #1
        STA COPY_MODE
        LDA SAVED_PLAYER
        BEQ restore_enemy
        JSR player_rect
        LDA PREV_X
        STA RECT_X
        LDA PREV_Y
        STA RECT_Y
        JSR copy_background
restore_enemy:
        LDA SAVED_ENEMY
        BEQ restore_done
        JSR enemy_rect
        LDA PREV_ENEMY
        STA RECT_X
        JSR copy_background
restore_done:
        LDA #0
        STA SAVED_PLAYER
        STA SAVED_ENEMY
        RTS

draw_actors:
        LDA #0
        STA COPY_MODE
        LDA ENEMY_ALIVE
        BEQ draw_player
        JSR enemy_rect
        LDA ENEMY_X
        STA PREV_ENEMY
        STA RECT_X
        JSR copy_background
        LDA #1
        STA SAVED_ENEMY
        LDA #0
        STA FLIP
        LDA #<enemy_idle
        STA SOURCE_LO
        LDA #>enemy_idle
        STA SOURCE_HI
        LDA FRAME
        AND #4
        BEQ draw_enemy_sprite
        LDA #<enemy_walk
        STA SOURCE_LO
        LDA #>enemy_walk
        STA SOURCE_HI
draw_enemy_sprite:
        JSR draw_sprite
draw_player:
        JSR player_rect
        LDA PLAYER_X
        STA PREV_X
        STA RECT_X
        LDA PLAYER_Y
        STA PREV_Y
        STA RECT_Y
        JSR copy_background
        LDA #1
        STA SAVED_PLAYER
        LDA FACING
        STA FLIP
        LDA #<player_idle
        STA SOURCE_LO
        LDA #>player_idle
        STA SOURCE_HI
        LDA GROUNDED
        BEQ player_air_sprite
        LDA INPUT
        AND #$C0
        BEQ player_sprite_ready
        LDA FRAME
        AND #2
        BEQ player_sprite_ready
        LDA #<player_walk
        STA SOURCE_LO
        LDA #>player_walk
        STA SOURCE_HI
        JMP player_sprite_ready
player_air_sprite:
        LDA #<player_jump
        STA SOURCE_LO
        LDA #>player_jump
        STA SOURCE_HI
player_sprite_ready:
        JSR draw_sprite
        ; Every gameplay picture ends here: hand the finished frame to the host.
        JMP present

; -------------------------------------------------------------------------
; Text. X/Y hold string address. ASCII A indexes glyph ZERO, not glyph one.
; Digits and punctuation have separate bounded tables; unknown bytes use '?'.
; Text terminates at NUL or the right/bottom edge. Both pointers handle carry.
; -------------------------------------------------------------------------
draw_text:
        STX TEXT_PTR_LO
        STY TEXT_PTR_HI
text_next:
        LDA TEXT_X
        CMP #126
        BCS text_done
        LDA TEXT_Y
        CMP #124
        BCS text_done
        LDY #0
        LDA (TEXT_PTR_LO),Y
        BEQ text_done
        STA TEXT_CHAR
        JSR draw_glyph
        LDA TEXT_X
        CLC
        ADC #4
        STA TEXT_X
        INC TEXT_PTR_LO
        BNE text_next
        INC TEXT_PTR_HI
        JMP text_next
text_done:
        RTS

select_font:
        LDA TEXT_CHAR
        CMP #65
        BCC font_number
        CMP #91
        BCS font_special
        SEC
        SBC #65
        STA TEXT_OFFSET
        LDA #<font_alpha
        STA GLYPH_LO
        LDA #>font_alpha
        STA GLYPH_HI
        JMP font_offset
font_number:
        CMP #48
        BCC font_special
        CMP #58
        BCS font_special
        SEC
        SBC #48
        STA TEXT_OFFSET
        LDA #<font_digits
        STA GLYPH_LO
        LDA #>font_digits
        STA GLYPH_HI
font_offset:
        LDA TEXT_OFFSET
        ASL A
        ASL A
        CLC
        ADC TEXT_OFFSET
        CLC
        ADC GLYPH_LO
        STA GLYPH_LO
        BCC font_ready
        INC GLYPH_HI
font_ready:
        RTS
font_special:
        LDX #<font_question
        LDY #>font_question
        CMP #32
        BNE font_try_slash
        LDX #<font_space
        LDY #>font_space
font_try_slash:
        CMP #47
        BNE font_try_dash
        LDX #<font_slash
        LDY #>font_slash
font_try_dash:
        CMP #45
        BNE font_selected
        LDX #<font_dash
        LDY #>font_dash
font_selected:
        STX GLYPH_LO
        STY GLYPH_HI
        RTS

draw_glyph:
        JSR select_font
        LDA TEXT_X
        STA RECT_X
        LDA TEXT_Y
        STA RECT_Y
        JSR row_pointer
        LDA #0
        STA TEXT_ROW
glyph_row:
        LDY TEXT_ROW
        LDA (GLYPH_LO),Y
        STA TEXT_MASK
        LDY #0
        LDA #4
        STA TEXT_OFFSET
glyph_pixel:
        CPY SKIP
        BCC glyph_next_pixel
        LDA TEXT_MASK
        AND TEXT_OFFSET
        BEQ glyph_next_pixel
        LDA TEXT_COLOR
        STA (PTR_LO),Y
glyph_next_pixel:
        LSR TEXT_OFFSET
        INY
        CPY #3
        BNE glyph_pixel
        JSR next_row
        INC TEXT_ROW
        LDA TEXT_ROW
        CMP #5
        BNE glyph_row
        RTS

; -------------------------------------------------------------------------
; Static scenery, HUD and screens. Rect tables: x,y,width,height,color.
; -------------------------------------------------------------------------
draw_rect_table:
        LDA #0
        STA TABLE_OFFSET
table_next:
        LDY TABLE_OFFSET
        LDA (SOURCE_LO),Y
        CMP #$FF
        BEQ table_done
        STA RECT_X
        INY
        LDA (SOURCE_LO),Y
        STA RECT_Y
        INY
        LDA (SOURCE_LO),Y
        STA RECT_W
        INY
        LDA (SOURCE_LO),Y
        STA RECT_H
        INY
        LDA (SOURCE_LO),Y
        STA RECT_COLOR
        INY
        STY TABLE_OFFSET
        JSR draw_rect
        JMP table_next
table_done:
        RTS

draw_level:
        LDA #SKY
        JSR fill_screen
        LDA #<scenery
        STA SOURCE_LO
        LDA #>scenery
        STA SOURCE_HI
        JSR draw_rect_table
        JSR draw_platforms
        JSR draw_coins
        JSR draw_flag
        JSR draw_spikes
        JMP draw_hud

draw_platforms:
        LDA #0
        STA INDEX
platform_draw_loop:
        LDX INDEX
        LDA PLAT_X,X
        STA RECT_X
        LDA PLAT_Y,X
        STA RECT_Y
        LDA PLAT_W,X
        STA RECT_W
        LDA #6
        STA RECT_H
        LDA #EARTH
        STA RECT_COLOR
        JSR draw_rect
        LDA #2
        STA RECT_H
        LDA #GRASS
        STA RECT_COLOR
        JSR draw_rect
        ; Dark rock seam and a bright inset on the grassy lip.
        LDX INDEX
        LDA PLAT_Y,X
        CLC
        ADC #5
        STA RECT_Y
        LDA #1
        STA RECT_H
        LDA #$48
        STA RECT_COLOR
        JSR draw_rect
        INC INDEX
        LDA INDEX
        CMP #3
        BNE platform_draw_loop
        RTS

draw_coins:
        LDA #0
        STA INDEX
coin_draw_loop:
        LDX INDEX
        LDA COINS
        AND coin_bits,X
        BNE coin_draw_next
        LDA COIN_X,X
        STA RECT_X
        LDA COIN_Y,X
        STA RECT_Y
        LDA #6
        STA RECT_W
        LDA #8
        STA RECT_H
        LDA #0
        STA FLIP
        LDA #<coin_sprite
        STA SOURCE_LO
        LDA #>coin_sprite
        STA SOURCE_HI
        JSR draw_sprite
coin_draw_next:
        INC INDEX
        LDA INDEX
        CMP #3
        BNE coin_draw_loop
        RTS

draw_flag:
        LDA #<flag_rects
        STA SOURCE_LO
        LDA #>flag_rects
        STA SOURCE_HI
        JMP draw_rect_table

draw_spikes:
        LDA SPIKE_X
        BEQ spike_draw_done
        STA RECT_X
        LDA #118
        STA RECT_Y
        LDA #8
        STA RECT_W
        LDA #2
        STA RECT_H
        LDA #INK
        STA RECT_COLOR
        JSR draw_rect
        INC RECT_X
        LDA #115
        STA RECT_Y
        LDA #2
        STA RECT_W
        LDA #4
        STA RECT_H
        LDA #WHITE
        STA RECT_COLOR
        JSR draw_rect
        LDA RECT_X
        CLC
        ADC #4
        STA RECT_X
        JMP draw_rect
spike_draw_done:
        RTS

draw_hud:
        LDA #0
        STA HUD_DIRTY
        STA RECT_X
        LDA #1
        STA RECT_Y
        LDA #128
        STA RECT_W
        LDA #9
        STA RECT_H
        LDA #NIGHT
        STA RECT_COLOR
        JSR draw_rect
        LDA LEVEL
        CLC
        ADC #49
        STA hud_text+3
        LDA COIN_COUNT
        CLC
        ADC #48
        STA hud_text+10
        LDA LIVES
        CLC
        ADC #48
        STA hud_text+17
        LDA #5
        STA TEXT_X
        LDA #3
        STA TEXT_Y
        LDA #WHITE
        STA TEXT_COLOR
        LDX #<hud_text
        LDY #>hud_text
        JSR draw_text
        LDA #90
        STA TEXT_X
        LDA #GOLD
        STA TEXT_COLOR
        LDX #<hud_goal
        LDY #>hud_goal
        JMP draw_text

; A centered panel leaves the few reserved device pixels outside the text.
draw_panel:
        LDA #NIGHT
        JSR fill_screen
        LDA #<panel_rects
        STA SOURCE_LO
        LDA #>panel_rects
        STA SOURCE_HI
        JSR draw_rect_table
        LDA #WHITE
        STA TEXT_COLOR
        RTS
draw_menu:
        JSR draw_panel
        LDA #32
        STA TEXT_X
        LDA #24
        STA TEXT_Y
        LDA #GOLD
        STA TEXT_COLOR
        LDX #<title_text
        LDY #>title_text
        JSR draw_text
        LDA #22
        STA TEXT_X
        LDA #36
        STA TEXT_Y
        LDA #WHITE
        STA TEXT_COLOR
        LDX #<subtitle_text
        LDY #>subtitle_text
        JSR draw_text
        LDA #20
        STA TEXT_X
        LDA #52
        STA TEXT_Y
        LDX #<move_text
        LDY #>move_text
        JSR draw_text
        LDA #20
        STA TEXT_X
        LDA #62
        STA TEXT_Y
        LDX #<jump_text
        LDY #>jump_text
        JSR draw_text
        LDA #20
        STA TEXT_X
        LDA #72
        STA TEXT_Y
        LDX #<goal_text
        LDY #>goal_text
        JSR draw_text
        LDA #20
        STA TEXT_X
        LDA #82
        STA TEXT_Y
        LDX #<stomp_text
        LDY #>stomp_text
        JSR draw_text
        LDA #26
        STA TEXT_X
        LDA #101
        STA TEXT_Y
        LDA #GOLD
        STA TEXT_COLOR
        LDX #<confirm_text
        LDY #>confirm_text
        JSR draw_text
        JMP present

draw_pause:
        JSR draw_panel
        LDA #52
        STA TEXT_X
        LDA #32
        STA TEXT_Y
        LDX #<pause_text
        LDY #>pause_text
        JSR draw_text
        LDA #26
        STA TEXT_X
        LDA #54
        STA TEXT_Y
        LDX #<resume_text
        LDY #>resume_text
        JSR draw_text
        LDA #24
        STA TEXT_X
        LDA #74
        STA TEXT_Y
        LDX #<menu_text
        LDY #>menu_text
        JSR draw_text
        JMP present

draw_dead:
        JSR draw_panel
        LDA #46
        STA TEXT_X
        LDA #32
        STA TEXT_Y
        LDA #$F4
        STA TEXT_COLOR
        LDX #<ouch_text
        LDY #>ouch_text
        LDA LIVES
        BNE dead_title_ready
        LDX #<dead_text
        LDY #>dead_text
dead_title_ready:
        JSR draw_text
        LDA #26
        STA TEXT_X
        LDA #55
        STA TEXT_Y
        LDA #WHITE
        STA TEXT_COLOR
        LDX #<retry_text
        LDY #>retry_text
        LDA LIVES
        BNE dead_hint_ready
        LDX #<again_text
        LDY #>again_text
dead_hint_ready:
        JSR draw_text
        JMP screen_confirm

draw_clear:
        JSR draw_panel
        LDA #42
        STA TEXT_X
        LDA #32
        STA TEXT_Y
        LDX #<clear_text
        LDY #>clear_text
        JSR draw_text
        LDA #34
        STA TEXT_X
        LDA #55
        STA TEXT_Y
        LDX #<next_text
        LDY #>next_text
        JSR draw_text
        JMP screen_confirm

draw_win:
        JSR draw_panel
        LDA #50
        STA TEXT_X
        LDA #30
        STA TEXT_Y
        LDA #GOLD
        STA TEXT_COLOR
        LDX #<win_text
        LDY #>win_text
        JSR draw_text
        LDA #28
        STA TEXT_X
        LDA #48
        STA TEXT_Y
        LDA #WHITE
        STA TEXT_COLOR
        LDX #<complete_text
        LDY #>complete_text
        JSR draw_text
        LDA #34
        STA TEXT_X
        LDA #64
        STA TEXT_Y
        LDX #<thanks_text
        LDY #>thanks_text
        JSR draw_text
screen_confirm:
        LDA #26
        STA TEXT_X
        LDA #88
        STA TEXT_Y
        LDA #GOLD
        STA TEXT_COLOR
        LDX #<confirm_text
        LDY #>confirm_text
        JSR draw_text
        JMP present

; Save-under rendering costs roughly one host frame. This small delay prevents
; idle menus from racing; gameplay remains responsive at the default CPU speed.
wait:
        LDX #3
wait_outer:
        LDY #80
wait_inner:
        DEY
        BNE wait_inner
        DEX
        BNE wait_outer
        RTS

; Hand the picture on screen to the host. The emulator presents a frame when
; the program says it is done painting, so nothing half drawn is ever shown.
; A program that never writes SYNC keeps the old present-every-slice behaviour.
present:
        LDA #1
        STA SYNC
        RTS

level_x:      .byte 24,58,90, 14,48,88, 28,66,30
level_y:      .byte 94,68,42, 92,66,40, 94,70,44
level_w:      .byte 30,32,32, 28,30,30, 28,28,30
level_coin_x: .byte 36,70,108, 24,60,104, 40,78,40
level_coin_y: .byte 84,58,32, 82,56,30, 84,60,34

; Sky decorations deliberately stay outside all collectible footprints.
scenery:
        .byte 104,15,12,12,$7F, 107,13,6,16,$7F
        .byte 6,24,16,4,$BF, 10,21,8,8,$DF
        .byte 48,16,22,3,$BF, 53,13,10,7,$DF
        .byte 0,120,128,8,$90, 0,120,128,2,$7C
        .byte 0,122,128,1,$30, 0,127,128,1,$48
        .byte 5,125,8,1,$B4, 26,124,5,1,$B4
        .byte 45,126,9,1,$48, 63,124,7,1,$B4
        .byte 89,125,9,1,$48, 114,124,7,1,$B4
        .byte $FF
flag_rects:
        .byte 117,98,1,22,$FF, 118,99,8,6,$7C
        .byte 118,99,8,1,$FC, 115,118,5,2,$25
        .byte $FF
panel_rects:
        .byte 8,15,112,99,$25, 9,16,110,97,$06
        .byte 9,16,110,2,$3B, 16,43,96,1,$25
        .byte 0,120,128,8,$90, 0,120,128,2,$7C
        .byte 14,8,2,2,$FF, 111,6,2,2,$7F
        .byte $FF
hud_goal: .byte 70,76,65,71 ; "FLAG"
        .byte 0
title_text: .byte 83,75,89,66,79,85,78,68 ; "SKYBOUND"
        .byte 0
subtitle_text: .byte 84,72,82,69,69,32,76,73,84,84,76,69,32,87,79,82,76,68,83 ; "THREE LITTLE WORLDS"
        .byte 0
move_text: .byte 65,82,82,79,87,83,32,45,32,77,79,86,69 ; "ARROWS - MOVE"
        .byte 0
jump_text: .byte 88,32,47,32,85,80,32,45,32,74,85,77,80 ; "X / UP - JUMP"
        .byte 0
goal_text: .byte 51,32,67,79,73,78,83,32,84,72,69,78,32,70,76,65,71 ; "3 COINS THEN FLAG"
        .byte 0
stomp_text: .byte 83,84,79,77,80,32,84,72,69,32,66,69,69,84,76,69,83 ; "STOMP THE BEETLES"
        .byte 0
confirm_text: .byte 80,82,69,83,83,32,88,32,47,32,69,78,84,69,82 ; "PRESS X / ENTER"
        .byte 0
pause_text: .byte 80,65,85,83,69,68 ; "PAUSED"
        .byte 0
resume_text: .byte 69,78,84,69,82,32,45,32,82,69,83,85,77,69 ; "ENTER - RESUME"
        .byte 0
menu_text: .byte 82,83,72,73,70,84,32,45,32,84,73,84,76,69 ; "RSHIFT - TITLE"
        .byte 0
ouch_text: .byte 84,82,89,32,65,71,65,73,78 ; "TRY AGAIN"
        .byte 0
dead_text: .byte 71,65,77,69,32,79,86,69,82 ; "GAME OVER"
        .byte 0
retry_text: .byte 82,69,84,82,89,32,84,72,73,83,32,83,84,65,71,69 ; "RETRY THIS STAGE"
        .byte 0
again_text: .byte 65,32,78,69,87,32,65,68,86,69,78,84,85,82,69 ; "A NEW ADVENTURE"
        .byte 0
clear_text: .byte 83,84,65,71,69,32,67,76,69,65,82 ; "STAGE CLEAR"
        .byte 0
next_text: .byte 79,78,32,84,79,32,84,72,69,32,78,69,88,84 ; "ON TO THE NEXT"
        .byte 0
win_text: .byte 89,79,85,32,87,73,78 ; "YOU WIN"
        .byte 0
complete_text: .byte 65,76,76,32,87,79,82,76,68,83,32,67,76,69,65,82,69,68 ; "ALL WORLDS CLEARED"
        .byte 0
thanks_text: .byte 78,73,67,69,32,74,85,77,80,73,78,71 ; "NICE JUMPING"
        .byte 0

; Hand-drawn RGB332 sprite data. $00 is transparent, $25 is the outline.
; Player frames face right; the renderer mirrors rows when facing left.
; Every player frame is 8x12 with visible soles on the final row.

player_idle: ; 8x12
        .byte $00,$00,$25,$25,$25,$25,$00,$00
        .byte $00,$25,$E8,$E8,$E8,$E8,$25,$00
        .byte $25,$E8,$FC,$FC,$E8,$E8,$E8,$25
        .byte $00,$25,$25,$FA,$FA,$FA,$FA,$25
        .byte $00,$00,$25,$FA,$FF,$25,$FA,$25
        .byte $00,$00,$25,$FA,$FA,$FA,$FA,$25
        .byte $00,$25,$E8,$E8,$25,$FA,$25,$00
        .byte $25,$E8,$1A,$1A,$1A,$25,$25,$00
        .byte $25,$1A,$25,$1A,$1A,$1A,$FA,$25
        .byte $00,$25,$2F,$2F,$2F,$2F,$25,$00
        .byte $00,$25,$2F,$25,$25,$2F,$25,$00
        .byte $25,$49,$49,$25,$25,$49,$49,$25

player_walk: ; 8x12
        .byte $00,$00,$25,$25,$25,$25,$00,$00
        .byte $00,$25,$E8,$E8,$E8,$E8,$25,$00
        .byte $25,$E8,$FC,$FC,$E8,$E8,$E8,$25
        .byte $00,$25,$25,$FA,$FA,$FA,$FA,$25
        .byte $00,$00,$25,$FA,$FF,$25,$FA,$25
        .byte $00,$00,$25,$FA,$FA,$FA,$FA,$25
        .byte $00,$25,$E8,$E8,$25,$FA,$25,$00
        .byte $25,$E8,$1A,$1A,$1A,$FA,$FA,$25
        .byte $00,$25,$25,$1A,$1A,$1A,$25,$00
        .byte $00,$00,$25,$2F,$2F,$2F,$25,$00
        .byte $00,$25,$2F,$2F,$25,$25,$2F,$25
        .byte $25,$49,$49,$25,$00,$00,$49,$25

player_jump: ; 8x12
        .byte $00,$00,$25,$25,$25,$25,$00,$00
        .byte $00,$25,$E8,$E8,$E8,$E8,$25,$00
        .byte $25,$E8,$FC,$FC,$E8,$E8,$E8,$25
        .byte $00,$25,$25,$FA,$FA,$FA,$FA,$25
        .byte $00,$00,$25,$FA,$FF,$25,$FA,$25
        .byte $25,$00,$25,$FA,$FA,$FA,$FA,$25
        .byte $25,$FA,$E8,$E8,$25,$FA,$25,$00
        .byte $00,$25,$1A,$1A,$1A,$FA,$FA,$25
        .byte $00,$25,$1A,$1A,$1A,$1A,$25,$00
        .byte $25,$49,$2F,$2F,$2F,$25,$00,$00
        .byte $25,$49,$25,$25,$2F,$2F,$25,$00
        .byte $00,$00,$00,$00,$25,$49,$49,$25

enemy_idle: ; 8x8
        .byte $00,$00,$25,$00,$00,$25,$00,$00
        .byte $00,$00,$25,$00,$00,$25,$00,$00
        .byte $00,$25,$25,$25,$25,$25,$25,$00
        .byte $25,$AF,$83,$83,$83,$AF,$83,$25
        .byte $25,$83,$83,$25,$83,$83,$FF,$25
        .byte $25,$83,$63,$25,$63,$83,$25,$25
        .byte $00,$25,$83,$83,$83,$83,$25,$00
        .byte $25,$00,$25,$00,$00,$25,$00,$25

enemy_walk: ; 8x8
        .byte $00,$25,$00,$00,$00,$00,$25,$00
        .byte $00,$00,$25,$00,$00,$25,$00,$00
        .byte $00,$25,$25,$25,$25,$25,$25,$00
        .byte $25,$AF,$83,$83,$83,$AF,$83,$25
        .byte $25,$83,$83,$25,$83,$83,$FF,$25
        .byte $25,$83,$63,$25,$63,$83,$25,$25
        .byte $00,$25,$83,$83,$83,$83,$25,$00
        .byte $00,$25,$00,$25,$25,$00,$25,$00

coin_sprite: ; 6x8
        .byte $00,$00,$25,$25,$00,$00
        .byte $00,$25,$FC,$FC,$25,$00
        .byte $25,$FC,$FF,$FC,$FC,$25
        .byte $25,$FC,$FF,$FC,$F0,$25
        .byte $25,$FC,$FF,$FC,$F0,$25
        .byte $25,$FC,$FC,$FC,$F0,$25
        .byte $00,$25,$F0,$F0,$25,$00
        .byte $00,$00,$25,$25,$00,$00

; 3x5 glyphs, one row per byte; bits 2..0 are left-to-right pixels.
; Glyph address = font_alpha + (ASCII - 65) * 5, likewise for digits.
font_alpha:
        .byte 2,5,7,5,5 ; A
        .byte 6,5,6,5,6 ; B
        .byte 3,4,4,4,3 ; C
        .byte 6,5,5,5,6 ; D
        .byte 7,4,6,4,7 ; E
        .byte 7,4,6,4,4 ; F
        .byte 3,4,5,5,3 ; G
        .byte 5,5,7,5,5 ; H
        .byte 7,2,2,2,7 ; I
        .byte 1,1,1,5,2 ; J
        .byte 5,5,6,5,5 ; K
        .byte 4,4,4,4,7 ; L
        .byte 5,7,7,5,5 ; M
        .byte 5,7,7,7,5 ; N
        .byte 2,5,5,5,2 ; O
        .byte 6,5,6,4,4 ; P
        .byte 2,5,5,3,1 ; Q
        .byte 6,5,6,5,5 ; R
        .byte 3,4,2,1,6 ; S
        .byte 7,2,2,2,2 ; T
        .byte 5,5,5,5,7 ; U
        .byte 5,5,5,5,2 ; V
        .byte 5,5,7,7,5 ; W
        .byte 5,5,2,5,5 ; X
        .byte 5,5,2,2,2 ; Y
        .byte 7,1,2,4,7 ; Z

font_digits:
        .byte 7,5,5,5,7 ; 0
        .byte 2,6,2,2,7 ; 1
        .byte 6,1,2,4,7 ; 2
        .byte 6,1,2,1,6 ; 3
        .byte 5,5,7,1,1 ; 4
        .byte 7,4,6,1,6 ; 5
        .byte 3,4,6,5,2 ; 6
        .byte 7,1,2,2,2 ; 7
        .byte 2,5,2,5,2 ; 8
        .byte 2,5,3,1,6 ; 9

font_space:    .byte 0,0,0,0,0
font_question: .byte 6,1,2,0,2
font_slash:    .byte 1,1,2,4,4
font_dash:     .byte 0,0,7,0,0
