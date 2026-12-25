// Gooswan APU: noise LFSR, wave channels, sweep, voice / HyperVoice,
// mixer readback ports and the stereo sample stream (24 kHz, or
// 48 kHz in enhanced mode).
namespace core;

var lfsr:          i64 = 0; // APU noise LFSR (15-bit, XNOR feedback), read back through ports 92/93
var noise_counter: i64 = 0; // ticks held before the next LFSR step (Swanium countdown)
fn step_lfsr() {
    let mode: i64 = (io_ports[SND_NOISE] as i64) & 7;
    var tap: i64 = 14;
    if mode == 1 { tap = 10; } else if mode == 2 { tap = 13; } else if mode == 3 { tap = 4; } else if mode == 4 { tap = 8; } else if mode == 5 { tap = 6; } else if mode == 6 { tap = 9; } else if mode == 7 { tap = 11; }
    let fb: i64 = 1 ^ ((lfsr >> 7) & 1) ^ ((lfsr >> tap) & 1);
    lfsr = ((lfsr << 1) | fb) & 0x7FFF;
}
fn noise_reset() {
    lfsr = 0;
    noise_counter = 2048 - apu_pitch(3);
}
fn noise_tick(dc: i64) {
    // A zero counter steps now; a reload holds for 2048 - pitch further ticks.
    var remaining = dc;
    while remaining > 0 {
        if remaining <= noise_counter { noise_counter -= remaining; return; }
        remaining -= noise_counter + 1;
        noise_counter = 2048 - apu_pitch(3);
        if ((io_ports[SND_NOISE] as i64) & 8) != 0 {
            lfsr = 0;
            io_ports[SND_NOISE] = ((io_ports[SND_NOISE] as i64) & 0xF7) as! u8;
        }
        step_lfsr();
    }
}

// noise_tick plus the enhanced-audio integral of the LFSR low bit:
// the sum over dc cycles of the bit as the per-cycle loop would read
// it after each cycle's noise step. A segment of noise_counter + 1
// cycles ends with a step, so its first noise_counter cycles read
// the old bit and its last cycle reads the new one.
// As above, plus the first moment sum(level * (pos + 1)) over the chunk,
// pos counting from `base` within the 64-cycle window. The moment pair
// (sum, moment) per window is what the triangular window in audio_emit
// combines across two adjacent windows.
fn noise_tick_integral(dc: i64, base: i64) -> i64, i64 {
    var remaining = dc;
    var total:  i64 = 0;
    var moment: i64 = 0;
    var pos:    i64 = base;
    while remaining > 0 {
        if remaining <= noise_counter {
            let bit = lfsr & 1;
            total += bit * remaining;
            moment += bit * (remaining * pos + remaining * (remaining + 1) / 2);
            noise_counter -= remaining;
            return total, moment;
        }
        let bit = lfsr & 1;
        total += bit * noise_counter;
        moment += bit * (noise_counter * pos + noise_counter * (noise_counter + 1) / 2);
        pos += noise_counter;
        remaining -= noise_counter + 1;
        noise_counter = 2048 - apu_pitch(3);
        if ((io_ports[SND_NOISE] as i64) & 8) != 0 {
            lfsr = 0;
            io_ports[SND_NOISE] = ((io_ports[SND_NOISE] as i64) & 0xF7) as! u8;
        }
        step_lfsr();
        total += lfsr & 1;
        moment += (lfsr & 1) * (pos + 1);
        pos += 1;
    }
    return total, moment;
}

var ch_period:   i64[4] = [0; 4];
var ch_idx:      i64[4] = [0; 4];
var ch_sample:   i64[4] = [0; 4];
var sweep_ctr:   i64    = 0;
var sweep_step:  i64    = 0;
var fast_primed: bool   = false;

fn apu_pitch(ch: i64) -> i64 {
    return (io_ports[SND_CH_PITCH + ch * 2] | ((io_ports[SND_CH_PITCH + 1 + ch * 2] as i64) << 8)) & 0x7FF;
}

fn apu_wave_at(ch: i64, idx: i64) -> i64 {
    let base: i64 = ((io_ports[SND_WAVE_BASE] as i64) << 6) + ch * 16;
    let b:    i64 = mem[base + (idx >> 1)];
    if (idx & 1) == 0 { return b & 0x0F; }
    return (b >> 4) & 0x0F;
}

fn apu_read_wave(ch: i64) { ch_sample[ch] = apu_wave_at(ch, ch_idx[ch]); }

