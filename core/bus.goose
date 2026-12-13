// Gooswan bus/system: WonderSwan memory map, I/O ports, timers,
// interrupt latching and delivery, and machine boot and frame execution.
namespace core;

// ---- WonderSwan machine mode (selected by the "ws" CLI argument) ----
// The SST harness keeps using the flat 1 MB array; in WS mode the physical
// address goes through the WonderSwan memory map instead: 64 KB internal
// RAM, a cartridge SRAM window, two banked ROM windows and the linear ROM
// window, all with (bank << 16 | offset) % rom_size addressing, matching
// Swanium's bus. Internal RAM stays in mem[0..0x10000) so the screen map
// and variables can be read back directly by the runner.
var cpu_halted: bool = false;

var ws_mode: bool    = false;
var rom:     u8[>..] = [];
// Cartridge SRAM, sized from the footer's save-type byte as Swanium does
// (0 = none: the window reads open bus and ignores writes).
var sram:      u8[524288] = [0; 524288];
var sram_size: i64        = 0;
fn sram_size_from_code(c: i64) -> i64 {
    if c == 0x01 { return 8192; } if c == 0x02 { return 32768; } if c == 0x03 { return 131072; }
    if c == 0x04 { return 262144; } if c == 0x05 { return 524288; }
    return 0;
}
var bk_ram:      i64      = 0xFF; // BANK_RAM
var bk_rom0:     i64      = 0xFF; // BANK_ROM0
var bk_rom1:     i64      = 0xFF; // BANK_ROM1
var bk_linear:   i64      = 0xFF; // BANK_LINEAR
var io_ports:    u8[256]  = [0; 256];
var int_cause:   i64      = 0;
var sys_ctrl1:   i64      = 0x02; // SYSTEM_CTRL1: bits 0,1,7 are sticky identity bits (bit1 = colour-capable), bits 2,3 writable
var last_tick:   i64      = 0;    // ws_cycles value at the previous ws_line_events call
var key_select:  i64      = 0;
var keys_state:  i64      = 0; // Y1-4 bits 0-3, X1-4 bits 4-7, Start bit 9, A bit 10, B bit 11
var ws_cycles:   i64      = 0; // total CPU cycles since reset (WS mode): drives the scanline model
var last_line:   i64      = 0; // scanline the model has advanced to (0..158)
var io_wmask_m:  i64[256] = [0; 256];  // SPHINX mono-mode port write masks (WSHWTest ioRegMasksSPHINXMono)
var io_always_m: i64[256] = [0; 256];  // SPHINX mono-mode port always-set read bits
var io_wmask_c:  i64[256] = [0; 256];  // SPHINX colour-mode port write masks (WSHWTest ioRegMasksSPHINX)
var io_always_c: i64[256] = [0; 256];  // SPHINX colour-mode port always-set read bits

fn rd8(p: i64) -> u8 {
    if !ws_mode { return mem[p]; }
    if boot_enabled && p >= 0x100000 - boot_size { return boot_image[p - (0x100000 - boot_size)]; }
    if p < 0x10000 { if model_mono && p >= 0x4000 { return 0x90; } return mem[p]; }  // mono: 16 KB of WRAM, open bus above
    if p < 0x20000 { if sram_size == 0 { return 0x90; } return sram[sram_base | ((p & 0xFFFF) & sram_mask)]; }
    if rom.len == 0 { return 0xFF; }
    // Banked windows and the linear window decode as Swanium's cartridge:
    // (bank << 16 | offset) and (C0 << 20 | address), modulo the ROM. A
    // non-power-of-two image (WSHWTest's 768 KB) sits at the top of the
    // next power-of-two space, as on a real cartridge; below it is open bus.
    // rom_span is a power of two, so the modulo is a mask; the bank part
    // is precomputed into rom0_base/rom1_base/linear_base on bank writes
    // (refresh_bank_bases), leaving one OR and one subtract per read.
    var off: i64 = 0;
    if p < 0x30000 { off = rom0_base | ((p & 0xFFFF) & rom_mask); }
    else if p < 0x40000 { off = rom1_base | ((p & 0xFFFF) & rom_mask); }
    else { off = linear_base | ((p & 0xFFFFF) & rom_mask); }
    let idx: i64 = off - rom_bias;
    if idx < 0 { return 0xFF; }
    return rom[idx];
}

