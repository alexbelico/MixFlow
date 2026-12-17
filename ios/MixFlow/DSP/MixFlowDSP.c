#include "MixFlowDSP.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

enum { MFX_WELCH_MAX = 65536 };

struct MFXWelch {
    int sample_rate;
    int streaming;
    int nperseg;
    int seg_count;
    int count;
    int capacity;
    double *buf;
    double *acc;
    int acc_n;
};

static int next_pow2(int n) {
    int p = 1;
    while (p < n) p <<= 1;
    return p;
}

static void fft_radix2(double *re, double *im, int n, int inverse) {
    int i, j, len, k;
    j = 0;
    for (i = 1; i < n; i++) {
        int bit = n >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) {
            double tr = re[i]; re[i] = re[j]; re[j] = tr;
            tr = im[i]; im[i] = im[j]; im[j] = tr;
        }
    }
    for (len = 2; len <= n; len <<= 1) {
        double ang = (inverse ? 2.0 : -2.0) * M_PI / (double)len;
        double wlen_re = cos(ang);
        double wlen_im = sin(ang);
        for (i = 0; i < n; i += len) {
            double wr = 1.0, wi = 0.0;
            int half = len >> 1;
            for (k = 0; k < half; k++) {
                int u = i + k;
                int v = u + half;
                double tr = wr * re[v] - wi * im[v];
                double ti = wr * im[v] + wi * re[v];
                re[v] = re[u] - tr;
                im[v] = im[u] - ti;
                re[u] += tr;
                im[u] += ti;
                tr = wr * wlen_re - wi * wlen_im;
                wi = wr * wlen_im + wi * wlen_re;
                wr = tr;
            }
        }
    }
    if (inverse) {
        double inv = 1.0 / (double)n;
        for (i = 0; i < n; i++) {
            re[i] *= inv;
            im[i] *= inv;
        }
    }
}

/* Unnormalized real rfft: bins 0..n/2 written to out_re/out_im. */
static void rfft_n(const double *x, int n, double *out_re, double *out_im) {
    int k;
    if (n > 0 && (n & (n - 1)) == 0) {
        double *re = (double *)malloc((size_t)n * sizeof(double));
        double *im = (double *)calloc((size_t)n, sizeof(double));
        if (!re || !im) {
            free(re);
            free(im);
            return;
        }
        memcpy(re, x, (size_t)n * sizeof(double));
        fft_radix2(re, im, n, 0);
        for (k = 0; k <= n / 2; k++) {
            out_re[k] = re[k];
            out_im[k] = im[k];
        }
        free(re);
        free(im);
        return;
    }

    /* Bluestein DFT, then keep the one-sided bins. */
    {
        int m = next_pow2(2 * n - 1);
        int i;
        double *a_re = (double *)calloc((size_t)m, sizeof(double));
        double *a_im = (double *)calloc((size_t)m, sizeof(double));
        double *b_re = (double *)calloc((size_t)m, sizeof(double));
        double *b_im = (double *)calloc((size_t)m, sizeof(double));
        double *chirp_re = (double *)malloc((size_t)n * sizeof(double));
        double *chirp_im = (double *)malloc((size_t)n * sizeof(double));
        if (!a_re || !a_im || !b_re || !b_im || !chirp_re || !chirp_im) {
            free(a_re); free(a_im); free(b_re); free(b_im); free(chirp_re); free(chirp_im);
            return;
        }
        for (i = 0; i < n; i++) {
            /* exp(j * pi * i^2 / n) */
            double ang = M_PI * (double)i * (double)i / (double)n;
            chirp_re[i] = cos(ang);
            chirp_im[i] = sin(ang);
            /* a[i] = x[i] * conj(chirp) */
            a_re[i] = x[i] * chirp_re[i];
            a_im[i] = x[i] * -chirp_im[i];
            b_re[i] = chirp_re[i];
            b_im[i] = chirp_im[i];
        }
        for (i = 1; i < n; i++) {
            b_re[m - i] = chirp_re[i];
            b_im[m - i] = chirp_im[i];
        }
        fft_radix2(a_re, a_im, m, 0);
        fft_radix2(b_re, b_im, m, 0);
        for (i = 0; i < m; i++) {
            double tr = a_re[i] * b_re[i] - a_im[i] * b_im[i];
            double ti = a_re[i] * b_im[i] + a_im[i] * b_re[i];
            a_re[i] = tr;
            a_im[i] = ti;
        }
        fft_radix2(a_re, a_im, m, 1);
        for (k = 0; k <= n / 2; k++) {
            /* X[k] = conv[k] * conj(chirp[k]) */
            out_re[k] = a_re[k] * chirp_re[k] + a_im[k] * chirp_im[k];
            out_im[k] = a_im[k] * chirp_re[k] - a_re[k] * chirp_im[k];
        }
        free(a_re); free(a_im); free(b_re); free(b_im); free(chirp_re); free(chirp_im);
    }
}