// Enhanced audio: the sum of the channel's levels over the next `dc` CPU
// cycles (level after each cycle, as apu_chan_advance would leave it) and
// its first moment sum(level * (pos + 1)), pos counting from `base`
// within the window, without touching the channel state. Averaging the
// sample window instead of point-sampling its last cycle removes most
// aliasing of fast waves; the moment feeds the triangular window.
fn apu_chan_integral(ch: i64, dc: i64, base: i64) -> i64, i64 {
    let first = max(ch_period[ch], 1);
    let cur = ch_sample[ch];
    if dc < first {
        return cur * dc, cur * (dc * base + dc * (dc + 1) / 2);
    }
    var total = cur * (first - 1);
    var moment = cur * ((first - 1) * base + (first - 1) * first / 2);
    var pos = base + first - 1;
    let period = 2048 - apu_pitch(ch);
    var left = dc - first + 1;
    let span = period * 32;
    if left >= span {
        var wave = 0;
        var wave_moment = 0;
        for k in 32 {
            let lvl = apu_wave_at(ch, (ch_idx[ch] + 1 + k) & 0x1F);
            wave += lvl;
            // Sum of (k * period + j + 1) for j in 0..period, times level.
            wave_moment += lvl * (k * period * period + period * (period + 1) / 2);
        }
        let spans = left / span;
        let span_sum = wave * period;
        total += span_sum * spans;
        moment += spans * (wave_moment + pos * span_sum) + span * span_sum * spans * (spans - 1) / 2;
        pos += span * spans;
        left = left % span;
    }
    var idx = ch_idx[ch];
    while left > 0 {
        idx = (idx + 1) & 0x1F;
        let n = min(left, period);
        let lvl = apu_wave_at(ch, idx);
        total += lvl * n;
        moment += lvl * (n * pos + n * (n + 1) / 2);
        pos += n;
        left -= n;
    }
    return total, moment;
}

fn apu_chan_advance(ch: i64, dc: i64, clock_lfsr: bool) {
    let first = max(ch_period[ch], 1);
    if dc < first { ch_period[ch] -= dc; return; }
    let period = 2048 - apu_pitch(ch);
    let rem = dc - first;
    var advances = 1;
    ch_period[ch] = period;
    if rem > 0 {
        advances += rem / period;
        ch_period[ch] -= rem % period;
    }
    ch_idx[ch] = (ch_idx[ch] + advances) & 0x1F;
    apu_read_wave(ch);
    if clock_lfsr {
        for step in advances { step_lfsr(); }
    }
}

fn apu_sweep_apply() {
    var delta: i64 = io_ports[SND_SWEEP_VALUE]; if delta >= 128 { delta -= 256; }
    var np:    i64 = apu_pitch(2) + delta;
    if np > 2047 { np = 0; } else if np < 0 { np = 2047; }
    io_ports[SND_CH_PITCH + 4] = (np & 0xFF) as! u8;
    io_ports[SND_CH_PITCH + 5] = ((np >> 8) & 0xFF) as! u8;
}

fn apu_sweep_tick() {
    if sweep_step > 0 { sweep_step -= 1; return; }
    sweep_step = (io_ports[SND_SWEEP_TIME] as i64) & 0x1F;
    apu_sweep_apply();
}

var sweep_prepaid: i64 = 0;

fn sweep_advance(dc: i64) {
    if dc <= 0 { return; }
    let ctrl: i64 = io_ports[SND_CTRL];
    if (ctrl & 0x40) == 0 || (ctrl & 0x04) == 0 { fast_primed = false; return; }
    if ((io_ports[SND_TEST] as i64) & 0x02) != 0 {
        var ticks: i64 = dc;
        if !fast_primed { fast_primed = true; ticks -= 1; }
        var i: i64 = 0;
        while i < ticks { apu_sweep_tick(); i += 1; }
    } else {
        sweep_ctr += dc;
        while sweep_ctr >= 8193 { sweep_ctr -= 8193; apu_sweep_tick(); }  // one sweep tick per 8193 CPU cycles (WSHWTest sound sweep)
    }
}