// Bandai 2003 carts (footer mapper byte 1) extend each bank register with
// a high byte (ports 0xD0-0xD5, 16-bit banks); the 2001 ignores them.
var mapper_2003: bool = false;
var bk_ram_hi:   i64  = 0xFF;
var bk_rom0_hi:  i64  = 0xFF;
var bk_rom1_hi:  i64  = 0xFF;
var rom_span:    i64  = 1; // smallest power of two >= the ROM size
fn ram_bank() -> i64 { if mapper_2003 { return bk_ram | (bk_ram_hi << 8); } return bk_ram; }
fn rom0_bank() -> i64 { if mapper_2003 { return bk_rom0 | (bk_rom0_hi << 8); } return bk_rom0; }
fn rom1_bank() -> i64 { if mapper_2003 { return bk_rom1 | (bk_rom1_hi << 8); } return bk_rom1; }

// Precomputed window bases for rd8/wb8 (see there): the bank part of
// each window address, already masked into the ROM/SRAM space, plus
// the masks and the top-alignment bias. Derived state only: refreshed
// wherever a bank register, the mapper flag, rom_span or sram_size
// changes (bank port writes, ws_boot, state restore), never saved.
var rom_mask:    i64 = 0;
var rom_bias:    i64 = 0;
var rom0_base:   i64 = 0;
var rom1_base:   i64 = 0;
var linear_base: i64 = 0;
var sram_mask:   i64 = 0;
var sram_base:   i64 = 0;
fn refresh_bank_bases() {
    rom_mask = rom_span - 1;
    rom_bias = rom_span - rom.len;
    rom0_base = (rom0_bank() << 16) & rom_mask;
    rom1_base = (rom1_bank() << 16) & rom_mask;
    linear_base = (bk_linear << 20) & rom_mask;
    sram_mask = if sram_size > 0 { sram_size - 1 } else { 0 };
    sram_base = (ram_bank() << 16) & sram_mask;
}

