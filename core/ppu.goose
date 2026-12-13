// Gooswan PPU: background/sprite rendering into the RGB444
// framebuffer (224x144), one completed scanline at a time.
//
// A line renders tile by tile: each 8-pixel tile row is fetched once
// and expanded into tile_px, palettes resolve through a per-line
// table (pal_table, filled lazily per palette), and the scroll/map/
// mode registers are read once at line start. render_line runs
// atomically when the line completes, so hoisting the registers to
// line start does not change when mid-line writes take effect.
namespace core;

var fb: u16[32256] = [0; 32256];

fn ppu_color_mode() -> bool { return !model_mono && ((io_ports[VIDEO_MODE] as i64) & 0x80) != 0; }  // a mono WonderSwan ignores the colour-mode bit (Swanium color_rendering_enabled)

fn ppu_shade(idx: i64) -> i64 {
    let b: i64 = io_ports[SHADE_POOL_BASE + (idx >> 1)];
    if (idx & 1) == 0 { return b & 15; }
    return (b >> 4) & 15;
}

fn ppu_grey(shade: i64) -> i64 { let n: i64 = 15 - (shade & 15); return (n << 8) | (n << 4) | n; }

fn ppu_resolve_mono(pal: i64, pixel: i64) -> i64 {
    let b: i64 = io_ports[PALETTE_BASE + pal * 2 + (pixel >> 1)];
    var pool: i64 = (b >> 4) & 7;
    if (pixel & 1) == 0 { pool = b & 7; }
    return ppu_grey(ppu_shade(pool));
}

fn ppu_resolve_color(pal: i64, pixel: i64) -> i64 {
    let a: i64 = 0xFE00 + (pal * 16 + pixel) * 2;
    return (mem[a] | ((mem[a + 1] as i64) << 8)) & 0xFFF;
}

fn ppu_backdrop() -> i64 {
    let b: i64 = io_ports[DISP_CTRL_HI];
    if ppu_color_mode() { return ppu_resolve_color(b >> 4, b & 15); }
    return ppu_grey(ppu_shade(b & 7));
}

// Per-line rendering state, set by ppu_line_begin.
var line_vm:    i64      = 0;      // VIDEO_MODE at line start
var line_color: bool     = false;  // ppu_color_mode() at line start
var pal_table:  i64[256] = [0; 256];  // resolved RGB444 per (palette, pixel)
var pal_done:   bool[16] = [false; 16];
var trans0:     bool[16] = [false; 16];  // pixel 0 transparent, per palette
var tile_px:    i64[8]   = [0; 8];    // one expanded tile row, display order

fn ppu_line_begin() {
    line_vm = io_ports[VIDEO_MODE];
    line_color = ppu_color_mode();
    for i in 16 { pal_done[i] = false; }
    // Only 4bpp makes color zero unconditionally transparent. Color 2bpp
    // uses the same palette-bit-2 opacity rule as monochrome.
    let all_trans: bool = line_color && (line_vm & 0x40) != 0;
    for pal in 16 { trans0[pal] = all_trans || !((pal >= 0 && pal <= 3) || (pal >= 8 && pal <= 11)); }
}

fn ppu_pal_row(pal: i64) {
    if pal_done[pal] { return; }
    pal_done[pal] = true;
    if line_color {
        for px in 16 { pal_table[pal * 16 + px] = ppu_resolve_color(pal, px); }
    } else {
        for px in 16 { pal_table[pal * 16 + px] = ppu_resolve_mono(pal, px & 3); }
    }
}

// Expand one tile row (ty 0-7) into tile_px in display order. The
// tile format follows the VIDEO_MODE bits exactly as the old
// per-pixel fetch did, including 4bpp tiles under a mono model.
fn ppu_tile_row(tile: i64, ty: i64, hflip: bool) {
    if (line_vm & 0x80) != 0 && (line_vm & 0x40) != 0 {
        let base: i64 = 0x4000 + tile * 32 + ty * 4;
        if (line_vm & 0x20) != 0 {
            for i in 4 {
                let b: i64 = mem[base + i];
                tile_px[i * 2] = (b >> 4) & 15;
                tile_px[i * 2 + 1] = b & 15;
            }
        } else {
            let p0: i64 = mem[base];
            let p1: i64 = mem[base + 1];
            let p2: i64 = mem[base + 2];
            let p3: i64 = mem[base + 3];
            for tx in 8 {
                let bit: i64 = 7 - tx;
                tile_px[tx] = (((p0 >> bit) & 1)) | (((p1 >> bit) & 1) << 1) | (((p2 >> bit) & 1) << 2) | (((p3 >> bit) & 1) << 3);
            }
        }
    } else {
        let a:  i64 = 0x2000 + tile * 16 + ty * 2;
        let lo: i64 = mem[a];
        let hi: i64 = mem[a + 1];
        for tx in 8 {
            let bit: i64 = 7 - tx;
            tile_px[tx] = ((((hi >> bit) & 1)) << 1) | ((lo >> bit) & 1);
        }
    }
    if hflip {
        for i in 4 { let t: i64 = tile_px[i]; tile_px[i] = tile_px[7 - i]; tile_px[7 - i] = t; }
    }
}

