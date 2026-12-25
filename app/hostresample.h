/* Stateful stereo s16 linear interpolation, matching Swanium's resampler.
   Keeping phase and the previous pair across pushes avoids frame-edge clicks. */
#ifndef GOOSWAN_HOSTRESAMPLE_H
#define GOOSWAN_HOSTRESAMPLE_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

typedef struct {
    uint32_t in_rate, out_rate, step;
    uint64_t phase;
    int16_t prev[2];
    bool has_prev;
} ha_resampler;

static void ha_resampler_init(ha_resampler *r, uint32_t in_rate, uint32_t out_rate) {
    *r = (ha_resampler){ .in_rate = in_rate, .out_rate = out_rate, .step = in_rate };
}

/* Output capacity in interleaved samples for `frames` input pairs. */
static size_t ha_resampler_bound(const ha_resampler *r, size_t frames) {
    return (size_t)(((uint64_t)frames * r->out_rate + r->step - 1) / r->step + 1) * 2;
}

static size_t ha_resampler_process(ha_resampler *r, const int16_t *input,
                                   size_t frames, int16_t *output) {
    size_t used = 0;
    for (size_t i = 0; i < frames; i++) {
        const int16_t *current = input + i * 2;
        if (!r->has_prev) {
            output[used++] = current[0]; output[used++] = current[1];
            r->has_prev = true;
            r->phase = r->step;
        } else {
            while (r->phase <= r->out_rate) {
                for (size_t ch = 0; ch < 2; ch++) {
                    /* Widen the product so full-scale transitions cannot overflow. */
                    int64_t delta = (int32_t)current[ch] - r->prev[ch];
                    output[used++] = (int16_t)(r->prev[ch] + delta * (int64_t)r->phase / r->out_rate);
                }
                r->phase += r->step;
            }
            r->phase -= r->out_rate;
        }
        r->prev[0] = current[0]; r->prev[1] = current[1];
    }
    return used;
}

/* Band-limited alternative to the linear interpolator above: a Kaiser-windowed
   sinc (32 taps, cutoff just under the lower of the source and destination
   Nyquist limits) evaluated at the same fractional positions. It removes the
   spectral images that linear upsampling leaves above the source band, and
   the aliasing linear downsampling (48 kHz core to a 44.1 kHz device) folds
   back in. Output length and cadence equal the linear resampler's; the
   signal is delayed by HA_SINC_HALF - 1 source frames. For downsampling the
   kernel is stretched by in_rate / out_rate so its cutoff tracks the
   destination Nyquist; the per-output normalisation restores unity gain. */
#define HA_SINC_HALF 16
#define HA_SINC_RES 256

/* Input history. Rates, step and phase live in the paired ha_resampler. */
typedef struct {
    int16_t hist[2 * HA_SINC_HALF][2];
    bool primed;
} ha_sinc;

static float ha_sinc_table[HA_SINC_HALF * HA_SINC_RES + 2];
static bool ha_sinc_ready;

/* libm-free helpers: the table is built once, so accuracy matters more than speed. */
static double ha_abs(double x) { return x < 0 ? -x : x; }
static double ha_sqrt(double x) {
    if (x <= 0) return 0;
    double g = x > 1 ? x : 1;
    for (int i = 0; i < 40; i++) g = 0.5 * (g + x / g);
    return g;
}
/* sin(pi * x) for any x: fold to [-0.5, 0.5], then a Taylor series. */
static double ha_sinpi(double x) {
    x -= 2 * (double)(long long)(x / 2);
    if (x > 1) x -= 2; else if (x < -1) x += 2;
    if (x > 0.5) x = 1 - x; else if (x < -0.5) x = -1 - x;
    const double t = 3.14159265358979323846 * x, t2 = t * t;
    double term = t, sum = t;
    for (int k = 1; k < 12; k++) { term *= -t2 / ((2 * k) * (2 * k + 1)); sum += term; }
    return sum;
}

static double ha_bessel_i0(double x) {
    double sum = 1, term = 1;
    for (int k = 1; k < 40; k++) { term *= (x / (2 * k)) * (x / (2 * k)); sum += term; }
    return sum;
}

static void ha_sinc_build(void) {
    if (ha_sinc_ready) return;
    const double fc = 0.46, beta = 8.0, pi = 3.14159265358979323846;
    for (int j = 0; j <= HA_SINC_HALF * HA_SINC_RES + 1; j++) {
        double d = (double)j / HA_SINC_RES, v = 0;
        if (d < HA_SINC_HALF) {
            double x = 2 * fc * d, s = x == 0 ? 1 : ha_sinpi(x) / (pi * x);
            double w = d / HA_SINC_HALF;
            v = 2 * fc * s * ha_bessel_i0(beta * ha_sqrt(1 - w * w)) / ha_bessel_i0(beta);
        }
        ha_sinc_table[j] = (float)v;
    }
    ha_sinc_ready = true;
}