// CPU read of I/O port p (0x00-0xFF). Ports with live hardware state
// (line counter, interrupt cause, keypad, EEPROM/RTC, mixer readback,
// bank registers) are answered from that state; everything else reads
// the stored byte through the SPHINX mask for the current mode.
fn port_rd(p: i64) -> i64 {
    apu_flush();  // deferred APU state must be current before any port observation
    let sample = match dbg_op { 0xE4 => 4, 0xE5 => 5, 0xEC, 0xED => 2, _ => 0 };
    if ws_mode && sample > 0 {
        if sweep_prepaid == 0 { sweep_advance(sample); sweep_prepaid = sample; }
        // Timer counters are sampled on the I/O bus inside IN. A scanline
        // boundary crossed before that point must already have clocked them.
        if cyc_in_exec && p >= HBLANK_TIMER_COUNTER && p <= VBLANK_TIMER_COUNTER + 1 {
            ws_scanline_events(ws_cycles + sample);
        }
    }
    if p == LCD_LINE { return (ws_cycles % FRAME_CYCLES) / 256; }
    if p == SYSTEM_CTRL1 { return sys_ctrl1; }  // (drives the SPHINX flag variants in test ROMs)
    if p == SND_OUTPUT_CTRL { return (io_ports[SND_OUTPUT_CTRL] as i64) & 0x0F; }  // only the low 4 bits exist (bit 7 is a status bit, unread here)
    if p >= SND_CH_OUT_R && p <= SND_CH_OUT_LR + 1 { return apu_out_port(p); }  // current mixer levels
    if p == SND_RANDOM { return lfsr & 0xFF; }
    if p == SND_RANDOM + 1 { return (lfsr >> 8) & 0xFF; }
    if p == INT_BASE {  // read as INT_VECTOR: on mono the low 3 bits report the highest pending cause (ws-test-suite soc/interrupts); colour reads them as 0 (WSHWTest)
        var v: i64 = (io_ports[INT_BASE] as i64) & 0xF8;
        if model_mono { var bit: i64 = 7; while bit > 0 && ((int_cause >> bit) & 1) == 0 { bit -= 1; } v |= bit; }
        return v;
    }
    if p == SERIAL_DATA { return if serial_attached { serial_read() } else { 0 }; }
    if p == SERIAL_STATUS && serial_attached { return serial_status(); }
    if p == INT_CAUSE { refresh_serial(); return int_cause; }  // (the TX-ready level re-asserts on read)
    if p == KEYPAD {  // selector echoed back, selected scan groups OR-ed into the low nibble
        var v: i64 = key_select;
        if (key_select & 0x10) != 0 { v |= keys_state & 0x0F; }
        if (key_select & 0x20) != 0 { v |= (keys_state >> 4) & 0x0F; }
        if (key_select & 0x40) != 0 { v |= (keys_state >> 8) & 0x0F; }
        return v;
    }
    if p == IEEP_DATA { return ee_output[1] & 0xFF; }  // IEEPROM data: the READ output latch, not the input shadow
    if p == IEEP_DATA + 1 { return (ee_output[1] >> 8) & 0xFF; }
    if p == IEEP_CTRL { return ie_status_read(); }  // IEEPROM status: ready | done | protect fault (reading polls the read delay)
    if p >= CEEP_DATA && p <= CEEP_CMD + 1 { if cart_eeprom { return io_ports[p]; } return 0xFF; }  // cart EEPROM latches, else open bus
    if p == CEEP_CTRL { if cart_eeprom { return 0x02 | ((io_ports[CEEP_CTRL] as i64) & 1); } return 0xFF; }  // cart EEPROM status: ready | DONE
    if p == SDMA_CTRL && ppu_color_mode() { return (io_ports[SDMA_CTRL] as i64) & 0xDF; }  // ENABLE reads live (it self-clears on a zero length / at the end), bit 5 does not exist
    if p == RTC_CMD { return if rtc_present { rtc_read_command() } else { 0x90 }; }  // cartridge RTC command/status, open bus when absent
    if p == RTC_DATA { return if rtc_present { rtc_read_data() } else { 0x90 }; }     // cartridge RTC data
    if p >= BANK16_RAM && p <= BANK16_ROM1 + 1 {  // Bandai 2003 bank registers (low bytes alias C1-C3), open bus on the 2001
        if !mapper_2003 { return 0x90; }
        if p == BANK16_RAM { return bk_ram; } if p == BANK16_RAM + 1 { return bk_ram_hi; } if p == BANK16_ROM0 { return bk_rom0; }
        if p == BANK16_ROM0 + 1 { return bk_rom0_hi; } if p == BANK16_ROM1 { return bk_rom1; } return bk_rom1_hi;
    }
    if p == BANK_LINEAR { return bk_linear; }
    if p == BANK_RAM { return bk_ram; }
    if p == BANK_ROM0 { return bk_rom0; }
    if p == BANK_ROM1 { return bk_rom1; }
    if p >= 0xB8 { return io_ports[p]; }  // past the SPHINX mask table: the stored byte
    if ppu_color_mode() { return (io_ports[p] & io_wmask_c[p]) | io_always_c[p]; }  // colour mode (colour model + SYSTEM_CTRL2 bit 7) selects the mask set
    return (io_ports[p] & io_wmask_m[p]) | io_always_m[p];
}
fn hexval(c: i64) -> i64 {
    if c >= 48 && c <= 57 { return c - 48; }
    if c >= 97 && c <= 102 { return c - 87; }
    return 0;
}
// SPHINX I/O register masks, transcribed from WSHWTest's
// ioRegMasksSPHINXMono / ioRegMasksSPHINX tables: one 4-hex-digit
// entry per port 0x00-0xB7 (184 ports), "WWAA" = write mask WW and
// always-set read bits AA. port_rd applies them as
// (value & write mask) | always-set for ports below 0xB8.
fn init_io_masks() {
    for i in 256 { io_wmask_m[i] = 0xFF; io_wmask_c[i] = 0xFF; }
    let mono = "3f000700ff00ff001f007f00ff007700ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff003f00ff00ff00ff000000ff000000ff00ff00ff00ff007700770077007700770077007700770070007700700077007000770070007700770077007700770077007700770077007000770070007700700077007000770000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000ff000000ff000000000000000000000000000000ff006f0000000000000000000000000000000000000000000000000000000000000000000000000000000000ff000700ff000700ff000700ff000700ff00ff00ff00ff00ff001f001700ff00ef00ff00ff00ff000f00ff00ff00ff00ff00ff00ff00ff00ff00ff0003000000ff0000000f000f00ff00ff00ff00ff00ff00ff00ff00ff00ff00000000000000ff00ff00ff00c400ff00ff0000001000";
    let colp = "3f00ff00ff00ff003f007f00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff003f00ff00ff00ff000000ff000000ff00ff00ff00ff0077007700770077007700770077007700700077007000770070007700700077007700770077007700770077007700770070007700700077007000770070007700fe00ff000f000000fe00ff00fe00ff0040000000ff00ff000f000000ff00ff000f0000005f000000000000000000000000000000000000000000000000000000ff000000ff000000000000000000000000000000ff006f0000000000000000000000000000000000000000000000000000000000000000000000000000000000ff000700ff000700ff000700ff000700ff00ff00ff00ff00ff001f001700ff00ef00ff00ff00ff000f00ff00ff00ff00ff00ff00ff00ff00ff00ff0003000000ff0000000f000f00ff00ff00ff00ff00ff00ff00ff00ff00ff00000000000000ff00ff00ff00c400ff00ff0000001000";
    for i in 184 {
        io_wmask_m[i] = hexval(mono[i * 4]) * 16 + hexval(mono[i * 4 + 1]);
        io_always_m[i] = hexval(mono[i * 4 + 2]) * 16 + hexval(mono[i * 4 + 3]);
        io_wmask_c[i] = hexval(colp[i * 4]) * 16 + hexval(colp[i * 4 + 1]);
        io_always_c[i] = hexval(colp[i * 4 + 2]) * 16 + hexval(colp[i * 4 + 3]);
    }
}
// Debug port-write watch (tools: GW_PWATCH).
var dbg_pwatch:      i64 = -1;
var dbg_pwatch_hits: i64 = 0;
var dbg_pwatch_last: i64 = 0;
var dbg_pwatch_val:  i64 = 0;

