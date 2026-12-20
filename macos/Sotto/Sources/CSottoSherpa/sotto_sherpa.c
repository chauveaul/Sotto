#include "sotto_sherpa.h"

#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "sherpa-onnx/c-api/c-api.h"

#define SOTTO_SAMPLE_RATE 16000
#define SOTTO_VAD_WINDOW 512
#define SOTTO_PATH_MAX 4096

struct SottoRecognizer {
  const SherpaOnnxOfflineRecognizer *rec;
};

struct SottoVad {
  const SherpaOnnxVoiceActivityDetector *vad;
  float residual[SOTTO_VAD_WINDOW];
  int32_t residual_count;
};

static int join_path(char *out, size_t cap, const char *dir, const char *name) {
  int n = snprintf(out, cap, "%s/%s", dir, name);
  return n > 0 && (size_t)n < cap;
}

static char *copy_string(const char *s) {
  size_t n = strlen(s) + 1;
  char *out = malloc(n);
  if (out) memcpy(out, s, n);
  return out;
}

static int file_exists(const char *path) {
  FILE *f = fopen(path, "rb");
  if (!f) return 0;
  fclose(f);
  return 1;
}

/// Finds the first file in dir whose name starts with prefix and ends with
/// suffix, as SherpaAsrEngine.kt does for Parakeet's versioned file names.
static int find_file(char *out, size_t cap, const char *dir, const char *prefix,
                     const char *suffix) {
  DIR *d = opendir(dir);
  if (!d) return 0;
  struct dirent *e;
  int found = 0;
  size_t pl = strlen(prefix), sl = strlen(suffix);
  while ((e = readdir(d)) != NULL) {
    size_t nl = strlen(e->d_name);
    if (nl < pl + sl) continue;
    if (strncmp(e->d_name, prefix, pl) != 0) continue;
    if (strcmp(e->d_name + nl - sl, suffix) != 0) continue;
    found = join_path(out, cap, dir, e->d_name);
    break;
  }
  closedir(d);
  return found;
}

SottoRecognizer *sotto_recognizer_create(SottoModelKind kind, const char *model_dir,
                                         int32_t num_threads) {
  if (!model_dir) return NULL;
  char tokens[SOTTO_PATH_MAX], a[SOTTO_PATH_MAX], b[SOTTO_PATH_MAX], c[SOTTO_PATH_MAX];
  if (!join_path(tokens, sizeof tokens, model_dir, "tokens.txt") || !file_exists(tokens)) {
    return NULL;
  }

  SherpaOnnxOfflineRecognizerConfig config;
  memset(&config, 0, sizeof config);
  config.feat_config.sample_rate = SOTTO_SAMPLE_RATE;
  config.feat_config.feature_dim = 80;
  config.decoding_method = "greedy_search";
  config.model_config.tokens = tokens;
  config.model_config.num_threads = num_threads > 0 ? num_threads : 2;
  config.model_config.provider = "cpu";
  config.model_config.debug = 0;

  switch (kind) {
    case SOTTO_MODEL_MOONSHINE_V2:
      if (!join_path(a, sizeof a, model_dir, "encoder_model.ort") || !file_exists(a)) return NULL;
      if (!join_path(b, sizeof b, model_dir, "decoder_model_merged.ort") || !file_exists(b)) {
        return NULL;
      }
      config.model_config.moonshine.encoder = a;
      config.model_config.moonshine.merged_decoder = b;
      break;
    case SOTTO_MODEL_PARAKEET_TDT:
      if (!find_file(a, sizeof a, model_dir, "encoder", ".onnx")) return NULL;
      if (!find_file(b, sizeof b, model_dir, "decoder", ".onnx")) return NULL;
      if (!find_file(c, sizeof c, model_dir, "joiner", ".onnx")) return NULL;
      config.model_config.transducer.encoder = a;
      config.model_config.transducer.decoder = b;
      config.model_config.transducer.joiner = c;
      config.model_config.model_type = "nemo_transducer";
      break;
    default:
      return NULL;
  }

  // sherpa-onnx copies every string it needs, so the stack buffers can go.
  const SherpaOnnxOfflineRecognizer *rec = SherpaOnnxCreateOfflineRecognizer(&config);
  if (!rec) return NULL;
  SottoRecognizer *r = calloc(1, sizeof *r);
  if (!r) {
    SherpaOnnxDestroyOfflineRecognizer(rec);
    return NULL;
  }
  r->rec = rec;
  return r;
}

void sotto_recognizer_destroy(SottoRecognizer *r) {
  if (!r) return;
  if (r->rec) SherpaOnnxDestroyOfflineRecognizer(r->rec);
  free(r);
}

