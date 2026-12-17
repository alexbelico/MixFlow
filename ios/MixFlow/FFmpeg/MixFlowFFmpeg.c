#include "MixFlowFFmpeg.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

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

static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER;

static char *g_log = NULL;
static size_t g_log_len = 0;
static size_t g_log_cap = 0;
static int g_capture = 0;

static void mfx_log_cb(void *avcl, int level, const char *fmt, va_list vl) {
    (void)avcl;
    if (!g_capture || level > av_log_get_level()) return;
    char line[4096];
    int n = vsnprintf(line, sizeof(line), fmt, vl);
    if (n < 0) return;
    if ((size_t)n >= sizeof(line)) n = (int)sizeof(line) - 1;
    if (g_log_len + (size_t)n + 1 > g_log_cap) {
        size_t cap = g_log_cap ? g_log_cap * 2 : 8192;
        while (cap < g_log_len + (size_t)n + 1) cap *= 2;
        char *grown = (char *)realloc(g_log, cap);
        if (!grown) return;
        g_log = grown;
        g_log_cap = cap;
    }
    memcpy(g_log + g_log_len, line, (size_t)n);
    g_log_len += (size_t)n;
    g_log[g_log_len] = 0;
}

static void log_reset(void) {
    g_log_len = 0;
    if (g_log) g_log[0] = 0;
}

static void set_err(char *err, int errlen, const char *msg) {
    if (!err || errlen <= 0) return;
    snprintf(err, (size_t)errlen, "%s", msg ? msg : "error");
}

static void set_averr(char *err, int errlen, int averr, const char *what) {
    char buf[256];
    av_strerror(averr, buf, sizeof(buf));
    if (g_log && g_log_len > 0) {
        const char *tail = g_log;
        if (g_log_len > 400) tail = g_log + g_log_len - 400;
        snprintf(err, (size_t)errlen, "%s: %s (%s)", what, buf, tail);
    } else {
        snprintf(err, (size_t)errlen, "%s: %s", what, buf);
    }
}

static int cancelled(volatile int *cancel) {
    return cancel && *cancel;
}

typedef struct {
    AVFormatContext *fmt;
    AVCodecContext *dec;
    int stream_index;
} MFXInput;

static void input_close(MFXInput *in) {
    if (!in) return;
    if (in->dec) avcodec_free_context(&in->dec);
    if (in->fmt) avformat_close_input(&in->fmt);
    in->dec = NULL;
    in->fmt = NULL;
}

static int input_open(const char *path, MFXInput *in, char *err, int errlen) {
    int ret;
    memset(in, 0, sizeof(*in));
    in->stream_index = -1;
    ret = avformat_open_input(&in->fmt, path, NULL, NULL);
    if (ret < 0) {
        set_averr(err, errlen, ret, "No se pudo abrir el audio");
        return -1;
    }
    ret = avformat_find_stream_info(in->fmt, NULL);
    if (ret < 0) {
        set_averr(err, errlen, ret, "No se pudo leer el audio");
        input_close(in);
        return -1;
    }
    ret = av_find_best_stream(in->fmt, AVMEDIA_TYPE_AUDIO, -1, -1, NULL, 0);
    if (ret < 0) {
        set_err(err, errlen, "El archivo no tiene una pista de audio.");
        input_close(in);
        return -1;
    }
    in->stream_index = ret;
    AVStream *st = in->fmt->streams[in->stream_index];
    const AVCodec *codec = avcodec_find_decoder(st->codecpar->codec_id);
    if (!codec) {
        set_err(err, errlen, "No hay decodificador para este audio.");
        input_close(in);
        return -1;
    }
    in->dec = avcodec_alloc_context3(codec);
    if (!in->dec) {
        set_err(err, errlen, "Sin memoria para el decodificador.");
        input_close(in);
        return -1;
    }
    ret = avcodec_parameters_to_context(in->dec, st->codecpar);
    if (ret < 0) {
        set_averr(err, errlen, ret, "Parametros de audio");
        input_close(in);
        return -1;
    }
    in->dec->pkt_timebase = st->time_base;
    ret = avcodec_open2(in->dec, codec, NULL);
    if (ret < 0) {
        set_averr(err, errlen, ret, "No se pudo abrir el decodificador");
        input_close(in);
        return -1;
    }
    return 0;
}

