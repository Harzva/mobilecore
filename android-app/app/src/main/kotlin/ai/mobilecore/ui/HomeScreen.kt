package ai.mobilecore.ui

import org.json.JSONObject

enum class StandardModelDownloadPhase {
    IDLE,
    DOWNLOADING,
    PAUSED,
    FAILED,
    COMPLETE
}

data class StandardModelDownloadUiModel(
    val phase: StandardModelDownloadPhase,
    val title: String,
    val progressPercent: Int,
    val progressLabel: String,
    val remainingLabel: String,
    val actionLabel: String,
    val actionEnabled: Boolean
)

object HomeScreenPresenter {
    fun standardModelDownload(
        phase: StandardModelDownloadPhase,
        bytesDownloaded: Long,
        totalBytes: Long,
        startedAtMs: Long,
        startedBytes: Long,
        nowMs: Long
    ): StandardModelDownloadUiModel {
        val percent = if (totalBytes > 0L) {
            ((bytesDownloaded.toDouble() / totalBytes.toDouble()) * 100).toInt().coerceIn(0, 100)
        } else {
            0
        }
        val remainingMs = estimateRemainingMs(bytesDownloaded, totalBytes, startedAtMs, startedBytes, nowMs)
        val title = when (phase) {
            StandardModelDownloadPhase.IDLE -> "下载标准模型"
            StandardModelDownloadPhase.DOWNLOADING -> "正在下载标准模型"
            StandardModelDownloadPhase.PAUSED -> "标准模型下载已暂停"
            StandardModelDownloadPhase.FAILED -> "标准模型下载失败"
            StandardModelDownloadPhase.COMPLETE -> "标准模型已下载"
        }
        val action = when (phase) {
            StandardModelDownloadPhase.IDLE -> "开始下载"
            StandardModelDownloadPhase.DOWNLOADING -> "暂停下载"
            StandardModelDownloadPhase.PAUSED -> "继续下载"
            StandardModelDownloadPhase.FAILED -> "重新下载"
            StandardModelDownloadPhase.COMPLETE -> "加载模型"
        }
        return StandardModelDownloadUiModel(
            phase = phase,
            title = title,
            progressPercent = percent,
            progressLabel = "${formatBytes(bytesDownloaded)} / ${if (totalBytes > 0L) formatBytes(totalBytes) else "约 469 MB"}",
            remainingLabel = when (phase) {
                StandardModelDownloadPhase.DOWNLOADING -> "预计剩余 ${formatRemainingDuration(remainingMs)}"
                StandardModelDownloadPhase.PAUSED -> "已保留下载进度"
                StandardModelDownloadPhase.FAILED -> "检查网络后可继续"
                StandardModelDownloadPhase.COMPLETE -> "文件已保存到本机，尚未加载"
                StandardModelDownloadPhase.IDLE -> "Qwen2.5 0.5B · 约 469 MB"
            },
            actionLabel = action,
            actionEnabled = true
        )
    }

    private fun estimateRemainingMs(
        downloaded: Long,
        total: Long,
        startedAtMs: Long,
        startedBytes: Long,
        nowMs: Long
    ): Long? {
        if (total <= downloaded || startedAtMs <= 0L || nowMs <= startedAtMs) return null
        val transferred = (downloaded - startedBytes).coerceAtLeast(0L)
        if (transferred <= 0L) return null
        val bytesPerMs = transferred.toDouble() / (nowMs - startedAtMs).toDouble()
        if (bytesPerMs <= 0.0) return null
        return ((total - downloaded) / bytesPerMs).toLong().coerceAtLeast(1L)
    }

    private fun formatBytes(bytes: Long): String {
        if (bytes <= 0L) return "0 MB"
        val mb = bytes / (1024.0 * 1024.0)
        return if (mb >= 1024.0) "%.1f GB".format(mb / 1024.0) else "%.0f MB".format(mb)
    }
}

data class ApiConfigSnapshot(
    val baseUrl: String = ApiConfigSnippetBuilder.DEFAULT_BASE_URL,
    val token: String = ApiConfigSnippetBuilder.DEFAULT_TOKEN_PLACEHOLDER,
    val modelId: String = ApiConfigSnippetBuilder.DEFAULT_MODEL_ID,
)

