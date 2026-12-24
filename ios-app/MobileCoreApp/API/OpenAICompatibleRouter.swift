import Foundation

final class OpenAICompatibleRouter {
    private let runtime: LlamaRuntime
    private let modelManager: ModelManager
    private let apiKey: String
    private let startedAt = Date()
    private let counterLock = NSLock()
    private var requestsTotal = 0
    private var requestsFailed = 0

    init(runtime: LlamaRuntime, modelManager: ModelManager, apiKey: String = "local") {
        self.runtime = runtime
        self.modelManager = modelManager
        self.apiKey = apiKey
    }

    func route(_ request: HTTPRequest) -> HTTPResponsePayload {
        if request.method == "OPTIONS" {
            return .json(statusCode: 200, object: [:])
        }

        if request.path == "/health" && request.method == "GET" {
            return health()
        }

        guard hasAuth(request) else {
            recordRequest(failed: true)
            return .json(statusCode: 401, object: [
                "error": ["message": "unauthorized", "type": "authentication_error"]
            ])
        }

        switch (request.method, request.path) {
        case ("GET", "/v1/models"):
            recordRequest(failed: false)
            return models()
        case ("POST", "/v1/chat/completions"):
            let resp = chatCompletions(request)
            recordRequest(failed: resp.statusCode >= 400)
            return resp
        case ("POST", "/v1/embeddings"):
            let resp = embeddings(request)
            recordRequest(failed: resp.statusCode >= 400)
            return resp
        case ("GET", "/metrics"):
            recordRequest(failed: false)
            return metrics()
        case ("GET", "/mobilecore/models/dirs"):
            recordRequest(failed: false)
            return .json(statusCode: 200, object: ["dirs": modelManager.modelDirectories()])
        case ("POST", "/mobilecore/model/load"):
            let resp = loadModel(request)
            recordRequest(failed: resp.statusCode >= 400)
            return resp
        case ("POST", "/mobilecore/model/unload"):
            recordRequest(failed: false)
            return unloadModel()
        case ("POST", "/mobilecore/cancel"):
            recordRequest(failed: false)
            return cancelOperation()
        default:
            recordRequest(failed: true)
            return .json(statusCode: 404, object: [
                "error": ["message": "not found", "type": "invalid_request_error"]
            ])
        }
    }

    func isStreamingChatRequest(_ request: HTTPRequest) -> Bool {
        guard request.method == "POST", request.path == "/v1/chat/completions", hasAuth(request) else {
            return false
        }
        guard let body = try? parseJSONBody(request) else {
            return false
        }
        return (body["stream"] as? Bool) == true
    }