// CPU write of v to I/O port p (0x00-0xFF). The byte is stored first
// (so later reads see it through the mask), then the port's side
// effects run: timer reloads, APU resets, DMA triggers, EEPROM/RTC
// commands, bank switches.
fn port_wr(p: i64, v: i64) {
    apu_flush();  // deferred APU state must be current before the write lands
    if p == dbg_pwatch { dbg_pwatch_hits += 1; dbg_pwatch_last = ((seg[1] as i64) << 16) | dbg_ip; dbg_pwatch_val = v; }
    if ws_mode && sweep_prepaid == 0 && (dbg_op == 0xE6 || dbg_op == 0xE7 || dbg_op == 0xEE || dbg_op == 0xEF) { let pre: i64 = est_cycles(r[1]) - (if dbg_op == 0xE7 || dbg_op == 0xEF { 1 } else { 2 }); if pre > 0 { sweep_advance(pre); sweep_prepaid += pre; } }  // OUT: sweep runs until the write lands (once per instruction)
    if p >= HBLANK_TIMER_COUNTER && p <= VBLANK_TIMER_COUNTER + 1 { return; }  // HBL/VBL timer counters are read-only
    io_ports[p] = v as! u8;
    if p == HBLANK_TIMER_RELOAD { io_ports[HBLANK_TIMER_COUNTER] = v as! u8; }        // writing a timer period also resets its counter (per byte)
    else if p == HBLANK_TIMER_RELOAD + 1 { io_ports[HBLANK_TIMER_COUNTER + 1] = v as! u8; }
    else if p == VBLANK_TIMER_RELOAD { io_ports[VBLANK_TIMER_COUNTER] = v as! u8; }
    else if p == VBLANK_TIMER_RELOAD + 1 { io_ports[VBLANK_TIMER_COUNTER + 1] = v as! u8; }
    if p == SND_NOISE && (v & 0x08) != 0 { noise_reset(); io_ports[SND_NOISE] = (v & 0x17) as! u8; }  // noise reset: reseed LFSR, bit self-clears
    if p == SND_SWEEP_VALUE || p == SND_SWEEP_TIME { sweep_ctr = 0; sweep_step = 0; }  // sweep register writes reset the sweep timer
    if p == SND_VOICE_SAMPLE { voice_feed(v); }  // voice data latch: feeds the reconstruction low-pass while voice mode is on
    if !model_mono && p >= HV_DIRECT_L_LO && p <= HV_DIRECT_R_HI { io_ports[HV_DATA] = 0; }  // HyperVoice direct write clears the data latch (colour only)
    if !model_mono && p == HV_DATA { io_ports[HV_DIRECT_L_LO] = 0; io_ports[HV_DIRECT_L_HI] = 0; io_ports[HV_DIRECT_R_LO] = 0; io_ports[HV_DIRECT_R_HI] = 0; }  // HyperVoice data write clears the direct words
    if p == SERIAL_DATA || p == SERIAL_STATUS { serial_write(p, v); }
    if p == INT_ENABLE { refresh_serial(); }
    if p == GDMA_CTRL && (v & 0x80) != 0 { run_gdma(); }  // GDMA trigger: synchronous burst on the enable write
    if p == SDMA_CTRL { sdma_tick(0); }  // start (or, with a zero length, self-clear ENABLE) right away
    if p == IEEP_CTRL { ie_control(v); }  // IEEPROM control: execute the latched command (IEEP_CMD)
    if p == IEEP_CTRL + 1 { io_ports[IEEP_CTRL + 1] = (v & 1) as! u8; }  // IEEPROM-adjacent control: only bit 0 exists
    if !cart_eeprom && p >= CEEP_DATA && p <= CEEP_CTRL + 1 { io_ports[p] = 0; }  // no cart EEPROM: writes ignored
    if p == CEEP_CTRL && cart_eeprom { ce_control(v); }  // cart EEPROM control: high nibble selects the operation
    if p == SYSTEM_CTRL1 {
        if (v & 0x80) != 0 { boot_enabled = false; }
        sys_ctrl1 = (sys_ctrl1 & 0x87) | (v & 0x0C);
    }
    else if p == KEYPAD { key_select = v & 0x70; }  // only select bits 4-6 exist
    else if p == INT_CAUSE_CLEAR {
        int_cause &= ~v;
    }
    else if p == RTC_CMD { if rtc_present { rtc_write_command(v); } }
    else if p == RTC_DATA { if rtc_present { rtc_write_data(v); } }
    else if p >= BANK16_RAM && p <= BANK16_ROM1 + 1 && mapper_2003 {
        if p == BANK16_RAM { bk_ram = v; } else if p == BANK16_RAM + 1 { bk_ram_hi = v; } else if p == BANK16_ROM0 { bk_rom0 = v; }
        else if p == BANK16_ROM0 + 1 { bk_rom0_hi = v; } else if p == BANK16_ROM1 { bk_rom1 = v; } else { bk_rom1_hi = v; }
        refresh_bank_bases();
    }
    else if p == BANK_LINEAR { bk_linear = v & 0x3F; refresh_bank_bases(); }
    else if p == BANK_RAM { bk_ram = v; refresh_bank_bases(); }
    else if p == BANK_ROM0 { bk_rom0 = v; refresh_bank_bases(); }
    else if p == BANK_ROM1 { bk_rom1 = v; refresh_bank_bases(); }
    if p == SND_CTRL || p == SDMA_CTRL || p == SND_TEST { apu_refresh_immediate(); }
}

