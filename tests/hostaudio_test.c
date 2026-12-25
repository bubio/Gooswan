/* Exercise the production adapter with a deterministic SDL device substitute. */
#include <stdio.h>
#include "../app/hostaudio.c"

struct SDL_AudioStream { int unused; };
static struct SDL_AudioStream device_stream;
static int native_rate = 48000, queued_bytes, source_rate, destroyed, resumed;
static bool format_ok = true;
static int16_t captured[32768];
static size_t captured_count;
bool SDL_InitSubSystem(uint32_t flags) { (void)flags; return true; }
void SDL_QuitSubSystem(uint32_t flags) { (void)flags; }
SDL_AudioStream *SDL_OpenAudioDeviceStream(uint32_t id, const SDL_AudioSpec *spec,
                                          SDL_AudioStreamCallback cb, void *u) {
    (void)id; (void)spec; (void)cb; (void)u; return &device_stream;
}
uint32_t SDL_GetAudioStreamDevice(SDL_AudioStream *s) { (void)s; return 1; }
bool SDL_GetAudioDeviceFormat(uint32_t id, SDL_AudioSpec *spec, int *frames) {
    (void)id; (void)frames; *spec = (SDL_AudioSpec){ 0, 2, native_rate }; return format_ok;
}
bool SDL_SetAudioStreamFormat(SDL_AudioStream *s, const SDL_AudioSpec *src, const SDL_AudioSpec *dst) {
    (void)s; (void)dst; source_rate = src->freq; return true;
}
bool SDL_ResumeAudioStreamDevice(SDL_AudioStream *s) { (void)s; resumed++; return true; }
bool SDL_PutAudioStreamData(SDL_AudioStream *s, const void *buf, int len) {
    (void)s;
    if (len < 0 || captured_count + (size_t)len / 2 > sizeof(captured) / sizeof(*captured)) return false;
    memcpy(captured + captured_count, buf, (size_t)len);
    captured_count += (size_t)len / 2; queued_bytes += len; return true;
}
int SDL_GetAudioStreamQueued(SDL_AudioStream *s) { (void)s; return queued_bytes; }
bool SDL_ClearAudioStream(SDL_AudioStream *s) { (void)s; queued_bytes = 0; captured_count = 0; return true; }
void SDL_DestroyAudioStream(SDL_AudioStream *s) { (void)s; destroyed++; }

static int passed, failed;
static void check(const char *name, bool ok) {
    if (ok) passed++; else { failed++; printf("AUDIO FAIL %s\n", name); }
}