    func streamChatCompletions(
        _ request: HTTPRequest,
        sendChunk: @escaping (Data) -> Bool,
        finish: @escaping () -> Void
    ) {
        defer { finish() }

        guard hasAuth(request) else {
            recordRequest(failed: true)
            _ = sendChunk(sseEvent(["error": ["message": "unauthorized", "type": "authentication_error"]]))
            _ = sendChunk(Data("data: [DONE]\n\n".utf8))
            return
        }

        guard runtime.isModelLoaded() else {
            recordRequest(failed: true)
            _ = sendChunk(sseEvent(["error": ["message": "no model loaded", "type": "server_error"]]))
            _ = sendChunk(Data("data: [DONE]\n\n".utf8))
            return
        }

        do {
            let parsed = try parseChatRequest(request)
            let created = Int(Date().timeIntervalSince1970)
            let responseId = "chatcmpl-ios-\(UUID().uuidString.prefix(8).lowercased())"

            if parsed.toolsEnabled {
                // Buffer output when tools are enabled so we can emit valid OpenAI delta.tool_calls.
                let result = try runtime.chat(messages: parsed.messages, options: parsed.options)
                let toolCalls = ToolCallParser.parse(from: result.message)

                if !toolCalls.isEmpty {
                    let initialChunk: [String: Any] = [
                        "id": responseId,
                        "object": "chat.completion.chunk",
                        "created": created,
                        "model": result.model,
                        "choices": [[
                            "index": 0,
                            "delta": [
                                "role": "assistant",
                                "tool_calls": toolCalls.enumerated().map { idx, call in
                                    [
                                        "index": idx,
                                        "id": call.id,
                                        "type": "function",
                                        "function": [
                                            "name": call.name,
                                            "arguments": call.argumentsJSON
                                        ]
                                    ] as [String: Any]
                                }
                            ],
                            "finish_reason": NSNull()
                        ]]
                    ]
                    _ = sendChunk(sseEvent(initialChunk))

                    let doneChunk: [String: Any] = [
                        "id": responseId,
                        "object": "chat.completion.chunk",
                        "created": created,
                        "model": result.model,
                        "choices": [[
                            "index": 0,
                            "delta": [:],
                            "finish_reason": "tool_calls"
                        ]]
                    ]
                    _ = sendChunk(sseEvent(doneChunk))
                } else {
                    let contentChunk: [String: Any] = [
                        "id": responseId,
                        "object": "chat.completion.chunk",
                        "created": created,
                        "model": result.model,
                        "choices": [[
                            "index": 0,
                            "delta": [
                                "role": "assistant",
                                "content": result.message
                            ],
                            "finish_reason": NSNull()
                        ]]
                    ]
                    _ = sendChunk(sseEvent(contentChunk))

                    let doneChunk: [String: Any] = [
                        "id": responseId,
                        "object": "chat.completion.chunk",
                        "created": created,
                        "model": result.model,
                        "choices": [[
                            "index": 0,
                            "delta": [:],
                            "finish_reason": result.finishReason
                        ]]
                    ]
                    _ = sendChunk(sseEvent(doneChunk))
                }

                _ = sendChunk(Data("data: [DONE]\n\n".utf8))
                recordRequest(failed: false)
                return
            }

            // Role header chunk
            let roleChunk: [String: Any] = [
                "id": responseId,
                "object": "chat.completion.chunk",
                "created": created,
                "model": parsed.options.model,
                "choices": [[
                    "index": 0,
                    "delta": ["role": "assistant"],
                    "finish_reason": NSNull()
                ]]
            ]
            if !sendChunk(sseEvent(roleChunk)) {
                recordRequest(failed: true)
                return
            }

            let result = try runtime.chat(messages: parsed.messages, options: parsed.options) { tokenText, _ in
                let deltaChunk: [String: Any] = [
                    "id": responseId,
                    "object": "chat.completion.chunk",
                    "created": created,
                    "model": parsed.options.model,
                    "choices": [[
                        "index": 0,
                        "delta": ["content": tokenText],
                        "finish_reason": NSNull()
                    ]]
                ]
                return sendChunk(self.sseEvent(deltaChunk))
            }

            let info = runtime.backendInfo()
            let finalChunk: [String: Any] = [
                "id": responseId,
                "object": "chat.completion.chunk",
                "created": created,
                "model": result.model,
                "choices": [[
                    "index": 0,
                    "delta": [:],
                    "finish_reason": result.finishReason
                ]],
                "usage": [
                    "prompt_tokens": result.promptTokens,
                    "completion_tokens": result.completionTokens,
                    "total_tokens": result.totalTokens
                ],
                "mobilecore": [
                    "backend": info.id,
                    "accelerator": result.accelerator,
                    "gpu_layers": result.gpuLayers,
                    "first_token_ms": result.firstTokenMs,
                    "decode_tokens_per_second": result.decodeTokensPerSecond,
                    "total_ms": result.totalMs
                ]
            ]
            _ = sendChunk(sseEvent(finalChunk))
            _ = sendChunk(Data("data: [DONE]\n\n".utf8))
            recordRequest(failed: false)
        } catch {
            recordRequest(failed: true)
            _ = sendChunk(sseEvent(["error": ["message": error.localizedDescription, "type": "invalid_request_error"]]))
            _ = sendChunk(Data("data: [DONE]\n\n".utf8))
        }
    }

