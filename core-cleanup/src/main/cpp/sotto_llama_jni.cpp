#include <jni.h>
#include <android/log.h>
#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#if SOTTO_HAS_LLAMA
#include "llama.h"
#endif

#define LOG_TAG "SottoLlama"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

namespace {

#if SOTTO_HAS_LLAMA
struct LlamaSession {
    llama_model * model = nullptr;
    llama_context * ctx = nullptr;
    const llama_vocab * vocab = nullptr;
    std::string model_path;
    std::mutex mutex;
};

LlamaSession g_session;
std::once_flag g_backend_once;

void unload_locked() {
    if (g_session.ctx != nullptr) {
        llama_free(g_session.ctx);
        g_session.ctx = nullptr;
    }
    if (g_session.model != nullptr) {
        llama_model_free(g_session.model);
        g_session.model = nullptr;
    }
    g_session.vocab = nullptr;
    g_session.model_path.clear();
}

std::string build_prompt(const llama_model * model, const std::string & system_prompt, const std::string & user_text) {
    const char * tmpl = llama_model_chat_template(model, nullptr);
    llama_chat_message msgs[2];
    msgs[0].role = "system";
    msgs[0].content = system_prompt.c_str();
    msgs[1].role = "user";
    msgs[1].content = user_text.c_str();

    std::vector<char> buf((system_prompt.size() + user_text.size()) * 2 + 256);
    int32_t needed = llama_chat_apply_template(
        tmpl != nullptr ? tmpl : "chatml",
        msgs,
        2,
        true,
        buf.data(),
        static_cast<int32_t>(buf.size())
    );
    if (needed >= static_cast<int32_t>(buf.size())) {
        buf.resize(static_cast<size_t>(needed) + 1);
        needed = llama_chat_apply_template(
            tmpl != nullptr ? tmpl : "chatml",
            msgs,
            2,
            true,
            buf.data(),
            static_cast<int32_t>(buf.size())
        );
    }
    if (needed > 0 && static_cast<size_t>(needed) <= buf.size()) {
        return std::string(buf.data(), static_cast<size_t>(needed));
    }

    // Fallback ChatML template if model has an unrecognized template
    return "<|im_start|>system\n" + system_prompt +
           "<|im_end|>\n<|im_start|>user\n" + user_text +
           "<|im_end|>\n<|im_start|>assistant\n";
}

jstring utf8_to_jstring(JNIEnv * env, const std::string & utf8) {
    // Convert standard UTF-8 (including 4-byte supplementary codepoints) to UTF-16 so
    // ART's CheckJNI never aborts on NewStringUTF Modified-UTF-8 validation or truncated sequences.
    std::vector<jchar> utf16;
    utf16.reserve(utf8.size());
    const size_t len = utf8.size();
    size_t i = 0;
    while (i < len) {
        uint8_t c = static_cast<uint8_t>(utf8[i]);
        uint32_t cp = 0;
        if (c < 0x80) {
            cp = c;
            i += 1;
        } else if ((c & 0xE0) == 0xC0 && i + 1 < len) {
            uint8_t c1 = static_cast<uint8_t>(utf8[i + 1]);
            if ((c1 & 0xC0) == 0x80) {
                cp = ((c & 0x1F) << 6) | (c1 & 0x3F);
                i += 2;
            } else {
                i += 1;
                continue;
            }
        } else if ((c & 0xF0) == 0xE0 && i + 2 < len) {
            uint8_t c1 = static_cast<uint8_t>(utf8[i + 1]);
            uint8_t c2 = static_cast<uint8_t>(utf8[i + 2]);
            if ((c1 & 0xC0) == 0x80 && (c2 & 0xC0) == 0x80) {
                cp = ((c & 0x0F) << 12) | ((c1 & 0x3F) << 6) | (c2 & 0x3F);
                i += 3;
            } else {
                i += 1;
                continue;
            }
        } else if ((c & 0xF8) == 0xF0 && i + 3 < len) {
            uint8_t c1 = static_cast<uint8_t>(utf8[i + 1]);
            uint8_t c2 = static_cast<uint8_t>(utf8[i + 2]);
            uint8_t c3 = static_cast<uint8_t>(utf8[i + 3]);
            if ((c1 & 0xC0) == 0x80 && (c2 & 0xC0) == 0x80 && (c3 & 0xC0) == 0x80) {
                cp = ((c & 0x07) << 18) | ((c1 & 0x3F) << 12) | ((c2 & 0x3F) << 6) | (c3 & 0x3F);
                i += 4;
            } else {
                i += 1;
                continue;
            }
        } else {
            i += 1;
            continue;
        }
        if (cp <= 0xFFFF) {
            if (cp < 0xD800 || cp > 0xDFFF) {
                utf16.push_back(static_cast<jchar>(cp));
            }
        } else if (cp <= 0x10FFFF) {
            cp -= 0x10000;
            utf16.push_back(static_cast<jchar>(0xD800 | (cp >> 10)));
            utf16.push_back(static_cast<jchar>(0xDC00 | (cp & 0x3FF)));
        }
    }
    return env->NewString(utf16.data(), static_cast<jsize>(utf16.size()));
}
#endif

std::string jstring_to_utf8(JNIEnv * env, jstring s) {
    if (s == nullptr) return {};
    const char * chars = env->GetStringUTFChars(s, nullptr);
    if (chars == nullptr) return {};
    std::string out(chars);
    env->ReleaseStringUTFChars(s, chars);
    return out;
}

} // namespace