fn hbl_count() -> i64 { io_ports[HBLANK_TIMER_COUNTER] | ((io_ports[HBLANK_TIMER_COUNTER + 1] as i64) << 8) }
fn set_hbl_count(v: i64) { io_ports[HBLANK_TIMER_COUNTER] = (v & 0xFF) as! u8; io_ports[HBLANK_TIMER_COUNTER + 1] = ((v >> 8) & 0xFF) as! u8; }
fn vbl_count() -> i64 { io_ports[VBLANK_TIMER_COUNTER] | ((io_ports[VBLANK_TIMER_COUNTER + 1] as i64) << 8) }
fn set_vbl_count(v: i64) { io_ports[VBLANK_TIMER_COUNTER] = (v & 0xFF) as! u8; io_ports[VBLANK_TIMER_COUNTER + 1] = ((v >> 8) & 0xFF) as! u8; }
fn tick_hbl() {
    let cnt: i64 = hbl_count();
    if cnt == 0 { return; }
    let ctrl:  i64  = io_ports[TIMER_CTRL];
    let irqen: bool = ((io_ports[INT_ENABLE] as i64) & 0x80) != 0;
    if (ctrl & 1) == 0 && !(cnt == 1 && irqen) { return; }  // disabled, except the counter=1 latch quirk (Swanium)
    if cnt == 1 {
        if irqen { int_cause |= 0x80; }
        if (ctrl & 2) != 0 { set_hbl_count(io_ports[HBLANK_TIMER_RELOAD] | ((io_ports[HBLANK_TIMER_RELOAD + 1] as i64) << 8)); } else { set_hbl_count(0); }
    } else { set_hbl_count(cnt - 1); }
}
fn tick_vbl() {
    int_cause |= 0x40 & (io_ports[INT_ENABLE] as i64);  // VBLANK_START latches into INT_CAUSE only when enabled (WSHWTest verifies this)
    let ctrl: i64 = io_ports[TIMER_CTRL];
    if (ctrl & 4) == 0 { return; }
    let cnt: i64 = vbl_count();
    if cnt == 0 { return; }
    if cnt == 1 {
        if ((io_ports[INT_ENABLE] as i64) & 0x20) != 0 { int_cause |= 0x20; }
        if (ctrl & 8) != 0 { set_vbl_count(io_ports[VBLANK_TIMER_RELOAD] | ((io_ports[VBLANK_TIMER_RELOAD + 1] as i64) << 8)); } else { set_vbl_count(0); }
    } else { set_vbl_count(cnt - 1); }
}