    private func hasAuth(_ request: HTTPRequest) -> Bool {
        request.headers["authorization"] == "Bearer \(apiKey)"
    }

    private func recordRequest(failed: Bool) {
        counterLock.lock()
        requestsTotal += 1
        if failed {
            requestsFailed += 1
        }
        counterLock.unlock()
    }

    private func requestCounts() -> (total: Int, failed: Int) {
        counterLock.lock()
        defer { counterLock.unlock() }
        return (requestsTotal, requestsFailed)
    }

    private func models() -> HTTPResponsePayload {
        let now = Int(Date().timeIntervalSince1970)
        let info = runtime.backendInfo()
        let models = modelManager.scanModels(loadedPath: runtime.loadedModelPath).map { model in
            [
                "id": model.id,
                "object": "model",
                "created": now,
                "owned_by": "mobilecore",
                "mobilecore": [
                    "path": model.path,
                    "format": model.format,
                    "backend": model.backend,
                    "accelerator": info.accelerator,
                    "quantization": model.quantization,
                    "context_length": model.contextLength,
                    "size_bytes": model.sizeBytes,
                    "loaded": model.loaded,
                    "default": model.isDefault,
                    "architecture": model.architecture,
                    "parameter_count_b": model.parameterCountB,
                    "parameter_label": model.parameterLabel,
                    "metadata_source": model.metadataSource
                ] as [String: Any]
            ] as [String: Any]
        }

        return .json(statusCode: 200, object: [
            "object": "list",
            "data": models
        ])
    }

    private func chatCompletions(_ request: HTTPRequest) -> HTTPResponsePayload {
        guard runtime.isModelLoaded() else {
            return .json(statusCode: 503, object: [
                "error": ["message": "no model loaded; load a GGUF model first", "type": "server_error"]
            ])
        }

        do {
            let parsed = try parseChatRequest(request)
            let result = try runtime.chat(messages: parsed.messages, options: parsed.options)
            let created = Int(Date().timeIntervalSince1970)
            let info = runtime.backendInfo()

            var messageDict: [String: Any] = ["role": "assistant"]
            var finishReason = result.finishReason
            if parsed.toolsEnabled {
                let toolCalls = ToolCallParser.parse(from: result.message)
                if !toolCalls.isEmpty {
                    messageDict["content"] = NSNull()
                    messageDict["tool_calls"] = toolCalls.map { call in
                        [
                            "id": call.id,
                            "type": "function",
                            "function": [
                                "name": call.name,
                                "arguments": call.argumentsJSON
                            ]
                        ] as [String: Any]
                    }
                    finishReason = "tool_calls"
                } else {
                    messageDict["content"] = result.message
                }
            } else {
                messageDict["content"] = result.message
            }

            return .json(statusCode: 200, object: [
                "id": "chatcmpl-ios-\(UUID().uuidString.prefix(8).lowercased())",
                "object": "chat.completion",
                "created": created,
                "model": result.model,
                "choices": [[
                    "index": 0,
                    "message": messageDict,
                    "finish_reason": finishReason
                ]],
                "usage": [
                    "prompt_tokens": result.promptTokens,
                    "completion_tokens": result.completionTokens,
                    "total_tokens": result.totalTokens
                ],
                "mobilecore": [
                    "backend": info.id,
                    "mode": info.mode,
                    "accelerator": result.accelerator,
                    "gpu_layers": result.gpuLayers,
                    "prompt_eval_ms": result.promptEvalMs,
                    "decode_tokens_per_second": result.decodeTokensPerSecond,
                    "first_token_ms": result.firstTokenMs,
                    "decode_ms": result.decodeMs,
                    "total_ms": result.totalMs,
                    "memory_peak_mb": result.memoryPeakMb
                ]
            ])
        } catch let error as RouterError {
            return .json(statusCode: error.httpStatusCode, object: [
                "error": ["message": error.localizedDescription, "type": "invalid_request_error"]
            ])
        } catch {
            return .json(statusCode: 400, object: [
                "error": ["message": error.localizedDescription, "type": "invalid_request_error"]
            ])
        }
    }