// Sprite line buffers: the first opaque sprite pixel per column (any
// priority) and the first opaque priority-1 (in front of SCR2) pixel.
var spr_any_c:    i64[224]  = [0; 224];
var spr_any_on:   bool[224] = [false; 224];
var spr_front_c:  i64[224]  = [0; 224];
var spr_front_on: bool[224] = [false; 224];

// Sprite attributes are latched per frame, as Swanium does: the table is
// captured just before line 142 renders and becomes active when the
// frame ends, so mid-frame OAM writes show up on the next frame. Until
// the first capture the live table is latched once.
var spr_latch:       i64[384] = [0; 384]; // w, y, x per entry
var spr_latch_n:     i64      = 0;
var spr_next:        i64[384] = [0; 384];
var spr_next_n:      i64      = 0;
var spr_latch_valid: bool     = false;

fn ppu_capture_sprites(into_next: bool) {
    let base:  i64 = ((io_ports[SPR_BASE] as i64) & 0x3F) << 9;
    let first: i64 = io_ports[SPR_FIRST];
    var count: i64 = io_ports[SPR_COUNT]; if count > 128 { count = 128; }
    for i in count {
        let ea: i64 = base + ((first + i) & 127) * 4;
        let w:  i64 = mem[ea] | ((mem[ea + 1] as i64) << 8);
        if into_next { spr_next[i * 3] = w; spr_next[i * 3 + 1] = mem[ea + 2]; spr_next[i * 3 + 2] = mem[ea + 3]; }
        else { spr_latch[i * 3] = w; spr_latch[i * 3 + 1] = mem[ea + 2]; spr_latch[i * 3 + 2] = mem[ea + 3]; }
    }
    if into_next { spr_next_n = count; } else { spr_latch_n = count; }
}
fn ppu_promote_sprites() {
    for i in spr_next_n * 3 { spr_latch[i] = spr_next[i]; }
    spr_latch_n = spr_next_n;
    spr_latch_valid = true;
}

// Fill the sprite line buffers for line y from the latched attribute
// table. At most 32 sprites per line count, in table order starting at
// SPR_FIRST; X wraps at 256.
fn ppu_sprite_line(y: i64) {
    for i in 224 { spr_any_on[i] = false; spr_front_on[i] = false; }
    if !spr_latch_valid { ppu_capture_sprites(false); spr_latch_valid = true; }
    let count:  i64 = spr_latch_n;
    let dc:     i64 = io_ports[DISP_CTRL];
    let win_x1: i64 = io_ports[SPR_WINDOW_X1];
    let win_x2: i64 = io_ports[SPR_WINDOW_X2];
    let win_y1: i64 = io_ports[SPR_WINDOW_Y1];
    let win_y2: i64 = io_ports[SPR_WINDOW_Y2];
    var used: i64 = 0;
    var n:    i64 = 0;
    while n < count && used < 32 {
        let w:  i64 = spr_latch[n * 3];
        let sy: i64 = spr_latch[n * 3 + 1];
        let sx: i64 = spr_latch[n * 3 + 2];
        n += 1;
        var dy: i64 = y - sy; if dy < 0 { dy += 256; }
        if dy >= 8 { continue; }
        used += 1;
        var ty: i64 = dy; if (w & 0x8000) != 0 { ty = 7 - ty; }
        let tile:  i64  = w & 0x1FF;
        let pal:   i64  = ((w >> 9) & 7) + 8;
        let prio:  bool = (w & 0x2000) != 0;
        let wattr: bool = (w & 0x1000) != 0;
        ppu_tile_row(tile, ty, (w & 0x4000) != 0);
        ppu_pal_row(pal);
        for dx in 8 {
            var x: i64 = sx + dx; if x >= 256 { x -= 256; }
            if x >= 224 { continue; }
            if spr_any_on[x] && (!prio || spr_front_on[x]) { continue; }
            if (dc & 8) != 0 && wattr && x >= win_x1 && x <= win_x2 && y >= win_y1 && y <= win_y2 { continue; }
            let px: i64 = tile_px[dx];
            if px == 0 && trans0[pal] { continue; }
            let c: i64 = pal_table[pal * 16 + px];
            if !spr_any_on[x] { spr_any_on[x] = true; spr_any_c[x] = c; }
            if prio && !spr_front_on[x] { spr_front_on[x] = true; spr_front_c[x] = c; }
        }
    }
}