fn ws_line_events() {
    apu_defer(ws_cycles - last_tick);
    last_tick = ws_cycles;
    ws_scanline_events(ws_cycles);
}

// The sample point of an IN may cross a scanline boundary before the
// instruction retires. last_line prevents clocking that boundary twice.
// next_line_at caches the absolute cycle of the next boundary so the
// per-instruction call usually costs one comparison instead of a
// modulo and a division; derived from ws_cycles/last_line, refreshed
// at boot and on state restore, never saved.
var next_line_at: i64 = 256;
fn refresh_next_line() {
    next_line_at = ws_cycles - (ws_cycles % FRAME_CYCLES) + (last_line + 1) * 256;
    if next_line_at <= ws_cycles { next_line_at = ws_cycles; }  // model behind: process on the next call
}
fn ws_scanline_events(cycles: i64) {
    if cycles < next_line_at && next_line_at - cycles <= 256 { return; }
    let line: i64 = (cycles % FRAME_CYCLES) / 256;
    next_line_at = cycles - (cycles % FRAME_CYCLES) + (line + 1) * 256;
    while last_line != line {
        last_line += 1; if last_line >= 159 { last_line = 0; }
        tick_hbl();
        if last_line == 144 { tick_vbl(); }
        if last_line == io_ports[DISP_INT_LINE] { int_cause |= 0x10 & (io_ports[INT_ENABLE] as i64); }
        var completed: i64 = last_line - 1; if completed < 0 { completed += 159; }
        if completed == 142 { ppu_capture_sprites(true); }  // latch next frame's sprite table before line 142 renders (Swanium)
        if completed < 144 { render_line(completed); }
        if last_line == 0 { ppu_promote_sprites(); }
    }
}
// Deliver the highest-priority pending hardware interrupt, if any is
// enabled and IF is set. Cause bits stay set until software clears them
// through port B6, as on hardware.
fn ws_deliver_int() -> bool {
    // Causes latch only while enabled, but a latched cause stays pending
    // after INT_ENABLE changes (Swanium; WSHWTest "IRQs happen when disabled").
    let pending: i64 = int_cause;
    if pending == 0 { return false; }
    cpu_halted = false;  // any latched cause wakes HLT even with IF=0 (it just isn't serviced then; WSTimingTest's HLT case relies on this)
    if (flags & F_IF) == 0 { return false; }
    var bit: i64 = 7;
    while bit > 0 && ((pending >> bit) & 1) == 0 { bit -= 1; }
    let ret: i64 = if irq_ret_override >= 0 { irq_ret_override } else { ip };
    irq_ret_override = -1;
    do_int_at(((io_ports[INT_BASE] as i64) & 0xF8) + bit, ret);
    return true;
}

