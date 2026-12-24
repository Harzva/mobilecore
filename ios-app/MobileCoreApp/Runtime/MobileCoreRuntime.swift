import Foundation

struct BackendInfo: Equatable {
    var id: String
    var name: String
    var version: String
    var mode: String
    var accelerator: String = "cpu"
    var metalAvailable: Bool = false
    var accelerateAvailable: Bool = false
    var gpuLayers: Int = 0
    var embeddingDim: Int = 0
    var residentMemoryMb: Int = 0
    var availableMemoryMb: Int = 0
}

struct LoadOptions: Equatable {
    var contextLength: Int = 4096
    var threads: Int = 4
    var gpuLayers: Int = -1
}

struct LoadResult: Equatable {
    var ok: Bool
    var modelId: String
    var path: String
    var loadTimeMs: Int
    var memoryUsedMb: Int
    var backend: String
    var accelerator: String = "cpu"
    var gpuLayers: Int = 0
}

struct ChatMessage: Equatable {
    var role: String
    var content: String
}

struct ChatOptions: Equatable {
    var model: String
    var maxTokens: Int = 256
    var temperature: Double = 0.7
    var topP: Double = 0.95
    var topK: Int = 40
    var stream: Bool = false
    var grammar: String? = nil
    var stop: [String] = []
}

struct ChatResult: Equatable {
    var model: String
    var message: String
    var finishReason: String
    var promptTokens: Int
    var completionTokens: Int
    var promptEvalMs: Int
    var firstTokenMs: Int
    var decodeMs: Int
    var totalMs: Int
    var decodeTokensPerSecond: Double
    var memoryPeakMb: Int
    var accelerator: String = "cpu"
    var gpuLayers: Int = 0

    var totalTokens: Int {
        promptTokens + completionTokens
    }
}

struct EmbeddingResult: Equatable {
    var model: String
    var embedding: [Double]
    var dimensions: Int
    var promptTokens: Int
}

protocol MobileCoreRuntime {
    func backendInfo() -> BackendInfo
    func loadModel(path: String, options: LoadOptions) throws -> LoadResult
    func unloadModel()
    func isModelLoaded() -> Bool
    func chat(messages: [ChatMessage], options: ChatOptions) throws -> ChatResult
    func embed(text: String) throws -> EmbeddingResult
    func metrics() -> RuntimeMetrics
}