fn apu_tick(dc: i64) {
    if dc <= 0 { return; }
    let ctrl: i64 = io_ports[SND_CTRL];
    if (ctrl & 0x20) == 0 { voice_lp_prev = 0; voice_level = 0; vq_reset(0); }
    let noise_enabled = (ctrl & 0x08) != 0 && (io_ports[SND_NOISE] & 0x10) != 0;
    let noise_mode = (ctrl & 0x80) != 0;
    let clock_noise = noise_enabled && noise_mode;
    // In wavetable mode, clock the LFSR at sample advances. Its reset
    // clears the register without restarting the wave period already in flight.
    let clock_wave_lfsr = noise_enabled && !noise_mode;
    var prepaid = sweep_prepaid;
    sweep_prepaid = 0;
    // Invariant across the chunk loop (nothing in it writes SND_CTRL,
    // SND_TEST or the noise enable bit): hoisted out of the chunk
    // loop. The inline fast paths below are the
    // exact dc < period / dc <= counter cases of the helpers they
    // replace, so results are unchanged; the helpers still run
    // whenever a boundary is crossed.
    let sweep_on = (ctrl & 0x44) == 0x44;
    let fast_sweep = sweep_on && ((io_ports[SND_TEST] as i64) & 0x02) != 0;
    let enhanced = aud_enabled && audio_hq;
    let noise_level = clock_noise_level_mode(ctrl);
    var remaining = dc;
    while remaining > 0 {
        // Advance in bulk, but never past the next output sample. The
        // feature clocks keep their exact results without a per-cycle
        // loop: noise integrates its LFSR bit in closed form
        // (noise_tick_integral), and a normal sweep chunk stops before
        // the sweep tick so channel 3's pitch is constant across it.
        // What still forces one cycle at a time is anything whose
        // ordering inside the chunk is observable: the SDMA latch
        // and the fast-sweep test mode.
        let sdma_on = !model_mono && ((io_ports[SDMA_CTRL] as i64) & 0x80) != 0;
        let aud_period: i64 = if enhanced { 64 } else { 128 };
        var chunk = if aud_enabled { min(remaining, aud_period - aud_acc) } else { remaining };
        // Voice interpolation accumulates per chunk, so where the old
        // feature loop ran it cycle by cycle (sweep or noise on), keep
        // that granularity to leave the enhanced PCM unchanged.
        if fast_sweep || sdma_on || (enhanced && (ctrl & 0x20) != 0 && (sweep_on || clock_noise)) { chunk = 1; }
        else if sweep_on {
            // Stop before the sweep tick (one per 8193 cycles); the
            // prepaid part already ran through sweep_advance, so it
            // does not count against the distance to the tick. A
            // limit of 1 lets the tick land in its own cycle, keeping
            // the old ordering for that cycle.
            let limit = max(1, 8192 - sweep_ctr + prepaid);
            if chunk > limit { chunk = limit; }
        }
        if enhanced {
            // Position of this chunk within the 64-cycle window; the
            // moment sums weight each cycle by pos + 1.
            let base = enh_cycles;
            let tri = chunk * base + chunk * (chunk + 1) / 2;
            for ch in 4 {
                if (ctrl & (1 << ch)) != 0 && !(ch == 3 && noise_level) {
                    if chunk < ch_period[ch] {
                        enh_acc[ch] += ch_sample[ch] * chunk;
                        enh_mom[ch] += ch_sample[ch] * tri;
                    } else {
                        let s, m = apu_chan_integral(ch, chunk, base);
                        enh_acc[ch] += s;
                        enh_mom[ch] += m;
                    }
                }
            }
            // HyperVoice ports cannot change inside a chunk (port writes
            // flush the APU first), so its level is constant here and the
            // window integral is exact, direct-word mode included.
            let hv_l, hv_r = hv_output();
            enh_hv_l += hv_l * chunk;
            enh_hv_r += hv_r * chunk;
            enh_hv_mom_l += hv_l * tri;
            enh_hv_mom_r += hv_r * tri;
        }
        if sdma_on { sdma_tick(chunk); } else { sdma_running = false; sdma_clock = 0; }
        if enhanced {
            // Voice off: the reset above zeroed the interpolation
            // queue, so vq_accumulate would add a zero level; only
            // its vq_pos advance is observable (voice_feed's clamp).
            if (ctrl & 0x20) != 0 { vq_accumulate(chunk); } else { vq_pos += chunk; }
        }
        var noise_integral: i64 = 0;
        var noise_moment:   i64 = 0;
        if clock_noise {
            if chunk <= noise_counter {
                if enhanced {
                    noise_integral = (lfsr & 1) * chunk;
                    noise_moment = (lfsr & 1) * (chunk * enh_cycles + chunk * (chunk + 1) / 2);
                }
                noise_counter -= chunk;
            }
            else if enhanced { noise_integral, noise_moment = noise_tick_integral(chunk, enh_cycles); }
            else { noise_tick(chunk); }
        }
        let paid = min(prepaid, chunk);
        prepaid -= paid;
        if chunk > paid {
            if sweep_on { sweep_advance(chunk - paid); } else { fast_primed = false; }
        }
        for ch in 4 {
            if (ctrl & (1 << ch)) != 0 {
                if chunk < ch_period[ch] { ch_period[ch] -= chunk; }
                else { apu_chan_advance(ch, chunk, ch == 3 && clock_wave_lfsr); }
            }
        }
        if enhanced {
            if noise_level { enh_acc[3] += noise_integral * 15; enh_mom[3] += noise_moment * 15; }
            enh_cycles += chunk;
        }
        if aud_enabled {
            aud_acc += chunk;
            if aud_acc >= aud_period { aud_acc -= aud_period; audio_emit(); }
        }
        remaining -= chunk;
    }
}