static int ensure_buf(MFXWelch *w, int need) {
    if (need <= w->capacity) return 1;
    int cap = w->capacity > 0 ? w->capacity : 4096;
    while (cap < need) {
        if (cap > 100000000) return 0;
        cap *= 2;
    }
    double *nbuf = (double *)realloc(w->buf, (size_t)cap * sizeof(double));
    if (!nbuf) return 0;
    w->buf = nbuf;
    w->capacity = cap;
    return 1;
}

static void process_segment(MFXWelch *w, const double *x) {
    int n = w->nperseg;
    int i, k, bins;
    double mean = 0.0, wsum = 0.0;
    double *seg = (double *)malloc((size_t)n * sizeof(double));
    double *re;
    double *im;
    if (!seg) return;
    for (i = 0; i < n; i++) mean += x[i];
    mean /= (double)n;
    for (i = 0; i < n; i++) {
        double win = 0.5 - 0.5 * cos((2.0 * M_PI * (double)i) / (double)n);
        seg[i] = (x[i] - mean) * win;
        wsum += win * win;
    }
    bins = n / 2 + 1;
    if (w->acc == NULL || w->acc_n != bins) {
        free(w->acc);
        w->acc = (double *)calloc((size_t)bins, sizeof(double));
        w->acc_n = w->acc ? bins : 0;
        w->seg_count = 0;
    }
    re = (double *)malloc((size_t)bins * sizeof(double));
    im = (double *)malloc((size_t)bins * sizeof(double));
    if (!w->acc || !re || !im) {
        free(seg); free(re); free(im);
        return;
    }
    rfft_n(seg, n, re, im);
    {
        double scale = 1.0 / ((double)w->sample_rate * wsum);
        int nyquist = (n % 2 == 0) ? (bins - 1) : bins;
        for (k = 0; k < bins; k++) {
            double p = (re[k] * re[k] + im[k] * im[k]) * scale;
            if (k > 0 && k < nyquist) p *= 2.0;
            w->acc[k] += p;
        }
    }
    w->seg_count += 1;
    free(seg);
    free(re);
    free(im);
}

static void drain(MFXWelch *w) {
    int hop;
    if (w->nperseg < 8 || w->count < w->nperseg) return;
    hop = w->nperseg / 2;
    if (hop < 1) hop = 1;
    while (w->count >= w->nperseg) {
        process_segment(w, w->buf);
        memmove(w->buf, w->buf + hop, (size_t)(w->count - hop) * sizeof(double));
        w->count -= hop;
    }
}

MFXWelch *mfx_welch_new(int sample_rate) {
    MFXWelch *w = (MFXWelch *)calloc(1, sizeof(MFXWelch));
    if (!w) return NULL;
    w->sample_rate = sample_rate > 0 ? sample_rate : 44100;
    return w;
}

void mfx_welch_free(MFXWelch *w) {
    if (!w) return;
    free(w->buf);
    free(w->acc);
    free(w);
}

void mfx_welch_push_interleaved(MFXWelch *w, const float *interleaved, int frames, int channels) {
    int i;
    if (!w || !interleaved || frames <= 0 || channels <= 0) return;
    if (!ensure_buf(w, w->count + frames)) return;
    for (i = 0; i < frames; i++) {
        int c;
        double s = 0.0;
        const float *fr = interleaved + (size_t)i * (size_t)channels;
        for (c = 0; c < channels; c++) s += (double)fr[c];
        w->buf[w->count++] = s / (double)channels;
    }
    if (!w->streaming && w->count > MFX_WELCH_MAX) {
        w->streaming = 1;
        w->nperseg = MFX_WELCH_MAX;
    }
    if (w->streaming) drain(w);
}

