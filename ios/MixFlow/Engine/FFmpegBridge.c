#include "FFmpegBridge.h"

#include <math.h>
#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <libavcodec/avcodec.h>
#include <libavfilter/avfilter.h>
#include <libavfilter/buffersink.h>
#include <libavfilter/buffersrc.h>
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#include <libavutil/error.h>
#include <libavutil/log.h>
#include <libavutil/opt.h>
#include <libavutil/samplefmt.h>
#include <libavutil/tx.h>
#include <libswresample/swresample.h>

static atomic_int g_cancel = 0;

void mf_set_cancel(int cancel) { atomic_store(&g_cancel, cancel); }
static int mf_cancelled(void) { return atomic_load(&g_cancel) != 0; }
void mf_free(void *p) { free(p); }

static char g_log[96 * 1024];
static int g_log_len = 0;

static void mf_log_cb(void *avcl, int level, const char *fmt, va_list vl) {
    (void)avcl;
    if (level > av_log_get_level()) return;
    char line[1024];
    vsnprintf(line, sizeof(line), fmt, vl);
    int n = (int)strlen(line);
    if (n <= 0) return;
    if (g_log_len + n >= (int)sizeof(g_log) - 1) {
        int keep = (int)sizeof(g_log) / 3;
        if (g_log_len > keep) {
            memmove(g_log, g_log + g_log_len - keep, (size_t)keep);
            g_log_len = keep;
            g_log[g_log_len] = 0;
        }
    }
    if (g_log_len + n < (int)sizeof(g_log) - 1) {
        memcpy(g_log + g_log_len, line, (size_t)n);
        g_log_len += n;
        g_log[g_log_len] = 0;
    }
}

static void mf_log_reset(int level) {
    static int installed = 0;
    if (!installed) {
        av_log_set_callback(mf_log_cb);
        installed = 1;
    }
    g_log_len = 0;
    g_log[0] = 0;
    av_log_set_level(level);
}

static void mf_set_err(char *err, int err_len, const char *msg) {
    if (!err || err_len <= 0) return;
    snprintf(err, (size_t)err_len, "%s", msg ? msg : "Error");
}

static void mf_err_code(char *err, int err_len, const char *what, int code) {
    char buf[256];
    av_strerror(code, buf, sizeof(buf));
    char tail[400];
    tail[0] = 0;
    if (g_log_len > 0) {
        int start = g_log_len > 280 ? g_log_len - 280 : 0;
        snprintf(tail, sizeof(tail), " %s", g_log + start);
    }
    if (err && err_len > 0)
        snprintf(err, (size_t)err_len, "%s (%s).%s", what, buf, tail);
}

static void mf_progress(mf_progress_fn fn, void *user, double fraction) {
    if (!fn) return;
    if (fraction < 0) fraction = 0;
    if (fraction > 1) fraction = 1;
    fn(fraction, user);
}

typedef struct SB {
    char *data;
    int len;
    int cap;
} SB;

static int sb_grow(SB *b, int extra) {
    if (b->len + extra + 1 <= b->cap) return 0;
    int cap = b->cap > 0 ? b->cap : 1024;
    while (cap < b->len + extra + 1) cap *= 2;
    char *p = (char *)realloc(b->data, (size_t)cap);
    if (!p) return -1;
    b->data = p;
    b->cap = cap;
    return 0;
}

static int sb_add(SB *b, const char *s) {
    int n = (int)strlen(s);
    if (sb_grow(b, n) < 0) return -1;
    memcpy(b->data + b->len, s, (size_t)n);
    b->len += n;
    b->data[b->len] = 0;
    return 0;
}