static double format_duration(const MFXInput *in) {
    if (in->fmt->duration > 0 && in->fmt->duration != AV_NOPTS_VALUE) {
        return (double)in->fmt->duration / (double)AV_TIME_BASE;
    }
    AVStream *st = in->fmt->streams[in->stream_index];
    if (st->duration > 0 && st->duration != AV_NOPTS_VALUE) {
        return st->duration * av_q2d(st->time_base);
    }
    return 0.0;
}

int mfx_probe(const char *path, MFXProbeInfo *out, char *err, int errlen) {
    MFXInput in;
    pthread_mutex_lock(&g_mu);
    av_log_set_callback(mfx_log_cb);
    av_log_set_level(AV_LOG_ERROR);
    g_capture = 1;
    log_reset();
    if (input_open(path, &in, err, errlen) != 0) {
        g_capture = 0;
        pthread_mutex_unlock(&g_mu);
        return -1;
    }
    AVStream *st = in.fmt->streams[in.stream_index];
    memset(out, 0, sizeof(*out));
    out->sample_rate = in.dec->sample_rate > 0 ? in.dec->sample_rate : st->codecpar->sample_rate;
    out->channels = in.dec->ch_layout.nb_channels > 0 ? in.dec->ch_layout.nb_channels : st->codecpar->ch_layout.nb_channels;
    out->duration = format_duration(&in);
    out->bits_per_sample = st->codecpar->bits_per_coded_sample;
    if (out->bits_per_sample <= 0) out->bits_per_sample = st->codecpar->bits_per_raw_sample;
    const char *name = avcodec_get_name(st->codecpar->codec_id);
    if (name) snprintf(out->codec, sizeof(out->codec), "%s", name);
    input_close(&in);
    g_capture = 0;
    pthread_mutex_unlock(&g_mu);
    return 0;
}

typedef struct {
    AVFilterGraph *graph;
    AVFilterContext *src;
    AVFilterContext *sink;
} MFXGraph;

static void graph_close(MFXGraph *g) {
    if (!g) return;
    if (g->graph) avfilter_graph_free(&g->graph);
    g->graph = NULL;
    g->src = NULL;
    g->sink = NULL;
}

