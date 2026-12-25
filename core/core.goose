// Gooswan core: the WonderSwan / WonderSwan Color machine as a Goose
// package (namespace `core`). Frontends and tools import it from their
// root file with `import core from "../core";`.
//
// The core does no file, window, audio-device or input-device I/O and
// imports nothing beyond std: a host hands it a ROM image, the pad
// state and save bytes, and reads back the framebuffer, the audio
// samples and the save bytes. The functions below are the API a
// frontend uses; the tools/ test harness additionally reaches into the
// modules white-box (same namespace).
namespace core;

import std;
import ports;
import cpu;
import cpu_timing;
import bus;
import dma;
import eeprom;
import ppu;
import rtc;
import apu;
import state;
import serial;

let SCREEN_W:     i64 = 224;
let SCREEN_H:     i64 = 144;
let AUDIO_RATE:   i64 = 24000;         // base rate; enhanced audio runs at 48000 (audio_rate())
let FRAME_CYCLES: i64 = 40704;         // 159 lines x 256 cycles
let CPU_HZ:       i64 = 3072000;

// Pad bits for run_frame's `keys`.
let KEY_Y1:    i64 = 1 << 0;
let KEY_Y2:    i64 = 1 << 1;
let KEY_Y3:    i64 = 1 << 2;
let KEY_Y4:    i64 = 1 << 3;
let KEY_X1:    i64 = 1 << 4;
let KEY_X2:    i64 = 1 << 5;
let KEY_X3:    i64 = 1 << 6;
let KEY_X4:    i64 = 1 << 7;
let KEY_START: i64 = 1 << 9;
let KEY_A:     i64 = 1 << 10;
let KEY_B:     i64 = 1 << 11;

// Save media, for save_size / save_read / save_load.
let SAVE_SRAM:            i64 = 0;
let SAVE_CART_EEPROM:     i64 = 1;
let SAVE_INTERNAL_EEPROM: i64 = 2;
let SAVE_RTC:             i64 = 3;      // the cartridge clock's 10 registers
let SAVE_KINDS:           i64 = 4;

// Hardware model for the next power_on: MODEL_AUTO follows the cartridge
// footer's colour flag (mono carts run on a mono WonderSwan).
let MODEL_AUTO:  i64 = -1;
let MODEL_MONO:  i64 = 0;
let MODEL_COLOR: i64 = 1;
fn set_model(m: i64) { model_forced = m; }
fn is_mono() -> bool { model_mono }

// Whether the cartridge footer marks the game as vertical (flags byte,
// footer offset 0xC, bit 0): the player holds the console on its side.
// The core still renders SCREEN_W x SCREEN_H; rotating the picture and
// the pads is the frontend's job.
fn is_vertical() -> bool {
    return rom.len > 16 && ((rom[rom.len - 4] as i64) & 1) != 0;
}

// Power on with a cartridge image (the whole .ws/.wsc file).
fn power_on(image: const u8[:]) {
    rom = [];
    rom.append(image);
    ws_boot();
}

// Run one frame (FRAME_CYCLES) with the given pad state. Returns false
// when the CPU hit an opcode the core does not implement; the machine
// then stays stopped and fault_cs/fault_ip/fault_op describe it.
fn run_frame(keys: i64) -> bool {
    keys_state = keys;
    ws_frame();
    return !ws_unsupported;
}
fn fault_op() -> i64 { dbg_op }
fn fault_cs() -> i64 { seg[1] }
fn fault_ip() -> i64 { dbg_ip }

// The framebuffer is core::fb: SCREEN_W x SCREEN_H RGB444 values
// (0x0RGB), row-major, complete after every run_frame.
fn pixel(x: i64, y: i64) -> i64 { fb[y * SCREEN_W + x] }

// Audio: off by default (headless runs pay nothing). When on, each
// run_frame appends interleaved stereo i16-range samples at
// audio_rate() to core::aud_buf; the host drains it with audio_clear().
fn set_audio(on: bool) { aud_enabled = on; apu_refresh_immediate(); }
fn audio_len() -> i64 { aud_buf.len }
fn audio_sample(i: i64) -> i64 { aud_buf[i] }
fn audio_clear() { aud_buf = []; }
// Enhanced audio (48 kHz window-averaged channels, interpolated voice,
// integrated HyperVoice); see apu.goose. Toggling changes audio_rate(),
// so the host must retune its resampler and drain or drop queued samples
// from the old rate first.
fn audio_enhance(on: bool) { set_audio_hq(on); }

// Save media. save_size is 0 when the cartridge has no such device.
fn save_size(kind: i64) -> i64 {
    if kind == SAVE_SRAM { return sram_size; }
    if kind == SAVE_CART_EEPROM { return if cart_eeprom { ee_size[0] } else { 0 }; }
    if kind == SAVE_INTERNAL_EEPROM { return 2048; }
    if kind == SAVE_RTC { return if rtc_present { 10 } else { 0 }; }
    return 0;
}
fn save_read(kind: i64, out: u8[>..]&) {
    let n: i64 = save_size(kind);
    for i in n {
        if kind == SAVE_SRAM { out.push(sram[i]); }
        else if kind == SAVE_CART_EEPROM { out.push(ee_data[i]); }
        else if kind == SAVE_RTC { out.push(rtc_reg[i] as! u8); }
        else { out.push(ee_data[2048 + i]); }
    }
}
fn save_load(kind: i64, data: const u8[:]) {
    let n = min(save_size(kind), data.len);
    for i in n {
        if kind == SAVE_SRAM { sram[i] = data[i]; }
        else if kind == SAVE_CART_EEPROM { ee_data[i] = data[i]; }
        else if kind == SAVE_RTC { rtc_reg[i] = if i == 3 { (data[i] as i64) & 7 } else { data[i] }; }
        else { ee_data[2048 + i] = data[i]; }
    }
}

// Cartridge RTC: set the clock (call after power_on; weekday 0 = Sunday).
// It then runs off emulated time. No effect on carts without an RTC.
fn has_rtc() -> bool { rtc_present }
fn set_rtc_datetime(year: i64, month: i64, day: i64, weekday: i64, hour: i64, minute: i64, second: i64) {
    rtc_set_datetime(year, month, day, weekday, hour, minute, second);
}

// Optional BIOS overlay, aligned to the next 4 KiB block at the top of
// the address space. Keep the image while disabled so a state can restore it.
var boot_image:   u8[65536] = [0; 65536];
var boot_size:    i64       = 0;
var boot_enabled: bool      = false;

fn power_on_with_bios(image: const u8[:], bios: const u8[:]) -> bool {
    if bios.len == 0 || bios.len > 65536 { return false; }
    power_on(image);
    boot_size = ((bios.len + 4095) / 4096) * 4096;
    for i in 65536 { boot_image[i] = 255; }
    for i in bios.len { boot_image[i] = bios[i]; }
    boot_enabled = true;
    r[4] = 0;
    sys_ctrl1 = if model_mono { 0x86 } else { 0x87 };
    return true;
}
