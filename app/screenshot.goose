// Screenshot saving: the emulated frame as a PNG under a gooswan
// folder inside the user's Pictures folder, resolved through
// SDL_GetUserFolder(SDL_FOLDER_PICTURES) so a relocated Pictures
// folder (Windows Known Folder, XDG_PICTURES_DIR on Linux) is
// honoured. If SDL cannot provide it, shots fall back to a
// screenshots folder in the configuration directory. The picture
// is the raw framebuffer in display orientation (vertical games are
// saved rotated, as shown), scaled by the current integer window scale
// with nearest-neighbour pixels. The bilinear/smooth filters are GPU
// presentation effects and are deliberately not baked in, so a shot
// stays pixel-exact and reproducible. PNG encoding is a minimal
// stored-block zlib stream: no new dependency, at the cost of larger
// files (about 0.9 MB at 3x for a 224x144 frame).

extern fn host_timestamp(out: u8[:]) -> i64;
extern fn hostpictures_dir(out: u8[:]) -> i64;

// GOOSWAN_SCREENSHOT_DIR overrides the destination (tests, portable use).
fn screenshot_dir() -> u8[>..] {
    var dir: u8[>..] = [];
    if env("GOOSWAN_SCREENSHOT_DIR", dir) && dir.len > 0 { return dir; }
    var path: u8[4096] = [0; 4096];
    let n = hostpictures_dir(path[..]);
    if n > 0 && n < 4096 { dir.append(path[..n]); }
    if dir.len == 0 && settings_dir.len > 0 { dir = str(settings_dir, "/screenshots"); }
    return dir;
}

fn png_crc32(data: const u8[:]) -> i64 {
    var crc: i64 = 0xFFFFFFFF;
    for b in data {
        crc ^= b;
        for bit in 8 {
            crc = if crc & 1 != 0 { (crc >> 1) ^ 0xEDB88320 } else { crc >> 1 };
        }
    }
    return crc ^ 0xFFFFFFFF;
}

fn png_push_be32(out: u8[>..]&, value: i64) {
    out.push(((value >> 24) & 0xFF) as! u8);
    out.push(((value >> 16) & 0xFF) as! u8);
    out.push(((value >> 8) & 0xFF) as! u8);
    out.push((value & 0xFF) as! u8);
}

fn png_chunk(out: u8[>..]&, kind: const u8[:], data: const u8[:]) {
    png_push_be32(out, data.len);
    let start = out.len;
    out.append(kind);
    out.append(data);
    png_push_be32(out, png_crc32(out[start..]));
}

// RGB pixels (3 bytes each, row-major) scaled by an integer factor.
fn screenshot_png(rgb: const u8[:], width: i64, height: i64, scale: i64) -> u8[>..] {
    let out_w = width * scale;
    let out_h = height * scale;
    // Raw scanlines, each prefixed with filter type 0 (none).
    var raw: u8[>..] = [];
    for y in out_h {
        raw.push(0);
        let src_y = y / scale;
        for x in out_w {
            let src = (src_y * width + x / scale) * 3;
            raw.push(rgb[src]);
            raw.push(rgb[src + 1]);
            raw.push(rgb[src + 2]);
        }
    }
    // zlib stream of stored (uncompressed) deflate blocks.
    var idat: u8[>..] = [];
    idat.push(0x78);
    idat.push(0x01);
    var offset: i64 = 0;
    while true {
        let chunk_len = min(raw.len - offset, 65535);
        let last = offset + chunk_len >= raw.len;
        idat.push(if last { 1 } else { 0 });
        idat.push((chunk_len & 0xFF) as! u8);
        idat.push(((chunk_len >> 8) & 0xFF) as! u8);
        let nchunk = chunk_len ^ 0xFFFF;
        idat.push((nchunk & 0xFF) as! u8);
        idat.push(((nchunk >> 8) & 0xFF) as! u8);
        idat.append(raw[offset..offset + chunk_len]);
        offset += chunk_len;
        if last { break; }
    }
    var adler_a: i64 = 1;
    var adler_b: i64 = 0;
    for b in raw {
        adler_a = (adler_a + b) % 65521;
        adler_b = (adler_b + adler_a) % 65521;
    }
    png_push_be32(idat, (adler_b << 16) | adler_a);

    var png: u8[>..] = [];
    let signature: u8[8] = [137, 80, 78, 71, 13, 10, 26, 10];
    png.append(signature[..]);
    var ihdr: u8[>..] = [];
    png_push_be32(ihdr, out_w);
    png_push_be32(ihdr, out_h);
    ihdr.push(8);
    ihdr.push(2);
    ihdr.push(0);
    ihdr.push(0);
    ihdr.push(0);
    png_chunk(png, "IHDR", ihdr[..]);
    png_chunk(png, "IDAT", idat[..]);
    png_chunk(png, "IEND", []);
    return png;
}

// The current frame in display orientation, as RGB bytes plus its size.
fn screenshot_frame_rgb() -> u8[>..], i64, i64 {
    let w, h = front_video_size();
    var rgb: u8[>..] = [];
    for y in core::SCREEN_H {
        for x in core::SCREEN_W {
            let color = if front_loaded { core::pixel(x, y) & 0xFFF } else { 0 };
            let index = front_video_pixel_index(x, y, settings.rotation);
            while rgb.len < (index + 1) * 3 { rgb.push(0); }
            rgb[index * 3] = (((color >> 8) & 15) * 17) as! u8;
            rgb[index * 3 + 1] = (((color >> 4) & 15) * 17) as! u8;
            rgb[index * 3 + 2] = ((color & 15) * 17) as! u8;
        }
    }
    return rgb, w, h;
}

fn screenshot_stem() -> u8[>..] {
    // ROM file name without its extension, reduced to characters that
    // are safe in a file name on every supported OS.
    var stem: u8[>..] = [];
    var limit = front_label.len;
    for i in front_label.len { if front_label[i] == '.' { limit = i; } }
    if limit == 0 { limit = front_label.len; }
    for i in limit {
        let c = front_label[i];
        let safe = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c >= 128;
        stem.push(if safe { c } else { '_' });
    }
    if stem.len == 0 { stem = str("gooswan"); }
    return stem;
}

fn front_save_screenshot() {
    if !front_loaded { front_notify("Open a cartridge ROM first"); return; }
    let dir = screenshot_dir();
    if dir.len == 0 || !app_mkdirs(dir) {
        front_notify("Could not create screenshots directory");
        return;
    }
    var stamp: u8[32] = [0; 32];
    let stamp_len = host_timestamp(stamp[..]);
    let when = if stamp_len > 0 && stamp_len < 32 { str(stamp[..stamp_len]) } else { str(clock_ns()) };
    let base = str(screenshot_stem(), "-", when);
    var path = str(dir, "/", base, ".png");
    var suffix: i64 = 2;
    while file_exists(path) {
        path = str(dir, "/", base, "-", suffix, ".png");
        suffix += 1;
    }
    let rgb, w, h = screenshot_frame_rgb();
    let png = screenshot_png(rgb[..], w, h, clamp(settings.scale, 1, 4));
    if !write_file_atomic(path, png[..]) {
        front_notify("Could not write screenshot");
        return;
    }
    front_notify(str("Screenshot saved: ", front_basename(path)));
}