    private func embeddings(_ request: HTTPRequest) -> HTTPResponsePayload {
        guard runtime.isModelLoaded() else {
            return .json(statusCode: 503, object: [
                "error": ["message": "no model loaded; load a GGUF model first", "type": "server_error"]
            ])
        }

        do {
            let body = try parseJSONBody(request)
            let inputs: [String]
            if let single = body["input"] as? String {
                inputs = [single]
            } else if let array = body["input"] as? [Any] {
                var parsed: [String] = []
                for item in array {
                    guard let s = item as? String else {
                        throw RouterError.badRequest("embeddings 'input' array must contain only strings.")
                    }
                    parsed.append(s)
                }
                inputs = parsed
            } else {
                throw RouterError.badRequest("embeddings request must include string or string-array 'input'.")
            }

            guard !inputs.isEmpty, inputs.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw RouterError.badRequest("embeddings 'input' must not be empty.")
            }

            var dataItems: [[String: Any]] = []
            var totalPromptTokens = 0
            var resolvedModel = body["model"] as? String ?? runtime.metrics().activeModel

            for (index, text) in inputs.enumerated() {
                let result = try runtime.embed(text: text)
                resolvedModel = result.model
                totalPromptTokens += result.promptTokens
                dataItems.append([
                    "object": "embedding",
                    "index": index,
                    "embedding": result.embedding
                ])
            }

            return .json(statusCode: 200, object: [
                "object": "list",
                "data": dataItems,
                "model": resolvedModel,
                "usage": [
                    "prompt_tokens": totalPromptTokens,
                    "total_tokens": totalPromptTokens
                ]
            ])
        } catch let error as RouterError {
            return .json(statusCode: error.httpStatusCode, object: [
                "error": ["message": error.localizedDescription, "type": "invalid_request_error"]
            ])
        } catch {
            return .json(statusCode: 500, object: [
                "error": ["message": error.localizedDescription, "type": "server_error"]
            ])
        }
    }

    private func loadModel(_ request: HTTPRequest) -> HTTPResponsePayload {
        do {
            let body = try parseJSONBody(request)
            let contextLength = max(128, min(body["context_length"] as? Int ?? 4096, 32768))
            let gpuLayers = body["gpu_layers"] as? Int ?? -1

            let targetPath: String
            if let requestedPath = body["path"] as? String, !requestedPath.isEmpty {
                targetPath = try modelManager.resolveConfinedModelURL(path: requestedPath).path
            } else if let modelId = body["model_id"] as? String ?? body["model"] as? String, !modelId.isEmpty {
                guard let found = modelManager.model(id: modelId, loadedPath: runtime.loadedModelPath) else {
                    return .json(statusCode: 404, object: [
                        "error": ["message": "model '\(modelId)' not found", "type": "invalid_request_error"]
                    ])
                }
                targetPath = found.path
            } else {
                guard let defaultModel = modelManager.defaultModel(loadedPath: runtime.loadedModelPath) else {
                    return .json(statusCode: 404, object: [
                        "error": ["message": "no local GGUF models available", "type": "invalid_request_error"]
                    ])
                }
                targetPath = defaultModel.path
            }

            let result = try runtime.loadModel(
                path: targetPath,
                options: LoadOptions(contextLength: contextLength, threads: 4, gpuLayers: gpuLayers)
            )
            return .json(statusCode: 200, object: [
                "ok": result.ok,
                "model_id": result.modelId,
                "path": result.path,
                "load_time_ms": result.loadTimeMs,
                "memory_used_mb": result.memoryUsedMb,
                "backend": result.backend,
                "accelerator": result.accelerator,
                "gpu_layers": result.gpuLayers
            ])
        } catch let error as ModelManagerError {
            return .json(statusCode: 400, object: [
                "error": ["message": error.localizedDescription, "type": "invalid_request_error"]
            ])
        } catch let error as RouterError {
            return .json(statusCode: error.httpStatusCode, object: [
                "error": ["message": error.localizedDescription, "type": "invalid_request_error"]
            ])
        } catch {
            return .json(statusCode: 500, object: [
                "error": ["message": error.localizedDescription, "type": "server_error"]
            ])
        }
    }

    private func unloadModel() -> HTTPResponsePayload {
        runtime.unloadModel()
        return .json(statusCode: 200, object: [
            "ok": true,
            "model_loaded": false,
            "active_model": "none"
        ])
    }

    private func cancelOperation() -> HTTPResponsePayload {
        runtime.cancelCurrentOperation()
        return .json(statusCode: 200, object: [
            "ok": true,
            "cancelled": true
        ])
    }

    private func metrics() -> HTTPResponsePayload {
        let metrics = runtime.metrics()
        let info = runtime.backendInfo()
        let counts = requestCounts()
        let uptime = max(0, Int(Date().timeIntervalSince(startedAt)))
        return .json(statusCode: 200, object: [
            "active_model": metrics.activeModel,
            "backend": metrics.backend,
            "accelerator": info.accelerator,
            "gpu_layers": info.gpuLayers,
            "uptime_seconds": uptime,
            "requests_total": counts.total,
            "requests_failed": counts.failed,
            "last_prompt_eval_ms": metrics.promptEvalMs,
            "last_decode_tokens_per_second": metrics.decodeTokensPerSecond,
            "average_decode_tokens_per_second": metrics.decodeTokensPerSecond,
            "last_first_token_ms": metrics.firstTokenMs,
            "last_decode_ms": metrics.decodeMs,
            "last_total_ms": metrics.totalMs,
            "last_prompt_tokens": metrics.promptTokens,
            "last_completion_tokens": metrics.completionTokens,
            "last_total_tokens": metrics.totalTokens,
            "memory_peak_mb": metrics.memoryPeakMb,
            "resident_memory_mb": info.residentMemoryMb,
            "available_memory_mb": info.availableMemoryMb
        ])
    }

    private func health() -> HTTPResponsePayload {
        let info = runtime.backendInfo()
        let m = runtime.metrics()
        let counts = requestCounts()
        let uptime = max(0, Int(Date().timeIntervalSince(startedAt)))

        #if targetEnvironment(simulator)
        let platform = "ios-simulator"
        #else
        let platform = "ios-device"
        #endif

        return .json(statusCode: 200, object: [
            "status": "ok",
            "protocol_version": 2,
            "service_id": "mobilecore.local",
            "service": "mobilecore-ios",
            "version": "0.2.0",
            "platform": platform,
            "model_loaded": runtime.isModelLoaded(),
            "active_model": m.activeModel,
            "backend": info.id,
            "mode": info.mode,
            "accelerator": info.accelerator,
            "gpu_layers": info.gpuLayers,
            "metal_available": info.metalAvailable,
            "accelerate_available": info.accelerateAvailable,
            "capabilities": [
                "chat": true,
                "streaming": true,
                "sse": true,
                "tool_calling": true,
                "structured_outputs": true,
                "embeddings": true,
                "cancel": true,
                "model_management": true,
                "vlm_rerank_enabled": false
            ],
            "memory": [
                "peak_mb": m.memoryPeakMb,
                "resident_mb": info.residentMemoryMb,
                "available_mb": info.availableMemoryMb
            ],
            "metrics": [
                "uptime_seconds": uptime,
                "requests_total": counts.total,
                "requests_failed": counts.failed,
                "last_decode_tokens_per_second": m.decodeTokensPerSecond,
                "last_first_token_ms": m.firstTokenMs,
                "last_total_ms": m.totalMs
            ]
        ])
    }

    private struct ParsedChatRequest {
        var messages: [ChatMessage]
        var options: ChatOptions
        var toolsEnabled: Bool
    }

    private func parseChatRequest(_ request: HTTPRequest) throws -> ParsedChatRequest {
        let body = try parseJSONBody(request)
        let model = body["model"] as? String ?? modelManager.defaultModelId(loadedPath: runtime.loadedModelPath)
        let maxTokens = body["max_tokens"] as? Int ?? 256
        let temperature = (body["temperature"] as? NSNumber)?.doubleValue ?? 0.7
        let topP = (body["top_p"] as? NSNumber)?.doubleValue ?? 0.95
        let topK = body["top_k"] as? Int ?? 40
        let stream = body["stream"] as? Bool ?? false

        var stop: [String] = []
        if let singleStop = body["stop"] as? String, !singleStop.isEmpty {
            stop = [singleStop]
        } else if let stopArray = body["stop"] as? [String] {
            stop = stopArray.filter { !$0.isEmpty }
        }

        var messages = (body["messages"] as? [[String: Any]] ?? []).map {
            ChatMessage(
                role: $0["role"] as? String ?? "user",
                content: $0["content"] as? String ?? ""
            )
        }

        var grammar: String? = nil
        var toolsEnabled = false

        // Parse response_format (json_object / json_schema)
        if let responseFormat = body["response_format"] as? [String: Any],
           let type = responseFormat["type"] as? String {
            switch type {
            case "text":
                break
            case "json_object":
                grammar = JSONSchemaGBNFCompiler.genericObjectGrammar
            case "json_schema":
                guard let jsonSchemaWrapper = responseFormat["json_schema"] as? [String: Any],
                      let schema = jsonSchemaWrapper["schema"] as? [String: Any] else {
                    throw RouterError.badRequest("response_format json_schema requires json_schema.schema object.")
                }
                grammar = try JSONSchemaGBNFCompiler.compile(schema: schema)
            default:
                throw RouterError.badRequest("Unsupported response_format.type '\(type)'.")
            }
        }

        // Parse tools & tool_choice
        if let tools = body["tools"] as? [[String: Any]], !tools.isEmpty {
            let toolChoice = body["tool_choice"]
            var mode = "auto"
            var forcedName: String? = nil

            if let choiceStr = toolChoice as? String {
                switch choiceStr {
                case "none": mode = "none"
                case "auto": mode = "auto"
                case "required": mode = "required"
                default:
                    throw RouterError.badRequest("Unsupported tool_choice '\(choiceStr)'.")
                }
            } else if let choiceDict = toolChoice as? [String: Any] {
                if let fn = choiceDict["function"] as? [String: Any],
                   let name = fn["name"] as? String, !name.isEmpty {
                    mode = "named"
                    forcedName = name
                } else {
                    throw RouterError.badRequest("Invalid tool_choice object.")
                }
            }

            if mode != "none" {
                toolsEnabled = true
                let toolPrompt = ToolCallParser.formatSystemPrompt(tools: tools, forcedName: forcedName, required: mode == "required")
                messages.insert(ChatMessage(role: "system", content: toolPrompt), at: 0)
                if grammar == nil && (mode == "required" || mode == "named") {
                    grammar = ToolCallParser.toolCallGrammar(forcedName: forcedName)
                }
            }
        }

        return ParsedChatRequest(
            messages: messages,
            options: ChatOptions(
                model: model,
                maxTokens: maxTokens,
                temperature: temperature,
                topP: topP,
                topK: topK,
                stream: stream,
                grammar: grammar,
                stop: stop
            ),
            toolsEnabled: toolsEnabled
        )
    }

    private func parseJSONBody(_ request: HTTPRequest) throws -> [String: Any] {
        guard !request.body.isEmpty else {
            return [:]
        }
        let object = try JSONSerialization.jsonObject(with: request.body)
        guard let dict = object as? [String: Any] else {
            throw RouterError.invalidJSONBody
        }
        return dict
    }

    private func sseEvent(_ object: Any) -> Data {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
            ?? Data("{}".utf8)
        let json = String(data: data, encoding: .utf8) ?? "{}"
        return Data("data: \(json)\n\n".utf8)
    }
}