extern "C" JNIEXPORT jboolean JNICALL
Java_dev_chauveau_sotto_cleanup_LlamaNativeBridge_nativeIsCompiledWithLlama(
    JNIEnv * /*env*/,
    jobject /*thiz*/
) {
#if SOTTO_HAS_LLAMA
    return JNI_TRUE;
#else
    return JNI_FALSE;
#endif
}

extern "C" JNIEXPORT jboolean JNICALL
Java_dev_chauveau_sotto_cleanup_LlamaNativeBridge_nativeLoadModel(
    JNIEnv * env,
    jobject /*thiz*/,
    jstring modelPath,
    jint nThreads
) {
#if SOTTO_HAS_LLAMA
    std::call_once(g_backend_once, []() { llama_backend_init(); });

    std::string path = jstring_to_utf8(env, modelPath);
    if (path.empty()) return JNI_FALSE;

    std::lock_guard<std::mutex> lock(g_session.mutex);
    if (g_session.ctx != nullptr && g_session.model_path == path) {
        return JNI_TRUE;
    }

    unload_locked();

    llama_model_params mparams = llama_model_default_params();
    mparams.n_gpu_layers = 0;

    llama_model * model = llama_model_load_from_file(path.c_str(), mparams);
    if (model == nullptr) {
        LOGE("Failed to load GGUF model at %s", path.c_str());
        return JNI_FALSE;
    }

    llama_context_params cparams = llama_context_default_params();
    cparams.n_ctx = 1024;
    cparams.n_batch = 256;
    cparams.n_threads = nThreads > 0 ? nThreads : 4;
    cparams.n_threads_batch = cparams.n_threads;

    llama_context * ctx = llama_init_from_model(model, cparams);
    if (ctx == nullptr) {
        LOGE("Failed to create llama_context");
        llama_model_free(model);
        return JNI_FALSE;
    }

    g_session.model = model;
    g_session.ctx = ctx;
    g_session.vocab = llama_model_get_vocab(model);
    g_session.model_path = path;
    LOGI("Loaded GGUF model: %s", path.c_str());
    return JNI_TRUE;
#else
    (void) env;
    (void) modelPath;
    (void) nThreads;
    return JNI_FALSE;
#endif
}

extern "C" JNIEXPORT void JNICALL
Java_dev_chauveau_sotto_cleanup_LlamaNativeBridge_nativeUnloadModel(
    JNIEnv * /*env*/,
    jobject /*thiz*/
) {
#if SOTTO_HAS_LLAMA
    std::lock_guard<std::mutex> lock(g_session.mutex);
    unload_locked();
    LOGI("Unloaded GGUF model");
#endif
}