static int sb_fmt(SB *b, const char *fmt, ...) {
    char tmp[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(tmp, sizeof(tmp), fmt, ap);
    va_end(ap);
    return sb_add(b, tmp);
}

static const char *mf_extract_json(void) {
    char *a = strrchr(g_log, '{');
    char *b = strrchr(g_log, '}');
    if (!a || !b || b < a) return NULL;
    return a;
}

/* ---------- welch (scipy.signal.welch defaults used by MixFlowAnalyzer.spectrum) ---------- */

typedef struct Welch {
    double *buf;
    int cap;
    int len;
    int64_t total;
    int64_t next;
    int nperseg;
    int hop;
    double *window;
    double *pxx;
    int nseg;
    AVTXContext *tx;
    av_tx_fn txfn;
    AVComplexDouble *tin;
    AVComplexDouble *tout;
} Welch;

static void welch_free(Welch *w) {
    if (!w) return;
    free(w->buf);
    free(w->window);
    free(w->pxx);
    free(w->tin);
    free(w->tout);
    av_tx_uninit(&w->tx);
    memset(w, 0, sizeof(*w));
}

static int welch_init_len(Welch *w, int n) {
    if (n < 2) return -1;
    w->nperseg = n;
    w->hop = n - (n / 2);
    if (w->hop < 1) w->hop = 1;
    w->window = (double *)calloc((size_t)n, sizeof(double));
    w->pxx = (double *)calloc((size_t)(n / 2 + 1), sizeof(double));
    w->tin = (AVComplexDouble *)calloc((size_t)n, sizeof(AVComplexDouble));
    w->tout = (AVComplexDouble *)calloc((size_t)n, sizeof(AVComplexDouble));
    if (!w->window || !w->pxx || !w->tin || !w->tout) return -1;
    if (n == 1) w->window[0] = 1;
    else {
        for (int i = 0; i < n; i++)
            w->window[i] = 0.5 - 0.5 * cos((2.0 * M_PI * i) / (double)(n - 1));
    }
    double scale = 1.0;
    int rc = av_tx_init(&w->tx, &w->txfn, AV_TX_DOUBLE_FFT, 0, n, &scale, AV_TX_UNALIGNED);
    if (rc < 0 || !w->txfn) return -1;
    return 0;
}

static void welch_segment(Welch *w, const double *x) {
    double mean = 0;
    for (int i = 0; i < w->nperseg; i++) mean += x[i];
    mean /= (double)w->nperseg;
    for (int i = 0; i < w->nperseg; i++) {
        w->tin[i].re = (x[i] - mean) * w->window[i];
        w->tin[i].im = 0;
    }
    w->txfn(w->tx, w->tout, w->tin, (ptrdiff_t)sizeof(AVComplexDouble));
    int half = w->nperseg / 2;
    int odd = w->nperseg & 1;
    for (int k = 0; k <= half; k++) {
        double re = w->tout[k].re, im = w->tout[k].im;
        double mag = re * re + im * im;
        if (odd) {
            if (k >= 1) mag *= 2.0;
        } else if (k >= 1 && k < half) {
            mag *= 2.0;
        }
        w->pxx[k] += mag;
    }
    w->nseg++;
}

static int welch_consume(Welch *w) {
    if (w->nperseg == 0 && w->total >= 65536) {
        if (welch_init_len(w, 65536) < 0) return -1;
    }
    if (w->nperseg == 0) return 0;
    int64_t base = w->total - w->len;
    while (w->next + w->nperseg <= w->total) {
        int off = (int)(w->next - base);
        if (off < 0 || off + w->nperseg > w->len) return -1;
        welch_segment(w, w->buf + off);
        w->next += w->hop;
        int drop = (int)(w->next - (w->total - w->len));
        if (drop > 0) {
            if (drop > w->len) drop = w->len;
            memmove(w->buf, w->buf + drop, (size_t)(w->len - drop) * sizeof(double));
            w->len -= drop;
        }
        base = w->total - w->len;
    }
    return 0;
}

static int welch_add(Welch *w, const double *src, int n) {
    int off = 0;
    while (off < n) {
        if (w->len >= w->cap) return -1;
        int take = n - off;
        if (take > w->cap - w->len) take = w->cap - w->len;
        memcpy(w->buf + w->len, src + off, (size_t)take * sizeof(double));
        w->len += take;
        w->total += take;
        off += take;
        if (welch_consume(w) < 0) return -1;
    }
    return 0;
}

static int welch_finish(Welch *w, int sr, double bands[7]) {
    for (int i = 0; i < 7; i++) bands[i] = 0;
    if (w->total < 2 || sr <= 0) return 0;
    if (w->nperseg == 0) {
        int n = (int)w->total;
        if (n > 65536) n = 65536;
        if (welch_init_len(w, n) < 0) return -1;
        if (welch_consume(w) < 0) return -1;
    }
    if (w->nseg <= 0) return 0;
    int half = w->nperseg / 2;
    double nyq = (double)sr / 2.0;
    double hi_total = 20000.0 < nyq ? 20000.0 : nyq;
    double total = 1e-20;
    for (int k = 0; k <= half; k++) {
        double f = (double)k * (double)sr / (double)w->nperseg;
        if (f >= 20.0 && f <= hi_total) total += w->pxx[k];
    }
    const double edges[7][2] = {
        {20, 60}, {60, 150}, {150, 350}, {350, 2000}, {2000, 5000}, {5000, 8000}, {8000, 16000},
    };
    for (int b = 0; b < 7; b++) {
        double sum = 0;
        double hi = edges[b][1] < nyq ? edges[b][1] : nyq;
        for (int k = 0; k <= half; k++) {
            double f = (double)k * (double)sr / (double)w->nperseg;
            if (f >= edges[b][0] && f < hi) sum += w->pxx[k];
        }
        bands[b] = sum / total;
    }
    return 0;
}

/* ---------- decode ---------- */

typedef struct MFIn {
    AVFormatContext *fmt;
    AVCodecContext *dec;
    SwrContext *swr;
    AVPacket *pkt;
    AVFrame *frame;
    int stream;
    int sr;
    int channels;
    int bits;
    double duration;
    char codec[40];
    int eof_pkt;
    int eof_dec;
    float *chunk;
    int chunk_cap;
    int64_t out_index;
} MFIn;

static void mf_in_close(MFIn *in) {
    if (!in) return;
    swr_free(&in->swr);
    av_frame_free(&in->frame);
    av_packet_free(&in->pkt);
    avcodec_free_context(&in->dec);
    avformat_close_input(&in->fmt);
    free(in->chunk);
    memset(in, 0, sizeof(*in));
}

static int mf_in_open(MFIn *in, const char *path, int out_sr, int force_mono, char *err, int err_len) {
    memset(in, 0, sizeof(*in));
    int ret = avformat_open_input(&in->fmt, path, NULL, NULL);
    if (ret < 0) { mf_err_code(err, err_len, "No se pudo abrir el audio", ret); return ret; }
    ret = avformat_find_stream_info(in->fmt, NULL);
    if (ret < 0) { mf_err_code(err, err_len, "No se pudo leer el audio", ret); return ret; }
    const AVCodec *codec = NULL;
    in->stream = av_find_best_stream(in->fmt, AVMEDIA_TYPE_AUDIO, -1, -1, &codec, 0);
    if (in->stream < 0 || !codec) {
        mf_set_err(err, err_len, "No hay pista de audio.");
        return AVERROR_STREAM_NOT_FOUND;
    }
    AVStream *st = in->fmt->streams[in->stream];
    in->dec = avcodec_alloc_context3(codec);
    if (!in->dec) { mf_set_err(err, err_len, "Sin memoria."); return AVERROR(ENOMEM); }
    ret = avcodec_parameters_to_context(in->dec, st->codecpar);
    if (ret < 0) { mf_err_code(err, err_len, "No se pudo preparar el decodificador", ret); return ret; }
    in->dec->pkt_timebase = st->time_base;
    ret = avcodec_open2(in->dec, codec, NULL);
    if (ret < 0) { mf_err_code(err, err_len, "No se pudo abrir el decodificador", ret); return ret; }
    if (in->dec->ch_layout.nb_channels <= 0) {
        int nch = st->codecpar->ch_layout.nb_channels > 0 ? st->codecpar->ch_layout.nb_channels : 2;
        av_channel_layout_default(&in->dec->ch_layout, nch);
    }
    in->sr = out_sr > 0 ? out_sr : (in->dec->sample_rate > 0 ? in->dec->sample_rate : st->codecpar->sample_rate);
    if (in->sr <= 0) { mf_set_err(err, err_len, "Sample rate inválido."); return AVERROR_INVALIDDATA; }
    AVChannelLayout dst;
    memset(&dst, 0, sizeof(dst));
    if (force_mono == 1) av_channel_layout_default(&dst, 1);
    else if (force_mono == 2) av_channel_layout_default(&dst, 2);
    else av_channel_layout_copy(&dst, &in->dec->ch_layout);
    in->channels = dst.nb_channels;
    ret = swr_alloc_set_opts2(&in->swr, &dst, AV_SAMPLE_FMT_FLT, in->sr,
                              &in->dec->ch_layout, in->dec->sample_fmt, in->dec->sample_rate, 0, NULL);
    av_channel_layout_uninit(&dst);
    if (ret < 0 || !in->swr || swr_init(in->swr) < 0) {
        mf_set_err(err, err_len, "No se pudo convertir el audio a float.");
        return AVERROR_UNKNOWN;
    }
    in->pkt = av_packet_alloc();
    in->frame = av_frame_alloc();
    in->bits = st->codecpar->bits_per_coded_sample;
    if (in->bits <= 0) in->bits = st->codecpar->bits_per_raw_sample;
    if (in->fmt->duration != AV_NOPTS_VALUE)
        in->duration = (double)in->fmt->duration / (double)AV_TIME_BASE;
    const char *cname = avcodec_get_name(st->codecpar->codec_id);
    snprintf(in->codec, sizeof(in->codec), "%s", cname ? cname : "unknown");
    return 0;
}

/* Returns frames (>0), 0 on EOF, <0 on error. *data points at in->chunk. */
static int mf_in_read(MFIn *in, const float **data) {
    while (1) {
        if (mf_cancelled()) return MF_CANCELLED;
        int ret = avcodec_receive_frame(in->dec, in->frame);
        if (ret == 0) {
            int out_est = swr_get_out_samples(in->swr, in->frame->nb_samples) + 32;
            if (out_est < 32) out_est = 32;
            int need = out_est * in->channels;
            if (need > in->chunk_cap) {
                float *p = (float *)realloc(in->chunk, (size_t)need * sizeof(float));
                if (!p) return AVERROR(ENOMEM);
                in->chunk = p;
                in->chunk_cap = need;
            }
            uint8_t *out_planes[1] = { (uint8_t *)in->chunk };
            int got = swr_convert(in->swr, out_planes, out_est, (const uint8_t **)in->frame->data, in->frame->nb_samples);
            av_frame_unref(in->frame);
            if (got < 0) return got;
            if (got == 0) continue;
            in->out_index += got;
            *data = in->chunk;
            return got;
        }
        if (ret != AVERROR(EAGAIN) && ret != AVERROR_EOF) return ret;
        if (in->eof_dec) {
            uint8_t *out_planes[1] = { (uint8_t *)in->chunk };
            if (!in->chunk) return 0;
            int got = swr_convert(in->swr, out_planes, in->chunk_cap / (in->channels > 0 ? in->channels : 1), NULL, 0);
            if (got <= 0) return 0;
            in->out_index += got;
            *data = in->chunk;
            return got;
        }
        if (!in->eof_pkt) {
            ret = av_read_frame(in->fmt, in->pkt);
            if (ret == AVERROR_EOF) {
                in->eof_pkt = 1;
                avcodec_send_packet(in->dec, NULL);
                continue;
            }
            if (ret < 0) return ret;
            if (in->pkt->stream_index != in->stream) { av_packet_unref(in->pkt); continue; }
            ret = avcodec_send_packet(in->dec, in->pkt);
            av_packet_unref(in->pkt);
            if (ret < 0) return ret;
        } else {
            in->eof_dec = 1;
        }
    }
}

static int cmp_double(const void *a, const void *b) {
    double da = *(const double *)a, db = *(const double *)b;
    return (da > db) - (da < db);
}

static double percentile_linear(double *sorted, int n, double q) {
    if (n <= 1) return n ? sorted[0] : 0;
    double idx = (n - 1) * (q / 100.0);
    int lo = (int)floor(idx);
    int hi = (int)ceil(idx);
    if (hi >= n) hi = n - 1;
    if (lo < 0) lo = 0;
    double frac = idx - lo;
    return sorted[lo] * (1.0 - frac) + sorted[hi] * frac;
}

static double round2(double x) { return round(x * 100.0) / 100.0; }
static double db_of(double v) { return 20.0 * log10(v > 1e-12 ? v : 1e-12); }

int mf_probe_duration(const char *path, double *duration, char *err, int err_len) {
    if (duration) *duration = 0;
    AVFormatContext *fmt = NULL;
    int ret = avformat_open_input(&fmt, path, NULL, NULL);
    if (ret < 0) { mf_err_code(err, err_len, "No se pudo abrir el audio", ret); return ret; }
    ret = avformat_find_stream_info(fmt, NULL);
    if (ret < 0) { avformat_close_input(&fmt); mf_err_code(err, err_len, "No se pudo leer el audio", ret); return ret; }
    double d = 0;
    if (fmt->duration != AV_NOPTS_VALUE) d = (double)fmt->duration / (double)AV_TIME_BASE;
    avformat_close_input(&fmt);
    if (duration) *duration = d;
    return MF_OK;
}

int mf_analyze(const char *path, char **json_out, mf_progress_fn progress, void *user, char *err, int err_len) {
    if (json_out) *json_out = NULL;
    mf_log_reset(AV_LOG_ERROR);
    MFIn in;
    int ret = mf_in_open(&in, path, 0, 0, err, err_len);
    if (ret < 0) { mf_in_close(&in); return ret; }
    const int sr = in.sr;
    const int ch = in.channels;
    Welch welch;
    memset(&welch, 0, sizeof(welch));
    welch.cap = 131072;
    welch.buf = (double *)calloc((size_t)welch.cap, sizeof(double));
    if (!welch.buf) { mf_in_close(&in); mf_set_err(err, err_len, "Sin memoria."); return AVERROR(ENOMEM); }

    double sum_m = 0, sum_m2 = 0, peak_m = 0;
    int64_t frames = 0;
    int64_t clip = 0, samples = 0;
    double sum_l = 0, sum_r = 0, sum_ll = 0, sum_rr = 0, sum_lr = 0, sum_mid2 = 0, sum_side2 = 0;
    int win = (int)(sr * 0.25); if (win < 1) win = 1;
    int dyn_win = (int)(sr * 3.0); if (dyn_win < 1) dyn_win = 1;
    double q_sum = 0; int q_n = 0; int q_index = 0; int q_run = -1; int quiet_count = 0;
    double d_sum = 0; int d_n = 0;
    double *dyn = NULL; int dyn_n = 0, dyn_cap = 0;
    const float *data = NULL;
    while ((ret = mf_in_read(&in, &data)) > 0) {
        int nfr = ret;
        double *mono = (double *)malloc((size_t)nfr * sizeof(double));
        if (!mono) { ret = AVERROR(ENOMEM); break; }
        for (int i = 0; i < nfr; i++) {
            double m = 0;
            for (int c = 0; c < ch; c++) {
                double s = data[i * ch + c];
                m += s;
                samples++;
                if (fabs(s) >= 0.999) clip++;
                q_sum += s * s; q_n++;
                d_sum += s * s; d_n++;
            }
            m /= (double)ch;
            mono[i] = m;
            sum_m += m;
            sum_m2 += m * m;
            double am = fabs(m);
            if (am > peak_m) peak_m = am;
            if (ch >= 2) {
                double l = data[i * ch + 0];
                double r = data[i * ch + 1];
                sum_l += l; sum_r += r; sum_ll += l * l; sum_rr += r * r; sum_lr += l * r;
                double mid = (l + r) * 0.5, side = (l - r) * 0.5;
                sum_mid2 += mid * mid; sum_side2 += side * side;
            }
            frames++;
            if ((frames % win) == 0) {
                double rms = q_n ? sqrt(q_sum / (double)q_n) : 0;
                int is_q = rms < pow(10.0, -55.0 / 20.0);
                if (is_q && q_run < 0) q_run = q_index;
                if (!is_q && q_run >= 0) {
                    if ((q_index - q_run) * 0.25 >= 0.5 && quiet_count < 100) quiet_count++;
                    q_run = -1;
                }
                q_index++;
                q_sum = 0; q_n = 0;
            }
            if ((frames % dyn_win) == 0 && d_n) {
                double rms = sqrt(d_sum / (double)d_n);
                if (dyn_n >= dyn_cap) {
                    int nc = dyn_cap ? dyn_cap * 2 : 256;
                    double *p = (double *)realloc(dyn, (size_t)nc * sizeof(double));
                    if (!p) { free(mono); ret = AVERROR(ENOMEM); goto analyze_fail; }
                    dyn = p; dyn_cap = nc;
                }
                if (dyn_n < 100000) dyn[dyn_n++] = db_of(rms);
                d_sum = 0; d_n = 0;
            }
        }
        if (welch_add(&welch, mono, nfr) < 0) { free(mono); ret = AVERROR(EINVAL); break; }
        free(mono);
        if (in.duration > 0)
            mf_progress(progress, user, (double)frames / (in.duration * (double)sr));
        ret = 1;
    }
    if (ret == MF_CANCELLED || mf_cancelled()) { ret = MF_CANCELLED; goto analyze_fail; }
    if (ret < 0) { mf_err_code(err, err_len, "Fallo al decodificar", ret); goto analyze_fail; }
    /* close the last quiet run the way Python appends a trailing False */
    if (q_n) {
        double rms = sqrt(q_sum / (double)q_n);
        int is_q = rms < pow(10.0, -55.0 / 20.0);
        if (is_q && q_run < 0) q_run = q_index;
        if (!is_q && q_run >= 0) {
            if ((q_index - q_run) * 0.25 >= 0.5 && quiet_count < 100) quiet_count++;
            q_run = -1;
        }
        q_index++;
    }
    if (q_run >= 0 && (q_index - q_run) * 0.25 >= 0.5 && quiet_count < 100) quiet_count++;
    if (d_n && dyn_n < 100000) {
        if (dyn_n >= dyn_cap) {
            double *p = (double *)realloc(dyn, (size_t)(dyn_n + 1) * sizeof(double));
            if (p) { dyn = p; dyn[dyn_n++] = db_of(sqrt(d_sum / (double)d_n)); }
        } else dyn[dyn_n++] = db_of(sqrt(d_sum / (double)d_n));
    }
    double bands[7];
    if (welch_finish(&welch, sr, bands) < 0) {
        mf_set_err(err, err_len, "No se pudo calcular el espectro.");
        ret = AVERROR(EINVAL);
        goto analyze_fail;
    }
    double dur = in.duration > 0 ? in.duration : (sr ? (double)frames / (double)sr : 0);
    int bits = in.bits;
    char codec[40];
    snprintf(codec, sizeof(codec), "%s", in.codec);
    int channels = ch;
    mf_in_close(&in);
    welch_free(&welch);

    double rms = frames ? sqrt(sum_m2 / (double)frames) : 0;
    double dc = frames ? sum_m / (double)frames : 0;
    double crest = rms > 0 ? peak_m / rms : 0;
    char *loud = NULL;
    ret = mf_loudnorm_json(path, -10, NULL, NULL, &loud, err, err_len);
    if (ret < 0) { free(dyn); return ret; }

    int trans = 0;
    double dmin = 0, dp10 = 0, dmed = 0, dp90 = 0, dmax = 0;
    if (dyn_n > 0) {
        dmin = dyn[0]; dmax = dyn[0];
        for (int i = 1; i < dyn_n; i++) {
            double delta = dyn[i] - dyn[i - 1];
            if (fabs(delta) >= 6.0 && trans < 100) trans++;
            if (dyn[i] < dmin) dmin = dyn[i];
            if (dyn[i] > dmax) dmax = dyn[i];
        }
        double *sorted = (double *)malloc((size_t)dyn_n * sizeof(double));
        if (sorted) {
            memcpy(sorted, dyn, (size_t)dyn_n * sizeof(double));
            qsort(sorted, (size_t)dyn_n, sizeof(double), cmp_double);
            dp10 = percentile_linear(sorted, dyn_n, 10);
            dmed = percentile_linear(sorted, dyn_n, 50);
            dp90 = percentile_linear(sorted, dyn_n, 90);
            free(sorted);
        }
    }
    SB sb = {0};
    sb_add(&sb, "{");
    sb_fmt(&sb, "\"sr\":%d,\"channels\":%d,\"bits\":%d,", sr, channels, bits);
    sb_fmt(&sb, "\"duration\":%.17g,\"codec\":\"%s\",", dur, codec);
    sb_fmt(&sb, "\"peak_dbfs\":%.17g,\"rms_dbfs\":%.17g,\"crest_factor_db\":%.17g,\"dc_offset\":%.17g,",
           db_of(peak_m), db_of(rms), 20.0 * log10(crest > 1e-12 ? crest : 1e-12), dc);
    sb_fmt(&sb, "\"spectrum\":{\"sub_20_60\":%.17g,\"bass_60_150\":%.17g,\"lowmid_150_350\":%.17g,"
           "\"mid_350_2k\":%.17g,\"presence_2k_5k\":%.17g,\"high_5k_8k\":%.17g,\"air_8k_16k\":%.17g},",
           bands[0], bands[1], bands[2], bands[3], bands[4], bands[5], bands[6]);
    sb_add(&sb, "\"diagnostics\":{");
    sb_fmt(&sb, "\"near_full_scale_sample_count\":%lld,\"near_full_scale_sample_ratio\":%.17g,",
           (long long)clip, samples ? (double)clip / (double)samples : 0);
    sb_fmt(&sb, "\"quiet_count\":%d,\"dyn_windows\":%d,\"dyn_transitions\":%d", quiet_count, dyn_n, trans);
    if (dyn_n > 0) {
        sb_fmt(&sb, ",\"dyn_minimum\":%.17g,\"dyn_p10\":%.17g,\"dyn_median\":%.17g,\"dyn_p90\":%.17g,\"dyn_maximum\":%.17g",
               round2(dmin), round2(dp10), round2(dmed), round2(dp90), round2(dmax));
    }
    if (channels >= 2 && frames > 0) {
        double n = (double)frames;
        double mean_l = sum_l / n, mean_r = sum_r / n;
        double var_l = sum_ll / n - mean_l * mean_l;
        double var_r = sum_rr / n - mean_r * mean_r;
        if (var_l < 0) var_l = 0;
        if (var_r < 0) var_r = 0;
        double std_l = sqrt(var_l), std_r = sqrt(var_r);
        double corr = 0;
        if (std_l > 1e-12 && std_r > 1e-12) corr = (sum_lr / n - mean_l * mean_r) / (std_l * std_r);
        double lr = sqrt(sum_ll / n), rr = sqrt(sum_rr / n);
        double mid_rms = sqrt(sum_mid2 / n), side_rms = sqrt(sum_side2 / n);
        sb_fmt(&sb, ",\"stereo\":{\"lr_correlation\":%.17g,\"left_rms_dbfs\":%.17g,\"right_rms_dbfs\":%.17g,"
               "\"left_right_rms_difference_db\":%.17g,\"side_to_mid_db\":%.17g}",
               corr, db_of(lr), db_of(rr), db_of(lr) - db_of(rr),
               20.0 * log10((side_rms > 1e-12 ? side_rms : 1e-12) / (mid_rms > 1e-12 ? mid_rms : 1e-12)));
    }
    sb_add(&sb, "},\"loudness\":");
    sb_add(&sb, loud ? loud : "{}");
    sb_add(&sb, "}");
    free(loud);
    free(dyn);
    if (!sb.data) { mf_set_err(err, err_len, "Sin memoria."); return AVERROR(ENOMEM); }
    if (json_out) *json_out = sb.data;
    else free(sb.data);
    mf_progress(progress, user, 1);
    return MF_OK;

analyze_fail:
    welch_free(&welch);
    mf_in_close(&in);
    free(dyn);
    if (ret == MF_CANCELLED) mf_set_err(err, err_len, "Cancelado");
    return ret < 0 ? ret : -1;
}

/* ---------- filter graph render / loudnorm ---------- */

typedef struct GraphOut {
    AVFormatContext *oc;
    AVCodecContext *enc;
    AVFilterGraph *graph;
    AVFilterContext *src;
    AVFilterContext *sink;
    SwrContext *swr;
    AVFrame *filt;
    AVFrame *encfr;
    AVPacket *pkt;
    int64_t cursor;
    int dst_rate;
    AVChannelLayout dst_layout;
    int opened;
} GraphOut;

static void graph_out_close(GraphOut *g, int write_trailer) {
    if (!g) return;
    if (g->enc && g->opened && g->oc) {
        avcodec_send_frame(g->enc, NULL);
        while (avcodec_receive_packet(g->enc, g->pkt) == 0) {
            g->pkt->stream_index = 0;
            av_interleaved_write_frame(g->oc, g->pkt);
            av_packet_unref(g->pkt);
        }
        if (write_trailer) av_write_trailer(g->oc);
    }
    swr_free(&g->swr);
    av_frame_free(&g->filt);
    av_frame_free(&g->encfr);
    av_packet_free(&g->pkt);
    avcodec_free_context(&g->enc);
    if (g->graph) avfilter_graph_free(&g->graph);
    if (g->oc) {
        if (g->oc->pb) avio_closep(&g->oc->pb);
        avformat_free_context(g->oc);
    }
    av_channel_layout_uninit(&g->dst_layout);
    memset(g, 0, sizeof(*g));
}

static int graph_open(GraphOut *g, AVCodecContext *dec, const char *filter, int sample_rate,
                      const char *out_path, int encode, char *err, int err_len) {
    memset(g, 0, sizeof(*g));
    g->graph = avfilter_graph_alloc();
    g->filt = av_frame_alloc();
    g->pkt = av_packet_alloc();
    if (!g->graph || !g->filt || !g->pkt) { mf_set_err(err, err_len, "Sin memoria."); return AVERROR(ENOMEM); }
    const AVFilter *abuf = avfilter_get_by_name("abuffer");
    const AVFilter *asink = avfilter_get_by_name("abuffersink");
    if (!abuf || !asink) { mf_set_err(err, err_len, "FFmpeg sin abuffer/abuffersink."); return AVERROR_FILTER_NOT_FOUND; }
    g->src = avfilter_graph_alloc_filter(g->graph, abuf, "in");
    g->sink = avfilter_graph_alloc_filter(g->graph, asink, "out");
    if (!g->src || !g->sink) { mf_set_err(err, err_len, "No se pudo crear el grafo."); return AVERROR(ENOMEM); }
    av_opt_set_int(g->src, "sample_rate", dec->sample_rate, AV_OPT_SEARCH_CHILDREN);
    av_opt_set(g->src, "sample_fmt", av_get_sample_fmt_name(dec->sample_fmt), AV_OPT_SEARCH_CHILDREN);
    av_opt_set_q(g->src, "time_base", (AVRational){1, dec->sample_rate}, AV_OPT_SEARCH_CHILDREN);
    char layout[128];
    av_channel_layout_describe(&dec->ch_layout, layout, sizeof(layout));
    if (av_opt_set(g->src, "channel_layout", layout, AV_OPT_SEARCH_CHILDREN) < 0)
        av_opt_set_int(g->src, "channels", dec->ch_layout.nb_channels, AV_OPT_SEARCH_CHILDREN);
    int ret = avfilter_init_str(g->src, NULL);
    if (ret < 0) { mf_err_code(err, err_len, "abuffer", ret); return ret; }
    ret = avfilter_init_str(g->sink, NULL);
    if (ret < 0) { mf_err_code(err, err_len, "abuffersink", ret); return ret; }
    AVFilterInOut *inputs = avfilter_inout_alloc();
    AVFilterInOut *outputs = avfilter_inout_alloc();
    if (!inputs || !outputs) { avfilter_inout_free(&inputs); avfilter_inout_free(&outputs); return AVERROR(ENOMEM); }
    outputs->name = av_strdup("in");
    outputs->filter_ctx = g->src;
    outputs->pad_idx = 0;
    outputs->next = NULL;
    inputs->name = av_strdup("out");
    inputs->filter_ctx = g->sink;
    inputs->pad_idx = 0;
    inputs->next = NULL;
    const char *desc = (filter && filter[0]) ? filter : "anull";
    ret = avfilter_graph_parse_ptr(g->graph, desc, &inputs, &outputs, NULL);
    avfilter_inout_free(&inputs);
    avfilter_inout_free(&outputs);
    if (ret < 0) { mf_err_code(err, err_len, "No se pudo armar la cadena de filtros", ret); return ret; }
    ret = avfilter_graph_config(g->graph, NULL);
    if (ret < 0) { mf_err_code(err, err_len, "La cadena de filtros no configuró", ret); return ret; }
    if (!encode) return MF_OK;

    int src_rate = av_buffersink_get_sample_rate(g->sink);
    int src_fmt = av_buffersink_get_format(g->sink);
    AVChannelLayout src_layout;
    memset(&src_layout, 0, sizeof(src_layout));
    av_buffersink_get_ch_layout(g->sink, &src_layout);
    g->dst_rate = sample_rate > 0 ? sample_rate : src_rate;
    av_channel_layout_copy(&g->dst_layout, &src_layout);
    ret = swr_alloc_set_opts2(&g->swr, &g->dst_layout, AV_SAMPLE_FMT_S32, g->dst_rate,
                              &src_layout, (enum AVSampleFormat)src_fmt, src_rate, 0, NULL);
    av_channel_layout_uninit(&src_layout);
    if (ret < 0 || !g->swr || swr_init(g->swr) < 0) {
        mf_set_err(err, err_len, "No se pudo preparar la salida de 24 bit.");
        return AVERROR_UNKNOWN;
    }
    const AVCodec *enc = avcodec_find_encoder(AV_CODEC_ID_PCM_S24LE);
    if (!enc) { mf_set_err(err, err_len, "FFmpeg sin el encoder pcm_s24le."); return AVERROR_ENCODER_NOT_FOUND; }
    g->enc = avcodec_alloc_context3(enc);
    g->enc->sample_fmt = AV_SAMPLE_FMT_S32;
    g->enc->sample_rate = g->dst_rate;
    av_channel_layout_copy(&g->enc->ch_layout, &g->dst_layout);
    g->enc->time_base = (AVRational){1, g->dst_rate};
    ret = avcodec_open2(g->enc, enc, NULL);
    if (ret < 0) { mf_err_code(err, err_len, "No se pudo abrir pcm_s24le", ret); return ret; }
    ret = avformat_alloc_output_context2(&g->oc, NULL, "wav", out_path);
    if (ret < 0 || !g->oc) { mf_set_err(err, err_len, "No se pudo crear el WAV."); return ret < 0 ? ret : AVERROR_UNKNOWN; }
    AVStream *st = avformat_new_stream(g->oc, NULL);
    avcodec_parameters_from_context(st->codecpar, g->enc);
    st->time_base = g->enc->time_base;
    if (!(g->oc->oformat->flags & AVFMT_NOFILE)) {
        ret = avio_open(&g->oc->pb, out_path, AVIO_FLAG_WRITE);
        if (ret < 0) { mf_err_code(err, err_len, "No se pudo escribir el WAV", ret); return ret; }
    }
    ret = avformat_write_header(g->oc, NULL);
    if (ret < 0) { mf_err_code(err, err_len, "No se pudo escribir la cabecera WAV", ret); return ret; }
    g->opened = 1;
    g->encfr = av_frame_alloc();
    return MF_OK;
}

static int graph_encode(GraphOut *g, AVFrame *filt, char *err, int err_len) {
    int src_rate = filt->sample_rate > 0 ? filt->sample_rate : av_buffersink_get_sample_rate(g->sink);
    int out_est = swr_get_out_samples(g->swr, filt->nb_samples) + 64;
    if (out_est < 64) out_est = 64;
    av_frame_unref(g->encfr);
    g->encfr->format = AV_SAMPLE_FMT_S32;
    g->encfr->sample_rate = g->dst_rate;
    av_channel_layout_copy(&g->encfr->ch_layout, &g->dst_layout);
    g->encfr->nb_samples = out_est;
    int ret = av_frame_get_buffer(g->encfr, 0);
    if (ret < 0) return ret;
    int got = swr_convert(g->swr, g->encfr->data, out_est, (const uint8_t **)filt->data, filt->nb_samples);
    if (got < 0) { mf_err_code(err, err_len, "Conversión a 24 bit", got); return got; }
    if (got == 0) return 0;
    g->encfr->nb_samples = got;
    g->encfr->pts = g->cursor;
    g->cursor += got;
    (void)src_rate;
    ret = avcodec_send_frame(g->enc, g->encfr);
    if (ret < 0) return ret;
    while ((ret = avcodec_receive_packet(g->enc, g->pkt)) == 0) {
        g->pkt->stream_index = 0;
        av_packet_rescale_ts(g->pkt, g->enc->time_base, g->oc->streams[0]->time_base);
        ret = av_interleaved_write_frame(g->oc, g->pkt);
        av_packet_unref(g->pkt);
        if (ret < 0) return ret;
    }
    if (ret != AVERROR(EAGAIN) && ret != AVERROR_EOF) return ret;
    return 0;
}

static int graph_push_decoder(AVFormatContext *fmt, AVCodecContext *dec, int stream, GraphOut *g,
                              int encode, mf_progress_fn progress, void *user, char *err, int err_len) {
    AVPacket *pkt = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    if (!pkt || !frame) { av_packet_free(&pkt); av_frame_free(&frame); return AVERROR(ENOMEM); }
    int64_t cursor = 0;
    double dur = (fmt->duration != AV_NOPTS_VALUE) ? (double)fmt->duration / (double)AV_TIME_BASE : 0;
    int ret = 0;
    int draining = 0;
    while (1) {
        if (mf_cancelled()) { ret = MF_CANCELLED; break; }
        ret = avcodec_receive_frame(dec, frame);
        if (ret == 0) {
            if (frame->pts == AV_NOPTS_VALUE) frame->pts = cursor;
            cursor += frame->nb_samples;
            ret = av_buffersrc_write_frame(g->src, frame);
            av_frame_unref(frame);
            if (ret < 0) { mf_err_code(err, err_len, "Filtro", ret); break; }
            while ((ret = av_buffersink_get_frame(g->sink, g->filt)) >= 0) {
                if (encode) {
                    int er = graph_encode(g, g->filt, err, err_len);
                    av_frame_unref(g->filt);
                    if (er < 0) { ret = er; goto push_done; }
                } else {
                    av_frame_unref(g->filt);
                }
            }
            if (ret != AVERROR(EAGAIN) && ret != AVERROR_EOF) { mf_err_code(err, err_len, "Filtro", ret); break; }
            ret = 0;
            if (dur > 0 && dec->sample_rate > 0)
                mf_progress(progress, user, (double)cursor / (dur * (double)dec->sample_rate));
            continue;
        }
        if (ret != AVERROR(EAGAIN) && ret != AVERROR_EOF) { mf_err_code(err, err_len, "Decodificador", ret); break; }
        if (draining) { ret = 0; break; }
        ret = av_read_frame(fmt, pkt);
        if (ret == AVERROR_EOF) {
            avcodec_send_packet(dec, NULL);
            draining = 1;
            continue;
        }
        if (ret < 0) { mf_err_code(err, err_len, "Lectura", ret); break; }
        if (pkt->stream_index != stream) { av_packet_unref(pkt); continue; }
        ret = avcodec_send_packet(dec, pkt);
        av_packet_unref(pkt);
        if (ret < 0) { mf_err_code(err, err_len, "Decodificador", ret); break; }
    }
push_done:
    if (ret == 0) {
        av_buffersrc_add_frame(g->src, NULL);
        while ((ret = av_buffersink_get_frame(g->sink, g->filt)) >= 0) {
            if (encode) {
                int er = graph_encode(g, g->filt, err, err_len);
                av_frame_unref(g->filt);
                if (er < 0) { ret = er; break; }
            } else av_frame_unref(g->filt);
        }
        if (ret == AVERROR_EOF || ret == AVERROR(EAGAIN)) ret = 0;
        if (encode && ret == 0) {
            while (1) {
                av_frame_unref(g->encfr);
                g->encfr->format = AV_SAMPLE_FMT_S32;
                g->encfr->sample_rate = g->dst_rate;
                av_channel_layout_copy(&g->encfr->ch_layout, &g->dst_layout);
                g->encfr->nb_samples = 4096;
                if (av_frame_get_buffer(g->encfr, 0) < 0) break;
                int got = swr_convert(g->swr, g->encfr->data, 4096, NULL, 0);
                if (got <= 0) break;
                g->encfr->nb_samples = got;
                g->encfr->pts = g->cursor;
                g->cursor += got;
                if (avcodec_send_frame(g->enc, g->encfr) < 0) break;
                while (avcodec_receive_packet(g->enc, g->pkt) == 0) {
                    g->pkt->stream_index = 0;
                    av_packet_rescale_ts(g->pkt, g->enc->time_base, g->oc->streams[0]->time_base);
                    av_interleaved_write_frame(g->oc, g->pkt);
                    av_packet_unref(g->pkt);
                }
            }
        }
    }
    av_packet_free(&pkt);
    av_frame_free(&frame);
    if (ret == MF_CANCELLED) mf_set_err(err, err_len, "Cancelado");
    return ret;
}

static int run_graph(const char *path, const char *out_path, const char *filter, int sample_rate,
                     int encode, mf_progress_fn progress, void *user, char *err, int err_len) {
    AVFormatContext *fmt = NULL;
    AVCodecContext *dec = NULL;
    int ret = avformat_open_input(&fmt, path, NULL, NULL);
    if (ret < 0) { mf_err_code(err, err_len, "No se pudo abrir el audio", ret); return ret; }
    ret = avformat_find_stream_info(fmt, NULL);
    if (ret < 0) { avformat_close_input(&fmt); mf_err_code(err, err_len, "No se pudo leer el audio", ret); return ret; }
    const AVCodec *codec = NULL;
    int stream = av_find_best_stream(fmt, AVMEDIA_TYPE_AUDIO, -1, -1, &codec, 0);
    if (stream < 0 || !codec) { avformat_close_input(&fmt); mf_set_err(err, err_len, "No hay pista de audio."); return AVERROR_STREAM_NOT_FOUND; }
    dec = avcodec_alloc_context3(codec);
    avcodec_parameters_to_context(dec, fmt->streams[stream]->codecpar);
    dec->pkt_timebase = fmt->streams[stream]->time_base;
    ret = avcodec_open2(dec, codec, NULL);
    if (ret < 0) { avcodec_free_context(&dec); avformat_close_input(&fmt); mf_err_code(err, err_len, "No se pudo abrir el decodificador", ret); return ret; }
    if (dec->ch_layout.nb_channels <= 0) {
        int nch = fmt->streams[stream]->codecpar->ch_layout.nb_channels;
        if (nch <= 0) nch = 2;
        av_channel_layout_default(&dec->ch_layout, nch);
    }
    if (dec->sample_rate <= 0) dec->sample_rate = fmt->streams[stream]->codecpar->sample_rate;
    GraphOut g;
    ret = graph_open(&g, dec, filter, sample_rate, out_path, encode, err, err_len);
    if (ret < 0) {
        graph_out_close(&g, 0);
        avcodec_free_context(&dec);
        avformat_close_input(&fmt);
        return ret;
    }
    ret = graph_push_decoder(fmt, dec, stream, &g, encode, progress, user, err, err_len);
    int failed = ret < 0;
    graph_out_close(&g, failed ? 0 : 1);
    avcodec_free_context(&dec);
    avformat_close_input(&fmt);
    if (!failed) mf_progress(progress, user, 1);
    return failed ? ret : MF_OK;
}

int mf_render(const char *in_path, const char *out_path, const char *filter, int sample_rate,
              mf_progress_fn progress, void *user, char *err, int err_len) {
    mf_log_reset(AV_LOG_ERROR);
    return run_graph(in_path, out_path, filter, sample_rate, 1, progress, user, err, err_len);
}

int mf_loudnorm_json(const char *path, double target_i, mf_progress_fn progress, void *user,
                     char **json_out, char *err, int err_len) {
    if (json_out) *json_out = NULL;
    mf_log_reset(AV_LOG_INFO);
    char filter[128];
    /* Analyzer passes I=-10 literally; the assistant passes the Python default float ("-10.0"). */
    if (target_i == -10.0)
        snprintf(filter, sizeof(filter), "loudnorm=I=-10:TP=-1:LRA=11:print_format=json");
    else
        snprintf(filter, sizeof(filter), "loudnorm=I=%.10g:TP=-1:LRA=11:print_format=json", target_i);
    int ret = run_graph(path, NULL, filter, 0, 0, progress, user, err, err_len);
    if (ret < 0) return ret;
    const char *json = mf_extract_json();
    if (!json) { mf_set_err(err, err_len, "No se encontro JSON de loudnorm"); return AVERROR_INVALIDDATA; }
    /* trim to the object */
    const char *end = strrchr(json, '}');
    if (!end) { mf_set_err(err, err_len, "No se encontro JSON de loudnorm"); return AVERROR_INVALIDDATA; }
    int n = (int)(end - json + 1);
    char *copy = (char *)malloc((size_t)n + 1);
    if (!copy) return AVERROR(ENOMEM);
    memcpy(copy, json, (size_t)n);
    copy[n] = 0;
    if (json_out) *json_out = copy;
    else free(copy);
    return MF_OK;
}

int mf_rms_db(const char *path, double max_seconds, double *rms_db, char *err, int err_len) {
    if (rms_db) *rms_db = -120;
    MFIn in;
    int ret = mf_in_open(&in, path, 8000, 1, err, err_len);
    if (ret < 0) { mf_in_close(&in); return ret; }
    int64_t limit = (int64_t)(max_seconds * 8000.0);
    if (limit < 1) limit = 1;
    double sum = 0;
    int64_t n = 0;
    const float *data = NULL;
    while (n < limit && (ret = mf_in_read(&in, &data)) > 0) {
        int got = ret;
        for (int i = 0; i < got && n < limit; i++, n++) sum += (double)data[i] * (double)data[i];
    }
    mf_in_close(&in);
    if (ret < 0 && ret != MF_CANCELLED) return ret;
    double rms = n ? sqrt(sum / (double)n) : 0;
    if (rms_db) *rms_db = db_of(rms);
    return MF_OK;
}

int mf_waveform(const char *path, int bins, float *peaks, char *err, int err_len) {
    if (bins < 1 || !peaks) return AVERROR(EINVAL);
    for (int i = 0; i < bins; i++) peaks[i] = 0;
    MFIn in;
    int ret = mf_in_open(&in, path, 4000, 1, err, err_len);
    if (ret < 0) { mf_in_close(&in); return ret; }
    int64_t total_est = in.duration > 0 ? (int64_t)(in.duration * 4000.0) : 0;
    if (total_est < bins) total_est = bins;
    int64_t per = total_est / bins;
    if (per < 1) per = 1;
    int64_t seen = 0;
    const float *data = NULL;
    while ((ret = mf_in_read(&in, &data)) > 0) {
        int got = ret;
        for (int i = 0; i < got; i++) {
            int bin = (int)(seen / per);
            if (bin >= bins) bin = bins - 1;
            float a = fabsf(data[i]);
            if (a > peaks[bin]) peaks[bin] = a;
            seen++;
        }
    }
    mf_in_close(&in);
    float mx = 0;
    for (int i = 0; i < bins; i++) if (peaks[i] > mx) mx = peaks[i];
    if (mx > 0) for (int i = 0; i < bins; i++) peaks[i] /= mx;
    return ret < 0 && ret != MF_CANCELLED ? ret : MF_OK;
}

int mf_verify_tail(const char *path, char **json_out, char *err, int err_len) {
    if (json_out) *json_out = NULL;
    double dur = 0;
    int ret = mf_probe_duration(path, &dur, err, err_len);
    if (ret < 0) return ret;
    SB sb = {0};
    if (dur < 2.0) {
        sb_add(&sb, "{\"ok\":true,\"reason\":\"short\"}");
        if (json_out) *json_out = sb.data; else free(sb.data);
        return MF_OK;
    }
    double take = dur * 0.15;
    if (take < 3.0) take = 3.0;
    if (take > 10.0) take = 10.0;
    if (take > dur - 0.5) take = dur - 0.5;
    double ss = dur - take;
    if (ss < 0) ss = 0;
    const int sr = 8000;
    MFIn in;
    ret = mf_in_open(&in, path, sr, 1, err, err_len);
    if (ret < 0) { mf_in_close(&in); return ret; }
    int64_t ts = (int64_t)(ss * (double)AV_TIME_BASE);
    av_seek_frame(in.fmt, -1, ts, AVSEEK_FLAG_BACKWARD);
    avcodec_flush_buffers(in.dec);
    int cap = (int)(take * sr) + sr;
    if (cap < sr) cap = sr;
    float *buf = (float *)calloc((size_t)cap, sizeof(float));
    int n = 0;
    const float *data = NULL;
    int64_t skip = 0;
    int have_skip = 0;
    while (n < cap && (ret = mf_in_read(&in, &data)) > 0) {
        int got = ret;
        if (!have_skip) {
            /* input seek may land slightly early; drop up to 1 second of preroll */
            have_skip = 1;
        }
        (void)skip;
        for (int i = 0; i < got && n < cap; i++) buf[n++] = data[i];
    }
    mf_in_close(&in);
    if (n < sr) {
        sb_add(&sb, "{\"ok\":true,\"reason\":\"empty\"}");
        free(buf);
        if (json_out) *json_out = sb.data; else free(sb.data);
        return MF_OK;
    }
    int n_tail = (int)(sr * 0.40);
    if (n_tail < 64) n_tail = 64;
    if (n_tail > n) n_tail = n / 2;
    int body_n, body_off;
    if (n > n_tail * 2) { body_off = 0; body_n = n - n_tail; }
    else { body_off = 0; body_n = n / 2; }
    const float *tail = buf + (n - n_tail);
    double peak_t = 0, sum_t = 0, sum_b = 0;
    for (int i = 0; i < n_tail; i++) {
        double a = fabs(tail[i]);
        if (a > peak_t) peak_t = a;
        sum_t += (double)tail[i] * tail[i];
    }
    for (int i = 0; i < body_n; i++) sum_b += (double)buf[body_off + i] * buf[body_off + i];
    int win = (int)(sr * 0.05); if (win < 16) win = 16;
    int np = 0;
    int pcap = n / win + 1;
    double *peaks = (double *)malloc((size_t)pcap * sizeof(double));
    if (peaks) {
        for (int i = 0; i + win <= n; i += win) {
            double pk = 0;
            for (int k = 0; k < win; k++) {
                double a = fabs(buf[i + k]);
                if (a > pk) pk = a;
            }
            peaks[np++] = db_of(pk);
        }
    }
    int spike = 0;
    if (np > 0) {
        double *sorted = (double *)malloc((size_t)np * sizeof(double));
        if (sorted) {
            memcpy(sorted, peaks, (size_t)np * sizeof(double));
            qsort(sorted, (size_t)np, sizeof(double), cmp_double);
            double med = sorted[np / 2];
            free(sorted);
            int from = np - (np / 4);
            if (from < 0) from = 0;
            if (from >= np) from = np - 1;
            for (int i = from; i < np; i++) if (peaks[i] > med + 9.0 && peaks[i] > -6.0) spike = 1;
        }
    }
    free(peaks);
    double peak_db = db_of(peak_t);
    double rms_t = db_of(sqrt(sum_t / (double)n_tail));
    double rms_b = db_of(body_n ? sqrt(sum_b / (double)body_n) : 0);
    int burst = (peak_db > -18.0) && (rms_t > rms_b + 6.0);
    int hard = peak_db > -1.2;
    int ok = !(burst || hard || spike);
    free(buf);
    sb_fmt(&sb, "{\"ok\":%s,\"peak_db\":%.6f,\"rms_db\":%.6f,\"body_rms_db\":%.6f,\"burst\":%s,\"hard_clip\":%s,\"spike\":%s,\"window_s\":%.4f}",
           ok ? "true" : "false", peak_db, rms_t, rms_b,
           burst ? "true" : "false", hard ? "true" : "false", spike ? "true" : "false", take);
    if (json_out) *json_out = sb.data; else free(sb.data);
    return MF_OK;
}

int mf_read_mono(const char *path, int sr, double max_seconds, float **samples, int *count,
                 char *err, int err_len) {
    if (samples) *samples = NULL;
    if (count) *count = 0;
    if (sr <= 0) sr = 2000;
    if (max_seconds <= 0) max_seconds = 30;
    MFIn in;
    int ret = mf_in_open(&in, path, sr, 1, err, err_len);
    if (ret < 0) { mf_in_close(&in); return ret; }
    int64_t limit = (int64_t)(max_seconds * (double)sr);
    if (limit < 1) limit = 1;
    if (limit > 2000000) limit = 2000000;
    float *buf = (float *)malloc((size_t)limit * sizeof(float));
    if (!buf) { mf_in_close(&in); mf_set_err(err, err_len, "Sin memoria."); return AVERROR(ENOMEM); }
    int n = 0;
    const float *data = NULL;
    while (n < limit && (ret = mf_in_read(&in, &data)) > 0) {
        int take = ret;
        if (n + take > limit) take = (int)(limit - n);
        memcpy(buf + n, data, (size_t)take * sizeof(float));
        n += take;
    }
    mf_in_close(&in);
    if (ret < 0 && ret != MF_CANCELLED) { free(buf); return ret; }
    if (samples) *samples = buf; else free(buf);
    if (count) *count = n;
    return MF_OK;
}

static int mf_add_abuffer(AVFilterGraph *graph, AVFilterContext **ctx, const char *name, int sr, char *err, int err_len) {
    const AVFilter *abuf = avfilter_get_by_name("abuffer");
    if (!abuf) { mf_set_err(err, err_len, "FFmpeg sin abuffer."); return AVERROR_FILTER_NOT_FOUND; }
    *ctx = avfilter_graph_alloc_filter(graph, abuf, name);
    if (!*ctx) return AVERROR(ENOMEM);
    av_opt_set_int(*ctx, "sample_rate", sr, AV_OPT_SEARCH_CHILDREN);
    av_opt_set(*ctx, "sample_fmt", "flt", AV_OPT_SEARCH_CHILDREN);
    av_opt_set_q(*ctx, "time_base", (AVRational){1, sr}, AV_OPT_SEARCH_CHILDREN);
    if (av_opt_set(*ctx, "channel_layout", "stereo", AV_OPT_SEARCH_CHILDREN) < 0)
        av_opt_set_int(*ctx, "channels", 2, AV_OPT_SEARCH_CHILDREN);
    int ret = avfilter_init_str(*ctx, NULL);
    if (ret < 0) mf_err_code(err, err_len, "abuffer", ret);
    return ret;
}

static int mf_amix_pair(const char *path_a, const char *path_b, const char *out_path, int sample_rate,
                        char *err, int err_len) {
    mf_log_reset(AV_LOG_ERROR);
    int sr = sample_rate > 0 ? sample_rate : 44100;
    MFIn a, b;
    memset(&a, 0, sizeof(a));
    memset(&b, 0, sizeof(b));
    int ret = mf_in_open(&a, path_a, sr, 2, err, err_len);
    if (ret < 0) return ret;
    ret = mf_in_open(&b, path_b, sr, 2, err, err_len);
    if (ret < 0) { mf_in_close(&a); return ret; }
    AVFilterGraph *graph = avfilter_graph_alloc();
    AVFilterContext *in0 = NULL, *in1 = NULL, *sink = NULL;
    if (!graph) { mf_in_close(&a); mf_in_close(&b); mf_set_err(err, err_len, "Sin memoria."); return AVERROR(ENOMEM); }
    ret = mf_add_abuffer(graph, &in0, "in0", sr, err, err_len);
    if (ret >= 0) ret = mf_add_abuffer(graph, &in1, "in1", sr, err, err_len);
    const AVFilter *asink = avfilter_get_by_name("abuffersink");
    if (ret >= 0 && asink) {
        sink = avfilter_graph_alloc_filter(graph, asink, "out");
        if (!sink) ret = AVERROR(ENOMEM);
        else ret = avfilter_init_str(sink, NULL);
    }
    if (ret >= 0 && !asink) { mf_set_err(err, err_len, "FFmpeg sin abuffersink."); ret = AVERROR_FILTER_NOT_FOUND; }
    if (ret >= 0) {
        AVFilterInOut *inputs = avfilter_inout_alloc();
        AVFilterInOut *outputs = avfilter_inout_alloc();
        AVFilterInOut *outputs2 = avfilter_inout_alloc();
        if (!inputs || !outputs || !outputs2) {
            avfilter_inout_free(&inputs);
            avfilter_inout_free(&outputs);
            avfilter_inout_free(&outputs2);
            mf_set_err(err, err_len, "Sin memoria.");
            ret = AVERROR(ENOMEM);
        } else {
        outputs->name = av_strdup("in0");
        outputs->filter_ctx = in0;
        outputs->pad_idx = 0;
        outputs->next = outputs2;
        outputs2->name = av_strdup("in1");
        outputs2->filter_ctx = in1;
        outputs2->pad_idx = 0;
        outputs2->next = NULL;
        inputs->name = av_strdup("out");
        inputs->filter_ctx = sink;
        inputs->pad_idx = 0;
        inputs->next = NULL;
        ret = avfilter_graph_parse_ptr(graph,
            "[in0][in1]amix=inputs=2:duration=longest:dropout_transition=0:normalize=0[out]",
            &inputs, &outputs, NULL);
        avfilter_inout_free(&inputs);
        avfilter_inout_free(&outputs);
        if (ret < 0) mf_err_code(err, err_len, "amix", ret);
        }
    }
    if (ret >= 0) {
        ret = avfilter_graph_config(graph, NULL);
        if (ret < 0) mf_err_code(err, err_len, "amix config", ret);
    }
    GraphOut g;
    memset(&g, 0, sizeof(g));
    if (ret >= 0) {
        const AVCodec *enc = avcodec_find_encoder(AV_CODEC_ID_PCM_S24LE);
        g.enc = enc ? avcodec_alloc_context3(enc) : NULL;
        g.filt = av_frame_alloc();
        g.pkt = av_packet_alloc();
        g.encfr = av_frame_alloc();
        g.dst_rate = sr;
        av_channel_layout_default(&g.dst_layout, 2);
        if (!g.enc || !enc) { mf_set_err(err, err_len, "FFmpeg sin pcm_s24le."); ret = AVERROR_ENCODER_NOT_FOUND; }
        else {
            g.enc->sample_fmt = AV_SAMPLE_FMT_S32;
            g.enc->sample_rate = sr;
            av_channel_layout_copy(&g.enc->ch_layout, &g.dst_layout);
            g.enc->time_base = (AVRational){1, sr};
            AVChannelLayout sink_layout;
            memset(&sink_layout, 0, sizeof(sink_layout));
            int sink_rate = sr;
            int sink_fmt = AV_SAMPLE_FMT_FLT;
            ret = avcodec_open2(g.enc, enc, NULL);
            if (ret >= 0) ret = avformat_alloc_output_context2(&g.oc, NULL, "wav", out_path);
            if (ret >= 0 && g.oc) {
                AVStream *st = avformat_new_stream(g.oc, NULL);
                avcodec_parameters_from_context(st->codecpar, g.enc);
                st->time_base = g.enc->time_base;
                ret = avio_open(&g.oc->pb, out_path, AVIO_FLAG_WRITE);
                if (ret >= 0) ret = avformat_write_header(g.oc, NULL);
                if (ret >= 0) g.opened = 1;
            }
            if (ret >= 0) {
                sink_rate = av_buffersink_get_sample_rate(sink);
                sink_fmt = av_buffersink_get_format(sink);
                av_buffersink_get_ch_layout(sink, &sink_layout);
                if (sink_rate <= 0) sink_rate = sr;
                ret = swr_alloc_set_opts2(&g.swr, &g.dst_layout, AV_SAMPLE_FMT_S32, sr,
                                          &sink_layout, (enum AVSampleFormat)sink_fmt, sink_rate, 0, NULL);
                av_channel_layout_uninit(&sink_layout);
                if (ret < 0 || !g.swr || swr_init(g.swr) < 0) {
                    mf_set_err(err, err_len, "No se pudo preparar la mezcla.");
                    ret = AVERROR_UNKNOWN;
                }
            }
        }
    }
    g.sink = sink;
    if (ret >= 0 && (!g.filt || !g.encfr || !g.swr)) {
        mf_set_err(err, err_len, "Sin memoria.");
        ret = AVERROR(ENOMEM);
    }
    int64_t pts0 = 0, pts1 = 0;
    int eof0 = 0, eof1 = 0;
    const float *data = NULL;
    while (ret >= 0 && (!eof0 || !eof1)) {
        if (!eof0) {
            int got = mf_in_read(&a, &data);
            if (got == MF_CANCELLED) { ret = MF_CANCELLED; break; }
            if (got < 0) { ret = got; break; }
            if (got == 0) { eof0 = 1; av_buffersrc_add_frame(in0, NULL); }
            else {
                AVFrame *f = av_frame_alloc();
                if (!f) { ret = AVERROR(ENOMEM); break; }
                f->format = AV_SAMPLE_FMT_FLT;
                f->sample_rate = sr;
                f->nb_samples = got;
                av_channel_layout_default(&f->ch_layout, 2);
                if (av_frame_get_buffer(f, 0) < 0) { av_frame_free(&f); ret = AVERROR(ENOMEM); break; }
                memcpy(f->data[0], data, (size_t)got * 2 * sizeof(float));
                f->pts = pts0; pts0 += got;
                ret = av_buffersrc_write_frame(in0, f);
                av_frame_free(&f);
                if (ret < 0) break;
            }
        }
        if (!eof1 && ret >= 0) {
            int got = mf_in_read(&b, &data);
            if (got == MF_CANCELLED) { ret = MF_CANCELLED; break; }
            if (got < 0) { ret = got; break; }
            if (got == 0) { eof1 = 1; av_buffersrc_add_frame(in1, NULL); }
            else {
                AVFrame *f = av_frame_alloc();
                if (!f) { ret = AVERROR(ENOMEM); break; }
                f->format = AV_SAMPLE_FMT_FLT;
                f->sample_rate = sr;
                f->nb_samples = got;
                av_channel_layout_default(&f->ch_layout, 2);
                if (av_frame_get_buffer(f, 0) < 0) { av_frame_free(&f); ret = AVERROR(ENOMEM); break; }
                memcpy(f->data[0], data, (size_t)got * 2 * sizeof(float));
                f->pts = pts1; pts1 += got;
                ret = av_buffersrc_write_frame(in1, f);
                av_frame_free(&f);
                if (ret < 0) break;
            }
        }
        while (ret >= 0 && (ret = av_buffersink_get_frame(sink, g.filt)) >= 0) {
            int er = graph_encode(&g, g.filt, err, err_len);
            av_frame_unref(g.filt);
            if (er < 0) { ret = er; break; }
        }
        if (ret == AVERROR(EAGAIN) || ret == AVERROR_EOF) ret = 0;
    }
    if (ret >= 0 && sink) {
        while ((ret = av_buffersink_get_frame(sink, g.filt)) >= 0) {
            int er = graph_encode(&g, g.filt, err, err_len);
            av_frame_unref(g.filt);
            if (er < 0) { ret = er; break; }
        }
        if (ret == AVERROR(EAGAIN) || ret == AVERROR_EOF) ret = 0;
    }
    int failed = ret < 0;
    graph_out_close(&g, failed ? 0 : 1);
    avfilter_graph_free(&graph);
    mf_in_close(&a);
    mf_in_close(&b);
    if (ret == MF_CANCELLED) mf_set_err(err, err_len, "Cancelado");
    return failed ? ret : MF_OK;
}

int mf_amix(const char **inputs, int count, const char *out_path, int sample_rate, char *err, int err_len) {
    if (!inputs || count < 1 || !out_path) {
        mf_set_err(err, err_len, "No hay stems para mezclar.");
        return -1;
    }
    if (count == 1) return mf_render(inputs[0], out_path, "anull", sample_rate, NULL, NULL, err, err_len);
    char ping[1024], pong[1024];
    snprintf(ping, sizeof(ping), "%s.mix1.wav", out_path);
    snprintf(pong, sizeof(pong), "%s.mix2.wav", out_path);
    char hold[1024];
    snprintf(hold, sizeof(hold), "%s", inputs[0]);
    int owned = 0;
    for (int i = 1; i < count; i++) {
        int last = i == count - 1;
        const char *dest = last ? out_path : (strcmp(hold, ping) == 0 ? pong : ping);
        int ret = mf_amix_pair(hold, inputs[i], dest, sample_rate, err, err_len);
        if (ret < 0) {
            if (owned) remove(hold);
            remove(ping);
            remove(pong);
            return ret;
        }
        if (owned) remove(hold);
        if (!last) {
            snprintf(hold, sizeof(hold), "%s", dest);
            owned = 1;
        }
    }
    remove(ping);
    remove(pong);
    return MF_OK;
}