char *sotto_recognizer_transcribe(SottoRecognizer *r, const float *samples, int32_t n,
                                  int32_t sample_rate) {
  if (!r || !r->rec || !samples || n <= 0) return NULL;
  const SherpaOnnxOfflineStream *stream = SherpaOnnxCreateOfflineStream(r->rec);
  if (!stream) return NULL;
  SherpaOnnxAcceptWaveformOffline(stream, sample_rate, samples, n);
  SherpaOnnxDecodeOfflineStream(r->rec, stream);
  const SherpaOnnxOfflineRecognizerResult *res = SherpaOnnxGetOfflineStreamResult(stream);
  char *out = NULL;
  if (res) {
    out = copy_string(res->text ? res->text : "");
    SherpaOnnxDestroyOfflineRecognizerResult(res);
  }
  SherpaOnnxDestroyOfflineStream(stream);
  return out;
}

void sotto_string_free(char *s) { free(s); }

SottoVad *sotto_vad_create(const char *model_path, float min_silence_seconds) {
  if (!model_path || !file_exists(model_path)) return NULL;
  SherpaOnnxVadModelConfig config;
  memset(&config, 0, sizeof config);
  config.silero_vad.model = model_path;
  config.silero_vad.threshold = 0.32f;
  config.silero_vad.min_silence_duration = min_silence_seconds > 0 ? min_silence_seconds : 1.1f;
  config.silero_vad.min_speech_duration = 0.12f;
  config.silero_vad.window_size = SOTTO_VAD_WINDOW;
  config.silero_vad.max_speech_duration = 30.0f;
  config.sample_rate = SOTTO_SAMPLE_RATE;
  config.num_threads = 1;
  config.provider = "cpu";
  config.debug = 0;

  // Two minutes of buffer, matching the Android recording cap.
  const SherpaOnnxVoiceActivityDetector *vad = SherpaOnnxCreateVoiceActivityDetector(&config, 120.0f);
  if (!vad) return NULL;
  SottoVad *v = calloc(1, sizeof *v);
  if (!v) {
    SherpaOnnxDestroyVoiceActivityDetector(vad);
    return NULL;
  }
  v->vad = vad;
  return v;
}

void sotto_vad_destroy(SottoVad *v) {
  if (!v) return;
  if (v->vad) SherpaOnnxDestroyVoiceActivityDetector(v->vad);
  free(v);
}

int32_t sotto_vad_accept(SottoVad *v, const float *samples, int32_t n) {
  if (!v || !v->vad) return 0;
  int32_t offset = 0;
  while (samples && offset < n) {
    int32_t need = SOTTO_VAD_WINDOW - v->residual_count;
    int32_t take = (n - offset) < need ? (n - offset) : need;
    memcpy(v->residual + v->residual_count, samples + offset, (size_t)take * sizeof(float));
    v->residual_count += take;
    offset += take;
    if (v->residual_count == SOTTO_VAD_WINDOW) {
      SherpaOnnxVoiceActivityDetectorAcceptWaveform(v->vad, v->residual, SOTTO_VAD_WINDOW);
      v->residual_count = 0;
    }
  }
  return SherpaOnnxVoiceActivityDetectorDetected(v->vad) ? 1 : 0;
}

void sotto_vad_flush(SottoVad *v) {
  if (!v || !v->vad) return;
  SherpaOnnxVoiceActivityDetectorFlush(v->vad);
}

int32_t sotto_vad_has_segment(SottoVad *v) {
  if (!v || !v->vad) return 0;
  return SherpaOnnxVoiceActivityDetectorEmpty(v->vad) ? 0 : 1;
}

float *sotto_vad_pop_segment(SottoVad *v, int32_t *out_n) {
  if (out_n) *out_n = 0;
  if (!v || !v->vad || SherpaOnnxVoiceActivityDetectorEmpty(v->vad)) return NULL;
  const SherpaOnnxSpeechSegment *seg = SherpaOnnxVoiceActivityDetectorFront(v->vad);
  float *copy = NULL;
  if (seg && seg->n > 0 && seg->samples) {
    copy = malloc((size_t)seg->n * sizeof(float));
    if (copy) {
      memcpy(copy, seg->samples, (size_t)seg->n * sizeof(float));
      if (out_n) *out_n = seg->n;
    }
  }
  if (seg) SherpaOnnxDestroySpeechSegment(seg);
  SherpaOnnxVoiceActivityDetectorPop(v->vad);
  return copy;
}

void sotto_samples_free(float *p) { free(p); }

void sotto_vad_reset(SottoVad *v) {
  if (!v || !v->vad) return;
  v->residual_count = 0;
  SherpaOnnxVoiceActivityDetectorReset(v->vad);
  SherpaOnnxVoiceActivityDetectorClear(v->vad);
}

const char *sotto_sherpa_version(void) { return SherpaOnnxGetVersionStr(); }