// Layer line buffers: SCR1 resolved over the backdrop, SCR2 resolved
// with its own opaque mask (window visibility applies at composite).
var line_c: i64[224]  = [0; 224];
var s2_c:   i64[224]  = [0; 224];
var s2_on:  bool[224] = [false; 224];

// Render one background layer (0 = SCR1 into line_c, 1 = SCR2 into
// s2_c/s2_on) for line y, tile by tile.
fn ppu_layer_line(layer: i64, y: i64) {
    var sx:  i64 = io_ports[SCR1_SCROLL_X];
    var sy:  i64 = io_ports[SCR1_SCROLL_Y];
    var nib: i64 = (io_ports[MAP_BASE] as i64) & 0x0F;
    if layer == 1 { sx = io_ports[SCR2_SCROLL_X]; sy = io_ports[SCR2_SCROLL_Y]; nib = ((io_ports[MAP_BASE] as i64) >> 4) & 0x0F; }
    if !line_color { nib = nib & 7; }
    let map_row: i64 = (nib << 11) + (((y + sy) & 0xFF) >> 3) * 64;
    let ty0:     i64 = (y + sy) & 7;
    var x:   i64 = 0;
    var bgx: i64 = sx;
    while x < 224 {
        let ea: i64 = map_row + (bgx >> 3) * 2;
        let w:  i64 = mem[ea] | ((mem[ea + 1] as i64) << 8);
        var tile: i64 = w & 0x1FF;
        if line_color && (w & 0x2000) != 0 { tile += 512; }
        let pal: i64 = (w >> 9) & 0x0F;
        let ty:  i64 = if (w & 0x8000) != 0 { 7 - ty0 } else { ty0 };
        ppu_tile_row(tile, ty, (w & 0x4000) != 0);
        ppu_pal_row(pal);
        let start: i64 = bgx & 7;
        var width: i64 = 8 - start;
        if x + width > 224 { width = 224 - x; }
        for i in width {
            let px: i64 = tile_px[start + i];
            if px == 0 && trans0[pal] { continue; }
            if layer == 0 { line_c[x + i] = pal_table[pal * 16 + px]; }
            else { s2_on[x + i] = true; s2_c[x + i] = pal_table[pal * 16 + px]; }
        }
        x += width;
        bgx = (bgx + width) & 0xFF;
    }
}

fn render_line(y: i64) {
    if y < 0 || y >= 144 { return; }
    let dc:  i64 = io_ports[DISP_CTRL];
    let bd:  i64 = ppu_backdrop();
    let row: i64 = y * 224;
    ppu_line_begin();
    for x in 224 { line_c[x] = bd; s2_on[x] = false; }
    if (dc & 1) != 0 { ppu_layer_line(0, y); }
    if (dc & 2) != 0 { ppu_layer_line(1, y); }
    if (dc & 4) != 0 { ppu_sprite_line(y); }
    // SCR2 window visibility for this line, as an x range plus invert.
    let s2_win:  bool = (dc & 0x20) != 0;
    let s2_inv:  bool = (dc & 0x10) != 0;
    let s2_in_y: bool = y >= io_ports[SCR2_WINDOW_Y1] && y <= io_ports[SCR2_WINDOW_Y2];
    let s2_x1:   i64  = io_ports[SCR2_WINDOW_X1];
    let s2_x2:   i64  = io_ports[SCR2_WINDOW_X2];
    for x in 224 {
        var c:      i64  = line_c[x];
        var s2_vis: bool = s2_on[x];
        if s2_vis && s2_win {
            let inside: bool = s2_in_y && x >= s2_x1 && x <= s2_x2;
            s2_vis = if s2_inv { !inside } else { inside };
        }
        if (dc & 4) != 0 {
            if s2_vis { if spr_front_on[x] { c = spr_front_c[x]; } else { c = s2_c[x]; } }
            else if spr_any_on[x] { c = spr_any_c[x]; }
        } else if s2_vis { c = s2_c[x]; }
        fb[row + x] = c as! u16;
    }
}