// Deferred APU advance: ws_line_events owes the APU each
// instruction's cycles instead of calling apu_tick per instruction
// (the call and its chunk scaffolding cost more than the bulk work
// itself). The debt is paid at every point where the CPU could
// observe or disturb APU state: port reads/writes (flush at
// port_rd/port_wr entry, before the access and its sweep
// pre-charge), writes into the waveform RAM (wb8), the frame end,
// and whenever 256 cycles have accrued. Between flushes the sound
// registers and waveform RAM cannot change, and apu_tick's bulk
// forms (closed-form noise, sweep-tick chunk stops, channel
// integrals) make a deferred advance identical to per-instruction
// advances. Three modes keep the old per-instruction advance
// because their chunk granularity is observable or bulk buys
// nothing: SDMA (its latch steps and source reads are timed to
// the cycle), fast-sweep test mode (one sweep tick per cycle),
// and enhanced voice interpolation (midpoint-sampled per chunk).
var apu_pending: i64 = 0;
// Cached form of the three immediate-advance conditions below, so the
// per-instruction path is one bool test. Refreshed wherever the inputs
// can change: port writes to SND_CTRL/SDMA_CTRL/SND_TEST, set_audio,
// set_audio_hq, boot and state restore. SDMA self-clearing its ENABLE
// bit inside apu_tick leaves this set until the next such write, which
// only keeps the (correct) per-instruction advance a little longer.
var apu_immediate: bool = false;

fn apu_refresh_immediate() {
    let ctrl: i64 = io_ports[SND_CTRL];
    apu_immediate = (!model_mono && (io_ports[SDMA_CTRL] & 0x80) != 0)
        || ((ctrl & 0x44) == 0x44 && (io_ports[SND_TEST] & 0x02) != 0)
        || (aud_enabled && audio_hq && (ctrl & 0x20) != 0);
}

fn apu_flush() {
    if apu_pending > 0 {
        let dc: i64 = apu_pending;
        apu_pending = 0;
        apu_tick(dc);
    }
}

fn apu_defer(dc: i64) {
    if apu_immediate {
        apu_flush();
        apu_tick(dc);
        return;
    }
    apu_pending += dc;
    if apu_pending >= 256 { apu_flush(); }
}

// ---- Audio sample stream (M5): one stereo sample per 128 CPU
// cycles (24 kHz), following Swanium's apu output model; enhanced
// mode emits every 64 cycles (48 kHz) instead. mix_waves
// sums sample x volume nibbles per side and scales by 32; the voice
// channel contributes its low-passed level routed by port 0x94 and
// scaled by 64; HyperVoice sums into the same domain; port 0x91
// then selects stereo (bit 7) or the mono speaker sum with its
// volume shift. Emission is gated by aud_enabled so the headless
// test runners pay nothing; the frontend drains aud_buf every frame.
var aud_enabled:   bool     = false;
var aud_acc:       i64      = 0;
var aud_buf:       i64[>..] = [];
var voice_lp_prev: i64      = 0;
var voice_level:   i64      = 0;