static int graph_open(const MFXInput *in, const char *filters, int out_rate, int out_channels,
                      enum AVSampleFormat out_fmt, MFXGraph *g, char *err, int errlen) {
    int ret;
    char args[512];
    char layout_in[128];
    char layout_out[128];
    const AVFilter *abuf = avfilter_get_by_name("abuffer");
    const AVFilter *asink = avfilter_get_by_name("abuffersink");
    AVFilterInOut *inputs = NULL;
    AVFilterInOut *outputs = NULL;
    AVRational tb;
    const char *filt = (filters && filters[0]) ? filters : "anull";
    memset(g, 0, sizeof(*g));
    if (!abuf || !asink) {
        set_err(err, errlen, "FFmpeg no incluye abuffer/abuffersink.");
        return -1;
    }
    g->graph = avfilter_graph_alloc();
    if (!g->graph) {
        set_err(err, errlen, "Sin memoria para el grafo de filtros.");
        return -1;
    }
    g->graph->nb_threads = 1;
    if (av_channel_layout_describe(&in->dec->ch_layout, layout_in, sizeof(layout_in)) < 0) {
        set_err(err, errlen, "Layout de canales no soportado.");
        graph_close(g);
        return -1;
    }
    tb = in->fmt->streams[in->stream_index]->time_base;
    if (tb.num <= 0 || tb.den <= 0) tb = (AVRational){1, in->dec->sample_rate};
    snprintf(args, sizeof(args),
             "time_base=%d/%d:sample_rate=%d:sample_fmt=%s:channel_layout=%s",
             tb.num, tb.den, in->dec->sample_rate,
             av_get_sample_fmt_name(in->dec->sample_fmt), layout_in);
    ret = avfilter_graph_create_filter(&g->src, abuf, "in", args, NULL, g->graph);
    if (ret < 0) {
        set_averr(err, errlen, ret, "abuffer");
        graph_close(g);
        return -1;
    }
    ret = avfilter_graph_create_filter(&g->sink, asink, "out", NULL, NULL, g->graph);
    if (ret < 0) {
        set_averr(err, errlen, ret, "abuffersink");
        graph_close(g);
        return -1;
    }
    {
        const enum AVSampleFormat fmts[] = { out_fmt, AV_SAMPLE_FMT_NONE };
        ret = av_opt_set_int_list(g->sink, "sample_fmts", fmts, AV_SAMPLE_FMT_NONE, AV_OPT_SEARCH_CHILDREN);
        if (ret < 0) {
            set_averr(err, errlen, ret, "sample_fmts");
            graph_close(g);
            return -1;
        }
    }
    if (out_rate > 0) {
        int rates[] = { out_rate, -1 };
        ret = av_opt_set_int_list(g->sink, "sample_rates", rates, -1, AV_OPT_SEARCH_CHILDREN);
        if (ret < 0) {
            set_averr(err, errlen, ret, "sample_rates");
            graph_close(g);
            return -1;
        }
    }
    if (out_channels <= 0) {
        snprintf(layout_out, sizeof(layout_out), "%s", layout_in);
    } else if (out_channels == 1) {
        snprintf(layout_out, sizeof(layout_out), "mono");
    } else if (out_channels == 2) {
        snprintf(layout_out, sizeof(layout_out), "stereo");
    } else {
        AVChannelLayout lay;
        av_channel_layout_default(&lay, out_channels);
        av_channel_layout_describe(&lay, layout_out, sizeof(layout_out));
        av_channel_layout_uninit(&lay);
    }
    ret = av_opt_set(g->sink, "ch_layouts", layout_out, AV_OPT_SEARCH_CHILDREN);
    if (ret < 0) {
        set_averr(err, errlen, ret, "ch_layouts");
        graph_close(g);
        return -1;
    }
    outputs = avfilter_inout_alloc();
    inputs = avfilter_inout_alloc();
    if (!outputs || !inputs) {
        avfilter_inout_free(&inputs);
        avfilter_inout_free(&outputs);
        set_err(err, errlen, "Sin memoria para el grafo.");
        graph_close(g);
        return -1;
    }
    outputs->name = av_strdup("in");
    outputs->filter_ctx = g->src;
    outputs->pad_idx = 0;
    outputs->next = NULL;
    inputs->name = av_strdup("out");
    inputs->filter_ctx = g->sink;
    inputs->pad_idx = 0;
    inputs->next = NULL;
    ret = avfilter_graph_parse_ptr(g->graph, filt, &inputs, &outputs, NULL);
    avfilter_inout_free(&inputs);
    avfilter_inout_free(&outputs);
    if (ret < 0) {
        set_averr(err, errlen, ret, "Grafo de filtros");
        graph_close(g);
        return -1;
    }
    ret = avfilter_graph_config(g->graph, NULL);
    if (ret < 0) {
        set_averr(err, errlen, ret, "No se pudo configurar el grafo");
        graph_close(g);
        return -1;
    }
    return 0;
}

static int pull_frames(MFXGraph *g, AVFrame *filt,
                       int (*handle)(AVFrame *, void *), void *handle_ctx,
                       char *err, int errlen) {
    int ret;
    while ((ret = av_buffersink_get_frame(g->sink, filt)) >= 0) {
        int hr = handle(filt, handle_ctx);
        av_frame_unref(filt);
        if (hr != 0) return hr;
    }
    if (ret == AVERROR(EAGAIN) || ret == AVERROR_EOF) return 0;
    set_averr(err, errlen, ret, "Filtro");
    return -1;
}

static int push_frame(MFXGraph *g, AVFrame *frame, AVFrame *filt,
                      int (*handle)(AVFrame *, void *), void *handle_ctx,
                      char *err, int errlen) {
    int flags = frame ? AV_BUFFERSRC_FLAG_KEEP_REF : 0;
    int ret = av_buffersrc_add_frame_flags(g->src, frame, flags);
    if (ret < 0) {
        set_averr(err, errlen, ret, "buffersrc");
        return -1;
    }
    return pull_frames(g, filt, handle, handle_ctx, err, errlen);
}

