package ai.mobilecore.runtime

import android.content.Context
import android.os.SystemClock
import android.util.Log
import org.json.JSONObject
import java.io.File

class MockRuntimeBackend(private val context: Context) : RuntimeBackend, MultimodalRuntimeBackend {
    private var activeModel: String? = null
    private var activeModelCanonicalPath: String? = null
    private var activeProjector: String? = null
    private var activeProjectorCanonicalPath: String? = null
    private var lastMetrics: RuntimeMetrics = RuntimeMetrics(
        activeModel = null,
        backend = "android-llama-cpp-stub"
    )

    override fun backendInfo(): BackendInfo {
        if (RuntimeBridge.isLibraryReady()) {
            val info = runCatching { JSONObject(RuntimeBridge.info()) }.getOrElse { JSONObject() }
            val accel = acceleratorName()
            return BackendInfo(
                id = info.optString("id", "android-llama-cpp-native"),
                platform = "android",
                engine = info.optString("backend", "llama.cpp"),
                modelFormats = listOf("gguf"),
                acceleration = listOf(accel),
                status = info.optString("status", "ready")
            )
        }

        return BackendInfo(
            id = "android-llama-cpp-stub",
            platform = "android",
            engine = "llama.cpp-stub",
            modelFormats = listOf("gguf"),
            acceleration = listOf("cpu"),
            status = "available"
        )
    }

    override fun acceleratorName(): String {
        if (!RuntimeBridge.isLibraryReady()) return "cpu"
        val accelJson = runCatching { JSONObject(RuntimeBridge.getAcceleratorInfo()) }.getOrNull()
        val fromAccel = accelJson?.optString("accelerator", "")?.trim().orEmpty()
        if (fromAccel.isNotEmpty()) return fromAccel
        val info = runCatching { JSONObject(RuntimeBridge.info()) }.getOrElse { JSONObject() }
        return info.optString("accelerator", "cpu").ifBlank { "cpu" }
    }

    override fun supportsToolCalling(): Boolean {
        if (!RuntimeBridge.isLibraryReady()) return false
        val info = runCatching { JSONObject(RuntimeBridge.info()) }.getOrElse { JSONObject() }
        return info.optBoolean("toolCalling", false) || info.optBoolean("grammarSupported", false)
    }

    override fun supportsStructuredOutputs(): Boolean {
        if (!RuntimeBridge.isLibraryReady()) return false
        val info = runCatching { JSONObject(RuntimeBridge.info()) }.getOrElse { JSONObject() }
        return info.optBoolean("grammarSupported", false) ||
            info.optBoolean("structuredOutputs", false) ||
            info.optBoolean("grammar", false)
    }

    override fun supportsEmbeddings(): Boolean {
        if (!RuntimeBridge.isLibraryReady()) return false
        val info = runCatching { JSONObject(RuntimeBridge.info()) }.getOrElse { JSONObject() }
        return info.optBoolean("embeddingsSupported", false) || info.optBoolean("embeddings", false)
    }

    override fun embed(inputs: List<String>, model: String): EmbeddingResult {
        if (!RuntimeBridge.isLibraryReady() || !isModelLoaded()) {
            throw UnsupportedOperationException("embeddings_not_supported")
        }
        val vectors = inputs.map { text ->
            val vec = RuntimeBridge.embed(text)
            if (vec.isEmpty()) {
                throw IllegalStateException("native embedding returned empty vector")
            }
            vec
        }
        val tokens = inputs.sumOf { (it.length + 3) / 4 }.coerceAtLeast(inputs.size)
        return EmbeddingResult(
            model = activeModel ?: model,
            embeddings = vectors,
            promptTokens = tokens,
            totalTokens = tokens
        )
    }

    override fun loadModel(modelPath: String, options: LoadOptions): LoadResult {
        val start = SystemClock.elapsedRealtime()
        activeModel = null
        activeModelCanonicalPath = null
        activeProjector = null
        activeProjectorCanonicalPath = null
        val nativeResult = JSONObject(
            RuntimeBridge.loadModel(modelPath, options.contextLength, options.threads, options.gpuLayers)
        )
        val candidateModel = nativeResult.optString(
            "modelId",
            modelPath.substringAfterLast('/')
                .substringBeforeLast(".gguf", missingDelimiterValue = modelPath.substringAfterLast('/'))
        )
        val ok = nativeResult.optBoolean("ok", RuntimeBridge.isLibraryReady())
        if (ok) {
            activeModel = candidateModel
            activeModelCanonicalPath = canonicalPath(modelPath)
            lastMetrics = lastMetrics.copy(
                activeModel = activeModel,
                backend = backendInfo().id,
                memoryPeakMb = nativeResult.optInt("memoryUsedMb", lastMetrics.memoryPeakMb)
            )
        }
        val elapsed = SystemClock.elapsedRealtime() - start

        return LoadResult(
            ok = ok,
            modelId = if (ok) candidateModel else activeModel ?: candidateModel,
            loadTimeMs = elapsed,
            memoryUsedMb = nativeResult.optLong("memoryUsedMb", 120)
        )
    }