void mfx_welch_finish(MFXWelch *w, double out_bands[7]) {
    static const double edges[7][2] = {
        {20, 60}, {60, 150}, {150, 350}, {350, 2000},
        {2000, 5000}, {5000, 8000}, {8000, 16000}
    };
    int b, k;
    double total = 0.0;
    double nyquist;
    double sr;
    for (b = 0; b < 7; b++) out_bands[b] = 0.0;
    if (!w) return;
    if (!w->streaming) {
        if (w->count < 8) return;
        w->nperseg = w->count < MFX_WELCH_MAX ? w->count : MFX_WELCH_MAX;
    }
    drain(w);
    if (!w->acc || w->seg_count <= 0 || w->nperseg < 8) return;
    sr = (double)w->sample_rate;
    nyquist = sr / 2.0;
    for (k = 0; k < w->acc_n; k++) {
        double f = (double)k * sr / (double)w->nperseg;
        double p = w->acc[k] / (double)w->seg_count;
        w->acc[k] = p;
        if (f >= 20.0 && f <= fmin(20000.0, nyquist)) total += p;
    }
    total += 1e-20;
    for (b = 0; b < 7; b++) {
        double lo = edges[b][0];
        double hi = fmin(edges[b][1], nyquist);
        double sum = 0.0;
        for (k = 0; k < w->acc_n; k++) {
            double f = (double)k * sr / (double)w->nperseg;
            if (f >= lo && f < hi) sum += w->acc[k];
        }
        out_bands[b] = sum / total;
    }
}

#ifdef MFX_DSP_MAIN
#include <stdio.h>
static double tone(int i) {
    double t = (double)i / 44100.0;
    return 0.2 * sin(2.0 * M_PI * 90.0 * t)
         + 0.15 * sin(2.0 * M_PI * 250.0 * t)
         + 0.1 * sin(2.0 * M_PI * 1000.0 * t)
         + 0.05 * sin(2.0 * M_PI * 4000.0 * t)
         + 0.02 * sin(2.0 * M_PI * 11000.0 * t);
}

static void print_rfft(int n) {
    double *x = (double *)malloc((size_t)n * sizeof(double));
    double *re = (double *)malloc((size_t)(n / 2 + 1) * sizeof(double));
    double *im = (double *)malloc((size_t)(n / 2 + 1) * sizeof(double));
    int k;
    for (k = 0; k < n; k++) x[k] = tone(k);
    rfft_n(x, n, re, im);
    printf("rfft %d", n);
    for (k = 0; k < 8 && k <= n / 2; k++) {
        double mag = sqrt(re[k] * re[k] + im[k] * im[k]);
        printf(" %.8f", mag);
    }
    printf("\n");
    free(x); free(re); free(im);
}

static void print_welch(int n) {
    MFXWelch *w = mfx_welch_new(44100);
    double bands[7];
    int i;
    float *buf = (float *)malloc((size_t)n * sizeof(float));
    for (i = 0; i < n; i++) buf[i] = (float)tone(i);
    /* Push in chunks so the streaming path is exercised. */
    for (i = 0; i < n; ) {
        int chunk = 4096;
        if (i + chunk > n) chunk = n - i;
        mfx_welch_push_interleaved(w, buf + i, chunk, 1);
        i += chunk;
    }
    mfx_welch_finish(w, bands);
    printf("welch %d", n);
    for (i = 0; i < 7; i++) printf(" %.10f", bands[i]);
    printf("\n");
    mfx_welch_free(w);
    free(buf);
}

int main(int argc, char **argv) {
    const char *mode = argc > 1 ? argv[1] : "welch";
    int n = argc > 2 ? atoi(argv[2]) : 200000;
    if (strcmp(mode, "rfft") == 0) print_rfft(n);
    else print_welch(n);
    return 0;
}
#endif