private struct ParsedToolCall {
    var id: String
    var name: String
    var argumentsJSON: String
}

private enum ToolCallParser {
    static func formatSystemPrompt(tools: [[String: Any]], forcedName: String?, required: Bool) -> String {
        let toolJSON = (try? JSONSerialization.data(withJSONObject: tools, options: []))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        if let forcedName {
            return "You must call the function \"\(forcedName)\". Respond ONLY with JSON: {\"name\":\"\(forcedName)\",\"arguments\":{...}}. Available tools: \(toolJSON)"
        }
        if required {
            return "You must call one of the available tools. Respond ONLY with JSON: {\"name\":\"<tool_name>\",\"arguments\":{...}}. Available tools: \(toolJSON)"
        }
        return "You have access to these tools: \(toolJSON). When calling a tool, respond ONLY with JSON: {\"name\":\"<tool_name>\",\"arguments\":{...}}."
    }

    static func toolCallGrammar(forcedName: String?) -> String {
        let nameRule: String
        if let forcedName {
            let escaped = forcedName.replacingOccurrences(of: "\"", with: "\\\"")
            nameRule = "\"\\\"\(escaped)\\\"\""
        } else {
            nameRule = "string"
        }
        return """
        root   ::= ws "{" ws "\\"name\\"" ws ":" ws \(nameRule) ws "," ws "\\"arguments\\"" ws ":" ws object ws "}" ws
        object ::= "{" ws ( string ":" ws value ("," ws string ":" ws value)* )? "}" ws
        value  ::= object | array | string | number | ("true" | "false" | "null") ws
        array  ::= "[" ws ( value ("," ws value)* )? "]" ws
        string ::= "\\"" ( [^"\\\\\\x7F\\x00-\\x1F] | "\\\\" (["\\\\/bfnrt] | "u" [0-9a-fA-F]{4}) )* "\\"" ws
        number ::= ("-"? ([0-9] | [1-9] [0-9]{0,15})) ("." [0-9]+)? ([eE] [-+]? [0-9]+)? ws
        ws     ::= | " " | "\\n" [ \\t]{0,20}
        """
    }