int64_t hostaudio_self_test(void) {
    check("invalid source rates rejected", !hostaudio_open(0) && !hostaudio_open(-1));
    const int16_t input[] = {0, 10, 100, 30, 200, 50};
    const int16_t expected[] = {0, 10, 50, 20, 100, 30, 150, 40, 200, 50};
    check("open", hostaudio_open(24000));
    check("stream consumes native-rate samples", source_rate == 48000);
    hostaudio_push((ha_i16_slice){input, 2}, 0);
    hostaudio_push((ha_i16_slice){input + 2, 4}, 0);
    check("interpolation across pushes", captured_count == 10 && !memcmp(captured, expected, sizeof(expected)));
    queued_bytes = 10176;
    check("queue converted to source-rate frames", hostaudio_queued() == 1272);
    hostaudio_clear();
    hostaudio_push((ha_i16_slice){input + 4, 2}, 0);
    check("clear resets previous pair and phase", captured_count == 2 && captured[0] == 200 && captured[1] == 50);
    hostaudio_clear(); hostaudio_volume(27);
    const int16_t signed_pair[] = {-101, 101};
    hostaudio_push((ha_i16_slice){signed_pair, 2}, 0);
    check("volume uses signed integer truncation", captured_count == 2 && captured[0] == -27 && captured[1] == 27);
    hostaudio_clear(); hostaudio_volume(100);
    // Feed 318 source frames per tick while the simulated device consumes
    // slightly more or less than the nominal 636 output frames.
    const int16_t silence[636] = {0};
    const ha_i16_slice frame = {silence, 636};
    const int64_t target = 1272;
    const int drains[] = {633, 639};
    for (size_t device = 0; device < sizeof(drains) / sizeof(*drains); device++) {
        hostaudio_clear();
        queued_bytes = (int)target * 8;
        bool stable = true;
        for (int tick = 0; tick < 3000; tick++) {
            captured_count = 0;
            hostaudio_push(frame, target);
            queued_bytes -= drains[device] * 4;
            int64_t queued = hostaudio_queued();
            if (queued < 600 || queued > 1900) stable = false;
        }
        check(device == 0 ? "queue adapts to a slower device" : "queue adapts to a faster device", stable);
    }
    hostaudio_clear();
    for (int i = 0; i < 20; i++) {
        captured_count = 0;
        hostaudio_push(frame, target);
    }
    check("queue stays bounded when the device stops draining", hostaudio_queued() == 2 * target);
    hostaudio_clear();
    check("clear restores the nominal conversion step", ha_resample.step == ha_resample.in_rate);
    hostaudio_close();
    check("close releases scratch", !ha_converted && ha_capacity == 0);
    hostaudio_volume(100);

    int16_t signal[514], whole[8192], split[8192];
    for (size_t i = 0; i < 514; i++) signal[i] = (int16_t)((int)i * 127 - 32000);
    const uint32_t rates[] = {16000, 24000, 44100, 48000, 96000};
    for (size_t k = 0; k < sizeof(rates)/sizeof(*rates); k++) {
        ha_resampler a, b;
        ha_resampler_init(&a, 24000, rates[k]); ha_resampler_init(&b, 24000, rates[k]);
        size_t n = ha_resampler_process(&a, signal, 257, whole), m = 0;
        for (size_t i = 0; i < 257; i++) m += ha_resampler_process(&b, signal + i * 2, 1, split + m);
        check("chunk boundaries do not alter PCM", n == m && !memcmp(whole, split, n * sizeof(*whole)));
        check("output bound sufficient", n <= ha_resampler_bound(&a, 257));
        check("output cadence", n == (rates[k] == 24000 ? 514 : ((uint64_t)256 * rates[k] / 24000 + 1) * 2));
        check("empty push preserves phase", ha_resampler_process(&a, signal, 0, whole) == 0 && a.phase == b.phase);
        if (rates[k] == 24000) check("same rate unchanged", !memcmp(whole, signal, sizeof(signal)));
    }
    ha_resampler r;
    ha_resampler_init(&r, 24000, 48000);
    const int16_t extreme[] = {32767, -32768, -32768, 32767};
    const int16_t extreme_expected[] = {32767, -32768, 0, -1, -32768, 32767};
    size_t n = ha_resampler_process(&r, extreme, 2, whole);
    check("full-scale transition avoids overflow", n == 6 && !memcmp(whole, extreme_expected, sizeof(extreme_expected)));

    /* Band-limited upsampling. */
    {
        int16_t dc[600], out_a[4096], out_b[4096];
        for (size_t i = 0; i < 600; i++) dc[i] = 10000;
        const uint32_t up[] = {44100, 48000, 96000};
        for (size_t k = 0; k < sizeof(up)/sizeof(*up); k++) {
            ha_resampler lin, a, b; ha_sinc ha, hb;
            ha_resampler_init(&lin, 24000, up[k]);
            ha_resampler_init(&a, 24000, up[k]); ha_resampler_init(&b, 24000, up[k]);
            ha_sinc_init(&ha); ha_sinc_init(&hb);
            size_t expect = ha_resampler_process(&lin, dc, 300, out_a);
            size_t n = ha_sinc_process(&a, &ha, dc, 300, out_b), m = 0;
            check("sinc output cadence matches linear", n == expect);
            bool flat = true;
            for (size_t i = 0; i < n; i++) if (out_b[i] < 9999 || out_b[i] > 10001) flat = false;
            check("sinc preserves DC", flat);
            int16_t split[4096];
            for (size_t i = 0; i < 300; i++) m += ha_sinc_process(&b, &hb, dc, 1, split + m);
            check("sinc chunk boundaries do not alter PCM", m == n && !memcmp(split, out_b, n * sizeof(*split)));
        }
        /* A 6 kHz tone: linear interpolation distorts it, sinc reconstructs it. */
        int16_t tone[1200], lin_out[8192], sinc_out[8192];
        for (size_t i = 0; i < 600; i++) {
            int16_t v = (int16_t)(10000 * ha_sinpi(2.0 * 6000 * (double)i / 24000));
            tone[i * 2] = v; tone[i * 2 + 1] = v;
        }
        ha_resampler l, s2; ha_sinc hs;
        ha_resampler_init(&l, 24000, 48000); ha_resampler_init(&s2, 24000, 48000); ha_sinc_init(&hs);
        size_t nl = ha_resampler_process(&l, tone, 600, lin_out);
        size_t ns = ha_sinc_process(&s2, &hs, tone, 600, sinc_out);
        double lin_err = 0, sinc_err = 0;
        for (size_t k = 100; k < 1000 && k * 2 + 1 < nl && k * 2 + 1 < ns; k++) {
            double ideal = 10000 * ha_sinpi(2.0 * 6000 * ((double)k * 0.5) / 24000);
            double ideal_delayed = 10000 * ha_sinpi(2.0 * 6000 * ((double)k * 0.5 - (HA_SINC_HALF - 1)) / 24000);
            if (ha_abs(lin_out[k * 2] - ideal) > lin_err) lin_err = ha_abs(lin_out[k * 2] - ideal);
            if (ha_abs(sinc_out[k * 2] - ideal_delayed) > sinc_err) sinc_err = ha_abs(sinc_out[k * 2] - ideal_delayed);
        }
        check("sinc reconstructs a tone within 1%", sinc_err < 100);
        check("linear interpolation is visibly worse on the same tone", lin_err > 1000);
    }
    hostaudio_enhance(1);
    native_rate = 48000; captured_count = 0; queued_bytes = 0;
    check("open for enhanced audio", hostaudio_open(24000));
    queued_bytes = 4000;
    hostaudio_enhance(1);
    check("toggling keeps the device queue", queued_bytes == 4000);
    queued_bytes = 0;
    {
        int16_t dcs[64];
        for (size_t i = 0; i < 64; i++) dcs[i] = 5000;
        hostaudio_push((ha_i16_slice){dcs, 64}, 0);
        check("enhanced push produces upsampled output", captured_count == 126);
        /* The DC blocker is already pulling the constant level down. */
        check("enhanced push blocks DC", captured[124] < 4600 && captured[124] > 0);
    }
    /* A long constant input decays to silence through the DC blocker. */
    {
        static int16_t dcs[9600];
        for (size_t i = 0; i < 9600; i++) dcs[i] = 5000;
        captured_count = 0; queued_bytes = 0;
        hostaudio_push((ha_i16_slice){dcs, 9600}, 0);
        int16_t tail = captured[captured_count - 2];
        check("DC decays to near zero", tail >= -25 && tail <= 25);
    }
    /* Retuning to the enhanced 48 kHz core rate: 1:1 with a 48 kHz device,
       and queue accounting follows the new source rate. */
    hostaudio_set_rate(48000);
    check("set_rate retunes the resampler", ha_resample.in_rate == 48000 && ha_resample.out_rate == 48000);
    captured_count = 0; queued_bytes = 0;
    {
        int16_t frame48[1272];
        for (size_t i = 0; i < 1272; i++) frame48[i] = 0;
        hostaudio_push((ha_i16_slice){frame48, 1272}, 0);
        check("48 kHz push is 1:1 at a 48 kHz device", captured_count == 1272);
        check("queue accounting at 48 kHz", hostaudio_queued() == 636);
    }
    hostaudio_set_rate(24000);
    hostaudio_enhance(0);
    /* DC blocker unit checks: constant decays, a 1 kHz tone passes. */
    {
        ha_dc dc; ha_dc_init(&dc, 48000);
        static int16_t buf[96000];
        for (size_t i = 0; i < 96000; i++) buf[i] = 10000;
        ha_dc_process(&dc, buf, 96000);
        check("DC blocker removes a constant offset", buf[95998] >= -5 && buf[95998] <= 5);
        ha_dc_init(&dc, 48000);
        for (size_t i = 0; i < 48000; i++) {
            int16_t v = (int16_t)(10000 * ha_sinpi(2.0 * 1000 * (double)i / 48000));
            buf[i * 2] = v; buf[i * 2 + 1] = v;
        }
        ha_dc_process(&dc, buf, 96000);
        int16_t peak = 0;
        for (size_t i = 48000; i < 96000; i++) if (buf[i] > peak) peak = buf[i];
        check("DC blocker passes a 1 kHz tone", peak > 9800 && peak <= 10100);
    }
    /* Soft clipping: identity below the knee, compressed above it,
       monotonic across the whole range, never reaching full scale. */
    {
        check("soft clip passes small signals unchanged",
              ha_soft_clip(0) == 0 && ha_soft_clip(1000) == 1000 && ha_soft_clip(-24576) == -24576);
        int16_t peak = ha_soft_clip(32767);
        check("soft clip compresses full scale below the rail", peak > 30000 && peak < 32767);
        check("soft clip is symmetric", ha_soft_clip(-32768) == -peak || ha_soft_clip(-32768) == -peak - 1);
        bool monotonic = true;
        int16_t prev = ha_soft_clip(-40000);
        for (int v = -39999; v <= 40000; v++) {
            int16_t y = ha_soft_clip((float)v);
            if (y < prev) monotonic = false;
            prev = y;
        }
        check("soft clip is monotonic", monotonic);
        check("soft clip asymptote is full scale", ha_soft_clip(100000) == 32767 && ha_soft_clip(40000) > 32000 && ha_soft_clip(40000) < 32767);
    }
    /* Band-limited downsampling 48 kHz -> 44.1 kHz: cadence matches the
       linear path, DC is preserved, chunk boundaries do not alter PCM,
       and a 23 kHz tone (above the destination Nyquist) is attenuated
       instead of aliasing back at full level. */
    {
        int16_t dc[1200], out_a[4096], out_b[4096], split[4096];
        for (size_t i = 0; i < 1200; i++) dc[i] = 10000;
        ha_resampler lin, a, b; ha_sinc ha, hb;
        ha_resampler_init(&lin, 48000, 44100);
        ha_resampler_init(&a, 48000, 44100); ha_resampler_init(&b, 48000, 44100);
        ha_sinc_init(&ha); ha_sinc_init(&hb);
        size_t expect = ha_resampler_process(&lin, dc, 600, out_a);
        size_t n = ha_sinc_process(&a, &ha, dc, 600, out_b), m = 0;
        check("sinc downsample cadence matches linear", n == expect);
        bool flat = true;
        for (size_t i = 0; i < n; i++) if (out_b[i] < 9999 || out_b[i] > 10001) flat = false;
        check("sinc downsample preserves DC", flat);
        for (size_t i = 0; i < 600; i++) m += ha_sinc_process(&b, &hb, dc + i * 2, 1, split + m);
        check("sinc downsample chunk boundaries do not alter PCM", m == n && !memcmp(split, out_b, n * sizeof(*split)));
        int16_t tone[2400], lin_out[4096], sinc_out[4096];
        for (size_t i = 0; i < 1200; i++) {
            int16_t v = (int16_t)(10000 * ha_sinpi(2.0 * 23000 * (double)i / 48000));
            tone[i * 2] = v; tone[i * 2 + 1] = v;
        }
        ha_resampler l, s2; ha_sinc hs;
        ha_resampler_init(&l, 48000, 44100); ha_resampler_init(&s2, 48000, 44100); ha_sinc_init(&hs);
        size_t nl = ha_resampler_process(&l, tone, 1200, lin_out);
        size_t ns = ha_sinc_process(&s2, &hs, tone, 1200, sinc_out);
        int lin_peak = 0, sinc_peak = 0;
        for (size_t i = 200; i < nl; i++) if (abs(lin_out[i]) > lin_peak) lin_peak = abs(lin_out[i]);
        for (size_t i = 200; i < ns; i++) if (abs(sinc_out[i]) > sinc_peak) sinc_peak = abs(sinc_out[i]);
        check("linear downsampling aliases the 23 kHz tone", lin_peak > 5000);
        check("sinc downsampling suppresses the alias", sinc_peak < lin_peak / 4);
    }
    hostaudio_close();
    native_rate = 44100;
    captured_count = 0; queued_bytes = 0;
    check("reopen at fractional device rate", hostaudio_open(24000) && source_rate == native_rate);
    hostaudio_push((ha_i16_slice){input, 6}, 0);
    check("fractional output length", captured_count == 8);
    hostaudio_close();
    format_ok = false;
    int old_destroyed = destroyed, old_resumed = resumed;
    check("failed device query reported", !hostaudio_open(24000));
    check("failed device query cleans up without resume", !ha_stream && destroyed == old_destroyed + 1 && resumed == old_resumed);
    printf("hostaudio_test: %d passed, %d failed\n", passed, failed);
    return failed;
}
