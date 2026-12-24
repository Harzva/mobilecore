#import "LlamaBridge.h"

#include "llama.h"

#include <mach/mach.h>
#include <os/proc.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <string>
#include <vector>

static NSString *JSONStringFromObject(id object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    if (data == nil) {
        return @"{}";
    }
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"{}";
}

static std::string UTF8String(NSString *value) {
    if (value == nil) {
        return "";
    }
    const char *utf8 = [value UTF8String];
    return utf8 == nullptr ? "" : utf8;
}

static NSString *NSStringFromStdString(const std::string &value) {
    return [[NSString alloc] initWithBytes:value.data()
                                    length:value.size()
                                  encoding:NSUTF8StringEncoding] ?: @"";
}

static NSString *ModelIdFromPath(NSString *path) {
    NSString *fileName = [[path lastPathComponent] stringByDeletingPathExtension];
    return fileName.length > 0 ? fileName : @"local-model";
}

static NSError *BridgeError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"ai.mobilecore.ios.llama"
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static long long ElapsedMs(std::chrono::steady_clock::time_point start,
                           std::chrono::steady_clock::time_point end) {
    return std::chrono::duration_cast<std::chrono::milliseconds>(end - start).count();
}

static long long ResidentMemoryMb(void) {
    mach_task_basic_info_data_t info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    kern_return_t status = task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count);
    if (status != KERN_SUCCESS) {
        return 0;
    }
    return static_cast<long long>(info.resident_size / (1024 * 1024));
}

static long long AvailableMemoryMb(void) {
#if !TARGET_OS_SIMULATOR
    return static_cast<long long>(os_proc_available_memory() / (1024 * 1024));
#else
    return static_cast<long long>([NSProcessInfo processInfo].physicalMemory / (1024 * 1024));
#endif
}

