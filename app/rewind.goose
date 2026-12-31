// Rewind: periodic in-memory snapshots on top of the save-state format.
// A raw state is ~1.7 MB, so entries are RLE-compressed; most are XOR
// deltas against the previous entry, with a full keyframe every
// REWIND_KEYFRAME entries so the oldest segment can be dropped whole.
// Holding Backspace steps back one entry at a time; releasing it resumes
// play from there and discards the rewound future.
let REWIND_INTERVAL:  i64 = 8;   // frames between snapshots (~0.11 s at 75.47 Hz)
let REWIND_KEYFRAME:  i64 = 128; // entries between full snapshots
let REWIND_MAX:       i64 = 900; // entries kept (~95 s of play)
let REWIND_MAX_BYTES: i64 = 33554432;
var rewind_blob:      u8[>..]   = [];
var rewind_off:       i64[900]  = [0; 900];
var rewind_len:       i64[900]  = [0; 900];
var rewind_key:       bool[900] = [false; 900];
var rewind_count:     i64       = 0;
var rewind_since:     i64       = 0;
var rewind_prev:      u8[>..]   = [];
var rewind_next_step: f64       = 0.0;

fn rewind_clear() {
    rewind_blob = []; rewind_count = 0; rewind_since = 0; rewind_prev = [];
}
fn rewind_bytes() -> i64 { return rewind_blob.len; }

// RLE tokens: tag 0 = literal run (u16 length, then bytes),
// tag 1 = repeat run (u16 length, then one byte).
fn rewind_encode(out: u8[>..]&, data: const u8[:], prev: const u8[:]) {
    var i: i64 = 0;
    while i < data.len {
        let b = if prev.len == data.len { data[i] ^ prev[i] } else { data[i] };
        var run: i64 = 1;
        while i + run < data.len && run < 65535 {
            let nb = if prev.len == data.len { data[i + run] ^ prev[i + run] } else { data[i + run] };
            if nb != b { break; }
            run += 1;
        }
        if run >= 4 {
            out.push(1); out.push((run & 255) as! u8); out.push(((run >> 8) & 255) as! u8); out.push(b);
            i += run;
        } else {
            let start = i;
            var lit: i64 = 0;
            while i + lit < data.len && lit < 65535 {
                let cb = if prev.len == data.len { data[i + lit] ^ prev[i + lit] } else { data[i + lit] };
                var r: i64 = 1;
                while i + lit + r < data.len && r < 4 {
                    let nb = if prev.len == data.len { data[i + lit + r] ^ prev[i + lit + r] } else { data[i + lit + r] };
                    if nb != cb { break; }
                    r += 1;
                }
                if r >= 4 { break; }
                lit += 1;
            }
            out.push(0); out.push((lit & 255) as! u8); out.push(((lit >> 8) & 255) as! u8);
            for n in lit {
                let at = start + n;
                out.push(if prev.len == data.len { data[at] ^ prev[at] } else { data[at] });
            }
            i += lit;
        }
    }
}
// Decode one entry onto base (empty for a keyframe, the previous raw
// state for a delta). Returns empty on any inconsistency.
fn rewind_decode(entry: const u8[:], base: const u8[:], raw_len: i64) -> u8[>..] {
    var out: u8[>..] = [];
    var i:   i64     = 0;
    while i < entry.len {
        if i + 3 > entry.len { return []; }
        let tag = entry[i];
        let len: i64 = entry[i + 1] + (entry[i + 2] as i64) * 256;
        i += 3;
        if tag == 0 {
            if i + len > entry.len { return []; }
            for n in len {
                let at = out.len;
                out.push(if base.len == raw_len { entry[i + n] ^ base[at] } else { entry[i + n] });
            }
            i += len;
        } else if tag == 1 {
            if i >= entry.len { return []; }
            for n in len {
                let at = out.len;
                out.push(if base.len == raw_len { entry[i] ^ base[at] } else { entry[i] });
            }
            i += 1;
        } else { return []; }
        if out.len > raw_len { return []; }
    }
    if out.len != raw_len { return []; }
    return out;
}
// Drop entries before the first keyframe at or after `keep_from`.
fn rewind_drop_before(keep_from: i64) {
    var start = keep_from;
    while start < rewind_count && !rewind_key[start] { start += 1; }
    if start >= rewind_count { rewind_clear(); return; }
    var blob:  u8[>..] = [];
    var count: i64     = 0;
    for n in start..rewind_count {
        let off = blob.len;
        for b in rewind_blob[rewind_off[n]..rewind_off[n] + rewind_len[n]] { blob.push(b); }
        rewind_off[count] = off; rewind_len[count] = rewind_len[n]; rewind_key[count] = rewind_key[n];
        count += 1;
    }
    rewind_blob = copy(blob); rewind_count = count;
}
fn rewind_capture() {
    if link_active() || !front_loaded { return; }
    rewind_since += 1;
    if rewind_since < REWIND_INTERVAL { return; }
    rewind_since = 0;
    let raw = core::save_state_bytes();
    if raw.len == 0 { return; }
    let keyframe = rewind_count == 0 || rewind_prev.len != raw.len || rewind_count % REWIND_KEYFRAME == 0;
    var entry: u8[>..] = [];
    if keyframe { rewind_encode(entry, raw, []); }
    else { rewind_encode(entry, raw, rewind_prev); }
    if rewind_count >= REWIND_MAX || rewind_blob.len + entry.len > REWIND_MAX_BYTES {
        rewind_drop_before(REWIND_KEYFRAME);
        if rewind_count >= REWIND_MAX { return; }
    }
    rewind_off[rewind_count] = rewind_blob.len;
    rewind_len[rewind_count] = entry.len;
    rewind_key[rewind_count] = keyframe;
    for b in entry { rewind_blob.push(b); }
    rewind_count += 1;
    rewind_prev = copy(raw);
}
// Restore entry `target` (0-based) and discard everything after it.
fn rewind_restore(target: i64) -> bool {
    if target < 0 || target >= rewind_count || rewind_prev.len == 0 { return false; }
    var start = target;
    while start > 0 && !rewind_key[start] { start -= 1; }
    if !rewind_key[start] { return false; }
    let raw_len = rewind_prev.len;
    var raw = rewind_decode(rewind_blob[rewind_off[start]..rewind_off[start] + rewind_len[start]], [], raw_len);
    if raw.len != raw_len { return false; }
    for n in start + 1..target + 1 {
        let next = rewind_decode(rewind_blob[rewind_off[n]..rewind_off[n] + rewind_len[n]], raw, raw_len);
        if next.len != raw_len { return false; }
        raw = copy(next);
    }
    if !core::load_state_bytes(raw) { return false; }
    rewind_count = target + 1;
    let kept = str(rewind_blob[..rewind_off[target] + rewind_len[target]]);
    rewind_blob = copy(kept);
    rewind_prev = copy(raw);
    rewind_since = 0;
    front_fault = false; front_bios_start = 0; front_resync();
    return true;
}
// Called from the frame loop instead of running frames while the key is
// held. Steps back at about twice play speed; returns true when held.
fn rewind_held() -> bool {
    if !gfx::key_down("Backspace") || front_dialog || front_settings || front_about || front_recent || front_states || front_menu_open { return false; }
    if link_active() || !front_loaded || rewind_count < 2 { return false; }
    let now = gfx::time();
    if now >= rewind_next_step {
        rewind_next_step = now + 0.05;
        rewind_restore(rewind_count - 2);
    }
    return true;
}
