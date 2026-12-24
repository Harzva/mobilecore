import Foundation

final class ModelManager {
    private static let defaultModelDefaultsKey = "ai.mobilecore.ios.defaultModelId"

    private let fileManager: FileManager
    private let userDefaults: UserDefaults
    let modelsDirectory: URL

    init(fileManager: FileManager = .default, userDefaults: UserDefaults = .standard) {
        self.fileManager = fileManager
        self.userDefaults = userDefaults
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.modelsDirectory = documents
            .appendingPathComponent("MobileCore", isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)
        try? fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
    }

    var persistedDefaultModelId: String? {
        userDefaults.string(forKey: Self.defaultModelDefaultsKey)
    }

    func setDefaultModel(id: String?) {
        let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            userDefaults.removeObject(forKey: Self.defaultModelDefaultsKey)
        } else {
            userDefaults.set(trimmed, forKey: Self.defaultModelDefaultsKey)
        }
    }

    func scanModels(loadedPath: String? = nil) -> [ModelMetadata] {
        let urls = (try? fileManager.contentsOfDirectory(
            at: modelsDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        let defaultId = persistedDefaultModelId
        return urls
            .filter { $0.pathExtension.lowercased() == "gguf" }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            .map { ModelMetadata.from(url: $0, loadedPath: loadedPath, defaultModelId: defaultId) }
    }

    func defaultModelId(loadedPath: String? = nil) -> String {
        let models = scanModels(loadedPath: loadedPath)
        if let preferredId = persistedDefaultModelId,
           let match = models.first(where: { $0.id == preferredId }) {
            return match.id
        }
        return models.first?.id ?? "local-model"
    }

    func defaultModel(loadedPath: String? = nil) -> ModelMetadata? {
        let models = scanModels(loadedPath: loadedPath)
        if let preferredId = persistedDefaultModelId,
           let match = models.first(where: { $0.id == preferredId }) {
            return match
        }
        return models.first
    }

    func firstAvailableModel(loadedPath: String? = nil) -> ModelMetadata? {
        defaultModel(loadedPath: loadedPath)
    }

    func model(id: String, loadedPath: String? = nil) -> ModelMetadata? {
        scanModels(loadedPath: loadedPath).first { $0.id == id }
    }

    func resolveConfinedModelURL(path: String) throws -> URL {
        let rootURL = modelsDirectory.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"

        let candidateURL = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        guard candidateURL.path.hasPrefix(rootPath) else {
            throw ModelManagerError.pathOutsideLibrary
        }
        guard candidateURL.pathExtension.lowercased() == "gguf" else {
            throw ModelManagerError.invalidExtension
        }
        return candidateURL
    }

    func importModel(from sourceURL: URL) throws -> ModelMetadata {
        guard sourceURL.pathExtension.lowercased() == "gguf" else {
            throw ModelManagerError.invalidExtension
        }

        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        try fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        let destination = uniqueDestination(for: sourceURL.lastPathComponent)
        try fileManager.copyItem(at: sourceURL, to: destination)
        let metadata = ModelMetadata.from(url: destination, loadedPath: nil, defaultModelId: persistedDefaultModelId)
        if persistedDefaultModelId == nil {
            setDefaultModel(id: metadata.id)
        }
        return metadata
    }

    func deleteModel(_ model: ModelMetadata, loadedPath: String?) throws {
        let targetURL = try resolveConfinedModelURL(path: model.path)
        if let loadedPath {
            let loadedURL = URL(fileURLWithPath: loadedPath).resolvingSymlinksInPath().standardizedFileURL
            if loadedURL.path == targetURL.path {
                throw ModelManagerError.modelCurrentlyLoaded
            }
        }
        guard fileManager.fileExists(atPath: targetURL.path) else {
            throw ModelManagerError.modelNotFound
        }
        try fileManager.removeItem(at: targetURL)
        if persistedDefaultModelId == model.id {
            setDefaultModel(id: scanModels(loadedPath: loadedPath).first?.id)
        }
    }

    func modelDirectories() -> [String] {
        [modelsDirectory.path]
    }

    private func uniqueDestination(for fileName: String) -> URL {
        let safeName = URL(fileURLWithPath: fileName).lastPathComponent
        let base = URL(fileURLWithPath: safeName).deletingPathExtension().lastPathComponent
        let ext = URL(fileURLWithPath: safeName).pathExtension
        var candidate = modelsDirectory.appendingPathComponent(safeName)
        var index = 2

        while fileManager.fileExists(atPath: candidate.path) {
            candidate = modelsDirectory.appendingPathComponent("\(base)-\(index).\(ext)")
            index += 1
        }

        return candidate
    }
}

enum ModelManagerError: LocalizedError {
    case invalidExtension
    case pathOutsideLibrary
    case modelCurrentlyLoaded
    case modelNotFound

    var errorDescription: String? {
        switch self {
        case .invalidExtension:
            return "Choose a .gguf model file."
        case .pathOutsideLibrary:
            return "Model path must remain inside the app model library."
        case .modelCurrentlyLoaded:
            return "Unload the active model before deleting it."
        case .modelNotFound:
            return "Model file was not found in the library."
        }
    }
}
