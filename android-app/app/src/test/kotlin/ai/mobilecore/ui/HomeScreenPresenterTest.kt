package ai.mobilecore.ui

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class HomeScreenPresenterTest {
    @Test
    fun `download presenter calculates progress and remaining time`() {
        val model = HomeScreenPresenter.standardModelDownload(
            phase = StandardModelDownloadPhase.DOWNLOADING,
            bytesDownloaded = 300L,
            totalBytes = 600L,
            startedAtMs = 1_000L,
            startedBytes = 100L,
            nowMs = 3_000L
        )

        assertEquals(50, model.progressPercent)
        assertEquals("暂停下载", model.actionLabel)
        assertTrue(model.remainingLabel.contains("3 秒"))
    }

    @Test
    fun `download phases keep the next action on the home surface`() {
        val paused = HomeScreenPresenter.standardModelDownload(
            phase = StandardModelDownloadPhase.PAUSED,
            bytesDownloaded = 366L,
            totalBytes = 469L,
            startedAtMs = 1_000L,
            startedBytes = 0L,
            nowMs = 2_000L
        )
        val complete = HomeScreenPresenter.standardModelDownload(
            phase = StandardModelDownloadPhase.COMPLETE,
            bytesDownloaded = 469L,
            totalBytes = 469L,
            startedAtMs = 1_000L,
            startedBytes = 0L,
            nowMs = 2_000L
        )

        assertEquals("继续下载", paused.actionLabel)
        assertEquals("已保留下载进度", paused.remainingLabel)
        assertEquals("加载模型", complete.actionLabel)
        assertEquals("文件已保存到本机，尚未加载", complete.remainingLabel)
        assertEquals(100, complete.progressPercent)
    }

    @Test
    fun `api config snippet builder emits valid mobilecode json curl and masks secrets`() {
        val secret = "sk-mobilecore-9876"
        val config = ApiConfigSnapshot(
            baseUrl = "http://127.0.0.1:8080/v1/",
            token = secret,
            modelId = "qwen2.5-0.5b-instruct-q4_k_m",
        )

        val mobileCodeJson = JSONObject(ApiConfigSnippetBuilder.buildMobileCodeConfigSnippet(config))
        assertEquals("http://127.0.0.1:8080/v1", mobileCodeJson.getString("base_url"))
        assertEquals(secret, mobileCodeJson.getString("api_key"))
        assertEquals("qwen2.5-0.5b-instruct-q4_k_m", mobileCodeJson.getString("model"))

        val curl = ApiConfigSnippetBuilder.buildCurlSnippet(config)
        assertTrue(curl.contains("http://127.0.0.1:8080/v1/chat/completions"))
        assertTrue(curl.contains("Authorization: Bearer $secret"))
        assertTrue(curl.contains("\"model\":\"qwen2.5-0.5b-instruct-q4_k_m\""))

        val bundle = ApiConfigSnippetBuilder.buildClipboardBundle(config)
        assertTrue(bundle.contains("BASE_URL=http://127.0.0.1:8080/v1"))
        assertTrue(bundle.contains("MODEL_ID=qwen2.5-0.5b-instruct-q4_k_m"))

        assertEquals("••••9876", ApiConfigSnippetBuilder.maskTokenForDisplay(secret))
        val sanitized = ApiConfigSnippetBuilder.sanitizeForLog("token=$secret", secret)
        assertFalse(sanitized.contains(secret))
        assertTrue(sanitized.contains("••••9876"))
    }

    @Test
    fun `home status presenter parses accelerator and capabilities with safe fallback`() {
        val infoJson = """{"accelerator":"cpu_kleidiai","nGpuLayers":0,"embeddingsSupported":true,"grammarSupported":true}"""
        val healthJson = """{"accelerator":"vulkan","n_gpu_layers":16,"capabilities":{"tool_calling":true,"structured_outputs":true,"embeddings":true,"vision_input":false,"audio_input":false}}"""

        val parsed = HomeStatusPresenter.parseAcceleratorAndCapabilities(infoJson, healthJson)
        assertEquals("vulkan", parsed.accelerator)
        assertEquals("Vulkan GPU · 16层", parsed.acceleratorLabel)
        assertEquals(16, parsed.gpuLayers)
        assertTrue(parsed.toolCalling)
        assertTrue(parsed.structuredOutputs)
        assertTrue(parsed.embeddings)
        assertFalse(parsed.visionInput)
        assertFalse(parsed.audioInput)
        assertEquals("health", parsed.source)

        val badges = HomeStatusPresenter.capabilityBadges(parsed).associateBy { it.label }
        assertTrue(badges["Tools"]?.enabled == true)
        assertTrue(badges["JSON"]?.enabled == true)
        assertTrue(badges["Embed"]?.enabled == true)
        assertFalse(badges["Vision"]?.enabled == true)
        assertFalse(badges["Audio"]?.enabled == true)

        val nativeOnly = HomeStatusPresenter.parseAcceleratorAndCapabilities(infoJson, null)
        assertEquals("cpu_kleidiai", nativeOnly.accelerator)
        assertEquals("CPU · KleidiAI", nativeOnly.acceleratorLabel)
        assertEquals("native", nativeOnly.source)

        val fallback = HomeStatusPresenter.parseAcceleratorAndCapabilities("{not-json", null, "cpu")
        assertEquals("cpu", fallback.accelerator)
        assertEquals("CPU", fallback.acceleratorLabel)
        assertEquals("fallback", fallback.source)
        assertFalse(fallback.visionInput)
    }
}