typedef struct {
    MFXPCMFn on_chunk;
    void *ctx;
    MFXProgressFn progress;
    void *progress_ctx;
    double duration;
    int64_t samples_seen;
    int sample_rate;
    double start_limit;
    double end_limit; /* <0 means no end */
    int64_t skip_samples;
    int64_t kept;
} MFXDecodeTap;

static int emit_flt(AVFrame *frame, void *vctx) {
    MFXDecodeTap *tap = (MFXDecodeTap *)vctx;
    int channels = frame->ch_layout.nb_channels;
    int i;
    const float *src;
    if (frame->format != AV_SAMPLE_FMT_FLT) return -1;
    src = (const float *)frame->data[0];
    if (!src || frame->nb_samples <= 0 || channels <= 0) return 0;
    /* Drop samples that belong before start_s when the seek landed early. */
    i = 0;
    if (tap->skip_samples > 0) {
        int64_t drop = tap->skip_samples;
        if (drop >= frame->nb_samples) {
            tap->skip_samples -= frame->nb_samples;
            return 0;
        }
        i = (int)drop;
        tap->skip_samples = 0;
    }
    if (tap->end_limit >= 0 && tap->sample_rate > 0) {
        int64_t max_keep = (int64_t)llround(tap->end_limit * tap->sample_rate);
        if (tap->kept >= max_keep) return 1;
        if (tap->kept + (frame->nb_samples - i) > max_keep) {
            int allow = (int)(max_keep - tap->kept);
            if (allow <= 0) return 1;
            if (tap->on_chunk(src + (size_t)i * (size_t)channels, allow, channels, tap->sample_rate, tap->ctx) != 0)
                return 1;
            tap->kept += allow;
            return 1;
        }
    }
    if (tap->on_chunk(src + (size_t)i * (size_t)channels, frame->nb_samples - i, channels, tap->sample_rate, tap->ctx) != 0)
        return 1;
    tap->kept += frame->nb_samples - i;
    return 0;
}

static int decode_loop(MFXInput *in, MFXGraph *g, double start_s,
                       MFXDecodeTap *tap, volatile int *cancel,
                       int (*handle)(AVFrame *, void *), void *handle_ctx,
                       char *err, int errlen) {
    AVPacket *pkt = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    AVFrame *filt = av_frame_alloc();
    AVStream *st = in->fmt->streams[in->stream_index];
    int ret = 0;
    if (!pkt || !frame || !filt) {
        set_err(err, errlen, "Sin memoria.");
        ret = -1;
        goto done;
    }
    if (start_s > 0.01) {
        int64_t ts = (int64_t)(start_s / av_q2d(st->time_base));
        if (av_seek_frame(in->fmt, in->stream_index, ts, AVSEEK_FLAG_BACKWARD) >= 0) {
            avcodec_flush_buffers(in->dec);
        }
    }
    while ((ret = av_read_frame(in->fmt, pkt)) >= 0) {
        if (cancelled(cancel)) {
            set_err(err, errlen, "Cancelado.");
            ret = -1;
            av_packet_unref(pkt);
            goto done;
        }
        if (pkt->stream_index != in->stream_index) {
            av_packet_unref(pkt);
            continue;
        }
        ret = avcodec_send_packet(in->dec, pkt);
        av_packet_unref(pkt);
        if (ret < 0) {
            set_averr(err, errlen, ret, "Decodificador");
            goto done;
        }
        while ((ret = avcodec_receive_frame(in->dec, frame)) >= 0) {
            if (tap && tap->progress && tap->duration > 0 && frame->pts != AV_NOPTS_VALUE) {
                double sec = frame->pts * av_q2d(st->time_base);
                double frac = sec / tap->duration;
                if (frac < 0) frac = 0;
                if (frac > 1) frac = 1;
                tap->progress(frac, tap->progress_ctx);
            }
            ret = push_frame(g, frame, filt, handle, handle_ctx, err, errlen);
            av_frame_unref(frame);
            if (ret > 0) { ret = 0; goto flush_graph; }
            if (ret < 0) goto done;
        }
        if (ret != AVERROR(EAGAIN) && ret != AVERROR_EOF) {
            set_averr(err, errlen, ret, "Decodificador");
            goto done;
        }
    }
    if (ret < 0 && ret != AVERROR_EOF) {
        set_averr(err, errlen, ret, "Lectura");
        goto done;
    }
    avcodec_send_packet(in->dec, NULL);
    while ((ret = avcodec_receive_frame(in->dec, frame)) >= 0) {
        ret = push_frame(g, frame, filt, handle, handle_ctx, err, errlen);
        av_frame_unref(frame);
        if (ret > 0) { ret = 0; goto flush_graph; }
        if (ret < 0) goto done;
    }
    if (ret < 0 && ret != AVERROR_EOF && ret != AVERROR(EAGAIN)) {
        set_averr(err, errlen, ret, "Decodificador");
        goto done;
    }
flush_graph:
    ret = push_frame(g, NULL, filt, handle, handle_ctx, err, errlen);
    if (ret > 0) ret = 0;
done:
    av_frame_free(&frame);
    av_frame_free(&filt);
    av_packet_free(&pkt);
    return ret < 0 ? -1 : 0;
}

