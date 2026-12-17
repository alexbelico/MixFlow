#ifndef MIXFLOW_FFMPEG_H
#define MIXFLOW_FFMPEG_H

#include <stdint.h>

/* Thin libavfilter wrapper. Every render runs the same -af graph the Windows
   app passes to ffmpeg, then writes 24-bit WAV (pcm_s24le) the way the CLI
   does with -c:a pcm_s24le. */

typedef struct {
    int sample_rate;
    int channels;
    double duration;
    int bits_per_sample;
    char codec[64];
} MFXProbeInfo;

typedef void (*MFXProgressFn)(double fraction, void *ctx);

/* Return 0 to keep going, non-zero to stop. */
typedef int (*MFXPCMFn)(const float *interleaved, int frames, int channels, int sample_rate, void *ctx);

int mfx_probe(const char *path, MFXProbeInfo *out, char *err, int errlen);

/* Runs `filter` (the loudnorm graph the Python code builds) and copies the
   JSON object loudnorm prints when the filter closes. */
int mfx_loudnorm_json(const char *path, const char *filter,
                      char *json, int json_cap,
                      MFXProgressFn progress, void *progress_ctx,
                      volatile int *cancel,
                      char *err, int errlen);

/* filters NULL or "" becomes anull. output_sample_rate 0 keeps the input rate.
   out_channels 0 keeps the input layout; 1 asks for mono (tail / RMS). */
int mfx_render_wav(const char *input, const char *output, const char *filters,
                   int output_sample_rate,
                   MFXProgressFn progress, void *progress_ctx,
                   volatile int *cancel,
                   char *err, int errlen);

/* Decode to interleaved float32. out_sample_rate/out_channels 0 keep the source.
   duration_s <= 0 means "until the end". */
int mfx_decode_f32(const char *path, double start_s, double duration_s,
                   int out_sample_rate, int out_channels,
                   MFXPCMFn on_chunk, void *ctx,
                   MFXProgressFn progress, void *progress_ctx,
                   volatile int *cancel,
                   char *err, int errlen);

/* RMS envelope, normalized to 0..1, for the preview waveform. */
int mfx_waveform_envelope(const char *path, int bins, float *envelope,
                          char *err, int errlen);

/* RMS in dBFS of the first max_seconds, mono, at sample_rate. Matches
   MixFlowAssistant._file_rms_db. */
int mfx_rms_db(const char *path, double max_seconds, int sample_rate, double *out_db,
               char *err, int errlen);

#endif
