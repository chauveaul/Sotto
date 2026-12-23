// A small C facade over the sherpa-onnx C API for the macOS app.
//
// sherpa-onnx's config structs are large and grow with every release; filling
// them from Swift means spelling out dozens of nested fields. This shim keeps
// that in C, where a zeroed struct is the documented default, and exposes only
// what Sotto needs: an offline recognizer (Moonshine v2 or Parakeet TDT) and
// the Silero VAD, mirroring core-asr and core-audio on Android.
#ifndef SOTTO_SHERPA_H
#define SOTTO_SHERPA_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SottoRecognizer SottoRecognizer;
typedef struct SottoVad SottoVad;

typedef enum {
  SOTTO_MODEL_MOONSHINE_V2 = 0,
  SOTTO_MODEL_PARAKEET_TDT = 1,
} SottoModelKind;

/// Loads an offline recognizer from a model directory. For Moonshine v2 the
/// directory holds encoder_model.ort, decoder_model_merged.ort and tokens.txt;
/// for Parakeet TDT it holds encoder*.onnx, decoder*.onnx, joiner*.onnx and
/// tokens.txt. Returns NULL if the files are missing or fail to load.
SottoRecognizer *sotto_recognizer_create(SottoModelKind kind, const char *model_dir,
                                         int32_t num_threads);
void sotto_recognizer_destroy(SottoRecognizer *r);

/// Decodes one chunk of mono float samples in [-1, 1]. Returns a newly
/// allocated UTF-8 string (free it with sotto_string_free), or NULL on error.
char *sotto_recognizer_transcribe(SottoRecognizer *r, const float *samples, int32_t n,
                                  int32_t sample_rate);
void sotto_string_free(char *s);

/// Silero VAD v5 at 16 kHz with Sotto's Android tuning (threshold 0.32,
/// 0.12 s minimum speech, 30 s maximum speech).
SottoVad *sotto_vad_create(const char *model_path, float min_silence_seconds);
void sotto_vad_destroy(SottoVad *v);
/// Feeds samples of any length; the shim buffers them into 512-sample windows.
/// Returns 1 while speech is detected.
int32_t sotto_vad_accept(SottoVad *v, const float *samples, int32_t n);
/// Flushes trailing speech. Call before draining segments at the end.
void sotto_vad_flush(SottoVad *v);
/// Returns 1 if a finished speech segment is waiting.
int32_t sotto_vad_has_segment(SottoVad *v);
/// Copies the front segment's samples into a newly allocated buffer, pops it,
/// and returns its length in *out_n. Free the buffer with sotto_samples_free.
float *sotto_vad_pop_segment(SottoVad *v, int32_t *out_n);
void sotto_samples_free(float *p);
void sotto_vad_reset(SottoVad *v);

/// The sherpa-onnx version string, for the About line and diagnostics.
const char *sotto_sherpa_version(void);

#ifdef __cplusplus
}
#endif

#endif
