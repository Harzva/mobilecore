#include <jni.h>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <sstream>
#include <string>
#include <vector>

#ifdef MOBILECORE_USE_LLAMA_CPP
#include "llama.h"
#include "mtmd.h"
#include "mtmd-helper.h"
#endif

#ifndef MOBILECORE_KLEIDIAI_COMPILED
#define MOBILECORE_KLEIDIAI_COMPILED 0
#endif

#ifndef MOBILECORE_VULKAN_COMPILED
#define MOBILECORE_VULKAN_COMPILED 0
#endif

namespace {
bool g_model_loaded = false;
std::string g_model_path;
std::string g_model_id = "local-model";
std::string g_active_accelerator = MOBILECORE_KLEIDIAI_COMPILED ? "cpu_kleidiai" : "cpu";
std::string g_fallback_reason;
int32_t g_n_gpu_layers = 0;
int32_t g_requested_gpu_layers = 0;
long long g_last_prompt_eval_ms = 0;
long long g_last_first_token_ms = 0;
long long g_last_decode_ms = 0;
long long g_last_total_ms = 0;
double g_last_decode_tokens_per_second = 0.0;
int32_t g_last_prompt_tokens = 0;
int32_t g_last_completion_tokens = 0;
long long g_last_memory_mb = 0;
std::atomic<bool> g_cancel_requested{false};

constexpr uint32_t kReplacementCharacter = 0xFFFD;

void append_utf8(std::string& output, uint32_t code_point) {
    if (code_point <= 0x7F) {
        output.push_back(static_cast<char>(code_point));
    } else if (code_point <= 0x7FF) {
        output.push_back(static_cast<char>(0xC0 | (code_point >> 6)));
        output.push_back(static_cast<char>(0x80 | (code_point & 0x3F)));
    } else if (code_point <= 0xFFFF) {
        output.push_back(static_cast<char>(0xE0 | (code_point >> 12)));
        output.push_back(static_cast<char>(0x80 | ((code_point >> 6) & 0x3F)));
        output.push_back(static_cast<char>(0x80 | (code_point & 0x3F)));
    } else {
        output.push_back(static_cast<char>(0xF0 | (code_point >> 18)));
        output.push_back(static_cast<char>(0x80 | ((code_point >> 12) & 0x3F)));
        output.push_back(static_cast<char>(0x80 | ((code_point >> 6) & 0x3F)));
        output.push_back(static_cast<char>(0x80 | (code_point & 0x3F)));
    }
}

std::string jstring_to_utf8(JNIEnv* env, jstring value) {
    if (value == nullptr) return {};
    const jsize length = env->GetStringLength(value);
    const jchar* chars = env->GetStringChars(value, nullptr);
    if (chars == nullptr) return {};

    std::string output;
    output.reserve(static_cast<size_t>(length) * 3);
    for (jsize index = 0; index < length; ++index) {
        uint32_t code_point = chars[index];
        if (code_point >= 0xD800 && code_point <= 0xDBFF) {
            if (index + 1 < length) {
                const uint32_t low = chars[index + 1];
                if (low >= 0xDC00 && low <= 0xDFFF) {
                    code_point = 0x10000 + ((code_point - 0xD800) << 10) + (low - 0xDC00);
                    ++index;
                } else {
                    code_point = kReplacementCharacter;
                }
            } else {
                code_point = kReplacementCharacter;
            }
        } else if (code_point >= 0xDC00 && code_point <= 0xDFFF) {
            code_point = kReplacementCharacter;
        }
        append_utf8(output, code_point);
    }
    env->ReleaseStringChars(value, chars);
    return output;
}

bool is_utf8_continuation(uint8_t byte) {
    return (byte & 0xC0) == 0x80;
}

void append_utf16(std::vector<jchar>& output, uint32_t code_point) {
    if (code_point <= 0xFFFF) {
        output.push_back(static_cast<jchar>(code_point));
        return;
    }
    code_point -= 0x10000;
    output.push_back(static_cast<jchar>(0xD800 + (code_point >> 10)));
    output.push_back(static_cast<jchar>(0xDC00 + (code_point & 0x3FF)));
}

jstring utf8_to_jstring(JNIEnv* env, const std::string& value) {
    std::vector<jchar> output;
    output.reserve(value.size());
    const auto* bytes = reinterpret_cast<const uint8_t*>(value.data());
    size_t index = 0;
    while (index < value.size()) {
        const uint8_t first = bytes[index];
        uint32_t code_point = kReplacementCharacter;
        size_t width = 1;
        if (first <= 0x7F) {
            code_point = first;
        } else if (first >= 0xC2 && first <= 0xDF && index + 1 < value.size() &&
                   is_utf8_continuation(bytes[index + 1])) {
            code_point = ((first & 0x1F) << 6) | (bytes[index + 1] & 0x3F);
            width = 2;
        } else if (first >= 0xE0 && first <= 0xEF && index + 2 < value.size() &&
                   is_utf8_continuation(bytes[index + 1]) &&
                   is_utf8_continuation(bytes[index + 2]) &&
                   !(first == 0xE0 && bytes[index + 1] < 0xA0) &&
                   !(first == 0xED && bytes[index + 1] >= 0xA0)) {
            code_point = ((first & 0x0F) << 12) |
                ((bytes[index + 1] & 0x3F) << 6) |
                (bytes[index + 2] & 0x3F);
            width = 3;
        } else if (first >= 0xF0 && first <= 0xF4 && index + 3 < value.size() &&
                   is_utf8_continuation(bytes[index + 1]) &&
                   is_utf8_continuation(bytes[index + 2]) &&
                   is_utf8_continuation(bytes[index + 3]) &&
                   !(first == 0xF0 && bytes[index + 1] < 0x90) &&
                   !(first == 0xF4 && bytes[index + 1] >= 0x90)) {
            code_point = ((first & 0x07) << 18) |
                ((bytes[index + 1] & 0x3F) << 12) |
                ((bytes[index + 2] & 0x3F) << 6) |
                (bytes[index + 3] & 0x3F);
            width = 4;
        }
        append_utf16(output, code_point);
        index += width;
    }

    const jchar empty = 0;
    return env->NewString(output.empty() ? &empty : output.data(), static_cast<jsize>(output.size()));
}

#ifdef MOBILECORE_USE_LLAMA_CPP
bool g_backend_initialized = false;
llama_model* g_model = nullptr;
llama_context* g_context = nullptr;
mtmd_context* g_mtmd_context = nullptr;
std::string g_mmproj_path;
bool g_mtmd_supports_vision = false;
bool g_mtmd_supports_audio = false;
std::string g_cached_media_id;
std::vector<float> g_cached_media_embeddings;
std::string g_cached_kv_media_id;
std::vector<llama_token> g_cached_kv_prefix_tokens;
llama_pos g_cached_kv_prefix_n_past = 0;

void ensure_backend_initialized() {
    if (!g_backend_initialized) {
        llama_backend_init();
        g_backend_initialized = true;
    }
}

bool detect_vulkan_available() {
#if MOBILECORE_VULKAN_COMPILED
    ensure_backend_initialized();
    return llama_supports_gpu_offload();
#else
    return false;
#endif
}

struct EmbeddingsGuard {
    llama_context* ctx;
    explicit EmbeddingsGuard(llama_context* c) : ctx(c) {
        if (ctx != nullptr) llama_set_embeddings(ctx, true);
    }
    ~EmbeddingsGuard() {
        if (ctx != nullptr) llama_set_embeddings(ctx, false);
    }
};

void release_llama_state() {
    g_cached_media_id.clear();
    g_cached_media_embeddings.clear();
    g_cached_kv_media_id.clear();
    g_cached_kv_prefix_tokens.clear();
    g_cached_kv_prefix_n_past = 0;
    if (g_mtmd_context != nullptr) {
        mtmd_free(g_mtmd_context);
        g_mtmd_context = nullptr;
    }
    g_mmproj_path.clear();
    g_mtmd_supports_vision = false;
    g_mtmd_supports_audio = false;
    if (g_context != nullptr) {
        llama_free(g_context);
        g_context = nullptr;
    }
    if (g_model != nullptr) {
        llama_model_free(g_model);
        g_model = nullptr;
    }
    g_model_loaded = false;
    g_n_gpu_layers = 0;
    g_active_accelerator = MOBILECORE_KLEIDIAI_COMPILED ? "cpu_kleidiai" : "cpu";
}

int32_t eval_mtmd_chunks_with_media_cache(
    mtmd_input_chunks* chunks,
    int32_t n_batch,
    llama_pos* new_n_past
) {
    llama_pos n_past = 0;
    const size_t chunk_count = mtmd_input_chunks_size(chunks);
    size_t media_index = chunk_count;
    std::string media_id;
    std::vector<llama_token> prefix_tokens;
    for (size_t index = 0; index < chunk_count; ++index) {
        const mtmd_input_chunk* chunk = mtmd_input_chunks_get(chunks, index);
        const mtmd_input_chunk_type type = mtmd_input_chunk_get_type(chunk);
        if (type == MTMD_INPUT_CHUNK_TYPE_IMAGE || type == MTMD_INPUT_CHUNK_TYPE_AUDIO) {
            media_index = index;
            const char* raw_id = mtmd_input_chunk_get_id(chunk);
            media_id = raw_id == nullptr ? "" : raw_id;
            break;
        }
        if (type == MTMD_INPUT_CHUNK_TYPE_TEXT) {
            size_t token_count = 0;
            const llama_token* tokens = mtmd_input_chunk_get_tokens_text(chunk, &token_count);
            if (tokens != nullptr) {
                prefix_tokens.insert(prefix_tokens.end(), tokens, tokens + token_count);
            }
        }
    }

    bool kv_prefix_hit = media_index < chunk_count && !media_id.empty() &&
        media_id == g_cached_kv_media_id &&
        prefix_tokens == g_cached_kv_prefix_tokens &&
        g_cached_kv_prefix_n_past > 0;
    llama_memory_t memory = llama_get_memory(g_context);
    if (kv_prefix_hit) {
        kv_prefix_hit = llama_memory_seq_rm(memory, 0, g_cached_kv_prefix_n_past, -1);
    }
    if (kv_prefix_hit) {
        n_past = g_cached_kv_prefix_n_past;
    } else {
        llama_memory_clear(memory, true);
        g_cached_kv_media_id.clear();
        g_cached_kv_prefix_tokens.clear();
        g_cached_kv_prefix_n_past = 0;
    }

    for (size_t index = 0; index < chunk_count; ++index) {
        if (kv_prefix_hit && index <= media_index) continue;
        const mtmd_input_chunk* chunk = mtmd_input_chunks_get(chunks, index);
        const bool logits_last = index + 1 == chunk_count;
        const mtmd_input_chunk_type type = mtmd_input_chunk_get_type(chunk);
        int32_t result = 0;
        if (type == MTMD_INPUT_CHUNK_TYPE_IMAGE || type == MTMD_INPUT_CHUNK_TYPE_AUDIO) {
            const char* raw_id = mtmd_input_chunk_get_id(chunk);
            const std::string chunk_media_id = raw_id == nullptr ? "" : raw_id;
            const size_t embedding_count = mtmd_input_chunk_get_n_tokens(chunk) *
                static_cast<size_t>(llama_model_n_embd_inp(g_model));
            const bool cache_hit = !chunk_media_id.empty() && chunk_media_id == g_cached_media_id &&
                g_cached_media_embeddings.size() == embedding_count;
            if (!cache_hit) {
                result = mtmd_encode_chunk(g_mtmd_context, chunk);
                if (result != 0) return result;
                const float* encoded = mtmd_get_output_embd(g_mtmd_context);
                g_cached_media_embeddings.assign(encoded, encoded + embedding_count);
                g_cached_media_id = chunk_media_id;
            }
            result = mtmd_helper_decode_image_chunk(
                g_mtmd_context,
                g_context,
                chunk,
                g_cached_media_embeddings.data(),
                n_past,
                0,
                n_batch,
                &n_past,
                nullptr,
                nullptr
            );
            if (result == 0 && index == media_index) {
                g_cached_kv_media_id = chunk_media_id;
                g_cached_kv_prefix_tokens = prefix_tokens;
                g_cached_kv_prefix_n_past = n_past;
            }
        } else {
            result = mtmd_helper_eval_chunk_single(
                g_mtmd_context,
                g_context,
                chunk,
                n_past,
                0,
                n_batch,
                logits_last,
                &n_past
            );
        }
        if (result != 0) return result;
        *new_n_past = n_past;
    }
    return 0;
}

bool file_exists(const std::string& path) {
    FILE* f = std::fopen(path.c_str(), "rb");
    if (f != nullptr) {
        std::fclose(f);
        return true;
    }
    return false;
}
#endif

std::string escape_json(const std::string& value) {
    std::ostringstream out;
    for (const char ch : value) {
        switch (ch) {
            case '\\': out << "\\\\"; break;
            case '"': out << "\\\""; break;
            case '\n': out << "\\n"; break;
            case '\r': out << "\\r"; break;
            case '\t': out << "\\t"; break;
            default: out << ch; break;
        }
    }
    return out.str();
}

std::string model_id_from_path(const std::string& model_path) {
    const auto slash = model_path.find_last_of("/\\");
    std::string name = slash == std::string::npos ? model_path : model_path.substr(slash + 1);
    const std::string suffix = ".gguf";
    if (name.size() > suffix.size() && name.compare(name.size() - suffix.size(), suffix.size(), suffix) == 0) {
        name.erase(name.size() - suffix.size());
    }
    return name.empty() ? "local-model" : name;
}

long long elapsed_ms(const std::chrono::steady_clock::time_point& start,
                     const std::chrono::steady_clock::time_point& end) {
    return std::chrono::duration_cast<std::chrono::milliseconds>(end - start).count();
}

std::string accelerator_info_json() {
    bool vulkan_available = false;
#ifdef MOBILECORE_USE_LLAMA_CPP
    vulkan_available = detect_vulkan_available();
#endif
    std::ostringstream compiled;
    compiled << "[\"cpu\"";
#if MOBILECORE_KLEIDIAI_COMPILED
    compiled << ",\"cpu_kleidiai\"";
#endif
#if MOBILECORE_VULKAN_COMPILED
    compiled << ",\"vulkan\"";
#endif
    compiled << "]";

    std::ostringstream json;
    json << "{"
         << "\"accelerator\":\"" << escape_json(g_active_accelerator) << "\","
         << "\"compiledBackends\":" << compiled.str() << ","
         << "\"kleidiAiCompiled\":" << (MOBILECORE_KLEIDIAI_COMPILED ? "true" : "false") << ","
         << "\"vulkanCompiled\":" << (MOBILECORE_VULKAN_COMPILED ? "true" : "false") << ","
         << "\"vulkanAvailable\":" << (vulkan_available ? "true" : "false") << ","
         << "\"nGpuLayers\":" << g_n_gpu_layers << ","
         << "\"requestedGpuLayers\":" << g_requested_gpu_layers << ","
         << "\"soc\":\"\","
         << "\"fallbackReason\":\"" << escape_json(g_fallback_reason) << "\""
         << "}";
    return json.str();
}

std::string chat_json(
    bool ok,
    const std::string& model_id,
    const std::string& message,
    int32_t prompt_tokens,
    int32_t completion_tokens,
    long long prompt_eval_ms,
    long long first_token_ms,
    long long decode_ms,
    long long total_ms,
    double decode_tokens_per_second,
    long long memory_peak_mb,
    const std::string& code = ""
) {
    std::ostringstream json;
    json << "{"
         << "\"ok\":" << (ok ? "true" : "false") << ","
         << "\"model\":\"" << escape_json(model_id) << "\","
         << "\"message\":\"" << escape_json(message) << "\","
         << "\"promptTokens\":" << prompt_tokens << ","
         << "\"completionTokens\":" << completion_tokens << ","
         << "\"totalTokens\":" << (prompt_tokens + completion_tokens) << ","
         << "\"promptEvalMs\":" << prompt_eval_ms << ","
         << "\"firstTokenMs\":" << first_token_ms << ","
         << "\"decodeMs\":" << decode_ms << ","
         << "\"totalMs\":" << total_ms << ","
         << "\"decodeTokensPerSecond\":" << decode_tokens_per_second << ","
         << "\"memoryPeakMb\":" << memory_peak_mb << ","
         << "\"accelerator\":\"" << escape_json(g_active_accelerator) << "\","
         << "\"nGpuLayers\":" << g_n_gpu_layers;
    if (!code.empty()) {
        json << ",\"code\":\"" << escape_json(code) << "\"";
    }
    json << "}";
    return json.str();
}

#ifdef MOBILECORE_USE_LLAMA_CPP
std::string format_user_prompt(const std::string& content) {
    const char* chat_template = g_model == nullptr ? nullptr : llama_model_chat_template(g_model, nullptr);
    if (chat_template != nullptr) {
        const llama_chat_message message = {"user", content.c_str()};
        const int32_t required = llama_chat_apply_template(
            chat_template,
            &message,
            1,
            true,
            nullptr,
            0
        );
        if (required > 0) {
            std::vector<char> formatted(static_cast<size_t>(required) + 1, '\0');
            const int32_t written = llama_chat_apply_template(
                chat_template,
                &message,
                1,
                true,
                formatted.data(),
                static_cast<int32_t>(formatted.size())
            );
            if (written > 0 && static_cast<size_t>(written) < formatted.size()) {
                return std::string(formatted.data(), static_cast<size_t>(written));
            }
        }
    }
    return std::string("<|im_start|>user\n") + content +
        "<|im_end|>\n<|im_start|>assistant\n";
}

std::string format_mtmd_user_prompt(const std::string& user_prompt) {
    const char* marker_value = g_mtmd_context == nullptr ? nullptr : mtmd_get_marker(g_mtmd_context);
    const std::string marker = marker_value == nullptr || marker_value[0] == '\0'
        ? mtmd_default_marker()
        : marker_value;
    return format_user_prompt(marker + "\n" + user_prompt);
}
#endif

jstring load_model_impl(
    JNIEnv* env,
    jstring modelPath,
    jint contextLength,
    jint threads,
    jint requestedGpuLayers
) {
    g_model_path = jstring_to_utf8(env, modelPath);
    g_model_id = model_id_from_path(g_model_path);
    g_requested_gpu_layers = static_cast<int32_t>(requestedGpuLayers);
    g_fallback_reason.clear();

#ifdef MOBILECORE_USE_LLAMA_CPP
    if (g_model_path.empty() || !file_exists(g_model_path)) {
        g_model_loaded = false;
        std::ostringstream json;
        json << "{"
             << "\"ok\":false,"
             << "\"code\":\"artifact_missing\","
             << "\"modelId\":\"" << escape_json(g_model_id) << "\","
             << "\"backend\":\"llama.cpp\","
             << "\"message\":\"model artifact not found\""
             << "}";
        return utf8_to_jstring(env, json.str());
    }

    ensure_backend_initialized();
    release_llama_state();

    const bool vulkan_available = detect_vulkan_available();
    int32_t gpu_layers = 0;
    if (requestedGpuLayers < 0) {
        gpu_layers = vulkan_available ? 99 : 0;
        if (!vulkan_available && MOBILECORE_VULKAN_COMPILED) {
            g_fallback_reason = "Vulkan backend compiled but no compatible GPU offload device detected";
        }
    } else if (requestedGpuLayers > 0) {
        if (vulkan_available) {
            gpu_layers = requestedGpuLayers;
        } else {
            gpu_layers = 0;
            g_fallback_reason = MOBILECORE_VULKAN_COMPILED
                ? "Vulkan device unavailable; fell back to CPU"
                : "Vulkan backend not compiled into this build; fell back to CPU";
        }
    }

    llama_model_params model_params = llama_model_default_params();
    model_params.n_gpu_layers = gpu_layers;
    g_model = llama_model_load_from_file(g_model_path.c_str(), model_params);

    // Safe CPU fallback if Vulkan load fails
    if (g_model == nullptr && gpu_layers > 0) {
        gpu_layers = 0;
        model_params.n_gpu_layers = 0;
        g_fallback_reason = "Vulkan model load failed; fell back to CPU";
        g_model = llama_model_load_from_file(g_model_path.c_str(), model_params);
    }

    if (g_model == nullptr) {
        g_model_loaded = false;
        std::ostringstream json;
        json << "{"
             << "\"ok\":false,"
             << "\"modelId\":\"" << escape_json(g_model_id) << "\","
             << "\"backend\":\"llama.cpp\","
             << "\"message\":\"llama_model_load_from_file failed\""
             << "}";
        return utf8_to_jstring(env, json.str());
    }

    const uint32_t n_ctx = static_cast<uint32_t>(std::max(128, contextLength));
    llama_context_params ctx_params = llama_context_default_params();
    ctx_params.n_ctx = n_ctx;
    ctx_params.n_batch = n_ctx;
    ctx_params.n_ubatch = std::min<uint32_t>(n_ctx, 512);
    const int32_t requested_threads = std::max(1, static_cast<int32_t>(threads));
    ctx_params.n_threads = requested_threads;
    ctx_params.n_threads_batch = requested_threads;
    g_context = llama_init_from_model(g_model, ctx_params);
    if (g_context == nullptr) {
        llama_model_free(g_model);
        g_model = nullptr;
        g_model_loaded = false;
        std::ostringstream json;
        json << "{"
             << "\"ok\":false,"
             << "\"modelId\":\"" << escape_json(g_model_id) << "\","
             << "\"backend\":\"llama.cpp\","
             << "\"message\":\"llama_init_from_model failed\""
             << "}";
        return utf8_to_jstring(env, json.str());
    }

    g_n_gpu_layers = gpu_layers;
    if (gpu_layers > 0 && vulkan_available) {
        g_active_accelerator = "vulkan";
    } else if (MOBILECORE_KLEIDIAI_COMPILED) {
        g_active_accelerator = "cpu_kleidiai";
    } else {
        g_active_accelerator = "cpu";
    }

    g_model_loaded = true;
    g_last_memory_mb = static_cast<long long>(llama_model_size(g_model) / (1024 * 1024));

    std::ostringstream json;
    json << "{"
         << "\"ok\":true,"
         << "\"modelId\":\"" << escape_json(g_model_id) << "\","
         << "\"contextLength\":" << contextLength << ","
         << "\"threads\":" << requested_threads << ","
         << "\"nGpuLayers\":" << g_n_gpu_layers << ","
         << "\"accelerator\":\"" << escape_json(g_active_accelerator) << "\","
         << "\"fallbackReason\":\"" << escape_json(g_fallback_reason) << "\","
         << "\"memoryUsedMb\":" << g_last_memory_mb << ","
         << "\"backend\":\"llama.cpp\","
         << "\"message\":\"llama.cpp model and context loaded\""
         << "}";
    return utf8_to_jstring(env, json.str());
#else
    g_model_loaded = true;
    g_n_gpu_layers = 0;
    g_active_accelerator = "cpu";
    std::ostringstream json;
    json << "{"
         << "\"ok\":true,"
         << "\"modelId\":\"" << escape_json(g_model_id) << "\","
         << "\"contextLength\":" << contextLength << ","
         << "\"threads\":" << std::max(1, static_cast<int32_t>(threads)) << ","
         << "\"nGpuLayers\":0,"
         << "\"accelerator\":\"cpu\","
         << "\"memoryUsedMb\":120,"
         << "\"backend\":\"llama.cpp-native-stub\","
         << "\"message\":\"model state loaded in JNI stub; real llama.cpp context is not linked yet\""
         << "}";
    return utf8_to_jstring(env, json.str());
#endif
}

jstring chat_impl(
    JNIEnv* env,
    jstring modelId,
    jstring prompt,
    jint maxTokens,
    jfloat temperature,
    const std::string& grammar
) {
    g_cancel_requested.store(false, std::memory_order_release);
    const std::string requested_model = modelId == nullptr
        ? "local-model"
        : jstring_to_utf8(env, modelId);
    const std::string prompt_text = jstring_to_utf8(env, prompt);

#ifdef MOBILECORE_USE_LLAMA_CPP
    if (g_model != nullptr && g_context != nullptr) {
        const auto total_start = std::chrono::steady_clock::now();
        const llama_vocab* vocab = llama_model_get_vocab(g_model);

        llama_sampler* sampler = llama_sampler_chain_init(llama_sampler_chain_default_params());
        if (!grammar.empty()) {
            llama_sampler* grammar_sampler = llama_sampler_init_grammar(vocab, grammar.c_str(), "root");
            if (grammar_sampler == nullptr) {
                llama_sampler_free(sampler);
                const std::string json = chat_json(
                    false,
                    requested_model,
                    "invalid GBNF grammar",
                    0, 0, 0, 0, 0, 0, 0.0, g_last_memory_mb,
                    "invalid_grammar"
                );
                return utf8_to_jstring(env, json);
            }
            llama_sampler_chain_add(sampler, grammar_sampler);
        }
        if (temperature > 0.01f) {
            llama_sampler_chain_add(sampler, llama_sampler_init_temp(temperature));
            llama_sampler_chain_add(sampler, llama_sampler_init_dist(LLAMA_DEFAULT_SEED));
        } else {
            llama_sampler_chain_add(sampler, llama_sampler_init_greedy());
        }

        const std::string formatted_prompt = format_user_prompt(prompt_text);
        const int32_t n_prompt = -llama_tokenize(
            vocab,
            formatted_prompt.c_str(),
            static_cast<int32_t>(formatted_prompt.size()),
            nullptr,
            0,
            true,
            true
        );
        if (n_prompt <= 0) {
            llama_sampler_free(sampler);
            const std::string json = chat_json(false, requested_model, "llama.cpp error: failed to tokenize prompt", 0, 0, 0, 0, 0, 0, 0.0, g_last_memory_mb);
            return utf8_to_jstring(env, json);
        }

        std::vector<llama_token> prompt_tokens(n_prompt);
        const int32_t tokenized = llama_tokenize(
            vocab,
            formatted_prompt.c_str(),
            static_cast<int32_t>(formatted_prompt.size()),
            prompt_tokens.data(),
            static_cast<int32_t>(prompt_tokens.size()),
            true,
            true
        );
        if (tokenized < 0) {
            llama_sampler_free(sampler);
            const std::string json = chat_json(false, requested_model, "llama.cpp error: prompt tokenization overflow", 0, 0, 0, 0, 0, 0, 0.0, g_last_memory_mb);
            return utf8_to_jstring(env, json);
        }

        llama_memory_clear(llama_get_memory(g_context), true);

        llama_batch batch = llama_batch_get_one(prompt_tokens.data(), static_cast<int32_t>(prompt_tokens.size()));
        const auto prompt_eval_start = std::chrono::steady_clock::now();
        if (llama_model_has_encoder(g_model)) {
            if (llama_encode(g_context, batch) != 0) {
                llama_sampler_free(sampler);
                const std::string json = chat_json(false, requested_model, "llama.cpp error: encoder decode failed", n_prompt, 0, 0, 0, 0, 0, 0.0, g_last_memory_mb);
                return utf8_to_jstring(env, json);
            }
            llama_token decoder_start_token_id = llama_model_decoder_start_token(g_model);
            if (decoder_start_token_id == LLAMA_TOKEN_NULL) {
                decoder_start_token_id = llama_vocab_bos(vocab);
            }
            batch = llama_batch_get_one(&decoder_start_token_id, 1);
            if (llama_decode(g_context, batch) != 0) {
                llama_sampler_free(sampler);
                const std::string json = chat_json(false, requested_model, "llama.cpp error: decoder start failed", n_prompt, 0, 0, 0, 0, 0, 0.0, g_last_memory_mb);
                return utf8_to_jstring(env, json);
            }
        } else if (llama_decode(g_context, batch) != 0) {
            llama_sampler_free(sampler);
            const std::string json = chat_json(false, requested_model, "llama.cpp error: prompt eval failed", n_prompt, 0, 0, 0, 0, 0, 0.0, g_last_memory_mb);
            return utf8_to_jstring(env, json);
        }
        const auto prompt_eval_end = std::chrono::steady_clock::now();
        const long long prompt_eval_ms = elapsed_ms(prompt_eval_start, prompt_eval_end);

        std::string generated;
        int32_t n_decode = 0;
        const int32_t capped_max_tokens = std::max(1, std::min(maxTokens, 512));
        const auto decode_start = std::chrono::steady_clock::now();
        long long first_token_ms = 0;

        bool cancelled = false;
        while (n_decode < capped_max_tokens) {
            if (g_cancel_requested.load(std::memory_order_acquire)) {
                cancelled = true;
                break;
            }
            llama_token token = llama_sampler_sample(sampler, g_context, -1);
            if (llama_vocab_is_eog(vocab, token)) {
                break;
            }

            char piece[256];
            const int32_t n_piece = llama_token_to_piece(vocab, token, piece, sizeof(piece), 0, true);
            if (n_piece > 0) {
                generated.append(piece, n_piece);
            }

            batch = llama_batch_get_one(&token, 1);
            // llama_sampler_sample() already calls llama_sampler_accept() in llama.cpp 2ed8d097+.
            n_decode += 1;
            if (n_decode == 1) {
                first_token_ms = elapsed_ms(total_start, std::chrono::steady_clock::now());
            }

            if (n_decode >= capped_max_tokens) {
                break;
            }

            if (g_cancel_requested.load(std::memory_order_acquire)) {
                cancelled = true;
                break;
            }
            if (llama_decode(g_context, batch) != 0) {
                llama_sampler_free(sampler);
                const std::string json = chat_json(false, requested_model, "llama.cpp error: token decode failed", n_prompt, n_decode, prompt_eval_ms, first_token_ms, 0, 0, 0.0, g_last_memory_mb);
                return utf8_to_jstring(env, json);
            }
        }

        const auto decode_end = std::chrono::steady_clock::now();
        llama_sampler_free(sampler);

        if (cancelled) {
            generated = "cancelled";
        } else if (generated.empty()) {
            generated = "llama.cpp generated an empty response";
        }

        const long long decode_ms = elapsed_ms(decode_start, decode_end);
        const long long total_ms = elapsed_ms(total_start, decode_end);
        const double decode_tps = decode_ms > 0
            ? static_cast<double>(n_decode) * 1000.0 / static_cast<double>(decode_ms)
            : 0.0;
        const long long memory_mb = g_model != nullptr
            ? static_cast<long long>(llama_model_size(g_model) / (1024 * 1024))
            : g_last_memory_mb;

        g_last_prompt_eval_ms = prompt_eval_ms;
        g_last_first_token_ms = first_token_ms;
        g_last_decode_ms = decode_ms;
        g_last_total_ms = total_ms;
        g_last_decode_tokens_per_second = decode_tps;
        g_last_prompt_tokens = n_prompt;
        g_last_completion_tokens = n_decode;
        g_last_memory_mb = memory_mb;

        const std::string json = chat_json(
            !cancelled,
            requested_model,
            generated,
            n_prompt,
            n_decode,
            prompt_eval_ms,
            first_token_ms,
            decode_ms,
            total_ms,
            decode_tps,
            memory_mb,
            cancelled ? "cancelled" : ""
        );
        return utf8_to_jstring(env, json);
    }
#endif

    std::ostringstream result;
    result << "Native stub response: model=" << requested_model
           << ", loaded=" << (g_model_loaded ? "true" : "false")
           << ", maxTokens=" << maxTokens
           << ", temperature=" << temperature
           << ". Prompt: " << prompt_text;

    const int32_t prompt_tokens = static_cast<int32_t>(prompt_text.size() / 4);
    const int32_t completion_tokens = static_cast<int32_t>(result.str().size() / 4);
    const std::string json = chat_json(
        true,
        requested_model,
        result.str(),
        prompt_tokens,
        completion_tokens,
        0, 0, 0, 0, 0.0, g_last_memory_mb
    );
    return utf8_to_jstring(env, json);
}
} // namespace

