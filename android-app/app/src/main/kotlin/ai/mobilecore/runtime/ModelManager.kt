package ai.mobilecore.runtime

import android.content.Context
import java.io.File

interface DefaultModelStore {
    fun getDefaultModelId(): String?
    fun setDefaultModelId(modelId: String?)
}

class InMemoryDefaultModelStore(
    private var defaultModelId: String? = null,
) : DefaultModelStore {
    override fun getDefaultModelId(): String? = defaultModelId

    override fun setDefaultModelId(modelId: String?) {
        defaultModelId = modelId?.trim()?.takeIf { it.isNotEmpty() }
    }
}

class SharedPreferencesDefaultModelStore(context: Context) : DefaultModelStore {
    private val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    override fun getDefaultModelId(): String? =
        prefs.getString(KEY_DEFAULT_MODEL_ID, null)?.trim()?.takeIf { it.isNotEmpty() }

    override fun setDefaultModelId(modelId: String?) {
        val normalized = modelId?.trim()?.takeIf { it.isNotEmpty() }
        prefs.edit().apply {
            if (normalized == null) remove(KEY_DEFAULT_MODEL_ID) else putString(KEY_DEFAULT_MODEL_ID, normalized)
        }.apply()
    }

    companion object {
        const val PREFS_NAME = "mobilecore_model_prefs"
        const val KEY_DEFAULT_MODEL_ID = "default_model_id"
    }
}

data class SafeDeleteCheck(
    val allowed: Boolean,
    val code: String,
    val message: String,
    val resolvedFile: File? = null,
    val reclaimableBytes: Long = 0L,
)

data class SafeDeleteResult(
    val ok: Boolean,
    val code: String,
    val message: String,
    val deletedPath: String? = null,
    val reclaimedBytes: Long = 0L,
)