int mfx_decode_f32(const char *path, double start_s, double duration_s,
                   int out_sample_rate, int out_channels,
                   MFXPCMFn on_chunk, void *ctx,
                   MFXProgressFn progress, void *progress_ctx,
                   volatile int *cancel,
                   char *err, int errlen) {
    MFXInput in;
    MFXGraph g;
    MFXDecodeTap tap;
    int rc;
    pthread_mutex_lock(&g_mu);
    av_log_set_callback(mfx_log_cb);
    av_log_set_level(AV_LOG_ERROR);
    g_capture = 1;
    log_reset();
    if (input_open(path, &in, err, errlen) != 0) {
        g_capture = 0;
        pthread_mutex_unlock(&g_mu);
        return -1;
    }
    if (graph_open(&in, "anull", out_sample_rate, out_channels, AV_SAMPLE_FMT_FLT, &g, err, errlen) != 0) {
        input_close(&in);
        g_capture = 0;
        pthread_mutex_unlock(&g_mu);
        return -1;
    }
    memset(&tap, 0, sizeof(tap));
    tap.on_chunk = on_chunk;
    tap.ctx = ctx;
    tap.progress = progress;
    tap.progress_ctx = progress_ctx;
    tap.duration = format_duration(&in);
    tap.sample_rate = av_buffersink_get_sample_rate(g.sink);
    tap.end_limit = duration_s > 0 ? duration_s : -1.0;
    /* Match `ffmpeg -ss start -t duration` (seek on the input, then read). */
    rc = decode_loop(&in, &g, start_s, &tap, cancel, emit_flt, &tap, err, errlen);
    graph_close(&g);
    input_close(&in);
    g_capture = 0;
    pthread_mutex_unlock(&g_mu);
    return rc;
}

static int json_extract(char *json, int json_cap, char *err, int errlen) {
    const char *s;
    const char *a;
    const char *b;
    size_t n;
    if (!g_log || g_log_len == 0) {
        set_err(err, errlen, "No se encontro JSON de loudnorm");
        return -1;
    }
    s = g_log;
    a = NULL;
    b = NULL;
    for (const char *p = s; *p; p++) {
        if (*p == '{') a = p;
    }
    if (!a) {
        set_err(err, errlen, "No se encontro JSON de loudnorm");
        return -1;
    }
    b = strrchr(a, '}');
    if (!b || b <= a) {
        set_err(err, errlen, "No se encontro JSON de loudnorm");
        return -1;
    }
    n = (size_t)(b - a + 1);
    if ((int)n + 1 > json_cap) {
        set_err(err, errlen, "JSON de loudnorm demasiado largo.");
        return -1;
    }
    memcpy(json, a, n);
    json[n] = 0;
    return 0;
}