extern "C" {

JNIEXPORT jstring JNICALL
Java_ai_mobilecore_runtime_RuntimeBridge_nativeRoundTripUtf8ForTest(
    JNIEnv* env,
    jobject /* this */,
    jstring value
) {
    return utf8_to_jstring(env, jstring_to_utf8(env, value));
}

JNIEXPORT jstring JNICALL
Java_ai_mobilecore_runtime_RuntimeBridge_nativeAcceleratorInfo(JNIEnv* env, jobject /* this */) {
    return utf8_to_jstring(env, accelerator_info_json());
}

JNIEXPORT jstring JNICALL
Java_ai_mobilecore_runtime_RuntimeBridge_nativeBackendInfo(JNIEnv* env, jobject /* this */) {
    bool vulkan_available = false;
#ifdef MOBILECORE_USE_LLAMA_CPP
    vulkan_available = detect_vulkan_available();
#endif
    std::ostringstream json;
    json << "{"
         << "\"id\":\""
#ifdef MOBILECORE_USE_LLAMA_CPP
         << "android-llama-cpp"
#else
         << "android-llama-cpp-native-stub"
#endif
         << "\","
         << "\"backend\":\"llama.cpp\","
         << "\"status\":\"" << (
#ifdef MOBILECORE_USE_LLAMA_CPP
             "linked"
#else
             "stub"
#endif
         ) << "\","
         << "\"llamaLinked\":"
#ifdef MOBILECORE_USE_LLAMA_CPP
         << "true,"
#else
         << "false,"
#endif
         << "\"accelerator\":\"" << escape_json(g_active_accelerator) << "\","
         << "\"nGpuLayers\":" << g_n_gpu_layers << ","
         << "\"kleidiAiCompiled\":" << (MOBILECORE_KLEIDIAI_COMPILED ? "true" : "false") << ","
         << "\"vulkanCompiled\":" << (MOBILECORE_VULKAN_COMPILED ? "true" : "false") << ","
         << "\"vulkanAvailable\":" << (vulkan_available ? "true" : "false") << ","
         << "\"embeddingsSupported\":" << (
#ifdef MOBILECORE_USE_LLAMA_CPP
             "true"
#else
             "false"
#endif
         ) << ","
         << "\"grammarSupported\":" << (
#ifdef MOBILECORE_USE_LLAMA_CPP
             "true"
#else
             "false"
#endif
         ) << ","
         << "\"modelLoaded\":" << (g_model_loaded ? "true" : "false") << ","
         << "\"mtmdLoaded\":" << (g_mtmd_context != nullptr ? "true" : "false") << ","
         << "\"visionInput\":" << (g_mtmd_context != nullptr && g_mtmd_supports_vision ? "true" : "false") << ","
         << "\"audioInput\":" << (g_mtmd_context != nullptr && g_mtmd_supports_audio ? "true" : "false") << ","
         << "\"audioSampleRate\":" << (g_mtmd_context != nullptr && g_mtmd_supports_audio ? mtmd_get_audio_sample_rate(g_mtmd_context) : 0) << ","
         << "\"mtmdProjectorLoaded\":" << (g_mtmd_context != nullptr ? "true" : "false") << ","
         << "\"mtmdProjector\":\"" << escape_json(g_mmproj_path.empty() ? "" : model_id_from_path(g_mmproj_path)) << "\","
         << "\"mtmdSupportsVision\":" << (g_mtmd_supports_vision ? "true" : "false") << ","
         << "\"mtmdSupportsAudio\":" << (g_mtmd_supports_audio ? "true" : "false") << ","
         << "\"visionProjectorLoaded\":" << (g_mtmd_context != nullptr && g_mtmd_supports_vision ? "true" : "false") << ","
         << "\"visionProjector\":\"" << escape_json(g_mmproj_path.empty() ? "" : model_id_from_path(g_mmproj_path)) << "\","
         << "\"activeModel\":\"" << escape_json(g_model_id) << "\","
         << "\"lastPromptEvalMs\":" << g_last_prompt_eval_ms << ","
         << "\"lastFirstTokenMs\":" << g_last_first_token_ms << ","
         << "\"lastDecodeMs\":" << g_last_decode_ms << ","
         << "\"lastTotalMs\":" << g_last_total_ms << ","
         << "\"lastDecodeTokensPerSecond\":" << g_last_decode_tokens_per_second << ","
         << "\"lastPromptTokens\":" << g_last_prompt_tokens << ","
         << "\"lastCompletionTokens\":" << g_last_completion_tokens << ","
         << "\"lastMemoryPeakMb\":" << g_last_memory_mb << ","
         << "\"message\":\"JNI bridge is loaded"
#ifdef MOBILECORE_USE_LLAMA_CPP
         << " and linked to llama.cpp"
#else
         << "; real llama.cpp linkage is not enabled yet"
#endif
         << "\""
         << "}";
    return utf8_to_jstring(env, json.str());
}

JNIEXPORT jstring JNICALL
Java_ai_mobilecore_runtime_RuntimeBridge_nativeLoadMtmdProjector(
    JNIEnv* env,
    jobject /* this */,
    jstring projectorPath,
    jint threads,
    jint imageMinTokens,
    jint imageMaxTokens
) {
#ifdef MOBILECORE_USE_LLAMA_CPP
    const std::string projector_path = jstring_to_utf8(env, projectorPath);
    if (g_model == nullptr || g_context == nullptr) {
        return utf8_to_jstring(env, "{\"ok\":false,\"code\":\"artifact_missing\",\"message\":\"load the text model before the mtmd projector\"}");
    }
    if (projector_path.empty() || !file_exists(projector_path)) {
        return utf8_to_jstring(env, "{\"ok\":false,\"code\":\"artifact_missing\",\"message\":\"mtmd projector not found\"}");
    }
    if (g_mtmd_context != nullptr) {
        mtmd_free(g_mtmd_context);
        g_mtmd_context = nullptr;
    }
    g_mmproj_path.clear();
    g_mtmd_supports_vision = false;
    g_mtmd_supports_audio = false;
    g_cached_media_id.clear();
    g_cached_media_embeddings.clear();
    g_cached_kv_media_id.clear();
    g_cached_kv_prefix_tokens.clear();
    g_cached_kv_prefix_n_past = 0;
    mtmd_context_params params = mtmd_context_params_default();
    params.use_gpu = g_n_gpu_layers > 0;
    params.print_timings = true;
    params.n_threads = std::max(1, static_cast<int32_t>(threads));
    params.warmup = false;
    params.image_min_tokens = std::max(0, static_cast<int32_t>(imageMinTokens));
    params.image_max_tokens = std::max(0, static_cast<int32_t>(imageMaxTokens));
    g_mtmd_context = mtmd_init_from_file(projector_path.c_str(), g_model, params);
    if (g_mtmd_context == nullptr && params.use_gpu) {
        params.use_gpu = false;
        g_mtmd_context = mtmd_init_from_file(projector_path.c_str(), g_model, params);
    }
    if (g_mtmd_context == nullptr) {
        return utf8_to_jstring(env, "{\"ok\":false,\"code\":\"model_load_failed\",\"message\":\"libmtmd failed to load the projector\"}");
    }
    g_mtmd_supports_vision = mtmd_support_vision(g_mtmd_context);
    g_mtmd_supports_audio = mtmd_support_audio(g_mtmd_context);
    if (!g_mtmd_supports_vision && !g_mtmd_supports_audio) {
        if (g_mtmd_context != nullptr) {
            mtmd_free(g_mtmd_context);
            g_mtmd_context = nullptr;
        }
        g_mtmd_supports_vision = false;
        g_mtmd_supports_audio = false;
        return utf8_to_jstring(env, "{\"ok\":false,\"code\":\"unsupported_modality\",\"message\":\"mtmd projector exposes neither image nor audio input\"}");
    }
    g_mmproj_path = projector_path;
    std::ostringstream json;
    json << "{\"ok\":true,\"backend\":\"llama.cpp/libmtmd\",\"projector\":\""
         << escape_json(model_id_from_path(g_mmproj_path)) << "\",\"visionInput\":"
         << (g_mtmd_supports_vision ? "true" : "false") << ",\"imageInput\":"
         << (g_mtmd_supports_vision ? "true" : "false") << ",\"audioInput\":"
         << (g_mtmd_supports_audio ? "true" : "false")
         << ",\"audioSampleRate\":" << (g_mtmd_supports_audio ? mtmd_get_audio_sample_rate(g_mtmd_context) : 0)
         << ",\"message\":\"mtmd projector loaded\"}";
    return utf8_to_jstring(env, json.str());
#else
    return utf8_to_jstring(env, "{\"ok\":false,\"code\":\"model_load_failed\",\"message\":\"llama.cpp is unavailable\"}");
#endif
}

JNIEXPORT jstring JNICALL
Java_ai_mobilecore_runtime_RuntimeBridge_nativeMediaChat(
    JNIEnv* env,
    jobject /* this */,
    jstring modelId,
    jstring mediaPath,
    jstring modality,
    jstring prompt,
    jint maxTokens
) {
#ifdef MOBILECORE_USE_LLAMA_CPP
    const std::string requested_model = modelId == nullptr ? g_model_id : jstring_to_utf8(env, modelId);
    const std::string media_path = jstring_to_utf8(env, mediaPath);
    const std::string requested_modality = jstring_to_utf8(env, modality);
    const std::string user_prompt = jstring_to_utf8(env, prompt);

    if (requested_modality != "image" && requested_modality != "audio") {
        const std::string json = chat_json(false, requested_model, "only image or audio input is supported", 0, 0, 0, 0, 0, 0, 0.0, g_last_memory_mb, "unsupported_modality");
        return utf8_to_jstring(env, json);
    }
    if (g_model == nullptr || g_context == nullptr || g_mtmd_context == nullptr) {
        const std::string json = chat_json(false, requested_model, "model or mtmd projector is not loaded", 0, 0, 0, 0, 0, 0, 0.0, g_last_memory_mb, "artifact_missing");
        return utf8_to_jstring(env, json);
    }
    const bool expects_audio = requested_modality == "audio";
    const bool modality_supported = expects_audio ? g_mtmd_supports_audio : g_mtmd_supports_vision;
    if (!modality_supported) {
        const std::string json = chat_json(false, requested_model, requested_modality + " input is not supported by the active mtmd projector", 0, 0, 0, 0, 0, 0, 0.0, g_last_memory_mb, "unsupported_modality");
        return utf8_to_jstring(env, json);
    }
    if (media_path.empty() || !file_exists(media_path)) {
        const std::string json = chat_json(false, requested_model, "media file is unavailable", 0, 0, 0, 0, 0, 0, 0.0, g_last_memory_mb, "media_missing");
        return utf8_to_jstring(env, json);
    }

    g_cancel_requested.store(false, std::memory_order_release);
    const auto total_start = std::chrono::steady_clock::now();
    mtmd_helper_bitmap_wrapper media = mtmd_helper_bitmap_init_from_file(
        g_mtmd_context,
        media_path.c_str(),
        false,
        mtmd_helper_init_opt_default()
    );
    if (media.bitmap == nullptr) {
        const std::string json = chat_json(false, requested_model, "libmtmd failed to decode media", 0, 0, 0, 0, 0, 0, 0.0, g_last_memory_mb, "media_decode_failed");
        return utf8_to_jstring(env, json);
    }
    if (media.video_ctx != nullptr) {
        mtmd_bitmap_free(media.bitmap);
        mtmd_helper_video_free(media.video_ctx);
        const std::string json = chat_json(false, requested_model, "video input is not supported", 0, 0, 0, 0, 0, 0, 0.0, g_last_memory_mb, "unsupported_modality");
        return utf8_to_jstring(env, json);
    }
    if (mtmd_bitmap_is_audio(media.bitmap) != expects_audio) {
        mtmd_bitmap_free(media.bitmap);
        const std::string json = chat_json(false, requested_model, "decoded media does not match the declared modality", 0, 0, 0, 0, 0, 0, 0.0, g_last_memory_mb, "unsupported_modality");
        return utf8_to_jstring(env, json);
    }

    const std::string formatted = format_mtmd_user_prompt(user_prompt);
    mtmd_input_text input_text{};
    input_text.text = formatted.c_str();
    input_text.text_len = formatted.size();
    input_text.add_special = true;
    input_text.parse_special = true;
    mtmd_input_chunks* chunks = mtmd_input_chunks_init();
    const mtmd_bitmap* bitmaps[] = {media.bitmap};
    const int32_t tokenize_result = mtmd_tokenize(g_mtmd_context, chunks, &input_text, bitmaps, 1);
    if (tokenize_result != 0) {
        mtmd_input_chunks_free(chunks);
        mtmd_bitmap_free(media.bitmap);
        const std::string json = chat_json(false, requested_model, "libmtmd prompt tokenization failed", 0, 0, 0, 0, 0, 0, 0.0, g_last_memory_mb, "model_load_failed");
        return utf8_to_jstring(env, json);
    }

    const int32_t n_prompt = static_cast<int32_t>(mtmd_helper_get_n_tokens(chunks));
    llama_pos n_past = 0;
    const auto prompt_eval_start = std::chrono::steady_clock::now();
    const int32_t eval_result = eval_mtmd_chunks_with_media_cache(chunks, 512, &n_past);
    mtmd_input_chunks_free(chunks);
    mtmd_bitmap_free(media.bitmap);
    if (eval_result != 0) {
        const std::string json = chat_json(false, requested_model, "libmtmd media/prompt evaluation failed", n_prompt, 0, 0, 0, 0, 0, 0.0, g_last_memory_mb, "model_load_failed");
        return utf8_to_jstring(env, json);
    }
    const auto prompt_eval_end = std::chrono::steady_clock::now();
    const long long prompt_eval_ms = elapsed_ms(prompt_eval_start, prompt_eval_end);

    const llama_vocab* vocab = llama_model_get_vocab(g_model);
    llama_sampler* sampler = llama_sampler_chain_init(llama_sampler_chain_default_params());
    llama_sampler_chain_add(sampler, llama_sampler_init_greedy());
    std::string generated;
    int32_t n_decode = 0;
    long long first_token_ms = 0;
    const int32_t capped_max_tokens = std::max(1, std::min(maxTokens, 128));
    const auto decode_start = std::chrono::steady_clock::now();
    bool cancelled = false;
    while (n_decode < capped_max_tokens) {
        if (g_cancel_requested.load(std::memory_order_acquire)) {
            cancelled = true;
            break;
        }
        const llama_token token = llama_sampler_sample(sampler, g_context, -1);
        if (llama_vocab_is_eog(vocab, token)) break;
        char piece[512];
        const int32_t n_piece = llama_token_to_piece(vocab, token, piece, sizeof(piece), 0, true);
        if (n_piece > 0) generated.append(piece, n_piece);
        // llama_sampler_sample() already calls llama_sampler_accept() in llama.cpp 2ed8d097+.
        n_decode += 1;
        if (n_decode == 1) first_token_ms = elapsed_ms(total_start, std::chrono::steady_clock::now());
        if (n_decode >= capped_max_tokens) break;
        llama_batch batch = llama_batch_get_one(const_cast<llama_token*>(&token), 1);
        if (llama_decode(g_context, batch) != 0) {
            llama_sampler_free(sampler);
            const std::string json = chat_json(false, requested_model, "llama.cpp multimodal token decode failed", n_prompt, n_decode, prompt_eval_ms, first_token_ms, 0, 0, 0.0, g_last_memory_mb, "model_load_failed");
            return utf8_to_jstring(env, json);
        }
    }
    const auto decode_end = std::chrono::steady_clock::now();
    llama_sampler_free(sampler);
    if (cancelled) generated = "cancelled";
    if (generated.empty() && !cancelled) generated = "llama.cpp generated an empty response";
    const long long decode_ms = elapsed_ms(decode_start, decode_end);
    const long long total_ms = elapsed_ms(total_start, decode_end);
    const double decode_tps = decode_ms > 0 ? static_cast<double>(n_decode) * 1000.0 / decode_ms : 0.0;
    g_last_prompt_eval_ms = prompt_eval_ms;
    g_last_first_token_ms = first_token_ms;
    g_last_decode_ms = decode_ms;
    g_last_total_ms = total_ms;
    g_last_decode_tokens_per_second = decode_tps;
    g_last_prompt_tokens = n_prompt;
    g_last_completion_tokens = n_decode;
    const std::string json = chat_json(!cancelled, requested_model, generated, n_prompt, n_decode, prompt_eval_ms, first_token_ms, decode_ms, total_ms, decode_tps, g_last_memory_mb, cancelled ? "cancelled" : "");
    return utf8_to_jstring(env, json);
#else
    return utf8_to_jstring(env, "{\"ok\":false,\"code\":\"model_load_failed\",\"message\":\"llama.cpp is unavailable\"}");
#endif
}

JNIEXPORT jstring JNICALL
Java_ai_mobilecore_runtime_RuntimeBridge_nativeLoadModel(
    JNIEnv* env,
    jobject /* this */,
    jstring modelPath,
    jint contextLength,
    jint threads
) {
    return load_model_impl(env, modelPath, contextLength, threads, -1);
}

JNIEXPORT jstring JNICALL
Java_ai_mobilecore_runtime_RuntimeBridge_nativeLoadModelWithGpu(
    JNIEnv* env,
    jobject /* this */,
    jstring modelPath,
    jint contextLength,
    jint threads,
    jint nGpuLayers
) {
    return load_model_impl(env, modelPath, contextLength, threads, nGpuLayers);
}

JNIEXPORT jstring JNICALL
Java_ai_mobilecore_runtime_RuntimeBridge_nativeChat(
    JNIEnv* env,
    jobject /* this */,
    jstring modelId,
    jstring prompt,
    jint maxTokens,
    jfloat temperature
) {
    return chat_impl(env, modelId, prompt, maxTokens, temperature, "");
}

JNIEXPORT jstring JNICALL
Java_ai_mobilecore_runtime_RuntimeBridge_nativeChatWithGrammar(
    JNIEnv* env,
    jobject /* this */,
    jstring modelId,
    jstring prompt,
    jint maxTokens,
    jfloat temperature,
    jstring grammar
) {
    return chat_impl(env, modelId, prompt, maxTokens, temperature, jstring_to_utf8(env, grammar));
}

JNIEXPORT jfloatArray JNICALL
Java_ai_mobilecore_runtime_RuntimeBridge_nativeEmbed(
    JNIEnv* env,
    jobject /* this */,
    jstring text
) {
#ifdef MOBILECORE_USE_LLAMA_CPP
    if (g_model == nullptr || g_context == nullptr || text == nullptr) {
        return nullptr;
    }
    const std::string input = jstring_to_utf8(env, text);
    if (input.empty()) {
        return nullptr;
    }

    const llama_vocab* vocab = llama_model_get_vocab(g_model);
    const int32_t n_prompt = -llama_tokenize(
        vocab,
        input.c_str(),
        static_cast<int32_t>(input.size()),
        nullptr,
        0,
        true,
        true
    );
    if (n_prompt <= 0) {
        return nullptr;
    }

    std::vector<llama_token> tokens(n_prompt);
    const int32_t tokenized = llama_tokenize(
        vocab,
        input.c_str(),
        static_cast<int32_t>(input.size()),
        tokens.data(),
        static_cast<int32_t>(tokens.size()),
        true,
        true
    );
    if (tokenized < 0) {
        return nullptr;
    }

    const uint32_t n_ctx = llama_n_ctx(g_context);
    if (static_cast<uint32_t>(tokens.size()) > n_ctx) {
        tokens.resize(n_ctx);
    }

    EmbeddingsGuard guard(g_context);
    llama_memory_clear(llama_get_memory(g_context), true);

    llama_batch batch = llama_batch_get_one(tokens.data(), static_cast<int32_t>(tokens.size()));
    const int32_t status = llama_model_has_encoder(g_model)
        ? llama_encode(g_context, batch)
        : llama_decode(g_context, batch);
    if (status != 0) {
        return nullptr;
    }

    const int32_t n_embd = llama_model_n_embd(g_model);
    if (n_embd <= 0) {
        return nullptr;
    }

    const float* raw_embd = llama_get_embeddings_seq(g_context, 0);
    if (raw_embd == nullptr) {
        raw_embd = llama_get_embeddings_ith(g_context, -1);
    }
    if (raw_embd == nullptr) {
        return nullptr;
    }

    std::vector<float> normalized(static_cast<size_t>(n_embd));
    double sum_sq = 0.0;
    for (int32_t i = 0; i < n_embd; ++i) {
        const float v = raw_embd[i];
        normalized[static_cast<size_t>(i)] = v;
        sum_sq += static_cast<double>(v) * static_cast<double>(v);
    }
    const double norm = std::sqrt(sum_sq);
    if (norm > 1e-12) {
        const float inv = static_cast<float>(1.0 / norm);
        for (float& v : normalized) {
            v *= inv;
        }
    }

    jfloatArray out = env->NewFloatArray(n_embd);
    if (out == nullptr) {
        return nullptr;
    }
    env->SetFloatArrayRegion(out, 0, n_embd, normalized.data());
    return out;
#else
    (void)env;
    (void)text;
    return nullptr;
#endif
}

JNIEXPORT void JNICALL
Java_ai_mobilecore_runtime_RuntimeBridge_nativeCancel(JNIEnv* /* env */, jobject /* this */) {
    g_cancel_requested.store(true, std::memory_order_release);
}

JNIEXPORT void JNICALL
Java_ai_mobilecore_runtime_RuntimeBridge_nativeUnload(JNIEnv* /* env */, jobject /* this */) {
#ifdef MOBILECORE_USE_LLAMA_CPP
    release_llama_state();
#else
    g_model_loaded = false;
    g_model_path.clear();
#endif
}

} // extern "C"