// ---- Machine boot + one frame, shared by the headless runner and
// the frontend. ws_boot expects the ROM in `rom` and a fresh
// process state; ws_frame runs exactly one 40,704-cycle frame with
// the current keys_state, delivering interrupts and the TF trap
// between instructions exactly as the runner always has.
var ws_prev_keys:   i64  = 0;
var ws_total:       i64  = 0;
var ws_unsupported: bool = false;
var ws_frame_carry: i64  = 0;
// Debug ring: CS:IP and first byte of the last 1024 instructions (cs << 24 | ip << 8 | byte).
var dbg_ring:     i64[1024] = [0; 1024];
var dbg_ring_pos: i64       = 0;
var dbg_ring_on:  bool      = false;  // off in normal play: recording costs a memory read per instruction (sst run turns it on with GW_TRACE)

fn ws_boot() {
    boot_enabled = false; boot_size = 0;
    for i in 32256 { fb[i] = 0; }
    for i in 4 { ch_period[i] = 0; ch_idx[i] = 0; ch_sample[i] = 0; }
    sweep_ctr = 0; sweep_step = 0; fast_primed = false;
    voice_lp_prev = 0; voice_level = 0; gdma_stall = 0;
    ws_mode = true;
    cpu_v20 = true;
    cpu_mz = true;
    if rom.len > 16 { model_mono = (rom[rom.len - 9] as i64) == 0; }
    if model_forced >= 0 { model_mono = model_forced == 0; }
    sram_size = if rom.len > 16 { sram_size_from_code(rom[rom.len - 5]) } else { 0 };
    for i in 524288 { sram[i] = 0; }
    if rom.len > 16 { ee_init_cart(rom[rom.len - 5]); rtc_power_on(rom[rom.len - 4], rom[rom.len - 3]); }
    for i in 1048576 { mem[i] = 0; }
    for i in 256 { io_ports[i] = 0; }
    bk_ram = 0xFF; bk_rom0 = 0xFF; bk_rom1 = 0xFF; bk_linear = 0xFF;
    bk_ram_hi = 0xFF; bk_rom0_hi = 0xFF; bk_rom1_hi = 0xFF;
    mapper_2003 = rom.len > 16 && (rom[rom.len - 3] as i64) == 1;
    rom_span = 1; while rom_span < rom.len { rom_span *= 2; }
    refresh_bank_bases();
    serial_reset();
    int_cause = 0; key_select = 0; keys_state = 0; cpu_halted = false; sys_ctrl1 = 0x02;
    irq_inhibit = 0; trap_inhibit = 0; irq_ret_override = -1;
    ea_register_changes = 0; xfer_flag = false;
    ws_cycles = 0; last_line = 0; next_line_at = 256; lfsr = 0; noise_counter = 0; last_tick = 0; init_cyc(); init_io_masks();
    for i in 8 { r[i] = 0; }
    for i in 4 { seg[i] = 0; }
    seg[1] = 0xFFFF; ip = 0; flags = 0;
    // Direct cartridge boot starts in the state the console bootstrap
    // leaves behind (Swanium / StoicGoose): a valid stack in mono WRAM,
    // the speaker volume at max and HW_FLAGS reporting the console type.
    r[4] = 0x2000;
    io_ports[SND_MAIN_VOL] = 3;
    sys_ctrl1 = if model_mono { 0x86 } else { 0x87 };
    ws_prev_keys = 0; ws_total = 0; ws_unsupported = false; ws_frame_carry = 0;
    sweep_prepaid = 0; sdma_running = false; sdma_clock = 0; apu_pending = 0;
    aud_acc = 0; aud_buf = []; enh_reset(); vq_reset(0);
    spr_latch_valid = false; spr_latch_n = 0; spr_next_n = 0;
    spr_gen += 1; s2_gen += 1;
    apu_refresh_immediate();
}