static void ha_sinc_init(ha_sinc *r) { ha_sinc_build(); memset(r, 0, sizeof(*r)); }

static float ha_sinc_weight(double d) {
    d = ha_abs(d) * HA_SINC_RES;
    size_t i = (size_t)d; float f = (float)(d - (double)i);
    return ha_sinc_table[i] + (ha_sinc_table[i + 1] - ha_sinc_table[i]) * f;
}

static int16_t ha_clip16(float v) {
    if (v >= 32767.f) return 32767;
    if (v <= -32768.f) return -32768;
    return (int16_t)(v + (v < 0 ? -0.5f : 0.5f));
}

static size_t ha_sinc_process(ha_resampler *l, ha_sinc *r, const int16_t *input, size_t frames, int16_t *output) {
    size_t used = 0;
    for (size_t i = 0; i < frames; i++) {
        const int16_t *current = input + i * 2;
        if (!r->primed) {
            for (int k = 0; k < 2 * HA_SINC_HALF; k++) { r->hist[k][0] = current[0]; r->hist[k][1] = current[1]; }
            output[used++] = current[0]; output[used++] = current[1];
            r->primed = true; l->phase = l->step;
            continue;
        }
        memmove(r->hist[0], r->hist[1], sizeof(r->hist) - sizeof(r->hist[0]));
        r->hist[2 * HA_SINC_HALF - 1][0] = current[0]; r->hist[2 * HA_SINC_HALF - 1][1] = current[1];
        /* Downsampling stretches the kernel so the cutoff sits just under
           the destination Nyquist instead of the source one. */
        double scale = l->out_rate < l->in_rate ? (double)l->out_rate / l->in_rate : 1.0;
        while (l->phase <= l->out_rate) {
            /* Position between hist[HALF-1] (older) and hist[HALF] (newer). */
            double frac = (double)l->phase / l->out_rate;
            float acc[2] = {0, 0}, norm = 0;
            for (int k = 0; k < 2 * HA_SINC_HALF; k++) {
                float w = ha_sinc_weight(((double)(k - (HA_SINC_HALF - 1)) - frac) * scale);
                acc[0] += w * r->hist[k][0]; acc[1] += w * r->hist[k][1]; norm += w;
            }
            output[used++] = ha_clip16(acc[0] / norm); output[used++] = ha_clip16(acc[1] / norm);
            l->phase += l->step;
        }
        l->phase -= l->out_rate;
    }
    return used;
}

/* One-pole DC blocker (high-pass, ~20 Hz): y = x - x_prev + R * y_prev.
   The wave channels are unipolar, so enhanced output carries a large DC
   offset that real hardware's AC coupling would remove; this strips it
   without touching audible bass (about -0.6 dB at 50 Hz). State is kept
   across pushes; reset on init and on enhance toggles. */
typedef struct {
    float x_prev[2], y_prev[2];
    float coeff; /* R, from the output rate */
} ha_dc;

static void ha_dc_init(ha_dc *d, uint32_t rate) {
    *d = (ha_dc){0};
    /* R = 1 - 2*pi*fc/rate for fc = 20 Hz. */
    d->coeff = rate > 0 ? (float)(1.0 - 125.66370614359172 / (double)rate) : 0.0f;
}

static void ha_dc_process(ha_dc *d, int16_t *samples, size_t count) {
    for (size_t i = 0; i + 1 < count; i += 2) {
        for (size_t ch = 0; ch < 2; ch++) {
            float x = (float)samples[i + ch];
            float y = x - d->x_prev[ch] + d->coeff * d->y_prev[ch];
            d->x_prev[ch] = x;
            d->y_prev[ch] = y;
            samples[i + ch] = ha_clip16(y);
        }
    }
}

/* Soft clipping for enhanced mode: unity gain up to a 0.75 full-scale knee,
   then a tanh bend (Pade approximant, exact at the clamp) with unit slope
   at the knee and full scale as the asymptote. The core hard-clips at
   full scale, so this only rounds peaks that reach the top quarter;
   small and moderate signals pass bit-identical. */
static float ha_tanh_approx(float z) {
    if (z > 3.0f) z = 3.0f;
    if (z < -3.0f) z = -3.0f;
    return z * (27.0f + z * z) / (27.0f + 9.0f * z * z);
}

static int16_t ha_soft_clip(float v) {
    const float knee = 24576.0f; /* 0.75 * 32768 */
    float a = v < 0 ? -v : v;
    if (a <= knee) return ha_clip16(v);
    float bent = knee + (32768.0f - knee) * ha_tanh_approx((a - knee) / (32768.0f - knee));
    return ha_clip16(v < 0 ? -bent : bent);
}

static void ha_soft_clip_process(int16_t *samples, size_t count) {
    for (size_t i = 0; i < count; i++) samples[i] = ha_soft_clip((float)samples[i]);
}
#endif