// Enhanced audio (audio_hq), a presentation-only layer: it never feeds back
// into emulated state, so it is not part of save states. Samples come at
// 48 kHz (one per 64 cycles). Wave, noise and HyperVoice levels are
// integrated under a window halfway between the plain 64-cycle box and
// the triangular window spanning two adjacent windows (the box average
// cascaded with itself: previous window weighted 1..64 rising, current
// 64..1 falling, normalised by 4160 for unity DC gain). The blend keeps
// most of the triangle's alias suppression (32 kHz residual -7.7 dB for
// the box, -15.3 dB for the triangle, -10.7 dB blended) with half its
// extra high-frequency droop (12 kHz: -0.91 / -1.82 / -1.36 dB) and
// 16 cycles of extra delay. Voice PCM is
// cubic-interpolated between latch writes (one interval behind them)
// instead of held, fed the raw latch value; the two-tap average in
// voice_feed only shapes the plain 24 kHz path. The core default is off,
// so the headless runners stay comparable with Swanium's 24 kHz point
// samples; the frontend turns it on from the enhanced_audio setting
// (on by default).
var audio_hq:          bool   = false;
var enh_acc:           i64[4] = [0; 4]; // sum of channel level x cycles this window
var enh_mom:           i64[4] = [0; 4]; // sum of level x (pos + 1) this window
var enh_prev_mom:      i64[4] = [0; 4]; // previous window's moment (rising half)
var enh_hv_l:          i64    = 0;      // sum of HyperVoice level x cycles this window
var enh_hv_r:          i64    = 0;
var enh_hv_mom_l:      i64    = 0;
var enh_hv_mom_r:      i64    = 0;
var enh_hv_prev_mom_l: i64    = 0;
var enh_hv_prev_mom_r: i64    = 0;
var enh_primed:        bool   = false; // a previous window exists for the triangle
var enh_cycles:        i64    = 0;     // cycles accumulated this window
var vq_acc:            i64    = 0;     // sum of voice level (x256) x cycles
var vq_q0:             i64    = 0;     // last three voice samples, x256, oldest first
var vq_q1:             i64    = 0;
var vq_q2:             i64    = 0;
var vq_len:            i64    = 1;   // cycles the current segment (q1 to q2) is played over
var vq_pos:            i64    = 0;

fn enh_reset() {
    for ch in 4 { enh_acc[ch] = 0; enh_mom[ch] = 0; enh_prev_mom[ch] = 0; }
    enh_hv_l = 0; enh_hv_r = 0; enh_hv_mom_l = 0; enh_hv_mom_r = 0;
    enh_hv_prev_mom_l = 0; enh_hv_prev_mom_r = 0;
    enh_primed = false; enh_cycles = 0; vq_acc = 0;
}
// End of a window: its moment becomes the triangle's rising half for the
// next sample. The first window after a reset has no predecessor, so it
// primes with its own moment, which makes that sample a plain box mean.
fn enh_roll() {
    for ch in 4 { enh_prev_mom[ch] = enh_mom[ch]; enh_acc[ch] = 0; enh_mom[ch] = 0; }
    enh_hv_prev_mom_l = enh_hv_mom_l; enh_hv_prev_mom_r = enh_hv_mom_r;
    enh_hv_l = 0; enh_hv_r = 0; enh_hv_mom_l = 0; enh_hv_mom_r = 0;
    enh_primed = true; enh_cycles = 0; vq_acc = 0;
}
fn vq_reset(v: i64) { vq_q0 = v * 256; vq_q1 = v * 256; vq_q2 = v * 256; vq_len = 1; vq_pos = 0; }
fn set_audio_hq(on: bool) { audio_hq = on; aud_acc = 0; enh_reset(); vq_reset(voice_level); apu_refresh_immediate(); }
// Sample rate of the aud_buf stream in the current mode.
fn audio_rate() -> i64 { return if audio_hq { 48000 } else { 24000 }; }

// Channel 4 plays the LFSR bit instead of its wave in this mode (see apu_chan_level).
fn clock_noise_level_mode(ctrl: i64) -> bool { return (ctrl & 0x88) == 0x88 && ((io_ports[SND_NOISE] as i64) & 0x10) != 0; }

