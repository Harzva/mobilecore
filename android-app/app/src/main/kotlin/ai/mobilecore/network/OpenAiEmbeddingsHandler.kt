package ai.mobilecore.network

import ai.mobilecore.runtime.RuntimeBackend
import org.json.JSONArray
import org.json.JSONObject

internal data class EmbeddingsHttpResult(
    val statusCode: Int,
    val body: String,
)

/**
 * OpenAI-compatible `POST /v1/embeddings` handler.
 * Fail-closed: returns 400 on invalid input, 503 when no model is loaded or backend lacks embeddings.
 */
internal class OpenAiEmbeddingsHandler(
    private val backend: RuntimeBackend,
) {
    fun handle(rawBody: String, defaultModel: String): EmbeddingsHttpResult {
        val request = try {
            JSONObject(rawBody)
        } catch (_: Exception) {
            return errorResult(400, ApiFailureCode.INVALID_REQUEST, "request body must be valid JSON")
        }

        val encodingFormat = request.optString("encoding_format", "float").trim().ifEmpty { "float" }
        if (encodingFormat != "float") {
            return errorResult(
                400,
                ApiFailureCode.INVALID_REQUEST,
                "unsupported encoding_format: only float is supported",
            )
        }

        val inputs = try {
            parseInputs(request)
        } catch (e: ApiRequestException) {
            return errorResult(400, e.failureCode, e.publicMessage)
        }

        val model = request.optString("model", "").trim().ifEmpty { defaultModel }
        if (!backend.isModelLoaded()) {
            return errorResult(503, ApiFailureCode.MODEL_LOAD_FAILED, "no model is currently loaded")
        }
        if (!backend.supportsEmbeddings()) {
            return errorResult(
                503,
                ApiFailureCode.UNSUPPORTED_MODALITY,
                "active runtime backend does not support embeddings",
            )
        }

        val result = try {
            backend.embed(inputs, model)
        } catch (_: UnsupportedOperationException) {
            return errorResult(
                503,
                ApiFailureCode.UNSUPPORTED_MODALITY,
                "active runtime backend does not support embeddings",
            )
        } catch (_: Exception) {
            return errorResult(503, ApiFailureCode.MODEL_LOAD_FAILED, "embedding computation failed")
        }

        if (result.embeddings.size != inputs.size) {
            return errorResult(503, ApiFailureCode.MODEL_LOAD_FAILED, "embedding count mismatch")
        }

        val dataArray = JSONArray()
        result.embeddings.forEachIndexed { index, vector ->
            val embeddingJson = JSONArray()
            for (value in vector) {
                embeddingJson.put(value.toDouble())
            }
            dataArray.put(
                JSONObject().apply {
                    put("object", "embedding")
                    put("index", index)
                    put("embedding", embeddingJson)
                },
            )
        }

        val response = JSONObject().apply {
            put("object", "list")
            put("data", dataArray)
            put("model", result.model.ifBlank { model })
            put(
                "usage",
                JSONObject().apply {
                    put("prompt_tokens", result.promptTokens)
                    put("total_tokens", result.totalTokens)
                },
            )
        }
        return EmbeddingsHttpResult(statusCode = 200, body = response.toString(2))
    }

    private fun parseInputs(request: JSONObject): List<String> {
        if (!request.has("input") || request.isNull("input")) {
            throw ApiRequestException(ApiFailureCode.INVALID_REQUEST, "input field is required")
        }
        val raw = request.opt("input")
        return when (raw) {
            is String -> {
                if (raw.isEmpty()) {
                    throw ApiRequestException(ApiFailureCode.INVALID_REQUEST, "input string must not be empty")
                }
                if (raw.length > MAX_INPUT_CHARS) {
                    throw ApiRequestException(ApiFailureCode.INVALID_REQUEST, "input exceeds maximum character limit")
                }
                listOf(raw)
            }
            is JSONArray -> {
                if (raw.length() == 0) {
                    throw ApiRequestException(ApiFailureCode.INVALID_REQUEST, "input array must not be empty")
                }
                if (raw.length() > MAX_BATCH_SIZE) {
                    throw ApiRequestException(ApiFailureCode.INVALID_REQUEST, "input batch exceeds maximum size of $MAX_BATCH_SIZE")
                }
                var totalChars = 0
                List(raw.length()) { index ->
                    val element = raw.opt(index)
                    if (element !is String || element.isEmpty()) {
                        throw ApiRequestException(
                            ApiFailureCode.INVALID_REQUEST,
                            "each input array element must be a non-empty string",
                        )
                    }
                    totalChars += element.length
                    if (totalChars > MAX_INPUT_CHARS) {
                        throw ApiRequestException(
                            ApiFailureCode.INVALID_REQUEST,
                            "total input exceeds maximum character limit",
                        )
                    }
                    element
                }
            }
            else -> throw ApiRequestException(
                ApiFailureCode.INVALID_REQUEST,
                "input must be a string or array of strings",
            )
        }
    }

    private fun errorResult(statusCode: Int, code: ApiFailureCode, message: String): EmbeddingsHttpResult =
        EmbeddingsHttpResult(statusCode = statusCode, body = OpenAiApiError.json(code, message))

    companion object {
        const val MAX_BATCH_SIZE = 64
        const val MAX_INPUT_CHARS = 128 * 1024
    }
}