typedef struct {
    MFXProgressFn progress;
    void *ctx;
    double duration;
    AVStream *st;
} MFXProg;

static int discard_frame(AVFrame *frame, void *v) {
    MFXProg *p = (MFXProg *)v;
    if (p->progress && p->duration > 0 && frame->pts != AV_NOPTS_VALUE && p->st) {
        double sec = frame->pts * av_q2d(p->st->time_base);
        double frac = sec / p->duration;
        if (frac < 0) frac = 0;
        if (frac > 1) frac = 1;
        p->progress(frac, p->ctx);
    }
    return 0;
}

int mfx_loudnorm_json(const char *path, const char *filter,
                      char *json, int json_cap,
                      MFXProgressFn progress, void *progress_ctx,
                      volatile int *cancel,
                      char *err, int errlen) {
    MFXInput in;
    MFXGraph g;
    MFXProg prog;
    int rc;
    if (!filter || !filter[0]) {
        set_err(err, errlen, "Filtro loudnorm vacio.");
        return -1;
    }
    pthread_mutex_lock(&g_mu);
    av_log_set_callback(mfx_log_cb);
    av_log_set_level(AV_LOG_INFO);
    g_capture = 1;
    log_reset();
    if (input_open(path, &in, err, errlen) != 0) {
        g_capture = 0;
        pthread_mutex_unlock(&g_mu);
        return -1;
    }
    if (graph_open(&in, filter, 0, 0, AV_SAMPLE_FMT_DBL, &g, err, errlen) != 0) {
        input_close(&in);
        g_capture = 0;
        pthread_mutex_unlock(&g_mu);
        return -1;
    }
    memset(&prog, 0, sizeof(prog));
    prog.progress = progress;
    prog.ctx = progress_ctx;
    prog.duration = format_duration(&in);
    prog.st = in.fmt->streams[in.stream_index];
    rc = decode_loop(&in, &g, 0, NULL, cancel, discard_frame, &prog, err, errlen);
    /* uninit of loudnorm prints the JSON */
    graph_close(&g);
    if (rc == 0) rc = json_extract(json, json_cap, err, errlen);
    input_close(&in);
    g_capture = 0;
    av_log_set_level(AV_LOG_ERROR);
    pthread_mutex_unlock(&g_mu);
    return rc;
}

typedef struct {
    AVCodecContext *enc;
    AVFormatContext *out;
    AVStream *st;
    AVPacket *pkt;
    MFXProgressFn progress;
    void *progress_ctx;
    double duration;
    int64_t samples;
    int sample_rate;
    char *err;
    int errlen;
    int failed;
} MFXEncode;

static int encode_one(MFXEncode *e, AVFrame *frame) {
    int ret = avcodec_send_frame(e->enc, frame);
    if (ret < 0) {
        set_averr(e->err, e->errlen, ret, "Codificador");
        e->failed = 1;
        return -1;
    }
    while ((ret = avcodec_receive_packet(e->enc, e->pkt)) >= 0) {
        av_packet_rescale_ts(e->pkt, e->enc->time_base, e->st->time_base);
        e->pkt->stream_index = e->st->index;
        ret = av_interleaved_write_frame(e->out, e->pkt);
        av_packet_unref(e->pkt);
        if (ret < 0) {
            set_averr(e->err, e->errlen, ret, "Escritura WAV");
            e->failed = 1;
            return -1;
        }
    }
    if (ret != AVERROR(EAGAIN) && ret != AVERROR_EOF) {
        set_averr(e->err, e->errlen, ret, "Codificador");
        e->failed = 1;
        return -1;
    }
    return 0;
}

static int encode_frame(AVFrame *frame, void *v) {
    MFXEncode *e = (MFXEncode *)v;
    if (e->failed) return -1;
    if (frame) {
        if (frame->format != AV_SAMPLE_FMT_S32) {
            set_err(e->err, e->errlen, "El grafo no entrego PCM s32 para pcm_s24le.");
            e->failed = 1;
            return -1;
        }
        /* WAV timestamps follow the sample count. afade already used the
           input timestamps inside the filter graph. */
        frame->pts = e->samples;
        e->samples += frame->nb_samples;
        if (e->progress && e->duration > 0 && e->sample_rate > 0) {
            double frac = (double)e->samples / (e->duration * (double)e->sample_rate);
            if (frac < 0) frac = 0;
            if (frac > 1) frac = 1;
            e->progress(frac, e->progress_ctx);
        }
    }
    return encode_one(e, frame);
}