// Catmull-Rom segment from q1 to q2, u in 1/4096 steps. The newest sample has
// no successor yet, so the end tangent comes from a quadratic extrapolation
// (clamped to the PCM range); the output therefore trails the writes by one
// interval. q0..q2 and the result are x256.
fn vq_level(pos: i64) -> i64 {
    let u = min(pos, vq_len) * 4096 / vq_len;
    let p3 = clamp(3 * vq_q2 - 3 * vq_q1 + vq_q0, -128 * 256, 127 * 256);
    let a = vq_q2 - vq_q0;
    let b = 2 * vq_q0 - 5 * vq_q1 + 4 * vq_q2 - p3;
    let c = 3 * vq_q1 - vq_q0 - 3 * vq_q2 + p3;
    return (2 * vq_q1 * 4096 * 4096 * 4096 + a * u * 4096 * 4096 + b * u * u * 4096 + c * u * u * u) / (2 * 4096 * 4096 * 4096);
}
fn vq_accumulate(chunk: i64) {
    vq_acc += vq_level(vq_pos + chunk / 2) * chunk;
    vq_pos += chunk;
}

fn voice_feed(v: i64) {
    if ((io_ports[SND_CTRL] as i64) & 0x20) != 0 {
        let x: i64 = v - 0x80;
        // The two-tap average shapes only the plain path's voice_level;
        // the enhanced interpolation queue below gets the raw sample, so
        // a step reaches full value instead of being halved first.
        voice_level = (x + voice_lp_prev) / 2;
        voice_lp_prev = x;
        // The next segment is played over the interval just measured.
        vq_q0 = vq_q1; vq_q1 = vq_q2; vq_q2 = x * 256;
        vq_len = clamp(vq_pos, 1, 2048); vq_pos = 0;
    }
}

fn clamp16(v: i64) -> i64 { if v > 32767 { return 32767; } if v < -32768 { return -32768; } return v; }

// Channel ch's current 4-bit level: its wave sample, or for channel 4
// in noise mode (0x90 bit 7, with CH4 and NOISE_ENABLE on) the LFSR's
// low bit as 0 / 15.
fn apu_chan_level(ch: i64, ctrl: i64) -> i64 {
    if ch == 3 && (ctrl & 0x88) == 0x88 && ((io_ports[SND_NOISE] as i64) & 0x10) != 0 { return if (lfsr & 1) != 0 { 15 } else { 0 }; }
    return ch_sample[ch];
}

fn audio_emit() {
    let ctrl: i64 = io_ports[SND_CTRL];
    let enhanced = audio_hq && enh_cycles > 0;
    // Half box, half triangle: the plain 64-cycle box mean (65 * sum,
    // normalised by 4160 = 65 * 64) averaged with the triangular window
    // over the previous and current windows (prev moment, weights 1..64,
    // plus 65 * sum - moment, weights 64..1, also over 4160), so the
    // combined numerator divides by 8320. The first window has no
    // predecessor and a partial window (mode toggled mid-window) has no
    // full triangle; both fall back to the box mean.
    let tri_ok = enhanced && enh_cycles == 64;
    var wl: i64 = 0; var wr: i64 = 0;
    for ch in 4 {
        if (ctrl & (1 << ch)) == 0 { continue; }
        if ch == 1 && (ctrl & 0x20) != 0 { continue; }
        var s: i64 = apu_chan_level(ch, ctrl);
        if tri_ok {
            let prev_mom = if enh_primed { enh_prev_mom[ch] } else { enh_mom[ch] };
            s = 130 * enh_acc[ch] + prev_mom - enh_mom[ch];
        } else if enhanced { s = 130 * enh_acc[ch]; }
        let vol: i64 = io_ports[SND_CH_VOL + ch];
        wl += s * (vol >> 4); wr += s * (vol & 0x0F);
    }
    if enhanced {
        let denom = if tri_ok { 8320 } else { 130 * enh_cycles };
        wl = wl * 32 / denom; wr = wr * 32 / denom;
    } else { wl *= 32; wr *= 32; }
    var vl: i64 = 0; var vr: i64 = 0;
    if (ctrl & 0x20) != 0 {
        let vv:    i64 = io_ports[SND_VOICE_VOL];
        let level: i64 = if enhanced { vq_acc / enh_cycles } else { voice_level * 256 };  // x256 fixed point
        if (vv & 0x04) != 0 { vl = level; } else if (vv & 0x08) != 0 { vl = level >> 1; }
        if (vv & 0x01) != 0 { vr = level; } else if (vv & 0x02) != 0 { vr = level >> 1; }
        vl = vl * 64 / 256; vr = vr * 64 / 256;
    } else { voice_lp_prev = 0; voice_level = 0; }
    var hl: i64 = 0; var hr: i64 = 0;
    if tri_ok {
        let prev_l = if enh_primed { enh_hv_prev_mom_l } else { enh_hv_mom_l };
        let prev_r = if enh_primed { enh_hv_prev_mom_r } else { enh_hv_mom_r };
        hl = (130 * enh_hv_l + prev_l - enh_hv_mom_l) / 8320;
        hr = (130 * enh_hv_r + prev_r - enh_hv_mom_r) / 8320;
    } else if enhanced { hl = enh_hv_l / enh_cycles; hr = enh_hv_r / enh_cycles; }
    else { hl, hr = hv_output(); }
    if enhanced { enh_roll(); } else { enh_reset(); }
    var l: i64 = wl + vl + hl; var r: i64 = wr + vr + hr;
    let oc: i64 = io_ports[SND_OUTPUT_CTRL];
    if (oc & 0x80) != 0 { l = clamp16(l); r = clamp16(r); }
    else { let m: i64 = clamp16((l + r) >> ((oc >> 1) & 3)); l = m; r = m; }
    aud_buf.push(l); aud_buf.push(r);
}