object ApiConfigSnippetBuilder {
    const val DEFAULT_BASE_URL = "http://127.0.0.1:8080/v1"
    const val DEFAULT_TOKEN_PLACEHOLDER = "local"
    const val DEFAULT_MODEL_ID = "local"

    fun effectiveToken(token: String?): String =
        token?.trim()?.takeIf { it.isNotEmpty() } ?: DEFAULT_TOKEN_PLACEHOLDER

    fun effectiveModelId(modelId: String?): String =
        modelId?.trim()?.takeIf { it.isNotEmpty() } ?: DEFAULT_MODEL_ID

    fun effectiveBaseUrl(baseUrl: String?): String =
        baseUrl?.trim()?.trimEnd('/')?.takeIf { it.isNotEmpty() } ?: DEFAULT_BASE_URL

    fun maskTokenForDisplay(token: String?): String {
        val effective = effectiveToken(token)
        if (effective == DEFAULT_TOKEN_PLACEHOLDER) return DEFAULT_TOKEN_PLACEHOLDER
        return if (effective.length > 4) "••••${effective.takeLast(4)}" else "••••"
    }

    fun sanitizeForLog(text: String, token: String?): String {
        val effective = token?.trim()?.takeIf { it.isNotEmpty() && it != DEFAULT_TOKEN_PLACEHOLDER } ?: return text
        return text.replace(effective, maskTokenForDisplay(effective))
    }

    fun buildCurlSnippet(config: ApiConfigSnapshot): String {
        val baseUrl = effectiveBaseUrl(config.baseUrl)
        val token = effectiveToken(config.token)
        val modelId = effectiveModelId(config.modelId)
        val safeModelJson = JSONObject.quote(modelId)
        return """
            curl -s $baseUrl/chat/completions \
              -H 'Authorization: Bearer $token' \
              -H 'Content-Type: application/json' \
              -d '{"model":$safeModelJson,"messages":[{"role":"user","content":"Say hi from MobileCore"}],"max_tokens":48}'
        """.trimIndent()
    }

    fun buildMobileCodeConfigSnippet(config: ApiConfigSnapshot): String {
        val baseUrl = effectiveBaseUrl(config.baseUrl)
        val token = effectiveToken(config.token)
        val modelId = effectiveModelId(config.modelId)
        return JSONObject()
            .put("provider", "mobilecore_local")
            .put("base_url", baseUrl)
            .put("api_key", token)
            .put("model", modelId)
            .toString(2)
    }

    fun buildClipboardBundle(config: ApiConfigSnapshot): String {
        val baseUrl = effectiveBaseUrl(config.baseUrl)
        val token = effectiveToken(config.token)
        val modelId = effectiveModelId(config.modelId)
        return buildString {
            appendLine("# MobileCore Local API Config")
            appendLine("BASE_URL=$baseUrl")
            appendLine("API_KEY=$token")
            appendLine("MODEL_ID=$modelId")
            appendLine()
            appendLine("# MobileCode JSON")
            appendLine(buildMobileCodeConfigSnippet(config))
            appendLine()
            appendLine("# cURL")
            append(buildCurlSnippet(config))
        }
    }
}

data class RuntimeCapabilitiesUi(
    val accelerator: String = "cpu",
    val acceleratorLabel: String = "CPU",
    val gpuLayers: Int = 0,
    val toolCalling: Boolean = false,
    val structuredOutputs: Boolean = false,
    val embeddings: Boolean = false,
    val visionInput: Boolean = false,
    val audioInput: Boolean = false,
    val source: String = "fallback",
)

data class CapabilityBadgeUi(
    val label: String,
    val enabled: Boolean,
    val detail: String,
)

