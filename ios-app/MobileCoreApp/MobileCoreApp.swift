import SwiftUI
import UIKit

@main
struct MobileCoreiOSApp: App {
    @StateObject private var appState = MobileCoreAppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
        }
    }
}

enum MobileCoreOperation: Equatable {
    case idle
    case importing(String)
    case loading(String)
    case chatting(String)

    var isActive: Bool {
        self != .idle
    }

    var title: String {
        switch self {
        case .idle:
            return "Ready"
        case .importing:
            return "Importing model"
        case .loading:
            return "Loading model"
        case .chatting:
            return "Generating reply"
        }
    }

    var detail: String {
        switch self {
        case .idle:
            return "Local runtime is ready."
        case .importing(let fileName):
            return fileName
        case .loading(let modelId):
            return modelId
        case .chatting(let modelId):
            return modelId
        }
    }

    var systemImage: String {
        switch self {
        case .idle:
            return "checkmark.circle.fill"
        case .importing:
            return "square.and.arrow.down"
        case .loading:
            return "cpu"
        case .chatting:
            return "message.badge.waveform"
        }
    }
}

@MainActor
final class MobileCoreAppState: ObservableObject {
    private let modelManager = ModelManager()
    private let runtime = LlamaRuntime()
    private lazy var server = LocalAPIServer(runtime: runtime, modelManager: modelManager)
    private var chatTask: Task<Void, Never>?

    @Published var models: [ModelMetadata] = []
    @Published var defaultModelId: String?
    @Published var isServerRunning = false
    @Published var activeModel = "none"
    @Published var statusMessage = "Ready"
    @Published var lastReply = ""
    @Published var lastMetrics = RuntimeMetrics()
    @Published var backendInfo = BackendInfo(id: "llama.cpp", name: "llama.cpp", version: "linked", mode: "cpu")
    @Published var operation = MobileCoreOperation.idle
    @Published var isChatCancelling = false
    @Published var copiedToastVisible = false
    @Published var replyCopiedToastVisible = false

    let apiKey = "local"

    var apiURL: String {
        "http://127.0.0.1:8080"
    }

    var isBusy: Bool {
        operation.isActive
    }

    var canCancelChat: Bool {
        if case .chatting = operation {
            return true
        }
        return false
    }

    var modelDirectory: String {
        modelManager.modelsDirectory.path
    }

    var acceleratorLabel: String {
        switch backendInfo.accelerator.lowercased() {
        case "metal":
            return backendInfo.gpuLayers > 0 ? "Metal (\(backendInfo.gpuLayers)L)" : "Metal"
        case "accelerate":
            return "Accelerate"
        default:
            return "CPU"
        }
    }

    init() {
        refreshModels()
        lastMetrics = runtime.metrics()
        startServerIfRequestedOrAuto()
        runInferenceProbeIfRequested()
    }

    func refreshModels() {
        backendInfo = runtime.backendInfo()
        defaultModelId = modelManager.persistedDefaultModelId
        models = modelManager.scanModels(loadedPath: runtime.loadedModelPath)
        lastMetrics = runtime.metrics()
        activeModel = lastMetrics.activeModel
    }

    func setDefaultModel(_ model: ModelMetadata) {
        modelManager.setDefaultModel(id: model.id)
        refreshModels()
        statusMessage = "Default model set to \(model.id)"
    }

    func importModel(from url: URL) {
        guard begin(.importing(url.lastPathComponent)) else {
            return
        }

        let modelManager = self.modelManager
        Task {
            do {
                let model = try await Task.detached(priority: .userInitiated) {
                    try modelManager.importModel(from: url)
                }.value
                refreshModels()
                statusMessage = "Imported \(model.fileName)"
            } catch {
                statusMessage = error.localizedDescription
            }
            operation = .idle
        }
    }