class ModelManager internal constructor(
    private val backend: RuntimeBackend,
    private val internalModelDir: File,
    private val externalModelDir: File?,
    private val defaultModelStore: DefaultModelStore = InMemoryDefaultModelStore(),
) {
    constructor(backend: RuntimeBackend, context: Context) : this(
        backend = backend,
        internalModelDir = File(context.filesDir, "models").apply { mkdirs() },
        externalModelDir = context.getExternalFilesDir("models")?.apply { mkdirs() },
        defaultModelStore = SharedPreferencesDefaultModelStore(context),
    )

    fun scanModels(): List<RuntimeModel> {
        val discovered = modelDirectories()
            .flatMap { dir ->
                dir.listFiles { file ->
                    file.isFile &&
                        file.extension.lowercase() == "gguf" &&
                        !file.name.startsWith("mmproj-", ignoreCase = true)
                }?.toList() ?: emptyList()
            }
            .distinctBy { it.absolutePath }

        val list = discovered.map { file ->
            val metadata = GgufMetadataReader.read(file)
            val id = file.nameWithoutExtension
            RuntimeModel(
                id = id,
                path = file.absolutePath,
                format = "gguf",
                backend = "llama.cpp",
                quantization = metadata.quantization,
                contextLength = metadata.contextLength,
                sizeBytes = file.length(),
                loaded = isExactPathLoaded(file.absolutePath),
                architecture = metadata.architecture,
                parameterCountB = metadata.parameterCountB,
                parameterLabel = metadata.parameterLabel,
                metadataSource = metadata.source
            )
        }

        return if (list.isNotEmpty()) {
            list
        } else {
            listOf(
                RuntimeModel(
                    id = "local-model",
                    path = File(externalModelDir ?: internalModelDir, "local-model.gguf").absolutePath,
                    format = "gguf",
                    backend = "llama.cpp",
                    quantization = "Q4_K_M",
                    contextLength = 4096,
                    sizeBytes = 0,
                    loaded = false,
                    architecture = "unknown",
                    parameterLabel = null,
                    metadataSource = "placeholder"
                )
            )
        }
    }

    fun scanProjectors(): List<RuntimeProjector> {
        return modelDirectories()
            .flatMap { dir ->
                dir.listFiles { file ->
                    file.isFile &&
                        file.extension.lowercase() == "gguf" &&
                        file.name.startsWith("mmproj-", ignoreCase = true)
                }?.toList() ?: emptyList()
            }
            .distinctBy { it.absolutePath }
            .map { file ->
                RuntimeProjector(
                    id = file.nameWithoutExtension,
                    path = file.absolutePath,
                    sizeBytes = file.length(),
                    modelFamily = pairingKey(file.nameWithoutExtension, projector = true),
                )
            }
    }

    fun defaultModelId(): String {
        val stored = defaultModelStore.getDefaultModelId()
        if (stored != null && isSafeModelId(stored) && modelById(stored) != null) {
            return modelById(stored)!!.id
        }
        return firstAvailableModel()?.id ?: "local-model"
    }

    fun rawDefaultModelId(): String? = defaultModelStore.getDefaultModelId()

    fun isDefaultModel(modelId: String): Boolean {
        val normalized = modelId.trim()
        if (!isSafeModelId(normalized)) return false
        return defaultModelId().equals(normalized, ignoreCase = true)
    }

    fun setDefaultModelId(modelId: String): Boolean {
        val normalized = modelId.trim()
        if (!isSafeModelId(normalized)) return false
        val target = modelById(normalized) ?: return false
        defaultModelStore.setDefaultModelId(target.id)
        return true
    }

    fun clearDefaultModelId() {
        defaultModelStore.setDefaultModelId(null)
    }

    fun switchToModel(
        modelId: String,
        options: LoadOptions = LoadOptions(),
        setAsDefault: Boolean = true,
    ): LoadResult {
        val normalized = modelId.trim()
        if (!isSafeModelId(normalized)) {
            return LoadResult(ok = false, modelId = "invalid-model", loadTimeMs = 0L, memoryUsedMb = 0L)
        }
        val target = modelById(normalized)
            ?: return LoadResult(ok = false, modelId = normalized, loadTimeMs = 0L, memoryUsedMb = 0L)
        val result = loadModelFile(File(target.path), options)
        if (result.ok && setAsDefault) {
            defaultModelStore.setDefaultModelId(target.id)
        }
        return result
    }

    fun canDeleteModel(modelFile: File): SafeDeleteCheck {
        val rawPath = modelFile.path
        if (rawPath.isBlank()) {
            return SafeDeleteCheck(
                allowed = false,
                code = "invalid_model",
                message = "模型路径为空",
            )
        }
        val allowedRoots = modelDirectories().mapNotNull { runCatching { it.canonicalFile }.getOrNull() }
        val resolved = runCatching { modelFile.canonicalFile }.getOrNull()
            ?: return SafeDeleteCheck(
                allowed = false,
                code = "invalid_model",
                message = "无法解析模型文件路径",
            )
        val withinAllowedRoot = allowedRoots.any { root ->
            resolved.path.startsWith(root.path + File.separator)
        }
        if (!withinAllowedRoot) {
            return SafeDeleteCheck(
                allowed = false,
                code = "path_outside_root",
                message = "拒绝删除应用模型目录之外的文件",
            )
        }
        if (!resolved.exists()) {
            return SafeDeleteCheck(
                allowed = false,
                code = "not_found",
                message = "模型文件不存在",
            )
        }
        if (!resolved.isFile || !resolved.extension.equals("gguf", ignoreCase = true)) {
            return SafeDeleteCheck(
                allowed = false,
                code = "invalid_model",
                message = "仅允许删除模型目录中的 .gguf 文件",
            )
        }
        if (isExactPathLoaded(resolved.absolutePath)) {
            return SafeDeleteCheck(
                allowed = false,
                code = "model_loaded",
                message = "模型当前正在运行中，请先卸载后再删除",
                resolvedFile = resolved,
                reclaimableBytes = resolved.length(),
            )
        }
        return SafeDeleteCheck(
            allowed = true,
            code = "ok",
            message = "可安全删除",
            resolvedFile = resolved,
            reclaimableBytes = resolved.length(),
        )
    }

    fun deleteModelFile(modelFile: File): SafeDeleteResult {
        val check = canDeleteModel(modelFile)
        if (!check.allowed || check.resolvedFile == null) {
            return SafeDeleteResult(
                ok = false,
                code = check.code,
                message = check.message,
                reclaimedBytes = 0L,
            )
        }
        val target = check.resolvedFile
        val expectedBytes = target.length()
        val deletedId = target.nameWithoutExtension
        val deleted = runCatching { target.delete() }.getOrDefault(false)
        if (!deleted) {
            return SafeDeleteResult(
                ok = false,
                code = "delete_failed",
                message = "删除模型文件失败",
                reclaimedBytes = 0L,
            )
        }
        val storedDefault = defaultModelStore.getDefaultModelId()
        if (storedDefault != null && storedDefault.equals(deletedId, ignoreCase = true)) {
            defaultModelStore.setDefaultModelId(null)
        }
        return SafeDeleteResult(
            ok = true,
            code = "deleted",
            message = "模型已安全删除",
            deletedPath = target.absolutePath,
            reclaimedBytes = expectedBytes,
        )
    }

    fun deleteModelById(modelId: String): SafeDeleteResult {
        val normalized = modelId.trim()
        if (!isSafeModelId(normalized)) {
            return SafeDeleteResult(
                ok = false,
                code = "invalid_model_id",
                message = "非法的模型标识，已拒绝删除",
            )
        }
        val model = modelById(normalized)
            ?: return SafeDeleteResult(
                ok = false,
                code = "not_found",
                message = "未找到对应模型文件",
            )
        return deleteModelFile(File(model.path))
    }

    fun firstAvailableModel(): RuntimeModel? {
        return scanModels().firstOrNull { it.sizeBytes > 0 }
    }

    /**
     * Loads only a real GGUF contained by an app-owned model directory. The caller may pass a
     * path discovered by the trusted installer, but path containment is still checked here at the
     * runtime boundary.
     */
    fun loadModelFile(modelFile: File, options: LoadOptions = LoadOptions()): LoadResult {
        val resolved = runCatching { modelFile.canonicalFile }.getOrNull()
        val allowedRoots = modelDirectories().mapNotNull { runCatching { it.canonicalFile }.getOrNull() }
        val allowed = resolved != null &&
            resolved.isFile &&
            resolved.extension.equals("gguf", ignoreCase = true) &&
            !resolved.name.startsWith("mmproj-", ignoreCase = true) &&
            allowedRoots.any { root ->
                resolved.path.startsWith(root.path + File.separator)
            }
        return if (allowed) {
            backend.loadModel(requireNotNull(resolved).absolutePath, options)
        } else {
            LoadResult(
                ok = false,
                modelId = "invalid-model",
                loadTimeMs = 0L,
                memoryUsedMb = 0L,
            )
        }
    }

    fun unloadModel(): Boolean = backend.unloadModel()

    /** Process-local canonical identity. It must not be serialized by public API handlers. */
    fun activeModelPath(): String? {
        if (!backend.isModelLoaded()) return null
        return canonicalPath(backend.activeModelPath())
    }

    fun isExactPathLoaded(modelPath: String): Boolean {
        val activePath = activeModelPath() ?: return false
        val candidatePath = canonicalPath(modelPath) ?: return false
        return activePath == candidatePath
    }

    /** Resolves the loaded model only by its exact canonical artifact path. */
    fun activeModel(): RuntimeModel? {
        val path = activeModelPath() ?: return null
        return modelByPath(path)
    }

    /** Resolve a public model id without exposing or accepting a filesystem path. */
    fun modelById(modelId: String): RuntimeModel? {
        val normalized = modelId.trim()
        if (normalized.isEmpty()) return null
        return scanModels().filter { model ->
            model.sizeBytes > 0 && model.id.equals(normalized, ignoreCase = true)
        }.singleOrNull()
    }

    /** Exact path lookup used only after canonical containment has already been established. */
    fun modelByPath(modelPath: String?): RuntimeModel? {
        val normalized = canonicalPath(modelPath) ?: return null
        return scanModels().filter { model ->
            model.sizeBytes > 0 && canonicalPath(model.path) == normalized
        }.singleOrNull()
    }

    fun projectorById(projectorId: String): RuntimeProjector? {
        val normalized = projectorId.trim()
        if (normalized.isEmpty()) return null
        return scanProjectors().filter { projector ->
            projector.sizeBytes > 0 && projector.id.equals(normalized, ignoreCase = true)
        }.singleOrNull()
    }

    fun projectorByPath(projectorPath: String?): RuntimeProjector? {
        val normalized = canonicalPath(projectorPath) ?: return null
        return scanProjectors().filter { projector ->
            projector.sizeBytes > 0 && canonicalPath(projector.path) == normalized
        }.singleOrNull()
    }

    /**
     * Auto-pair only when exactly one same-directory projector has the same
     * normalized model family. Ambiguous projector sets require an explicit
     * public projector_id at the API boundary.
     */
    fun projectorForModel(modelId: String): RuntimeProjector? {
        val model = modelById(modelId) ?: return null
        val family = pairingKey(model.id, projector = false)
        val modelParent = File(model.path).parentFile?.absolutePath ?: return null
        return scanProjectors().filter { projector ->
            File(projector.path).parentFile?.absolutePath == modelParent &&
                projector.modelFamily == family
        }.singleOrNull()
    }

    fun isProjectorCompatible(modelId: String, projectorId: String): Boolean {
        val model = modelById(modelId) ?: return false
        val projector = projectorById(projectorId) ?: return false
        return File(model.path).parentFile?.absolutePath ==
            File(projector.path).parentFile?.absolutePath &&
            pairingKey(model.id, projector = false) == projector.modelFamily
    }

    fun modelDirectories(): List<File> {
        return listOfNotNull(internalModelDir, externalModelDir).distinctBy { canonicalPath(it.path) }
    }

    private fun canonicalPath(path: String?): String? {
        if (path.isNullOrBlank()) return null
        return runCatching { File(path).canonicalPath }.getOrNull()
    }

    private fun pairingKey(value: String, projector: Boolean): String {
        var normalized = value.removeSuffix(".gguf").lowercase()
        if (projector) normalized = normalized.removePrefix("mmproj-").removePrefix("mmproj_")
        normalized = normalized
            .replace("qwen_qwen", "qwen")
            .replace("qwen-qwen", "qwen")
            .replace(
                Regex("(?i)[-_.](?:q[2-8](?:_[a-z0-9]+)*|bf16|f16|fp16|fp32)$"),
                "",
            )
        return normalized.replace(Regex("[^a-z0-9.]+"), "-").trim('-')
    }

    companion object {
        fun isSafeModelId(modelId: String): Boolean {
            val normalized = modelId.trim()
            if (normalized.isEmpty()) return false
            if (normalized.contains('/') || normalized.contains('\\')) return false
            if (normalized.contains("..")) return false
            if (normalized.contains('\u0000')) return false
            return true
        }
    }
}