    override fun unloadModel(): Boolean {
        val hadModel = activeModel != null
        RuntimeBridge.unload()
        activeModel = null
        activeModelCanonicalPath = null
        activeProjector = null
        activeProjectorCanonicalPath = null
        lastMetrics = RuntimeMetrics(activeModel = null, backend = backendInfo().id)
        return hadModel
    }

    override fun isModelLoaded(): Boolean = activeModel != null

    override fun activeModelPath(): String? = activeModelCanonicalPath

    override fun loadProjector(
        projectorPath: String,
        projectorId: String,
        threads: Int,
    ): Boolean {
        if (activeModel == null) return false
        val result = runCatching {
            JSONObject(
                RuntimeBridge.loadMtmdProjector(
                    projectorPath = projectorPath,
                    threads = threads,
                    imageMaxTokens = 256,
                ),
            )
        }.getOrNull()
        val ok = result?.optBoolean("ok", false) == true
        if (!ok) {
            Log.e(
                "MobileCoreRuntime",
                "projector_load_failed code=${result?.optString("code", "model_load_failed") ?: "model_load_failed"}",
            )
        }
        activeProjector = projectorId.takeIf { ok }
        activeProjectorCanonicalPath = canonicalPath(projectorPath).takeIf { ok }
        return ok
    }

    override fun multimodalStatus(): RuntimeMultimodalStatus {
        val projectorId = activeProjector ?: return RuntimeMultimodalStatus()
        val native = runCatching { JSONObject(RuntimeBridge.info()) }.getOrElse { JSONObject() }
        return RuntimeMultimodalStatus(
            projectorId = projectorId,
            projectorPath = activeProjectorCanonicalPath,
            imageInput = native.optBoolean("visionInput", false),
            audioInput = native.optBoolean("audioInput", false),
            audioSampleRateHz = native.optInt("audioSampleRate", 0),
        )
    }

    override fun chat(messages: List<ChatMessage>, options: ChatOptions): ChatResult {
        val prompt = messages.joinToString("\n") { "${it.role}: ${it.content}" }
        val startedAt = SystemClock.elapsedRealtime()
        val rawAnswer = if (RuntimeBridge.isLibraryReady()) {
            RuntimeBridge.chat(
                options.model,
                prompt,
                options.maxTokens,
                options.temperature,
                options.grammar,
            )
        } else {
            "Mock response: 这是当前 MobileCore 骨架返回的演示文本。你问的是「${messages.lastOrNull()?.content ?: ""}」。"
        }
        val elapsed = (SystemClock.elapsedRealtime() - startedAt).toInt()
        val result = parseNativeChatResult(rawAnswer, prompt, options, elapsed)

        lastMetrics = RuntimeMetrics(
            activeModel = activeModel ?: result.model,
            backend = backendInfo().id,
            promptEvalMs = result.promptEvalMs,
            firstTokenMs = result.firstTokenMs,
            decodeMs = result.decodeMs,
            totalMs = result.totalMs,
            decodeTokensPerSecond = result.decodeTokensPerSecond,
            memoryPeakMb = result.memoryPeakMb,
            promptTokens = result.promptTokens,
            completionTokens = result.completionTokens,
            totalTokens = result.totalTokens
        )
        return result
    }

    override fun streamChat(messages: List<ChatMessage>, options: ChatOptions): Sequence<ChatToken> {
        val result = chat(messages, options)
        return result.message.split(" ").withIndex().asSequence().map { (idx, word) ->
            ChatToken(index = idx, content = "$word ")
        }
    }

    override fun cancelInference(): Boolean = RuntimeBridge.cancel()