    func deleteModel(_ model: ModelMetadata) {
        guard !isBusy else {
            statusMessage = "Wait for the current task to finish."
            return
        }
        do {
            try modelManager.deleteModel(model, loadedPath: runtime.loadedModelPath)
            refreshModels()
            statusMessage = "Deleted \(model.fileName)"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func loadModel(_ model: ModelMetadata) {
        guard begin(.loading(model.id)) else {
            return
        }

        let runtime = self.runtime
        let path = model.path
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try runtime.loadModel(path: path, options: LoadOptions())
                }.value
                refreshModels()
                statusMessage = "Loaded \(result.modelId) (\(result.accelerator))"
            } catch {
                statusMessage = error.localizedDescription
            }
            operation = .idle
        }
    }

    func loadDefaultModel() {
        guard let model = modelManager.defaultModel(loadedPath: runtime.loadedModelPath) else {
            statusMessage = "Import a GGUF model first."
            return
        }
        loadModel(model)
    }

    func unloadModel() {
        guard !isBusy else {
            statusMessage = "Wait for the current task to finish."
            return
        }
        runtime.unloadModel()
        refreshModels()
        statusMessage = "Model unloaded"
    }

    func startServer() {
        do {
            try server.start(port: 8080)
            isServerRunning = true
            statusMessage = "Local API running on \(apiURL)"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func stopServer() {
        server.stop()
        isServerRunning = false
        statusMessage = "Local API stopped"
    }

    func copyAPIConfig() {
        let modelId = activeModel == "none"
            ? modelManager.defaultModelId(loadedPath: runtime.loadedModelPath)
            : activeModel
        let snippet = """
        {
          "service": "mobilecore.local",
          "protocol_version": 2,
          "base_url": "\(apiURL)/v1",
          "api_key": "\(apiKey)",
          "model": "\(modelId)",
          "accelerator": "\(backendInfo.accelerator)",
          "curl_example": "curl -s \(apiURL)/v1/chat/completions -H 'Authorization: Bearer \(apiKey)' -H 'Content-Type: application/json' -d '{\"model\":\"\(modelId)\",\"messages\":[{\"role\":\"user\",\"content\":\"Hello\"}],\"stream\":true}'"
        }
        """
        UIPasteboard.general.string = snippet
        statusMessage = "Copied API config for \(modelId)"
        copiedToastVisible = true
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            copiedToastVisible = false
        }
    }

    func copyReply() {
        let text = lastReply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return
        }
        UIPasteboard.general.string = lastReply
        statusMessage = "Copied reply"
        replyCopiedToastVisible = true
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            replyCopiedToastVisible = false
        }
    }

    func runTestChat() {
        let metrics = runtime.metrics()
        let model = metrics.activeModel == "none"
            ? modelManager.defaultModelId(loadedPath: runtime.loadedModelPath)
            : metrics.activeModel

        guard begin(.chatting(model)) else {
            return
        }

        isChatCancelling = false
        lastReply = ""
        let runtime = self.runtime
        let onToken: LlamaRuntime.StreamTokenHandler = { [weak self] tokenText, _ in
            Task { @MainActor in
                self?.appendStreamToken(tokenText)
            }
            return true
        }

        chatTask = Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try runtime.chat(
                        messages: [ChatMessage(role: "user", content: "Hello from MobileCore iOS")],
                        options: ChatOptions(model: model, maxTokens: 64),
                        onToken: onToken
                    )
                }.value
                if lastReply.isEmpty || lastReply != result.message {
                    lastReply = result.message
                }
                refreshModels()
                statusMessage = result.finishReason == "cancelled" ? "Reply cancelled" : "Reply ready"
            } catch {
                statusMessage = error.localizedDescription
            }
            isChatCancelling = false
            operation = .idle
            chatTask = nil
        }
    }

    func cancelTestChat() {
        guard canCancelChat else {
            return
        }

        isChatCancelling = true
        statusMessage = "Cancelling reply"
        runtime.cancelCurrentOperation()
    }

    private func begin(_ nextOperation: MobileCoreOperation) -> Bool {
        guard !operation.isActive else {
            statusMessage = "Wait for the current task to finish."
            return false
        }

        isChatCancelling = false
        operation = nextOperation
        statusMessage = nextOperation.title
        return true
    }

    private func appendStreamToken(_ tokenText: String) {
        guard canCancelChat else {
            return
        }

        lastReply += tokenText
        if !isChatCancelling {
            statusMessage = "Streaming reply"
        }
    }

    private func startServerIfRequestedOrAuto() {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--tuima-auto-start-api") || arguments.contains("--mobilecore-auto-start-api") {
            startServer()
        }
    }

    private func runInferenceProbeIfRequested() {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--tuima-inference-probe") else {
            return
        }

        let marker = argumentValue(named: "--tuima-probe-marker", in: arguments) ?? "TUIMA_IOS_OK"
        let maxTokens = Int(argumentValue(named: "--tuima-probe-max-tokens", in: arguments) ?? "24") ?? 24
        let outputURL = modelManager.modelsDirectory
            .deletingLastPathComponent()
            .appendingPathComponent("qa", isDirectory: true)
            .appendingPathComponent("ios-inference-probe.json")
        let platform = Self.probePlatform
        let modelManager = self.modelManager
        let runtime = self.runtime

        statusMessage = "Running iOS inference probe"
        Task {
            let report: [String: Any]
            do {
                guard let model = modelManager.defaultModel(loadedPath: runtime.loadedModelPath) else {
                    throw InferenceProbeError.modelNotFound
                }

                report = try await Task.detached(priority: .userInitiated) {
                    let load = try runtime.loadModel(
                        path: model.path,
                        options: LoadOptions(contextLength: 512, threads: 4, gpuLayers: -1)
                    )
                    let result = try runtime.chat(
                        messages: [
                            ChatMessage(
                                role: "user",
                                content: "Reply with exactly \(marker) and nothing else."
                            )
                        ],
                        options: ChatOptions(
                            model: load.modelId,
                            maxTokens: max(1, min(maxTokens, 64)),
                            temperature: 0,
                            stream: false
                        )
                    )
                    let normalizedReply = result.message
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let markerMatched = normalizedReply == marker

                    return [
                        "schema_version": 2,
                        "valid": result.completionTokens > 0 && markerMatched,
                        "platform": platform,
                        "backend": runtime.backendInfo().id,
                        "backend_mode": runtime.backendInfo().mode,
                        "accelerator": load.accelerator,
                        "gpu_layers": load.gpuLayers,
                        "model_id": load.modelId,
                        "load_time_ms": load.loadTimeMs,
                        "prompt": "Reply with exactly <marker> and nothing else.",
                        "expected_marker": marker,
                        "marker_matched": markerMatched,
                        "reply": normalizedReply,
                        "finish_reason": result.finishReason,
                        "prompt_tokens": result.promptTokens,
                        "completion_tokens": result.completionTokens,
                        "first_token_ms": result.firstTokenMs,
                        "decode_ms": result.decodeMs,
                        "total_ms": result.totalMs,
                        "decode_tokens_per_second": result.decodeTokensPerSecond,
                        "memory_peak_mb": result.memoryPeakMb
                    ]
                }.value
                statusMessage = (report["valid"] as? Bool) == true
                    ? "iOS inference probe passed"
                    : "iOS inference probe failed"
            } catch {
                report = [
                    "schema_version": 2,
                    "valid": false,
                    "platform": platform,
                    "error": error.localizedDescription
                ]
                statusMessage = "iOS inference probe failed"
            }

            do {
                try FileManager.default.createDirectory(
                    at: outputURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let data = try JSONSerialization.data(
                    withJSONObject: report,
                    options: [.prettyPrinted, .sortedKeys]
                )
                try data.write(to: outputURL, options: .atomic)
            } catch {
                statusMessage = "Could not write inference probe report"
            }
            refreshModels()
        }
    }

    private func argumentValue(named name: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else {
            return nil
        }
        return arguments[index + 1]
    }

    private static var probePlatform: String {
#if targetEnvironment(simulator)
        "ios-simulator"
#else
        "ios-device"
#endif
    }
}

enum InferenceProbeError: LocalizedError {
    case modelNotFound

    var errorDescription: String? {
        switch self {
        case .modelNotFound:
            return "No GGUF model is available for the inference probe."
        }
    }
}
