package ai.mobilecore.network

import ai.mobilecore.runtime.BackendInfo
import ai.mobilecore.runtime.ChatMessage
import ai.mobilecore.runtime.ChatOptions
import ai.mobilecore.runtime.ChatResult
import ai.mobilecore.runtime.ChatToken
import ai.mobilecore.runtime.EmbeddingResult
import ai.mobilecore.runtime.LoadOptions
import ai.mobilecore.runtime.LoadResult
import ai.mobilecore.runtime.RuntimeBackend
import ai.mobilecore.runtime.RuntimeMetrics
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class OpenAiEmbeddingsHandlerTest {
    private class FakeEmbeddingsBackend(
        private val loaded: Boolean,
        private val embeddingsSupported: Boolean,
    ) : RuntimeBackend {
        override fun backendInfo() = BackendInfo(
            id = "fake",
            platform = "android",
            engine = "llama.cpp",
            modelFormats = listOf("gguf"),
            acceleration = listOf("cpu_kleidiai"),
            status = "ready",
        )

        override fun loadModel(modelPath: String, options: LoadOptions) =
            LoadResult(true, "embed-model", 10L, 100L)

        override fun unloadModel() = true
        override fun isModelLoaded() = loaded
        override fun supportsEmbeddings() = embeddingsSupported
        override fun embed(inputs: List<String>, model: String): EmbeddingResult {
            val vectors = inputs.mapIndexed { idx, text ->
                floatArrayOf(idx.toFloat(), text.length.toFloat(), 1.0f)
            }
            return EmbeddingResult(
                model = model,
                embeddings = vectors,
                promptTokens = inputs.sumOf { it.length / 2 + 1 },
                totalTokens = inputs.sumOf { it.length / 2 + 1 },
            )
        }

        override fun chat(messages: List<ChatMessage>, options: ChatOptions) =
            ChatResult(model = options.model, message = "ok")

        override fun streamChat(messages: List<ChatMessage>, options: ChatOptions): Sequence<ChatToken> =
            emptySequence()

        override fun metrics() = RuntimeMetrics(activeModel = if (loaded) "embed-model" else null, backend = "fake")
    }

    @Test
    fun returnsOpenAiListForStringAndStringArray() {
        val handler = OpenAiEmbeddingsHandler(FakeEmbeddingsBackend(loaded = true, embeddingsSupported = true))

        val single = handler.handle("""{"input":"hello world","model":"qwen3-embed"}""", "default")
        assertEquals(200, single.statusCode)
        val singleJson = JSONObject(single.body)
        assertEquals("list", singleJson.getString("object"))
        assertEquals("qwen3-embed", singleJson.getString("model"))
        assertEquals(1, singleJson.getJSONArray("data").length())
        assertEquals("embedding", singleJson.getJSONArray("data").getJSONObject(0).getString("object"))
        assertEquals(0, singleJson.getJSONArray("data").getJSONObject(0).getInt("index"))
        assertEquals(3, singleJson.getJSONArray("data").getJSONObject(0).getJSONArray("embedding").length())
        assertTrue(singleJson.getJSONObject("usage").getInt("total_tokens") > 0)

        val batch = handler.handle(
            JSONObject().put("input", JSONArray().put("alpha").put("beta")).toString(),
            "default-embed",
        )
        assertEquals(200, batch.statusCode)
        val batchJson = JSONObject(batch.body)
        assertEquals("default-embed", batchJson.getString("model"))
        assertEquals(2, batchJson.getJSONArray("data").length())
        assertEquals(1, batchJson.getJSONArray("data").getJSONObject(1).getInt("index"))
    }

    @Test
    fun returns400OnInvalidInputs() {
        val handler = OpenAiEmbeddingsHandler(FakeEmbeddingsBackend(loaded = true, embeddingsSupported = true))

        assertEquals(400, handler.handle("not-json", "m").statusCode)
        assertEquals(400, handler.handle("{}", "m").statusCode)
        assertEquals(400, handler.handle("""{"input":""}""", "m").statusCode)
        assertEquals(400, handler.handle("""{"input":[]}""", "m").statusCode)
        assertEquals(400, handler.handle("""{"input":["ok",123]}""", "m").statusCode)
        assertEquals(400, handler.handle("""{"input":"ok","encoding_format":"base64"}""", "m").statusCode)
    }

    @Test
    fun returns503WhenNoModelOrBackendUnsupported() {
        val noModel = OpenAiEmbeddingsHandler(FakeEmbeddingsBackend(loaded = false, embeddingsSupported = true))
        assertEquals(503, noModel.handle("""{"input":"hello"}""", "m").statusCode)

        val unsupported = OpenAiEmbeddingsHandler(FakeEmbeddingsBackend(loaded = true, embeddingsSupported = false))
        assertEquals(503, unsupported.handle("""{"input":"hello"}""", "m").statusCode)
    }
}
