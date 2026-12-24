import Foundation

final class LlamaRuntime: MobileCoreRuntime {
    typealias StreamTokenHandler = (String, Int) -> Bool

    private let bridge = LlamaBridge()
    private let stateLock = NSLock()
    private var loadedModelPathValue: String?
    private var metricsValue = RuntimeMetrics()

    var loadedModelPath: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return loadedModelPathValue
    }

    func backendInfo() -> BackendInfo {
        guard let data = bridge.backendInfo().data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return BackendInfo(id: "llama.cpp", name: "llama.cpp", version: "unknown", mode: "unavailable")
        }

        let accelerator = json["accelerator"] as? String ?? json["mode"] as? String ?? "cpu"
        return BackendInfo(
            id: json["id"] as? String ?? "llama.cpp",
            name: json["name"] as? String ?? "llama.cpp",
            version: json["version"] as? String ?? "unknown",
            mode: json["mode"] as? String ?? accelerator,
            accelerator: accelerator,
            metalAvailable: json["metal_available"] as? Bool ?? false,
            accelerateAvailable: json["accelerate_available"] as? Bool ?? false,
            gpuLayers: json["gpu_layers"] as? Int ?? 0,
            embeddingDim: json["embedding_dim"] as? Int ?? 0,
            residentMemoryMb: json["resident_memory_mb"] as? Int ?? 0,
            availableMemoryMb: json["available_memory_mb"] as? Int ?? 0
        )
    }

    func loadModel(path: String, options: LoadOptions) throws -> LoadResult {
        let startedAt = Date()
        try bridge.loadModel(
            atPath: path,
            contextLength: options.contextLength,
            gpuLayers: options.gpuLayers
        )

        let info = backendInfo()
        let result = LoadResult(
            ok: true,
            modelId: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
            path: path,
            loadTimeMs: max(1, Int(Date().timeIntervalSince(startedAt) * 1000)),
            memoryUsedMb: info.residentMemoryMb,
            backend: info.id,
            accelerator: info.accelerator,
            gpuLayers: info.gpuLayers
        )
        stateLock.lock()
        loadedModelPathValue = path
        metricsValue.activeModel = result.modelId
        metricsValue.backend = result.backend
        metricsValue.accelerator = info.accelerator
        metricsValue.gpuLayers = info.gpuLayers
        metricsValue.memoryPeakMb = max(metricsValue.memoryPeakMb, info.residentMemoryMb)
        stateLock.unlock()
        return result
    }

    func unloadModel() {
        bridge.unloadModel()
        let info = backendInfo()
        stateLock.lock()
        loadedModelPathValue = nil
        metricsValue.activeModel = "none"
        metricsValue.accelerator = info.accelerator
        metricsValue.gpuLayers = 0
        stateLock.unlock()
    }

    func isModelLoaded() -> Bool {
        loadedModelPath != nil
    }

    func chat(messages: [ChatMessage], options: ChatOptions) throws -> ChatResult {
        try chat(messages: messages, options: options, onToken: nil)
    }

    func chat(messages: [ChatMessage], options: ChatOptions, onToken: StreamTokenHandler?) throws -> ChatResult {
        let messagesJSON = try jsonString(
            messages.map { ["role": $0.role, "content": $0.content] }
        )
        var optionsDict: [String: Any] = [
            "model": options.model,
            "max_tokens": options.maxTokens,
            "temperature": options.temperature,
            "top_p": options.topP,
            "top_k": options.topK,
            "stream": options.stream
        ]
        if let grammar = options.grammar, !grammar.isEmpty {
            optionsDict["grammar"] = grammar
        }
        if !options.stop.isEmpty {
            optionsDict["stop"] = options.stop
        }
        let optionsJSON = try jsonString(optionsDict)

        var bridgeError: NSError?
        let responseJSON = bridge.chat(
            withMessagesJSON: messagesJSON,
            optionsJSON: optionsJSON,
            tokenHandler: onToken.map { handler in
                { tokenText, tokenIndex in
                    handler(tokenText, tokenIndex)
                }
            },
            error: &bridgeError
        )
        if let bridgeError {
            throw bridgeError
        }
        guard let data = responseJSON.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LlamaRuntimeError.invalidBridgeResponse
        }

        let info = backendInfo()
        let accelerator = json["accelerator"] as? String ?? info.accelerator
        let gpuLayers = json["gpu_layers"] as? Int ?? info.gpuLayers
        let result = ChatResult(
            model: json["model"] as? String ?? options.model,
            message: json["message"] as? String ?? "",
            finishReason: json["finish_reason"] as? String ?? "stop",
            promptTokens: json["prompt_tokens"] as? Int ?? 0,
            completionTokens: json["completion_tokens"] as? Int ?? 0,
            promptEvalMs: json["prompt_eval_ms"] as? Int ?? 0,
            firstTokenMs: json["first_token_ms"] as? Int ?? 0,
            decodeMs: json["decode_ms"] as? Int ?? 0,
            totalMs: json["total_ms"] as? Int ?? 0,
            decodeTokensPerSecond: json["decode_tokens_per_second"] as? Double ?? 0,
            memoryPeakMb: json["memory_peak_mb"] as? Int ?? 0,
            accelerator: accelerator,
            gpuLayers: gpuLayers
        )
        stateLock.lock()
        metricsValue = RuntimeMetrics(
            activeModel: result.model,
            backend: info.id,
            accelerator: accelerator,
            gpuLayers: gpuLayers,
            promptEvalMs: result.promptEvalMs,
            firstTokenMs: result.firstTokenMs,
            decodeMs: result.decodeMs,
            totalMs: result.totalMs,
            decodeTokensPerSecond: result.decodeTokensPerSecond,
            promptTokens: result.promptTokens,
            completionTokens: result.completionTokens,
            memoryPeakMb: result.memoryPeakMb
        )
        stateLock.unlock()
        return result
    }

    func embed(text: String) throws -> EmbeddingResult {
        var bridgeError: NSError?
        let responseJSON = bridge.embedText(text, error: &bridgeError)
        if let bridgeError {
            throw bridgeError
        }
        guard let data = responseJSON.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let numbers = json["embedding"] as? [NSNumber] else {
            throw LlamaRuntimeError.invalidBridgeResponse
        }

        let vector = numbers.map { $0.doubleValue }
        return EmbeddingResult(
            model: json["model"] as? String ?? metrics().activeModel,
            embedding: vector,
            dimensions: json["dimensions"] as? Int ?? vector.count,
            promptTokens: json["prompt_tokens"] as? Int ?? 0
        )
    }

    func cancelCurrentOperation() {
        bridge.cancelCurrentOperation()
    }

    func metrics() -> RuntimeMetrics {
        stateLock.lock()
        defer { stateLock.unlock() }
        return metricsValue
    }

    private func jsonString(_ object: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

enum LlamaRuntimeError: LocalizedError {
    case invalidBridgeResponse
    case loadFailed

    var errorDescription: String? {
        switch self {
        case .invalidBridgeResponse:
            return "Llama bridge returned invalid JSON."
        case .loadFailed:
            return "Failed to load GGUF model."
        }
    }
}