object HomeStatusPresenter {
    fun parseAcceleratorAndCapabilities(
        infoJson: String?,
        healthJson: String?,
        deviceBackendFallback: String = "cpu",
    ): RuntimeCapabilitiesUi {
        val info = infoJson?.takeIf { it.isNotBlank() }?.let { runCatching { JSONObject(it) }.getOrNull() }
        val health = healthJson?.takeIf { it.isNotBlank() }?.let { runCatching { JSONObject(it) }.getOrNull() }
        val capabilities = health?.optJSONObject("capabilities")

        val rawAccelerator = sequenceOf(
            health?.optString("accelerator"),
            info?.optString("accelerator"),
            info?.optString("backend"),
            deviceBackendFallback,
        ).firstOrNull { !it.isNullOrBlank() && !it.equals("stub", ignoreCase = true) && !it.equals("null", ignoreCase = true) }
            ?.trim()
            ?.lowercase()
            ?: "cpu"

        val normalizedAccelerator = normalizeAccelerator(rawAccelerator)
        val gpuLayers = when {
            health != null && health.has("n_gpu_layers") -> health.optInt("n_gpu_layers", 0)
            info != null && info.has("n_gpu_layers") -> info.optInt("n_gpu_layers", 0)
            info != null && info.has("gpuLayers") -> info.optInt("gpuLayers", 0)
            else -> 0
        }.coerceAtLeast(0)

        val toolCalling = capabilities?.optBoolean("tool_calling", false)
            ?: health?.optBoolean("tool_calling", false)
            ?: info?.optBoolean("grammarSupported", false)
            ?: false
        val structuredOutputs = capabilities?.optBoolean("structured_outputs", false)
            ?: health?.optBoolean("structured_outputs", false)
            ?: info?.optBoolean("grammarSupported", false)
            ?: false
        val embeddings = capabilities?.optBoolean("embeddings", false)
            ?: health?.optBoolean("embeddings", false)
            ?: info?.optBoolean("embeddingsSupported", false)
            ?: false
        val visionInput = capabilities?.optBoolean("vision_input", false)
            ?: health?.optBoolean("vision_input", false)
            ?: info?.optBoolean("visionInput", false)
            ?: false
        val audioInput = capabilities?.optBoolean("audio_input", false)
            ?: health?.optBoolean("audio_input", false)
            ?: info?.optBoolean("audioInput", false)
            ?: false

        val source = when {
            health != null -> "health"
            info != null -> "native"
            else -> "fallback"
        }

        return RuntimeCapabilitiesUi(
            accelerator = normalizedAccelerator,
            acceleratorLabel = acceleratorDisplayLabel(normalizedAccelerator, gpuLayers),
            gpuLayers = gpuLayers,
            toolCalling = toolCalling,
            structuredOutputs = structuredOutputs,
            embeddings = embeddings,
            visionInput = visionInput,
            audioInput = audioInput,
            source = source,
        )
    }

    fun normalizeAccelerator(raw: String?): String {
        val value = raw?.trim()?.lowercase().orEmpty()
        return when {
            value.contains("vulkan") -> "vulkan"
            value.contains("kleidiai") || value.contains("kleidi") -> "cpu_kleidiai"
            value.contains("metal") -> "metal"
            value.contains("opencl") -> "opencl"
            value.contains("nnapi") -> "nnapi"
            else -> "cpu"
        }
    }

    fun acceleratorDisplayLabel(accelerator: String, gpuLayers: Int = 0): String {
        return when (normalizeAccelerator(accelerator)) {
            "vulkan" -> if (gpuLayers > 0) "Vulkan GPU · ${gpuLayers}层" else "Vulkan GPU"
            "cpu_kleidiai" -> "CPU · KleidiAI"
            "metal" -> if (gpuLayers > 0) "Metal GPU · ${gpuLayers}层" else "Metal GPU"
            "opencl" -> "OpenCL"
            "nnapi" -> "NNAPI"
            else -> "CPU"
        }
    }

    fun capabilityBadges(caps: RuntimeCapabilitiesUi): List<CapabilityBadgeUi> = listOf(
        CapabilityBadgeUi("Tools", caps.toolCalling, if (caps.toolCalling) "支持工具调用" else "未启用"),
        CapabilityBadgeUi("JSON", caps.structuredOutputs, if (caps.structuredOutputs) "支持结构化输出" else "未启用"),
        CapabilityBadgeUi("Embed", caps.embeddings, if (caps.embeddings) "支持向量嵌入" else "未启用"),
        CapabilityBadgeUi("Vision", caps.visionInput, if (caps.visionInput) "已挂载视觉输入" else "未挂载"),
        CapabilityBadgeUi("Audio", caps.audioInput, if (caps.audioInput) "已挂载音频输入" else "未挂载"),
    )
}