    override fun mediaChat(
        modelId: String,
        mediaPath: String,
        mediaType: String,
        prompt: String,
        maxTokens: Int,
    ): ChatResult {
        val startedAt = SystemClock.elapsedRealtime()
        val modality = when (mediaType) {
            RuntimeBridge.MtmdInputModality.IMAGE.wireName -> RuntimeBridge.MtmdInputModality.IMAGE
            RuntimeBridge.MtmdInputModality.AUDIO.wireName -> RuntimeBridge.MtmdInputModality.AUDIO
            else -> throw MultimodalRuntimeException("unsupported_modality")
        }
        val rawAnswer = RuntimeBridge.mediaChat(modelId, mediaPath, modality, prompt, maxTokens)
        val payload = runCatching { JSONObject(rawAnswer) }.getOrNull()
        if (payload != null && !payload.optBoolean("ok", true)) {
            val failureCode = payload.optString("code", "model_load_failed")
                .ifBlank { "model_load_failed" }
            val failureStage = when (payload.optString("message", "")) {
                "libmtmd failed to decode media" -> "decode"
                "libmtmd prompt tokenization failed" -> "tokenize"
                "libmtmd media/prompt evaluation failed" -> "evaluate"
                else -> "runtime"
            }
            Log.e(
                "MobileCoreRuntime",
                "media_chat_failed code=$failureCode stage=$failureStage modality=${modality.wireName}",
            )
            throw MultimodalRuntimeException(
                failureCode,
            )
        }
        val elapsed = (SystemClock.elapsedRealtime() - startedAt).toInt()
        val options = ChatOptions(model = modelId, maxTokens = maxTokens)
        val result = parseNativeChatResult(rawAnswer, prompt, options, elapsed)
        lastMetrics = RuntimeMetrics(
            activeModel = activeModel ?: result.model,
            backend = backendInfo().id,
            promptEvalMs = result.promptEvalMs,
            firstTokenMs = result.firstTokenMs,
            decodeMs = result.decodeMs,
            totalMs = result.totalMs,
            decodeTokensPerSecond = result.decodeTokensPerSecond,
            memoryPeakMb = result.memoryPeakMb,
            promptTokens = result.promptTokens,
            completionTokens = result.completionTokens,
            totalTokens = result.totalTokens,
        )
        return result
    }

    override fun metrics(): RuntimeMetrics {
        return lastMetrics.copy(activeModel = activeModel ?: lastMetrics.activeModel, backend = backendInfo().id)
    }

    fun describeModelList(): String = JSONObject().apply {
        put("backend", backendInfo().engine)
        put("modelDir", context.filesDir.absolutePath)
        put("status", if (isModelLoaded()) "loaded" else "idle")
    }.toString()

    private fun canonicalPath(path: String): String? {
        return runCatching { File(path).canonicalPath }.getOrNull()
    }

    private fun parseNativeChatResult(
        rawAnswer: String,
        prompt: String,
        options: ChatOptions,
        elapsedMs: Int
    ): ChatResult {
        val fallbackPromptTokens = prompt.length / 4
        val fallbackCompletionTokens = rawAnswer.length / 4
        if (!rawAnswer.trimStart().startsWith("{")) {
            return ChatResult(
                model = options.model,
                message = rawAnswer,
                finishReason = "stop",
                promptTokens = fallbackPromptTokens,
                completionTokens = fallbackCompletionTokens,
                totalTokens = fallbackPromptTokens + fallbackCompletionTokens,
                totalMs = elapsedMs
            )
        }

        return try {
            val payload = JSONObject(rawAnswer)
            val message = payload.optString("message", rawAnswer)
            val promptTokens = payload.optInt("promptTokens", fallbackPromptTokens)
            val completionTokens = payload.optInt("completionTokens", message.length / 4)
            val decodeMs = payload.optInt("decodeMs", 0)
            val nativeTps = payload.optDouble("decodeTokensPerSecond", 0.0)
            val computedTps = if (nativeTps > 0.0) {
                nativeTps
            } else if (decodeMs > 0) {
                completionTokens * 1000.0 / decodeMs
            } else {
                0.0
            }
            ChatResult(
                model = payload.optString("model", options.model),
                message = message,
                finishReason = if (payload.optBoolean("ok", true)) "stop" else "error",
                failureCode = payload.optString("code").ifBlank { null },
                promptTokens = promptTokens,
                completionTokens = completionTokens,
                totalTokens = payload.optInt("totalTokens", promptTokens + completionTokens),
                promptEvalMs = payload.optInt("promptEvalMs", 0),
                firstTokenMs = payload.optInt("firstTokenMs", 0),
                decodeMs = decodeMs,
                totalMs = payload.optInt("totalMs", elapsedMs),
                decodeTokensPerSecond = computedTps,
                memoryPeakMb = payload.optInt("memoryPeakMb", lastMetrics.memoryPeakMb)
            )
        } catch (_: Exception) {
            ChatResult(
                model = options.model,
                message = rawAnswer,
                finishReason = "stop",
                promptTokens = fallbackPromptTokens,
                completionTokens = fallbackCompletionTokens,
                totalTokens = fallbackPromptTokens + fallbackCompletionTokens,
                totalMs = elapsedMs
            )
        }
    }
}