int mfx_render_wav(const char *input, const char *output, const char *filters,
                   int output_sample_rate,
                   MFXProgressFn progress, void *progress_ctx,
                   volatile int *cancel,
                   char *err, int errlen) {
    MFXInput in;
    MFXGraph g;
    MFXEncode enc;
    const AVCodec *codec;
    int ret;
    int rc = -1;
    memset(&enc, 0, sizeof(enc));
    enc.err = err;
    enc.errlen = errlen;
    pthread_mutex_lock(&g_mu);
    av_log_set_callback(mfx_log_cb);
    av_log_set_level(AV_LOG_ERROR);
    g_capture = 1;
    log_reset();
    if (input_open(input, &in, err, errlen) != 0) goto unlock;
    if (graph_open(&in, filters, output_sample_rate, 0, AV_SAMPLE_FMT_S32, &g, err, errlen) != 0) {
        input_close(&in);
        goto unlock;
    }
    codec = avcodec_find_encoder(AV_CODEC_ID_PCM_S24LE);
    if (!codec) {
        set_err(err, errlen, "Falta el codificador pcm_s24le.");
        graph_close(&g);
        input_close(&in);
        goto unlock;
    }
    ret = avformat_alloc_output_context2(&enc.out, NULL, "wav", output);
    if (ret < 0 || !enc.out) {
        set_err(err, errlen, "No se pudo crear el WAV.");
        graph_close(&g);
        input_close(&in);
        goto unlock;
    }
    enc.st = avformat_new_stream(enc.out, NULL);
    enc.enc = avcodec_alloc_context3(codec);
    enc.pkt = av_packet_alloc();
    if (!enc.st || !enc.enc || !enc.pkt) {
        set_err(err, errlen, "Sin memoria para el WAV.");
        goto render_fail;
    }
    enc.enc->sample_fmt = AV_SAMPLE_FMT_S32;
    enc.enc->sample_rate = av_buffersink_get_sample_rate(g.sink);
    enc.enc->bits_per_raw_sample = 24;
    if (av_buffersink_get_ch_layout(g.sink, &enc.enc->ch_layout) < 0) {
        set_err(err, errlen, "Layout de salida desconocido.");
        goto render_fail;
    }
    enc.enc->time_base = (AVRational){1, enc.enc->sample_rate};
    if (enc.out->oformat->flags & AVFMT_GLOBALHEADER)
        enc.enc->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
    ret = avcodec_open2(enc.enc, codec, NULL);
    if (ret < 0) {
        set_averr(err, errlen, ret, "pcm_s24le");
        goto render_fail;
    }
    ret = avcodec_parameters_from_context(enc.st->codecpar, enc.enc);
    if (ret < 0) {
        set_averr(err, errlen, ret, "Parametros WAV");
        goto render_fail;
    }
    enc.st->codecpar->bits_per_coded_sample = 24;
    enc.st->time_base = enc.enc->time_base;
    ret = avio_open(&enc.out->pb, output, AVIO_FLAG_WRITE);
    if (ret < 0) {
        set_averr(err, errlen, ret, "No se pudo escribir el WAV");
        goto render_fail;
    }
    ret = avformat_write_header(enc.out, NULL);
    if (ret < 0) {
        set_averr(err, errlen, ret, "Cabecera WAV");
        goto render_fail;
    }
    enc.progress = progress;
    enc.progress_ctx = progress_ctx;
    enc.duration = format_duration(&in);
    enc.sample_rate = enc.enc->sample_rate;
    if (decode_loop(&in, &g, 0, NULL, cancel, encode_frame, &enc, err, errlen) != 0 || enc.failed)
        goto render_fail;
    if (encode_one(&enc, NULL) != 0) goto render_fail;
    ret = av_write_trailer(enc.out);
    if (ret < 0) {
        set_averr(err, errlen, ret, "Cierre WAV");
        goto render_fail;
    }
    rc = 0;
render_fail:
    if (enc.out && enc.out->pb) avio_closep(&enc.out->pb);
    av_packet_free(&enc.pkt);
    if (enc.enc) avcodec_free_context(&enc.enc);
    if (enc.out) avformat_free_context(enc.out);
    graph_close(&g);
    input_close(&in);
unlock:
    g_capture = 0;
    pthread_mutex_unlock(&g_mu);
    return rc;
}