extern "C" JNIEXPORT jstring JNICALL
Java_dev_chauveau_sotto_cleanup_LlamaNativeBridge_nativeRewrite(
    JNIEnv * env,
    jobject /*thiz*/,
    jstring systemPrompt,
    jstring userText,
    jint maxTokens,
    jlong timeoutMs
) {
#if SOTTO_HAS_LLAMA
    std::lock_guard<std::mutex> lock(g_session.mutex);
    if (g_session.ctx == nullptr || g_session.model == nullptr || g_session.vocab == nullptr) {
        return nullptr;
    }

    const std::string sys = jstring_to_utf8(env, systemPrompt);
    const std::string usr = jstring_to_utf8(env, userText);
    if (usr.empty()) return env->NewStringUTF("");

    const std::string prompt = build_prompt(g_session.model, sys, usr);

    llama_memory_clear(llama_get_memory(g_session.ctx), true);

    const int32_t max_prompt_tokens = 768;
    std::vector<llama_token> tokens(max_prompt_tokens);
    int32_t n_tokens = llama_tokenize(
        g_session.vocab,
        prompt.c_str(),
        static_cast<int32_t>(prompt.size()),
        tokens.data(),
        max_prompt_tokens,
        true,
        true
    );
    if (n_tokens <= 0 || n_tokens > max_prompt_tokens) {
        LOGE("Tokenization failed (code=%d)", n_tokens);
        return nullptr;
    }
    tokens.resize(static_cast<size_t>(n_tokens));

    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeoutMs > 0 ? timeoutMs : 4500);

    // Evaluate prompt in chunks matching n_batch
    const int32_t chunk_size = 256;
    for (int32_t offset = 0; offset < n_tokens; offset += chunk_size) {
        if (std::chrono::steady_clock::now() > deadline) {
            LOGE("Prompt eval exceeded timeout");
            return nullptr;
        }
        int32_t cur = std::min(chunk_size, n_tokens - offset);
        llama_batch batch = llama_batch_get_one(tokens.data() + offset, cur);
        if (llama_decode(g_session.ctx, batch) != 0) {
            LOGE("Prompt llama_decode failed");
            return nullptr;
        }
    }

    llama_sampler_chain_params sparams = llama_sampler_chain_default_params();
    llama_sampler * smpl = llama_sampler_chain_init(sparams);
    llama_sampler_chain_add(smpl, llama_sampler_init_temp(0.1f));
    llama_sampler_chain_add(smpl, llama_sampler_init_greedy());

    std::string output;
    const int32_t ctx_remaining = std::max(0, static_cast<int32_t>(llama_n_ctx(g_session.ctx)) - n_tokens);
    const int32_t requested_limit = maxTokens > 0 ? maxTokens : 160;
    const int32_t limit = std::min(requested_limit, ctx_remaining);
    char piece_buf[128];

    for (int32_t step = 0; step < limit; ++step) {
        if (std::chrono::steady_clock::now() > deadline) {
            LOGI("Rewrite hit timeout at token %d", step);
            llama_sampler_free(smpl);
            return nullptr;
        }

        llama_token id = llama_sampler_sample(smpl, g_session.ctx, -1);
        if (llama_vocab_is_eog(g_session.vocab, id)) {
            break;
        }

        int32_t n = llama_token_to_piece(g_session.vocab, id, piece_buf, sizeof(piece_buf), 0, false);
        if (n > 0 && static_cast<size_t>(n) <= sizeof(piece_buf)) {
            output.append(piece_buf, static_cast<size_t>(n));
        } else if (n < 0) {
            std::vector<char> big_buf(static_cast<size_t>(-n));
            int32_t n2 = llama_token_to_piece(
                g_session.vocab, id, big_buf.data(), static_cast<int32_t>(big_buf.size()), 0, false
            );
            if (n2 > 0 && static_cast<size_t>(n2) <= big_buf.size()) {
                output.append(big_buf.data(), static_cast<size_t>(n2));
            }
        }

        llama_batch next = llama_batch_get_one(&id, 1);
        if (llama_decode(g_session.ctx, next) != 0) {
            LOGE("Token llama_decode failed at step %d", step);
            llama_sampler_free(smpl);
            return nullptr;
        }
    }

    llama_sampler_free(smpl);
    return utf8_to_jstring(env, output);
#else
    (void) env;
    (void) systemPrompt;
    (void) userText;
    (void) maxTokens;
    (void) timeoutMs;
    return nullptr;
#endif
}
