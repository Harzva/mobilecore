package ai.mobilecore.network

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OpenAiToolsAndGrammarTest {
    private fun weatherToolJson(): JSONObject = JSONObject().apply {
        put("type", "function")
        put(
            "function",
            JSONObject().apply {
                put("name", "get_weather")
                put("description", "Get current weather for a city")
                put(
                    "parameters",
                    JSONObject().apply {
                        put("type", "object")
                        put(
                            "properties",
                            JSONObject().apply {
                                put("city", JSONObject().put("type", "string"))
                                put(
                                    "unit",
                                    JSONObject()
                                        .put("type", "string")
                                        .put("enum", JSONArray().put("c").put("f")),
                                )
                            },
                        )
                        put("required", JSONArray().put("city"))
                    },
                )
            },
        )
    }

    @Test
    fun parsesToolsAndCompilesRequiredToolGrammar() {
        val request = JSONObject().apply {
            put("tools", JSONArray().put(weatherToolJson()))
            put("tool_choice", "required")
        }
        val parsed = OpenAiToolsAndGrammar.parse(request)

        assertEquals(1, parsed.tools.size)
        assertEquals("get_weather", parsed.tools.first().name)
        assertTrue(parsed.toolChoice is OpenAiToolChoice.Required)
        assertNotNull(parsed.grammar)
        assertTrue(parsed.grammar!!.contains("root ::="))
        assertTrue(parsed.grammar!!.contains("tool_calls"))
        assertTrue(parsed.grammar!!.contains("get_weather"))
        assertNotNull(parsed.systemInstruction)
    }

    @Test
    fun parsesNamedToolChoiceAndRejectsUnknownTool() {
        val validRequest = JSONObject().apply {
            put("tools", JSONArray().put(weatherToolJson()))
            put(
                "tool_choice",
                JSONObject()
                    .put("type", "function")
                    .put("function", JSONObject().put("name", "get_weather")),
            )
        }
        val parsed = OpenAiToolsAndGrammar.parse(validRequest)
        assertEquals(OpenAiToolChoice.Named("get_weather"), parsed.toolChoice)
        assertNotNull(parsed.grammar)

        val unknownRequest = JSONObject().apply {
            put("tools", JSONArray().put(weatherToolJson()))
            put(
                "tool_choice",
                JSONObject()
                    .put("type", "function")
                    .put("function", JSONObject().put("name", "does_not_exist")),
            )
        }
        try {
            OpenAiToolsAndGrammar.parse(unknownRequest)
            throw AssertionError("Expected ApiRequestException for unknown tool")
        } catch (e: ApiRequestException) {
            assertEquals(ApiFailureCode.INVALID_REQUEST, e.failureCode)
        }
    }

    @Test
    fun rejectsToolChoiceRequiredWithoutTools() {
        val request = JSONObject().put("tool_choice", "required")
        try {
            OpenAiToolsAndGrammar.parse(request)
            throw AssertionError("Expected ApiRequestException")
        } catch (e: ApiRequestException) {
            assertEquals(ApiFailureCode.INVALID_REQUEST, e.failureCode)
        }
    }

    @Test
    fun compilesJsonObjectAndJsonSchemaGrammars() {
        val jsonObjectFormat = OpenAiToolsAndGrammar.parse(
            JSONObject().put("response_format", JSONObject().put("type", "json_object")),
        )
        assertNotNull(jsonObjectFormat.grammar)
        assertTrue(jsonObjectFormat.grammar!!.startsWith("root ::= ws object ws"))

        val schemaRequest = JSONObject().put(
            "response_format",
            JSONObject()
                .put("type", "json_schema")
                .put(
                    "json_schema",
                    JSONObject()
                        .put("name", "person")
                        .put("strict", true)
                        .put(
                            "schema",
                            JSONObject()
                                .put("type", "object")
                                .put(
                                    "properties",
                                    JSONObject()
                                        .put("name", JSONObject().put("type", "string"))
                                        .put("age", JSONObject().put("type", "integer"))
                                        .put(
                                            "tags",
                                            JSONObject()
                                                .put("type", "array")
                                                .put("items", JSONObject().put("type", "string")),
                                        ),
                                )
                                .put("required", JSONArray().put("name").put("age")),
                        ),
                ),
        )
        val schemaParsed = OpenAiToolsAndGrammar.parse(schemaRequest)
        val grammar = schemaParsed.grammar!!
        assertTrue(grammar.contains("root ::="))
        assertTrue(grammar.contains("name"))
        assertTrue(grammar.contains("age"))
        assertTrue(grammar.contains("integer"))
        assertTrue(grammar.contains("tags"))
        // Required keys appear before optional keys so no dangling leading comma can be emitted.
        assertTrue(grammar.contains("ws \",\" ws"))
    }

    @Test
    fun parsesToolCallsFromJsonAndXmlTagsAndRespectsToolChoiceNone() {
        val tools = OpenAiToolsAndGrammar.parseTools(JSONObject().put("tools", JSONArray().put(weatherToolJson())))

        val jsonOutput = """{"tool_calls":[{"name":"get_weather","arguments":{"city":"Beijing","unit":"c"}}]}"""
        val jsonParsed = OpenAiToolsAndGrammar.parseToolCalls(jsonOutput, tools, OpenAiToolChoice.Auto)
        assertEquals("tool_calls", jsonParsed.finishReason)
        assertNull(jsonParsed.content)
        assertEquals(1, jsonParsed.toolCalls.size)
        assertEquals("get_weather", jsonParsed.toolCalls[0].name)
        assertEquals("Beijing", JSONObject(jsonParsed.toolCalls[0].argumentsJson).getString("city"))

        val xmlOutput = """<tool_call>{"name":"get_weather","arguments":{"city":"Shanghai"}}</tool_call>"""
        val xmlParsed = OpenAiToolsAndGrammar.parseToolCalls(xmlOutput, tools, OpenAiToolChoice.Required)
        assertEquals("tool_calls", xmlParsed.finishReason)
        assertEquals("get_weather", xmlParsed.toolCalls[0].name)

        val noneParsed = OpenAiToolsAndGrammar.parseToolCalls(jsonOutput, tools, OpenAiToolChoice.None)
        assertEquals("stop", noneParsed.finishReason)
        assertTrue(noneParsed.toolCalls.isEmpty())
        assertEquals(jsonOutput, noneParsed.content)
    }

    @Test
    fun streamsToolCallDeltasInOpenAiSseFormat() {
        val call = ParsedToolCall(
            id = "call_abc123",
            name = "get_weather",
            argumentsJson = """{"city":"Tokyo"}""",
        )
        val body = OpenAiSseEncoder.encode(
            id = "chatcmpl-tools",
            created = 1700000000,
            model = "qwen3",
            content = "",
            finishReason = "tool_calls",
            promptTokens = 10,
            completionTokens = 8,
            totalTokens = 18,
            mobileCoreMetadata = JSONObject().put("grammar_constrained", true),
            chunkCodePoints = 6,
            toolCalls = listOf(call),
        )
        val events = body.lineSequence()
            .filter { it.startsWith("data: ") && it != "data: [DONE]" }
            .map { JSONObject(it.removePrefix("data: ")) }
            .toList()

        val toolChunks = events.filter {
            it.getJSONArray("choices").getJSONObject(0).getJSONObject("delta").has("tool_calls")
        }
        assertTrue(toolChunks.size >= 2)
        val firstToolDelta = toolChunks.first()
            .getJSONArray("choices").getJSONObject(0)
            .getJSONObject("delta").getJSONArray("tool_calls").getJSONObject(0)
        assertEquals("call_abc123", firstToolDelta.getString("id"))
        assertEquals("get_weather", firstToolDelta.getJSONObject("function").getString("name"))

        val assembledArgs = toolChunks.joinToString("") { event ->
            event.getJSONArray("choices").getJSONObject(0)
                .getJSONObject("delta").getJSONArray("tool_calls").getJSONObject(0)
                .getJSONObject("function").getString("arguments")
        }
        assertEquals("""{"city":"Tokyo"}""", assembledArgs)
        assertEquals(
            "tool_calls",
            events.last().getJSONArray("choices").getJSONObject(0).getString("finish_reason"),
        )
        assertTrue(body.endsWith("data: [DONE]\n\n"))
    }
}