typedef struct {
    float *acc;
    int *counts;
    int bins;
    int64_t index;
    int64_t total;
} MFXEnv;

static int env_chunk(const float *interleaved, int frames, int channels, int sample_rate, void *v) {
    MFXEnv *e = (MFXEnv *)v;
    int i, c;
    (void)sample_rate;
    if (e->total <= 0 || channels <= 0) return 0;
    for (i = 0; i < frames; i++) {
        double s = 0.0;
        int bin;
        for (c = 0; c < channels; c++) {
            float vch = interleaved[i * channels + c];
            s += (double)vch * (double)vch;
        }
        s /= (double)channels;
        bin = (int)((e->index * e->bins) / e->total);
        if (bin >= e->bins) bin = e->bins - 1;
        if (bin < 0) bin = 0;
        e->acc[bin] += (float)s;
        e->counts[bin] += 1;
        e->index++;
    }
    return 0;
}

int mfx_waveform_envelope(const char *path, int bins, float *envelope, char *err, int errlen) {
    MFXProbeInfo info;
    MFXEnv env;
    int i;
    float mx;
    if (bins < 8) {
        set_err(err, errlen, "bins");
        return -1;
    }
    if (mfx_probe(path, &info, err, errlen) != 0) return -1;
    memset(envelope, 0, (size_t)bins * sizeof(float));
    memset(&env, 0, sizeof(env));
    env.bins = bins;
    env.acc = (float *)calloc((size_t)bins, sizeof(float));
    env.counts = (int *)calloc((size_t)bins, sizeof(int));
    if (!env.acc || !env.counts) {
        free(env.acc);
        free(env.counts);
        set_err(err, errlen, "Sin memoria.");
        return -1;
    }
    env.total = (int64_t)llround(info.duration * 8000.0);
    if (env.total < bins) env.total = bins;
    if (mfx_decode_f32(path, 0, 0, 8000, 1, env_chunk, &env, NULL, NULL, NULL, err, errlen) != 0) {
        free(env.acc);
        free(env.counts);
        return -1;
    }
    mx = 1e-8f;
    for (i = 0; i < bins; i++) {
        float rms = 0.f;
        if (env.counts[i] > 0) rms = sqrtf(env.acc[i] / (float)env.counts[i]);
        envelope[i] = rms;
        if (rms > mx) mx = rms;
    }
    for (i = 0; i < bins; i++) {
        float n = envelope[i] / mx;
        if (n > 1.f) n = 1.f;
        envelope[i] = n;
    }
    free(env.acc);
    free(env.counts);
    return 0;
}

typedef struct {
    double sum;
    int64_t n;
} MFXRms;

static int rms_chunk(const float *interleaved, int frames, int channels, int sample_rate, void *v) {
    MFXRms *r = (MFXRms *)v;
    int i;
    (void)sample_rate;
    (void)channels;
    for (i = 0; i < frames; i++) {
        double s = interleaved[i];
        r->sum += s * s;
        r->n++;
    }
    return 0;
}

int mfx_rms_db(const char *path, double max_seconds, int sample_rate, double *out_db, char *err, int errlen) {
    MFXRms r;
    double rms;
    memset(&r, 0, sizeof(r));
    if (mfx_decode_f32(path, 0, max_seconds, sample_rate, 1, rms_chunk, &r, NULL, NULL, NULL, err, errlen) != 0)
        return -1;
    rms = r.n > 0 ? sqrt(r.sum / (double)r.n) : 0.0;
    if (rms < 1e-12) rms = 1e-12;
    *out_db = 20.0 * log10(rms);
    return 0;
}