// Port accesses land partway through an IN/OUT instruction, not at
// its end: WSHWTest's fast-sweep CPU-cycle case pins the pitch write
// to 2 cycles before the end of OUT imm8 (7 cycles, so 5 cycles run
// before the write takes effect) and the pitch sample to 4 cycles
// into IN imm8. port_rd/port_wr therefore pre-charge the sweep for
// the cycles that elapse before the access, and apu_tick skips the
// prepaid part of the next delta. Only the sweep is cycle-sensitive
// at this granularity; channel phase and the noise LFSR are not
// pre-charged (their test suites pass without it).

fn apu_out_port(p: i64) -> i64 {
    let ctrl: i64 = io_ports[SND_CTRL];
    var left:  i64 = 0;
    var right: i64 = 0;
    for ch in 4 {
        if (ctrl & (1 << ch)) == 0 { continue; }
        if ch == 1 && (ctrl & 0x20) != 0 { continue; }
        let s:   i64 = apu_chan_level(ch, ctrl);
        let vol: i64 = io_ports[SND_CH_VOL + ch];
        left += s * (vol >> 4);
        right += s * (vol & 0x0F);
    }
    if (ctrl & 0x20) != 0 { let vv: i64 = io_ports[SND_VOICE_SAMPLE]; left += vv; right += vv; }
    var v: i64 = left + right;
    if (p & 0xFE) == SND_CH_OUT_R { v = right; }
    if (p & 0xFE) == SND_CH_OUT_L { v = left; }
    return (v >> ((p & 1) * 8)) & 0xFF;
}

// ---- HyperVoice (colour only): the 8-bit data latch (port 0x69) or
// the signed 16-bit direct words (ports 0x64-0x67) as an extra PCM
// source, following Swanium's apu model (after Mednafen), mixed into
// the sample stream by audio_emit. It is CPU-invisible (no readback
// port), so the maths is pinned by Swanium's own test vectors in
// apu_test.
fn hv_sample(ctrl: i64, data: i64) -> i64 {
    let shift: i64 = ctrl & 3;
    let mode:  i64 = ctrl & 0x0C;
    var expanded: i64 = 0;
    if mode == 0 { expanded = data << (8 - shift); }
    else if mode == 4 { expanded = (data - 256) << (8 - shift); }
    else if mode == 8 { expanded = s8(data) << (8 - shift); }
    else { expanded = data << 8; }
    var t: i64 = expanded;
    if t > 32767 { t -= 65536; }
    if t < -32768 { t += 65536; }
    return t >> 5;
}

fn hv_output() -> i64, i64 {
    let ctrl: i64 = io_ports[HV_CTRL];
    if model_mono || !ppu_color_mode() || (ctrl & 0x80) == 0 { return 0, 0; }
    let dl: i64 = s16(io_ports[HV_DIRECT_L_LO] | ((io_ports[HV_DIRECT_L_HI] as i64) << 8));
    let dr: i64 = s16(io_ports[HV_DIRECT_R_LO] | ((io_ports[HV_DIRECT_R_HI] as i64) << 8));
    if dl != 0 || dr != 0 { return dl, dr; }
    let s:    i64 = hv_sample(ctrl, io_ports[HV_DATA]) * 32;
    let chan: i64 = io_ports[HV_CHAN_CTRL];
    let l:    i64 = if (chan & 0x40) != 0 { s } else { 0 };
    let r:    i64 = if (chan & 0x20) != 0 { s } else { 0 };
    return l, r;
}
