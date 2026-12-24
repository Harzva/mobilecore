package ai.mobilecore.network

import ai.mobilecore.g2d.AgenticG2dEngine
import ai.mobilecore.g2d.G2dAgentToolCall
import ai.mobilecore.g2d.G2dBranchTool
import ai.mobilecore.g2d.G2dClipCandidate
import ai.mobilecore.g2d.G2dExperts
import ai.mobilecore.g2d.G2dVlmRerankCapability
import ai.mobilecore.g2d.G2dVlmReranker
import ai.mobilecore.runtime.ArtifactHealth
import ai.mobilecore.runtime.MobileCoreHealthSnapshot
import ai.mobilecore.runtime.ModalityCapabilities
import ai.mobilecore.runtime.ResourcePreflightHealth
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class HealthV2AndVlmRerankTest {
    @Test
    fun healthSnapshotAdvertisesV2CapabilitiesAndHonestVlmFlag() {
        val snapshot = MobileCoreHealthSnapshot(
            version = "0.2.0",
            activeModel = "qwen3-0.6b",
            quantization = "Q4_K_M",
            modelLoaded = true,
            runtime = "llama.cpp",
            backend = "cpu_kleidiai",
            llamaRevision = "abc123",
            capabilities = ModalityCapabilities(
                textInput = true,
                imageInput = false,
                audioInput = false,
                videoInput = false,
                textOutput = true,
                audioOutput = false,
                toolCalling = true,
                structuredOutputs = true,
                embeddings = false,
                vlmRerankEnabled = false,
            ),
            mainArtifact = ArtifactHealth("m.gguf", "", 100L, true, true),
            projectorArtifact = ArtifactHealth("", "", 0L, false, false),
            preflight = ResourcePreflightHealth(8_000_000_000L, 1_000_000_000L, 10_000_000_000L, 1_000_000_000L),
            accelerator = "cpu_kleidiai",
        )
        val json = snapshot.toJson()
        val caps = json.getJSONObject("capabilities")

        assertEquals("cpu_kleidiai", json.getString("accelerator"))
        assertFalse(json.getBoolean("vlm_rerank_enabled"))
        assertTrue(caps.getBoolean("tool_calling"))
        assertTrue(caps.getBoolean("structured_outputs"))
        assertFalse(caps.getBoolean("embeddings"))
        assertFalse(caps.getBoolean("vlm_rerank_enabled"))
    }

    @Test
    fun vlmRerankGateIsStrictlyDisabledForClipOnlyAndEnabledForVerifiedVlm() {
        val clipOnly = G2dVlmRerankCapability(
            vlmLoaded = false,
            imageInputSupported = true,
            modelId = "clip-vit",
            isClipOnly = true,
        )
        assertFalse(clipOnly.enabled)

        val clipFlaggedTrue = G2dVlmRerankCapability(
            vlmLoaded = true,
            imageInputSupported = true,
            modelId = "clip-vit",
            isClipOnly = true,
        )
        assertFalse(clipFlaggedTrue.enabled)

        val verifiedVlm = G2dVlmRerankCapability(
            vlmLoaded = true,
            imageInputSupported = true,
            modelId = "qwen3.5-0.8b-vl",
            isClipOnly = false,
        )
        assertTrue(verifiedVlm.enabled)
    }

    @Test
    fun agenticRouterSkipsRerankerWhenClipOnlyAndAppliesWhenVerifiedVlm() {
        val ranking = listOf(
            G2dClipCandidate(id = 1, label = "cat", probability = 0.6),
            G2dClipCandidate(id = 2, label = "dog", probability = 0.4),
        )
        var rerankCalls = 0
        val reranker = G2dVlmReranker<Int> { _, shortlist ->
            rerankCalls++
            shortlist.reversed().mapIndexed { idx, item ->
                item.copy(probability = if (idx == 0) 0.8 else 0.2)
            }
        }
        val routeAgent = { _: ai.mobilecore.g2d.G2dAgentRoutingRequest ->
            G2dAgentToolCall(G2dBranchTool.CLIP_DIRECT.wireName, "test", 0.9)
        }
        val experts = G2dExperts<Int>()

        val clipOnlyEngine = AgenticG2dEngine(
            routeAgent = routeAgent,
            vlmRerankCapability = G2dVlmRerankCapability(vlmLoaded = false, imageInputSupported = true, isClipOnly = true),
            vlmReranker = reranker,
        )
        val clipResult = clipOnlyEngine.infer("pets", "s1", 224, 224, ranking, experts)
        assertEquals(0, rerankCalls)
        assertFalse(clipResult.routing.vlmRerankEnabled)
        assertFalse(clipResult.routing.vlmRerankApplied)
        assertEquals(1, clipResult.inference.prediction)

        val vlmEngine = AgenticG2dEngine(
            routeAgent = routeAgent,
            vlmRerankCapability = G2dVlmRerankCapability(
                vlmLoaded = true,
                imageInputSupported = true,
                modelId = "qwen3.5-0.8b-vl",
                isClipOnly = false,
            ),
            vlmReranker = reranker,
        )
        val vlmResult = vlmEngine.infer("pets", "s1", 224, 224, ranking, experts)
        assertEquals(1, rerankCalls)
        assertTrue(vlmResult.routing.vlmRerankEnabled)
        assertTrue(vlmResult.routing.vlmRerankApplied)
        assertEquals(2, vlmResult.inference.prediction)
    }
}
