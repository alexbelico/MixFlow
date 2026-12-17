#ifndef MIXFLOW_FFMPEG_BRIDGE_H
#define MIXFLOW_FFMPEG_BRIDGE_H

#include <stddef.h>

/* 0 success, -2 cancelled, other negative failure. err may be NULL. */
#define MF_OK 0
#define MF_CANCELLED -2

typedef void (*mf_progress_fn)(double fraction, void *user);

void mf_set_cancel(int cancel);
void mf_free(void *p);

/* Full MIX analysis: probe, streaming RMS/peak/crest/DC, welch bands, diagnostics, loudnorm JSON. */
int mf_analyze(const char *path, char **json_out, mf_progress_fn progress, void *user,
               char *err, int err_len);

/* loudnorm measurement pass. *json_out is the raw JSON object (malloc). */
int mf_loudnorm_json(const char *path, double target_i, mf_progress_fn progress, void *user,
                     char **json_out, char *err, int err_len);

/* Run a libavfilter graph (NULL/empty = anull) and write pcm_s24le WAV.
   sample_rate 0 keeps the graph rate; otherwise resamples like ffmpeg -ar. */
int mf_render(const char *in_path, const char *out_path, const char *filter,
              int sample_rate, mf_progress_fn progress, void *user,
              char *err, int err_len);

int mf_probe_duration(const char *path, double *duration, char *err, int err_len);

/* verify_audio_tail(). *out_json is a small object. */
int mf_verify_tail(const char *path, char **json_out, char *err, int err_len);

/* First max_seconds at 8 kHz mono, matching _file_rms_db. */
int mf_rms_db(const char *path, double max_seconds, double *rms_db, char *err, int err_len);

/* Peak envelope, `bins` floats written to peaks[0..bins). */
int mf_waveform(const char *path, int bins, float *peaks, char *err, int err_len);

/* Mono float samples at `sr`, capped at max_seconds. Caller frees with mf_free. */
int mf_read_mono(const char *path, int sr, double max_seconds, float **samples, int *count,
                 char *err, int err_len);

/* Sum files with amix=normalize=0, duration=longest. sample_rate 0 keeps the first file rate. */
int mf_amix(const char **inputs, int count, const char *out_path, int sample_rate,
            char *err, int err_len);

#endif
