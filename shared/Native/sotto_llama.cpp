#include "sotto_llama.h"

#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#include "llama.h"

#if defined(SOTTO_LOAD_BACKENDS)
#include <dlfcn.h>
#include "ggml-backend.h"
#endif

namespace {

struct LlamaSession {
    llama_model *model = nullptr;
    llama_context *ctx = nullptr;
    const llama_vocab *vocab = nullptr;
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

void init_backends() {
#if defined(SOTTO_LOAD_BACKENDS)
    // The backends for this processor (and GPU) are separate files next to this library.
    Dl_info info;
    if (dladdr(reinterpret_cast<void *>(&init_backends), &info) != 0 && info.dli_fname != nullptr) {
        const std::string file(info.dli_fname);
        ggml_backend_load_all_from_path(file.substr(0, file.find_last_of('/')).c_str());
    }
#endif
    llama_backend_init();
}

char *copy_string(const std::string &s) {
    char *out = static_cast<char *>(std::malloc(s.size() + 1));
    if (out != nullptr) {
        std::memcpy(out, s.c_str(), s.size() + 1);
    }
    return out;
}

std::string build_prompt(const llama_model *model,
                         const std::string &system_prompt,
                         const std::string &user_text) {
    const char *tmpl = llama_model_chat_template(model, nullptr);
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
    if (needed > static_cast<int32_t>(buf.size())) {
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
    if (needed > 0) {
        return std::string(buf.data(), static_cast<size_t>(needed));
    }

    return "<|im_start|>system\n" + system_prompt +
           "<|im_end|>\n<|im_start|>user\n" + user_text +
           "<|im_end|>\n<|im_start|>assistant\n";
}

} // namespace

extern "C" int32_t sotto_llama_load_model(const char *model_path, int32_t n_threads) {
    if (model_path == nullptr || model_path[0] == '\0') {
        return 0;
    }

    std::call_once(g_backend_once, init_backends);

    std::lock_guard<std::mutex> lock(g_session.mutex);
    const std::string path(model_path);
    if (g_session.ctx != nullptr && g_session.model_path == path) {
        return 1;
    }

    unload_locked();

    llama_model_params mparams = llama_model_default_params();
#if defined(__aarch64__) && defined(GGML_USE_METAL)
    mparams.n_gpu_layers = 99;
#elif defined(SOTTO_LOAD_BACKENDS)
    // Only the Vulkan build has a GPU backend.
    mparams.n_gpu_layers = llama_supports_gpu_offload() ? 99 : 0;
#else
    mparams.n_gpu_layers = 0;
#endif

    llama_model *model = llama_model_load_from_file(path.c_str(), mparams);
    if (model == nullptr && mparams.n_gpu_layers > 0) {
        // Fallback to CPU if the GPU can't be used.
        mparams.n_gpu_layers = 0;
        model = llama_model_load_from_file(path.c_str(), mparams);
    }
    if (model == nullptr) {
        return 0;
    }

    llama_context_params cparams = llama_context_default_params();
    cparams.n_ctx = 1536;
    cparams.n_batch = 256;
    cparams.n_threads = n_threads > 0 ? n_threads : 4;
    cparams.n_threads_batch = cparams.n_threads;

    llama_context *ctx = llama_init_from_model(model, cparams);
    if (ctx == nullptr) {
        llama_model_free(model);
        return 0;
    }

    g_session.model = model;
    g_session.ctx = ctx;
    g_session.vocab = llama_model_get_vocab(model);
    g_session.model_path = path;
    return 1;
}

extern "C" void sotto_llama_unload_model(void) {
    std::lock_guard<std::mutex> lock(g_session.mutex);
    unload_locked();
}

extern "C" char *sotto_llama_rewrite(const char *system_prompt,
                                     const char *user_text,
                                     int32_t max_tokens,
                                     int64_t timeout_ms) {
    std::lock_guard<std::mutex> lock(g_session.mutex);
    if (g_session.ctx == nullptr || g_session.model == nullptr || g_session.vocab == nullptr) {
        return nullptr;
    }

    const std::string sys = system_prompt != nullptr ? system_prompt : "";
    const std::string usr = user_text != nullptr ? user_text : "";
    if (usr.empty()) {
        return copy_string("");
    }

    const std::string prompt = build_prompt(g_session.model, sys, usr);

    llama_memory_clear(llama_get_memory(g_session.ctx), true);

    const int32_t max_prompt_tokens = 1024;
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
    if (n_tokens <= 0) {
        return nullptr;
    }
    tokens.resize(static_cast<size_t>(n_tokens));

    const auto deadline = std::chrono::steady_clock::now() +
                          std::chrono::milliseconds(timeout_ms > 0 ? timeout_ms : 4500);

    const int32_t chunk_size = 256;
    for (int32_t offset = 0; offset < n_tokens; offset += chunk_size) {
        if (std::chrono::steady_clock::now() > deadline) {
            return nullptr;
        }
        int32_t cur = std::min(chunk_size, n_tokens - offset);
        llama_batch batch = llama_batch_get_one(tokens.data() + offset, cur);
        if (llama_decode(g_session.ctx, batch) != 0) {
            return nullptr;
        }
    }

    llama_sampler_chain_params sparams = llama_sampler_chain_default_params();
    llama_sampler *smpl = llama_sampler_chain_init(sparams);
    llama_sampler_chain_add(smpl, llama_sampler_init_temp(0.1f));
    llama_sampler_chain_add(smpl, llama_sampler_init_greedy());

    std::string output;
    const int32_t limit = max_tokens > 0 ? max_tokens : 160;
    char piece_buf[128];

    for (int32_t step = 0; step < limit; ++step) {
        if (std::chrono::steady_clock::now() > deadline) {
            llama_sampler_free(smpl);
            return nullptr;
        }

        llama_token id = llama_sampler_sample(smpl, g_session.ctx, -1);
        if (llama_vocab_is_eog(g_session.vocab, id)) {
            break;
        }

        int32_t n = llama_token_to_piece(g_session.vocab, id, piece_buf, sizeof(piece_buf), 0, false);
        if (n > 0) {
            output.append(piece_buf, static_cast<size_t>(n));
        }

        llama_batch next = llama_batch_get_one(&id, 1);
        if (llama_decode(g_session.ctx, next) != 0) {
            llama_sampler_free(smpl);
            return nullptr;
        }
    }

    llama_sampler_free(smpl);
    return copy_string(output);
}

extern "C" void sotto_llama_string_free(char *s) {
    std::free(s);
}
