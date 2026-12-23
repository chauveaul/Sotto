#ifndef SOTTO_LLAMA_H
#define SOTTO_LLAMA_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Loads a GGUF model for local transcript cleanup / rewrite. Returns 1 on
/// success, 0 on failure. Re-calling with the same path is a no-op.
int32_t sotto_llama_load_model(const char *model_path, int32_t n_threads);

/// Releases the loaded model and context.
void sotto_llama_unload_model(void);

/// Runs a single-turn chat rewrite with a hard deadline (timeout_ms).
/// Returns a newly allocated UTF-8 string (free with sotto_llama_string_free)
/// or NULL on error / timeout.
char *sotto_llama_rewrite(const char *system_prompt, const char *user_text,
                          int32_t max_tokens, int64_t timeout_ms);

void sotto_llama_string_free(char *s);

#ifdef __cplusplus
}
#endif

#endif