fn ws_frame() {
    if keys_state != 0 && ws_prev_keys == 0 { int_cause |= 0x02 & (io_ports[INT_ENABLE] as i64); }  // KEY_PRESS cause latches on the press edge, only when enabled
    ws_prev_keys = keys_state;
    rtc_tick(40704);
    var spent: i64 = ws_frame_carry;  // overshoot of the last frame's final instruction (Swanium's cycle_carry)
    while spent < 40704 {
        if serial_attached { serial_tick(); refresh_serial(); }
        // Swanium's order: IRQ acceptance (unless held off by the previous
        // instruction), one instruction, then the TF trap for it.
        let inhibited: bool = irq_inhibit > 0;
        if inhibited { irq_inhibit -= 1; }
        // While held off, HLT wakes only on a cause that is still enabled;
        // ws_deliver_int wakes on any latched cause. No test pins which
        // of the two is right for a cause whose enable was since cleared.
        if inhibited { if (int_cause & io_ports[INT_ENABLE]) != 0 { cpu_halted = false; } }
        else if ws_deliver_int() { ea_register_changes = 0; ws_cycles += 40; spent += 40; }  // hardware IRQ entry = 40 (fault entry is 44; the 4-cycle difference is what ExIrq measures)
        if !cpu_halted {
            let regs_before = r;
            if dbg_ring_on { dbg_ring[dbg_ring_pos] = ((seg[1] as i64) << 24) | ((ip as i64) << 8) | (rd8(phys(seg[1], ip))); dbg_ring_pos = (dbg_ring_pos + 1) & 1023; }
            fault_chg = 0; cyc_in_exec = true; irq_ret_override = -1;
            let okc: bool = exec_one(); cyc_in_exec = false;
            if !okc { ws_unsupported = true; apu_flush(); return; }
            ws_total += 1;
            let c: i64 = est_cycles(regs_before[1]) + gdma_stall;
            ea_register_changes = (if r[3] != regs_before[3] { 1 } else { 0 })
                | (if r[5] != regs_before[5] { 2 } else { 0 })
                | (if r[6] != regs_before[6] { 4 } else { 0 })
                | (if r[7] != regs_before[7] { 8 } else { 0 });
            gdma_stall = 0;
            ws_cycles += c; spent += c;
            if c >= 256 && rep_prefix != 0 && ((dbg_op >= 0xA4 && dbg_op <= 0xAF) || (dbg_op >= 0x6C && dbg_op <= 0x6F)) { irq_ret_override = dbg_ip; }
            if trap_inhibit > 0 { trap_inhibit -= 1; }
            else if (flags & F_TF) != 0 { ea_register_changes = 0; do_int(1); ws_cycles += 33; spent += 33; }  // TF single-step trap (entry charge fitted from WSTimingTest's trap case)
        } else { ws_cycles += 32; spent += 32; }
        // ws_line_events inlined: owe the APU this instruction's cycles
        // and process scanline boundaries only when one is due.
        let dcyc: i64 = ws_cycles - last_tick;
        last_tick = ws_cycles;
        if apu_immediate { apu_flush(); apu_tick(dcyc); }
        else { apu_pending += dcyc; if apu_pending >= 256 { apu_flush(); } }
        if ws_cycles >= next_line_at || next_line_at - ws_cycles > 256 { ws_scanline_events(ws_cycles); }
    }
    apu_flush();  // the frame's samples and APU state are complete on return
    ws_frame_carry = spent - 40704;
}

// Hardware model: the monochrome WonderSwan (model_mono) or a Color-class
// machine. ws_boot picks it from the cartridge footer's colour flag, as
// Swanium's HardwareModel::from_color_flag does; model_forced (set via
// core::set_model before power_on) overrides that choice.
var model_mono:   bool = false;
var model_forced: i64  = -1; // -1 = from the footer, 0 = mono, 1 = colour