static NSString *FallbackPromptFromMessages(NSArray *messages) {
    NSMutableString *prompt = [NSMutableString string];
    for (NSDictionary *message in messages) {
        if (![message isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *role = message[@"role"];
        NSString *content = message[@"content"];
        if (![content isKindOfClass:[NSString class]] || content.length == 0) {
            continue;
        }

        if ([role isKindOfClass:[NSString class]] && role.length > 0) {
            [prompt appendFormat:@"%@: %@\n", role, content];
        } else {
            [prompt appendFormat:@"%@\n", content];
        }
    }

    if (prompt.length == 0) {
        return @"user: Hello\nassistant:";
    }
    [prompt appendString:@"assistant:"];
    return prompt;
}

static NSString *PromptFromMessages(NSArray *messages, const llama_model *model) {
    std::vector<std::string> roles;
    std::vector<std::string> contents;
    roles.reserve(messages.count);
    contents.reserve(messages.count);

    for (NSDictionary *message in messages) {
        if (![message isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *content = message[@"content"];
        if (![content isKindOfClass:[NSString class]] || content.length == 0) {
            continue;
        }
        NSString *role = [message[@"role"] isKindOfClass:[NSString class]]
            ? message[@"role"]
            : @"user";
        roles.push_back(UTF8String(role));
        contents.push_back(UTF8String(content));
    }

    if (contents.empty()) {
        return @"user: Hello\nassistant:";
    }

    std::vector<llama_chat_message> chat;
    chat.reserve(contents.size());
    size_t contentBytes = 0;
    for (size_t index = 0; index < contents.size(); ++index) {
        chat.push_back({roles[index].c_str(), contents[index].c_str()});
        contentBytes += roles[index].size() + contents[index].size();
    }

    const char *chatTemplate = llama_model_chat_template(model, nullptr);
    if (chatTemplate == nullptr) {
        return FallbackPromptFromMessages(messages);
    }

    std::vector<char> buffer(std::max<size_t>(1024, contentBytes * 2 + 256));
    int32_t promptBytes = llama_chat_apply_template(
        chatTemplate,
        chat.data(),
        chat.size(),
        true,
        buffer.data(),
        static_cast<int32_t>(buffer.size())
    );
    if (promptBytes < 0) {
        return FallbackPromptFromMessages(messages);
    }
    if (static_cast<size_t>(promptBytes) >= buffer.size()) {
        buffer.resize(static_cast<size_t>(promptBytes) + 1);
        promptBytes = llama_chat_apply_template(
            chatTemplate,
            chat.data(),
            chat.size(),
            true,
            buffer.data(),
            static_cast<int32_t>(buffer.size())
        );
    }
    if (promptBytes < 0) {
        return FallbackPromptFromMessages(messages);
    }

    return NSStringFromStdString(std::string(buffer.data(), static_cast<size_t>(promptBytes)));
}

static NSArray *MessagesFromJSON(NSString *messagesJSON) {
    NSData *data = [messagesJSON dataUsingEncoding:NSUTF8StringEncoding];
    if (data == nil) {
        return @[];
    }

    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [parsed isKindOfClass:[NSArray class]] ? parsed : @[];
}

static NSDictionary *OptionsFromJSON(NSString *optionsJSON) {
    NSData *data = [optionsJSON dataUsingEncoding:NSUTF8StringEncoding];
    if (data == nil) {
        return @{};
    }

    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [parsed isKindOfClass:[NSDictionary class]] ? parsed : @{};
}

static BOOL SystemInfoContains(NSString *needle) {
    const char *raw = llama_print_system_info();
    if (raw == nullptr) {
        return NO;
    }
    NSString *info = [NSString stringWithUTF8String:raw] ?: @"";
    return [info rangeOfString:needle options:NSCaseInsensitiveSearch].location != NSNotFound;
}

static void L2Normalize(std::vector<float> &vec) {
    double sumSq = 0.0;
    for (float v : vec) {
        sumSq += static_cast<double>(v) * static_cast<double>(v);
    }
    if (sumSq <= 1e-12) {
        return;
    }
    const float invNorm = static_cast<float>(1.0 / std::sqrt(sumSq));
    for (float &v : vec) {
        v *= invNorm;
    }
}

static BOOL EndsWithAnyStop(const std::string &generated,
                            const std::vector<std::string> &stops,
                            std::string &matchedStop) {
    for (const std::string &stop : stops) {
        if (stop.empty() || generated.size() < stop.size()) {
            continue;
        }
        if (generated.compare(generated.size() - stop.size(), stop.size(), stop) == 0) {
            matchedStop = stop;
            return YES;
        }
    }
    return NO;
}

@implementation LlamaBridge {
    NSString *_activeModelPath;
    NSString *_activeModelId;
    NSInteger _contextLength;
    NSInteger _activeGpuLayers;
    NSString *_activeAccelerator;
    NSInteger _embeddingDim;
    BOOL _backendInitialized;
    BOOL _metalAvailable;
    BOOL _accelerateAvailable;
    llama_model *_model;
    llama_context *_context;
    long long _lastPromptEvalMs;
    long long _lastFirstTokenMs;
    long long _lastDecodeMs;
    long long _lastTotalMs;
    double _lastDecodeTokensPerSecond;
    int32_t _lastPromptTokens;
    int32_t _lastCompletionTokens;
    long long _memoryPeakMb;
    std::atomic_bool _cancelRequested;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _activeModelId = @"none";
        _activeAccelerator = @"cpu";
        _activeGpuLayers = 0;
        _embeddingDim = 0;
        _cancelRequested.store(false);
    }
    return self;
}

- (void)dealloc {
    [self unloadModel];
    if (_backendInitialized) {
        llama_backend_free();
    }
}

- (void)ensureBackendInitialized {
    if (!_backendInitialized) {
        llama_backend_init();
        _backendInitialized = YES;
        _metalAvailable = llama_supports_gpu_offload() || SystemInfoContains(@"MTL") || SystemInfoContains(@"Metal");
        _accelerateAvailable = SystemInfoContains(@"ACCELERATE") || SystemInfoContains(@"BLAS");
        if (_metalAvailable) {
            _activeAccelerator = @"metal";
        } else if (_accelerateAvailable) {
            _activeAccelerator = @"accelerate";
        } else {
            _activeAccelerator = @"cpu";
        }
    }
}

- (NSString *)backendInfo {
    [self ensureBackendInitialized];
    NSString *mode = _activeAccelerator ?: @"cpu";
    if ([mode isEqualToString:@"metal"] && _model != nullptr && _activeGpuLayers == 0) {
        mode = _accelerateAvailable ? @"accelerate" : @"cpu";
    }
    return JSONStringFromObject(@{
        @"id": @"llama.cpp",
        @"name": @"llama.cpp",
        @"version": @"linked",
        @"mode": mode,
        @"accelerator": mode,
        @"metal_available": @(_metalAvailable),
        @"accelerate_available": @(_accelerateAvailable),
        @"gpu_layers": @(_activeGpuLayers),
        @"embedding_dim": @(_embeddingDim),
        @"status": @"linked",
        @"llama_linked": @YES,
        @"model_loaded": @(_model != nullptr && _context != nullptr),
        @"active_model": _activeModelId ?: @"none",
        @"active_model_path": _activeModelPath ?: @"",
        @"context_length": @(_contextLength),
        @"last_prompt_eval_ms": @(_lastPromptEvalMs),
        @"last_first_token_ms": @(_lastFirstTokenMs),
        @"last_decode_ms": @(_lastDecodeMs),
        @"last_total_ms": @(_lastTotalMs),
        @"last_decode_tokens_per_second": @(_lastDecodeTokensPerSecond),
        @"last_prompt_tokens": @(_lastPromptTokens),
        @"last_completion_tokens": @(_lastCompletionTokens),
        @"memory_peak_mb": @(_memoryPeakMb),
        @"resident_memory_mb": @(ResidentMemoryMb()),
        @"available_memory_mb": @(AvailableMemoryMb()),
        @"system_info": [NSString stringWithUTF8String:llama_print_system_info()] ?: @""
    });
}

- (BOOL)loadModelAtPath:(NSString *)path contextLength:(NSInteger)contextLength error:(NSError **)error {
    return [self loadModelAtPath:path contextLength:contextLength gpuLayers:-1 error:error];
}

- (BOOL)loadModelAtPath:(NSString *)path
          contextLength:(NSInteger)contextLength
              gpuLayers:(NSInteger)gpuLayers
                  error:(NSError **)error {
    @synchronized (self) {
        _cancelRequested.store(false);
        if (path.length == 0 || ![[NSFileManager defaultManager] fileExistsAtPath:path]) {
            if (error != nil) {
                *error = BridgeError(1001, @"GGUF model file does not exist.");
            }
            return NO;
        }

        [self ensureBackendInitialized];
        [self unloadModel];

        const auto startedAt = std::chrono::steady_clock::now();
        const std::string modelPath = UTF8String(path);
        const uint32_t nCtx = static_cast<uint32_t>(std::max<NSInteger>(128, contextLength));
        const int threadCount = static_cast<int>(std::max<NSInteger>(
            1,
            std::min<NSInteger>([NSProcessInfo processInfo].processorCount, 6)
        ));

        int32_t targetGpuLayers = 0;
        if (_metalAvailable && gpuLayers != 0) {
#if TARGET_OS_SIMULATOR
            // iOS Simulator's emulated Metal layer can produce inf in rms_norm under some kernels.
            // Use Accelerate/CPU when auto (-1) on Simulator; honor explicit positive gpuLayers.
            targetGpuLayers = gpuLayers > 0 ? static_cast<int32_t>(gpuLayers) : 0;
#else
            targetGpuLayers = gpuLayers < 0 ? 99 : static_cast<int32_t>(gpuLayers);
#endif
        }

        auto tryLoad = [&](int32_t nGpuLayers) -> BOOL {
            llama_model_params modelParams = llama_model_default_params();
            modelParams.n_gpu_layers = nGpuLayers;
            _model = llama_model_load_from_file(modelPath.c_str(), modelParams);
            if (_model == nullptr) {
                return NO;
            }

            llama_context_params contextParams = llama_context_default_params();
            contextParams.n_ctx = nCtx;
            contextParams.n_batch = std::min<uint32_t>(nCtx, 1024);
            contextParams.n_ubatch = std::min<uint32_t>(nCtx, 512);
            contextParams.n_threads = threadCount;
            contextParams.n_threads_batch = threadCount;

            _context = llama_init_from_model(_model, contextParams);
            if (_context == nullptr) {
                llama_model_free(_model);
                _model = nullptr;
                return NO;
            }
            return YES;
        };

        BOOL loaded = tryLoad(targetGpuLayers);
        if (!loaded && targetGpuLayers > 0) {
            // Safe fallback to CPU/Accelerate if Metal offload fails.
            targetGpuLayers = 0;
            loaded = tryLoad(0);
        }
        if (!loaded) {
            if (error != nil) {
                *error = BridgeError(1002, @"Failed to load GGUF model or initialize llama context.");
            }
            return NO;
        }

        _activeModelPath = [path copy];
        _activeModelId = ModelIdFromPath(path);
        _contextLength = contextLength;
        _activeGpuLayers = targetGpuLayers;
        _embeddingDim = llama_model_n_embd(_model);
        if (targetGpuLayers > 0 && _metalAvailable) {
            _activeAccelerator = @"metal";
        } else if (_accelerateAvailable) {
            _activeAccelerator = @"accelerate";
        } else {
            _activeAccelerator = @"cpu";
        }
        _memoryPeakMb = std::max<long long>(
            static_cast<long long>(llama_model_size(_model) / (1024 * 1024)),
            ResidentMemoryMb()
        );
        _lastTotalMs = ElapsedMs(startedAt, std::chrono::steady_clock::now());
        return YES;
    }
}

- (NSString *)chatWithMessagesJSON:(NSString *)messagesJSON optionsJSON:(NSString *)optionsJSON error:(NSError **)error {
    return [self chatWithMessagesJSON:messagesJSON optionsJSON:optionsJSON tokenHandler:nil error:error];
}

- (NSString *)chatWithMessagesJSON:(NSString *)messagesJSON
                        optionsJSON:(NSString *)optionsJSON
                       tokenHandler:(LlamaBridgeTokenHandler)tokenHandler
                              error:(NSError **)error {
    @synchronized (self) {
        if (_model == nullptr || _context == nullptr) {
            if (error != nil) {
                *error = BridgeError(2001, @"Load a GGUF model before calling chat.");
            }
            return @"{}";
        }

        NSDictionary *options = OptionsFromJSON(optionsJSON);
        NSArray *messages = MessagesFromJSON(messagesJSON);
        NSString *requestedModel = [options[@"model"] isKindOfClass:[NSString class]]
            ? options[@"model"]
            : (_activeModelId ?: @"local-model");
        NSString *prompt = PromptFromMessages(messages, _model);
        NSInteger requestedMaxTokens = [options[@"max_tokens"] respondsToSelector:@selector(integerValue)]
            ? [options[@"max_tokens"] integerValue]
            : 256;
        const int32_t maxTokens = static_cast<int32_t>(std::max<NSInteger>(1, std::min<NSInteger>(requestedMaxTokens, 2048)));
        const double temperature = [options[@"temperature"] respondsToSelector:@selector(doubleValue)]
            ? [options[@"temperature"] doubleValue]
            : 0.7;
        const double topP = [options[@"top_p"] respondsToSelector:@selector(doubleValue)]
            ? [options[@"top_p"] doubleValue]
            : 0.95;
        const int32_t topK = [options[@"top_k"] respondsToSelector:@selector(intValue)]
            ? [options[@"top_k"] intValue]
            : 40;
        NSString *grammarStr = [options[@"grammar"] isKindOfClass:[NSString class]] ? options[@"grammar"] : nil;

        std::vector<std::string> stopSequences;
        id stopObj = options[@"stop"];
        if ([stopObj isKindOfClass:[NSString class]] && [(NSString *)stopObj length] > 0) {
            stopSequences.push_back(UTF8String((NSString *)stopObj));
        } else if ([stopObj isKindOfClass:[NSArray class]]) {
            for (id item in (NSArray *)stopObj) {
                if ([item isKindOfClass:[NSString class]] && [(NSString *)item length] > 0) {
                    stopSequences.push_back(UTF8String((NSString *)item));
                }
            }
        }

        _cancelRequested.store(false);

        const auto totalStart = std::chrono::steady_clock::now();
        const llama_vocab *vocab = llama_model_get_vocab(_model);
        const std::string promptText = UTF8String(prompt);
        const int32_t promptTokenCount = -llama_tokenize(
            vocab,
            promptText.c_str(),
            static_cast<int32_t>(promptText.size()),
            nullptr,
            0,
            true,
            true
        );

        if (promptTokenCount <= 0) {
            if (error != nil) {
                *error = BridgeError(2002, @"llama_tokenize failed.");
            }
            return @"{}";
        }

        std::vector<llama_token> promptTokens(promptTokenCount);
        const int32_t tokenized = llama_tokenize(
            vocab,
            promptText.c_str(),
            static_cast<int32_t>(promptText.size()),
            promptTokens.data(),
            static_cast<int32_t>(promptTokens.size()),
            true,
            true
        );
        if (tokenized < 0) {
            if (error != nil) {
                *error = BridgeError(2003, @"Prompt tokenization overflowed.");
            }
            return @"{}";
        }

        llama_set_embeddings(_context, false);
        llama_memory_clear(llama_get_memory(_context), true);

        llama_sampler *sampler = llama_sampler_chain_init(llama_sampler_chain_default_params());
        if (grammarStr != nil && grammarStr.length > 0) {
            std::string grammar = UTF8String(grammarStr);
            llama_sampler *grammarSampler = llama_sampler_init_grammar(vocab, grammar.c_str(), "root");
            if (grammarSampler == nullptr) {
                llama_sampler_free(sampler);
                if (error != nil) {
                    *error = BridgeError(2010, @"Invalid GBNF grammar for structured output or tool calling.");
                }
                return @"{}";
            }
            llama_sampler_chain_add(sampler, grammarSampler);
        }

        if (temperature <= 0.001) {
            llama_sampler_chain_add(sampler, llama_sampler_init_greedy());
        } else {
            if (topK > 0) {
                llama_sampler_chain_add(sampler, llama_sampler_init_top_k(topK));
            }
            if (topP > 0.0 && topP < 1.0) {
                llama_sampler_chain_add(sampler, llama_sampler_init_top_p(static_cast<float>(topP), 1));
            }
            llama_sampler_chain_add(sampler, llama_sampler_init_temp(static_cast<float>(temperature)));
            llama_sampler_chain_add(sampler, llama_sampler_init_dist(LLAMA_DEFAULT_SEED));
        }

        llama_batch batch = llama_batch_get_one(promptTokens.data(), static_cast<int32_t>(promptTokens.size()));
        const auto promptEvalStart = std::chrono::steady_clock::now();
        if (llama_model_has_encoder(_model)) {
            if (llama_encode(_context, batch) != 0) {
                llama_sampler_free(sampler);
                if (error != nil) {
                    *error = BridgeError(2004, @"llama_encode failed.");
                }
                return @"{}";
            }

            llama_token decoderStartToken = llama_model_decoder_start_token(_model);
            if (decoderStartToken == LLAMA_TOKEN_NULL) {
                decoderStartToken = llama_vocab_bos(vocab);
            }
            batch = llama_batch_get_one(&decoderStartToken, 1);
            if (llama_decode(_context, batch) != 0) {
                llama_sampler_free(sampler);
                if (error != nil) {
                    *error = BridgeError(2005, @"llama_decode decoder start failed.");
                }
                return @"{}";
            }
        } else if (llama_decode(_context, batch) != 0) {
            llama_sampler_free(sampler);
            if (error != nil) {
                *error = BridgeError(2006, @"llama_decode prompt eval failed.");
            }
            return @"{}";
        }
        const auto promptEvalEnd = std::chrono::steady_clock::now();

        std::string generated;
        std::string pendingUTF8;
        std::string matchedStop;
        int32_t decodedTokens = 0;
        bool cancelled = false;
        bool stoppedByLength = false;
        bool stoppedBySequence = false;
        long long firstTokenMs = 0;
        const auto decodeStart = std::chrono::steady_clock::now();

        while (decodedTokens < maxTokens) {
            if (_cancelRequested.load()) {
                cancelled = true;
                break;
            }

            llama_token token = llama_sampler_sample(sampler, _context, -1);
            if (llama_vocab_is_eog(vocab, token)) {
                break;
            }

            std::vector<char> piece(256);
            int32_t pieceSize = llama_token_to_piece(vocab, token, piece.data(), static_cast<int32_t>(piece.size()), 0, true);
            if (pieceSize < 0) {
                piece.resize(static_cast<size_t>(-pieceSize));
                pieceSize = llama_token_to_piece(vocab, token, piece.data(), static_cast<int32_t>(piece.size()), 0, true);
            }
            if (pieceSize > 0) {
                generated.append(piece.data(), static_cast<size_t>(pieceSize));
                pendingUTF8.append(piece.data(), static_cast<size_t>(pieceSize));
            }

            batch = llama_batch_get_one(&token, 1);
            // llama_sampler_sample() already calls llama_sampler_accept(sampler, token).
            decodedTokens += 1;
            if (decodedTokens == 1) {
                firstTokenMs = ElapsedMs(totalStart, std::chrono::steady_clock::now());
            }

            if (!stopSequences.empty() && EndsWithAnyStop(generated, stopSequences, matchedStop)) {
                generated.resize(generated.size() - matchedStop.size());
                stoppedBySequence = true;
                break;
            }

            if (tokenHandler != nil && !pendingUTF8.empty()) {
                NSString *tokenText = NSStringFromStdString(pendingUTF8);
                if (tokenText.length > 0) {
                    pendingUTF8.clear();
                    if (!tokenHandler(tokenText, decodedTokens)) {
                        cancelled = true;
                        break;
                    }
                }
            }
            if (decodedTokens >= maxTokens) {
                stoppedByLength = true;
                break;
            }
            if (_cancelRequested.load()) {
                cancelled = true;
                break;
            }
            if (llama_decode(_context, batch) != 0) {
                llama_sampler_free(sampler);
                if (error != nil) {
                    *error = BridgeError(2007, @"llama_decode token step failed.");
                }
                return @"{}";
            }
        }

        if (!stoppedBySequence && tokenHandler != nil && !pendingUTF8.empty()) {
            NSString *tokenText = NSStringFromStdString(pendingUTF8);
            if (tokenText.length > 0) {
                tokenHandler(tokenText, decodedTokens);
            }
        }

        const auto decodeEnd = std::chrono::steady_clock::now();
        llama_sampler_free(sampler);
        _cancelRequested.store(false);

        const long long promptEvalMs = ElapsedMs(promptEvalStart, promptEvalEnd);
        const long long decodeMs = ElapsedMs(decodeStart, decodeEnd);
        const long long totalMs = ElapsedMs(totalStart, decodeEnd);
        const double decodeTokensPerSecond = decodeMs > 0
            ? static_cast<double>(decodedTokens) * 1000.0 / static_cast<double>(decodeMs)
            : 0.0;

        _lastPromptEvalMs = promptEvalMs;
        _lastFirstTokenMs = firstTokenMs;
        _lastDecodeMs = decodeMs;
        _lastTotalMs = totalMs;
        _lastDecodeTokensPerSecond = decodeTokensPerSecond;
        _lastPromptTokens = promptTokenCount;
        _lastCompletionTokens = decodedTokens;
        _memoryPeakMb = std::max<long long>(_memoryPeakMb, ResidentMemoryMb());

        return JSONStringFromObject(@{
            @"model": _activeModelId ?: requestedModel,
            @"message": NSStringFromStdString(generated),
            @"finish_reason": cancelled ? @"cancelled" : (stoppedByLength ? @"length" : @"stop"),
            @"prompt_tokens": @(promptTokenCount),
            @"completion_tokens": @(decodedTokens),
            @"prompt_eval_ms": @(promptEvalMs),
            @"first_token_ms": @(firstTokenMs),
            @"decode_ms": @(decodeMs),
            @"total_ms": @(totalMs),
            @"decode_tokens_per_second": @(decodeTokensPerSecond),
            @"memory_peak_mb": @(_memoryPeakMb),
            @"context_length": @(_contextLength),
            @"accelerator": _activeAccelerator ?: @"cpu",
            @"gpu_layers": @(_activeGpuLayers)
        });
    }
}

- (NSString *)embedText:(NSString *)text error:(NSError **)error {
    @synchronized (self) {
        if (_model == nullptr || _context == nullptr) {
            if (error != nil) {
                *error = BridgeError(3001, @"Load a GGUF model before requesting embeddings.");
            }
            return @"{}";
        }

        const std::string input = UTF8String(text);
        if (input.empty()) {
            if (error != nil) {
                *error = BridgeError(3002, @"Embedding input text must not be empty.");
            }
            return @"{}";
        }

        const llama_vocab *vocab = llama_model_get_vocab(_model);
        const int32_t tokenCount = -llama_tokenize(
            vocab,
            input.c_str(),
            static_cast<int32_t>(input.size()),
            nullptr,
            0,
            true,
            true
        );
        if (tokenCount <= 0) {
            if (error != nil) {
                *error = BridgeError(3003, @"Failed to tokenize embedding input.");
            }
            return @"{}";
        }

        std::vector<llama_token> tokens(tokenCount);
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
            if (error != nil) {
                *error = BridgeError(3004, @"Embedding tokenization overflowed.");
            }
            return @"{}";
        }

        const int32_t nCtx = static_cast<int32_t>(llama_n_ctx(_context));
        if (tokenCount > nCtx) {
            tokens.resize(static_cast<size_t>(nCtx));
        }

        llama_memory_clear(llama_get_memory(_context), true);
        llama_set_embeddings(_context, true);

        llama_batch batch = llama_batch_get_one(tokens.data(), static_cast<int32_t>(tokens.size()));
        int rc = 0;
        if (llama_model_has_encoder(_model) && !llama_model_has_decoder(_model)) {
            rc = llama_encode(_context, batch);
        } else {
            rc = llama_decode(_context, batch);
        }

        if (rc != 0) {
            llama_set_embeddings(_context, false);
            if (error != nil) {
                *error = BridgeError(3005, @"llama embedding evaluation failed.");
            }
            return @"{}";
        }

        const int32_t nEmbd = llama_model_n_embd(_model);
        const float *raw = llama_get_embeddings_seq(_context, 0);
        if (raw == nullptr) {
            raw = llama_get_embeddings_ith(_context, -1);
        }
        if (raw == nullptr) {
            raw = llama_get_embeddings(_context);
        }

        if (raw == nullptr || nEmbd <= 0) {
            llama_set_embeddings(_context, false);
            if (error != nil) {
                *error = BridgeError(3006, @"Model did not return embedding vectors.");
            }
            return @"{}";
        }

        std::vector<float> vec(raw, raw + nEmbd);
        L2Normalize(vec);
        llama_set_embeddings(_context, false);

        NSMutableArray<NSNumber *> *jsonVec = [NSMutableArray arrayWithCapacity:static_cast<NSUInteger>(nEmbd)];
        for (float v : vec) {
            [jsonVec addObject:@(std::isfinite(v) ? v : 0.0f)];
        }

        return JSONStringFromObject(@{
            @"model": _activeModelId ?: @"local-model",
            @"embedding": jsonVec,
            @"dimensions": @(nEmbd),
            @"prompt_tokens": @(static_cast<int32_t>(tokens.size()))
        });
    }
}

- (void)cancelCurrentOperation {
    _cancelRequested.store(true);
}

- (void)unloadModel {
    @synchronized (self) {
        _cancelRequested.store(true);
        if (_context != nullptr) {
            llama_free(_context);
            _context = nullptr;
        }
        if (_model != nullptr) {
            llama_model_free(_model);
            _model = nullptr;
        }
        _activeModelPath = nil;
        _activeModelId = @"none";
        _contextLength = 0;
        _activeGpuLayers = 0;
        _embeddingDim = 0;
        if (_metalAvailable) {
            _activeAccelerator = @"metal";
        } else if (_accelerateAvailable) {
            _activeAccelerator = @"accelerate";
        } else {
            _activeAccelerator = @"cpu";
        }
    }
}

@end
