#ifndef MIXFLOW_DSP_H
#define MIXFLOW_DSP_H

#include <stddef.h>

/* Streaming Welch PSD in the same configuration MixFlowAnalyzer.spectrum uses
   with SciPy: signal.welch(x, fs=sr, nperseg=min(65536, len(x))).
   Window is the periodic Hann (SciPy's default for welch), 50% overlap,
   constant detrend, density scaling, one-sided doubling of bins 1..Nyquist-1.
   Band powers are fractions of the 20 Hz .. min(20 kHz, Nyquist) sum. */

typedef struct MFXWelch MFXWelch;

MFXWelch *mfx_welch_new(int sample_rate);
void mfx_welch_free(MFXWelch *w);

/* Interleaved PCM. Mono for the spectrum is the mean of the channels,
   matching channels.mean(axis=1) in MixFlowAnalyzer. */
void mfx_welch_push_interleaved(MFXWelch *w, const float *interleaved, int frames, int channels);

/* out_bands[7]: sub, bass, lowmid, mid, presence, high, air. */
void mfx_welch_finish(MFXWelch *w, double out_bands[7]);

#endif