    static func parse(from rawText: String) -> [ParsedToolCall] {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var candidates: [String] = []
        if let start = trimmed.range(of: "<tool_call>"),
           let end = trimmed.range(of: "</tool_call>", range: start.upperBound..<trimmed.endIndex) {
            candidates.append(String(trimmed[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        candidates.append(trimmed)

        for candidate in candidates {
            guard let data = candidate.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            if let list = obj["tool_calls"] as? [[String: Any]] {
                let parsed = list.compactMap { parseSingle($0) }
                if !parsed.isEmpty { return parsed }
            }
            if let single = parseSingle(obj) {
                return [single]
            }
        }
        return []
    }

    private static func parseSingle(_ dict: [String: Any]) -> ParsedToolCall? {
        let name: String?
        let rawArgs: Any?
        if let fn = dict["function"] as? [String: Any] {
            name = fn["name"] as? String
            rawArgs = fn["arguments"]
        } else {
            name = dict["name"] as? String
            rawArgs = dict["arguments"]
        }
        guard let name, !name.isEmpty else { return nil }

        let argsJSON: String
        if let str = rawArgs as? String {
            argsJSON = str
        } else if let obj = rawArgs,
                  let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
                  let str = String(data: data, encoding: .utf8) {
            argsJSON = str
        } else {
            argsJSON = "{}"
        }

        return ParsedToolCall(
            id: "call_\(UUID().uuidString.prefix(8).lowercased())",
            name: name,
            argumentsJSON: argsJSON
        )
    }
}

private enum JSONSchemaGBNFCompiler {
    static let genericObjectGrammar = """
    root   ::= object
    object ::= "{" ws ( string ":" ws value ("," ws string ":" ws value)* )? "}" ws
    value  ::= object | array | string | number | ("true" | "false" | "null") ws
    array  ::= "[" ws ( value ("," ws value)* )? "]" ws
    string ::= "\\"" ( [^"\\\\\\x7F\\x00-\\x1F] | "\\\\" (["\\\\/bfnrt] | "u" [0-9a-fA-F]{4}) )* "\\"" ws
    number ::= ("-"? ([0-9] | [1-9] [0-9]{0,15})) ("." [0-9]+)? ([eE] [-+]? [0-9]+)? ws
    ws     ::= | " " | "\\n" [ \\t]{0,20}
    """

    static func compile(schema: [String: Any]) throws -> String {
        guard let type = schema["type"] as? String else {
            return genericObjectGrammar
        }
        if type == "object", let props = schema["properties"] as? [String: [String: Any]], !props.isEmpty {
            let keys = props.keys.sorted()
            var rules: [String] = []
            var pairs: [String] = []
            for (idx, key) in keys.enumerated() {
                let ruleName = "prop\(idx)"
                let propType = props[key]?["type"] as? String ?? "string"
                rules.append("\(ruleName) ::= \(gbnfRule(for: propType))")
                let escapedKey = key.replacingOccurrences(of: "\"", with: "\\\"")
                pairs.append("\"\\\"\(escapedKey)\\\"\" ws \":\" ws \(ruleName)")
            }
            let body = pairs.joined(separator: " \",\" ws ")
            return """
            root   ::= "{" ws \(body) "}" ws
            \(rules.joined(separator: "\n"))
            object ::= "{" ws ( string ":" ws value ("," ws string ":" ws value)* )? "}" ws
            value  ::= object | array | string | number | ("true" | "false" | "null") ws
            array  ::= "[" ws ( value ("," ws value)* )? "]" ws
            string ::= "\\"" ( [^"\\\\\\x7F\\x00-\\x1F] | "\\\\" (["\\\\/bfnrt] | "u" [0-9a-fA-F]{4}) )* "\\"" ws
            number ::= ("-"? ([0-9] | [1-9] [0-9]{0,15})) ("." [0-9]+)? ([eE] [-+]? [0-9]+)? ws
            ws     ::= | " " | "\\n" [ \\t]{0,20}
            """
        }
        return genericObjectGrammar
    }

    private static func gbnfRule(for jsonType: String) -> String {
        switch jsonType {
        case "string": return "string"
        case "number", "integer": return "number"
        case "boolean": return "(\"true\" | \"false\") ws"
        case "array": return "array"
        case "object": return "object"
        case "null": return "\"null\" ws"
        default: return "value"
        }
    }
}

enum RouterError: LocalizedError {
    case invalidJSONBody
    case badRequest(String)

    var httpStatusCode: Int {
        400
    }

    var errorDescription: String? {
        switch self {
        case .invalidJSONBody:
            return "Request body must be a JSON object."
        case .badRequest(let message):
            return message
        }
    }
}

struct HTTPResponsePayload {
    var statusCode: Int
    var reason: String
    var body: Data
    var headers: [String: String]

    static func json(statusCode: Int, object: Any) -> HTTPResponsePayload {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]))
            ?? Data("{}".utf8)
        return HTTPResponsePayload(
            statusCode: statusCode,
            reason: reasonPhrase(for: statusCode),
            body: data,
            headers: ["Content-Type": "application/json; charset=utf-8"]
        )
    }

    private static func reasonPhrase(for statusCode: Int) -> String {
        switch statusCode {
        case 200:
            return "OK"
        case 400:
            return "Bad Request"
        case 401:
            return "Unauthorized"
        case 404:
            return "Not Found"
        case 409:
            return "Conflict"
        case 500:
            return "Internal Server Error"
        case 503:
            return "Service Unavailable"
        default:
            return "OK"
        }
    }
}
