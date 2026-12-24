package ai.mobilecore.network

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

internal data class OpenAiToolDefinition(
    val name: String,
    val description: String,
    val parameters: JSONObject,
)

internal sealed class OpenAiToolChoice {
    object None : OpenAiToolChoice()
    object Auto : OpenAiToolChoice()
    object Required : OpenAiToolChoice()
    data class Named(val name: String) : OpenAiToolChoice()
}

internal sealed class OpenAiResponseFormat {
    object Text : OpenAiResponseFormat()
    object JsonObject : OpenAiResponseFormat()
    data class JsonSchema(
        val name: String,
        val schema: JSONObject,
        val strict: Boolean,
    ) : OpenAiResponseFormat()
}

data class ParsedToolCall(
    val id: String,
    val name: String,
    val argumentsJson: String,
) {
    fun toOpenAiJson(): JSONObject = JSONObject().apply {
        put("id", id)
        put("type", "function")
        put(
            "function",
            JSONObject().apply {
                put("name", name)
                put("arguments", argumentsJson)
            },
        )
    }
}

internal data class ToolCallParseResult(
    val content: String?,
    val toolCalls: List<ParsedToolCall>,
    val finishReason: String,
)

internal data class ParsedToolsAndFormat(
    val tools: List<OpenAiToolDefinition>,
    val toolChoice: OpenAiToolChoice,
    val responseFormat: OpenAiResponseFormat,
    val grammar: String?,
    val systemInstruction: String?,
)

/**
 * OpenAI-compatible parser and GBNF grammar compiler for `tools`, `tool_choice`,
 * and `response_format` (`json_object` / `json_schema`).
 */
internal object OpenAiToolsAndGrammar {
    private const val MAX_SCHEMA_DEPTH = 16
    private const val MAX_TOOLS = 64
    private val TOOL_CALL_TAG_REGEX =
        Regex("<tool_call>\\s*(\\{.*?\\})\\s*</tool_call>", setOf(RegexOption.DOT_MATCHES_ALL))
    private val TOOL_NAME_REGEX = Regex("^[a-zA-Z0-9_-]{1,64}$")

    fun parse(request: JSONObject): ParsedToolsAndFormat {
        val tools = parseTools(request)
        val toolChoice = parseToolChoice(request, tools)
        val responseFormat = parseResponseFormat(request)

        val grammar = when {
            responseFormat is OpenAiResponseFormat.JsonObject ||
                responseFormat is OpenAiResponseFormat.JsonSchema -> compileResponseFormatGrammar(responseFormat)
            toolChoice is OpenAiToolChoice.Required ||
                toolChoice is OpenAiToolChoice.Named -> compileToolCallGrammar(tools, toolChoice)
            else -> null
        }

        val systemInstruction = buildSystemInstruction(tools, toolChoice, responseFormat)
        return ParsedToolsAndFormat(
            tools = tools,
            toolChoice = toolChoice,
            responseFormat = responseFormat,
            grammar = grammar,
            systemInstruction = systemInstruction,
        )
    }

    fun parseTools(request: JSONObject): List<OpenAiToolDefinition> {
        if (!request.has("tools") || request.isNull("tools")) return emptyList()
        val array = request.optJSONArray("tools")
            ?: throw ApiRequestException(ApiFailureCode.INVALID_REQUEST, "tools must be an array")
        if (array.length() > MAX_TOOLS) {
            throw ApiRequestException(ApiFailureCode.INVALID_REQUEST, "too many tools declared")
        }
        val result = ArrayList<OpenAiToolDefinition>(array.length())
        val seenNames = HashSet<String>()
        for (i in 0 until array.length()) {
            val item = array.optJSONObject(i)
                ?: throw ApiRequestException(ApiFailureCode.INVALID_REQUEST, "tool entry must be an object")
            val type = item.optString("type", "")
            if (type != "function") {
                throw ApiRequestException(ApiFailureCode.INVALID_REQUEST, "only function tools are supported")
            }
            val fn = item.optJSONObject("function")
                ?: throw ApiRequestException(ApiFailureCode.INVALID_REQUEST, "tool.function must be an object")
            val name = fn.optString("name", "").trim()
            if (name.isEmpty() || !TOOL_NAME_REGEX.matches(name)) {
                throw ApiRequestException(ApiFailureCode.INVALID_REQUEST, "tool function name is invalid")
            }
            if (!seenNames.add(name)) {
                throw ApiRequestException(ApiFailureCode.INVALID_REQUEST, "duplicate tool function name: $name")
            }
            val description = fn.optString("description", "")
            val parameters = if (!fn.has("parameters") || fn.isNull("parameters")) {
                JSONObject().put("type", "object").put("properties", JSONObject())
            } else {
                fn.optJSONObject("parameters")
                    ?: throw ApiRequestException(ApiFailureCode.INVALID_REQUEST, "tool parameters must be a JSON object")
            }
            result += OpenAiToolDefinition(name = name, description = description, parameters = parameters)
        }
        return result
    }

    fun parseToolChoice(request: JSONObject, tools: List<OpenAiToolDefinition>): OpenAiToolChoice {
        if (!request.has("tool_choice") || request.isNull("tool_choice")) {
            return if (tools.isEmpty()) OpenAiToolChoice.None else OpenAiToolChoice.Auto
        }
        val raw = request.opt("tool_choice")
        return when (raw) {
            is String -> when (raw) {
                "none" -> OpenAiToolChoice.None
                "auto" -> OpenAiToolChoice.Auto
                "required" -> {
                    if (tools.isEmpty()) {
                        throw ApiRequestException(
                            ApiFailureCode.INVALID_REQUEST,
                            "tool_choice=required requires at least one tool",
                        )
                    }
                    OpenAiToolChoice.Required
                }
                else -> throw ApiRequestException(
                    ApiFailureCode.INVALID_REQUEST,
                    "unsupported tool_choice value: $raw",
                )
            }
            is JSONObject -> {
                val type = raw.optString("type", "")
                if (type != "function") {
                    throw ApiRequestException(
                        ApiFailureCode.INVALID_REQUEST,
                        "tool_choice object must have type=function",
                    )
                }
                val fn = raw.optJSONObject("function")
                    ?: throw ApiRequestException(
                        ApiFailureCode.INVALID_REQUEST,
                        "tool_choice.function must be an object",
                    )
                val name = fn.optString("name", "").trim()
                if (name.isEmpty()) {
                    throw ApiRequestException(
                        ApiFailureCode.INVALID_REQUEST,
                        "tool_choice.function.name is required",
                    )
                }
                if (tools.none { it.name == name }) {
                    throw ApiRequestException(
                        ApiFailureCode.INVALID_REQUEST,
                        "tool_choice references unknown tool: $name",
                    )
                }
                OpenAiToolChoice.Named(name)
            }
            else -> throw ApiRequestException(
                ApiFailureCode.INVALID_REQUEST,
                "tool_choice must be a string or object",
            )
        }
    }

    fun parseResponseFormat(request: JSONObject): OpenAiResponseFormat {
        if (!request.has("response_format") || request.isNull("response_format")) {
            return OpenAiResponseFormat.Text
        }
        val obj = request.optJSONObject("response_format")
            ?: throw ApiRequestException(
                ApiFailureCode.INVALID_REQUEST,
                "response_format must be an object",
            )
        return when (val type = obj.optString("type", "")) {
            "text" -> OpenAiResponseFormat.Text
            "json_object" -> OpenAiResponseFormat.JsonObject
            "json_schema" -> {
                val jsonSchema = obj.optJSONObject("json_schema")
                    ?: throw ApiRequestException(
                        ApiFailureCode.INVALID_REQUEST,
                        "response_format.json_schema must be an object",
                    )
                val name = jsonSchema.optString("name", "response").trim().ifEmpty { "response" }
                val schema = jsonSchema.optJSONObject("schema")
                    ?: throw ApiRequestException(
                        ApiFailureCode.INVALID_REQUEST,
                        "response_format.json_schema.schema must be an object",
                    )
                val strict = jsonSchema.optBoolean("strict", false)
                OpenAiResponseFormat.JsonSchema(name = name, schema = schema, strict = strict)
            }
            else -> throw ApiRequestException(
                ApiFailureCode.INVALID_REQUEST,
                "unsupported response_format type: $type",
            )
        }
    }

    fun compileResponseFormatGrammar(format: OpenAiResponseFormat): String? = when (format) {
        is OpenAiResponseFormat.Text -> null
        is OpenAiResponseFormat.JsonObject -> buildString {
            appendLine("root ::= ws object ws")
            append(STANDARD_JSON_GBNF_RULES)
        }
        is OpenAiResponseFormat.JsonSchema -> {
            val compiler = JsonSchemaGbnfCompiler(format.schema)
            compiler.compile()
        }
    }

    fun compileToolCallGrammar(
        tools: List<OpenAiToolDefinition>,
        toolChoice: OpenAiToolChoice,
    ): String? {
        if (tools.isEmpty()) return null
        val candidateTools = when (toolChoice) {
            is OpenAiToolChoice.None, is OpenAiToolChoice.Auto -> return null
            is OpenAiToolChoice.Required -> tools
            is OpenAiToolChoice.Named -> tools.filter { it.name == toolChoice.name }
        }
        if (candidateTools.isEmpty()) return null

        val rules = StringBuilder()
        val callRuleNames = mutableListOf<String>()
        candidateTools.forEachIndexed { index, tool ->
            val argRuleName = "tool-args-$index"
            val callRuleName = "tool-call-$index"
            val compiler = JsonSchemaGbnfCompiler(tool.parameters, rootRuleName = argRuleName)
            rules.append(compiler.compileRulesOnly())
            val escapedName = gbnfStringLiteral(tool.name)
            rules.appendLine(
                "$callRuleName ::= \"{\" ws \"\\\"name\\\"\" ws \":\" ws $escapedName ws \",\" ws \"\\\"arguments\\\"\" ws \":\" ws $argRuleName ws \"}\"",
            )
            callRuleNames += callRuleName
        }

        val union = callRuleNames.joinToString(" | ")
        return buildString {
            appendLine("root ::= ws \"{\" ws \"\\\"tool_calls\\\"\" ws \":\" ws \"[\" ws $union (ws \",\" ws ($union))* ws \"]\" ws \"}\" ws")
            append(rules)
            append(STANDARD_JSON_GBNF_RULES)
        }
    }

    fun parseToolCalls(
        rawOutput: String,
        allowedTools: List<OpenAiToolDefinition>,
        toolChoice: OpenAiToolChoice,
        callIdPrefix: String = "call_",
    ): ToolCallParseResult {
        if (allowedTools.isEmpty() || toolChoice is OpenAiToolChoice.None) {
            return ToolCallParseResult(content = rawOutput, toolCalls = emptyList(), finishReason = "stop")
        }
        val allowedNames = allowedTools.map { it.name }.toSet()
        val extracted = extractToolCalls(rawOutput, allowedNames, callIdPrefix)

        if (toolChoice is OpenAiToolChoice.Named) {
            val matching = extracted.filter { it.name == toolChoice.name }
            if (matching.isEmpty()) {
                throw ApiRequestException(
                    ApiFailureCode.INVALID_REQUEST,
                    "model output did not invoke required tool: ${toolChoice.name}",
                )
            }
            return ToolCallParseResult(content = null, toolCalls = matching, finishReason = "tool_calls")
        }

        if (toolChoice is OpenAiToolChoice.Required && extracted.isEmpty()) {
            throw ApiRequestException(
                ApiFailureCode.INVALID_REQUEST,
                "model output did not invoke any required tool",
            )
        }

        return if (extracted.isNotEmpty()) {
            ToolCallParseResult(content = null, toolCalls = extracted, finishReason = "tool_calls")
        } else {
            ToolCallParseResult(content = rawOutput, toolCalls = emptyList(), finishReason = "stop")
        }
    }

    private fun extractToolCalls(
        rawOutput: String,
        allowedNames: Set<String>,
        callIdPrefix: String,
    ): List<ParsedToolCall> {
        val calls = mutableListOf<ParsedToolCall>()

        // 1. Check <tool_call>{...}</tool_call> tags (Qwen / Hermes style).
        TOOL_CALL_TAG_REGEX.findAll(rawOutput).forEach { match ->
            parseSingleCallObject(match.groupValues[1], allowedNames, callIdPrefix)?.let(calls::add)
        }
        if (calls.isNotEmpty()) return calls

        // 2. Check direct JSON payload (raw or inside markdown code fence).
        val trimmed = rawOutput.trim()
            .removePrefix("```json")
            .removePrefix("```")
            .removeSuffix("```")
            .trim()
        val jsonStart = trimmed.indexOf('{')
        val jsonEnd = trimmed.lastIndexOf('}')
        if (jsonStart >= 0 && jsonEnd > jsonStart) {
            val candidate = trimmed.substring(jsonStart, jsonEnd + 1)
            val obj = runCatching { JSONObject(candidate) }.getOrNull()
            if (obj != null) {
                val arr = obj.optJSONArray("tool_calls")
                if (arr != null) {
                    for (i in 0 until arr.length()) {
                        val item = arr.optJSONObject(i) ?: continue
                        parseCallFromJsonObject(item, allowedNames, callIdPrefix)?.let(calls::add)
                    }
                    if (calls.isNotEmpty()) return calls
                }
                parseCallFromJsonObject(obj, allowedNames, callIdPrefix)?.let(calls::add)
            }
        }
        return calls
    }

    private fun parseSingleCallObject(
        jsonText: String,
        allowedNames: Set<String>,
        callIdPrefix: String,
    ): ParsedToolCall? {
        val obj = runCatching { JSONObject(jsonText) }.getOrNull() ?: return null
        return parseCallFromJsonObject(obj, allowedNames, callIdPrefix)
    }

    private fun parseCallFromJsonObject(
        obj: JSONObject,
        allowedNames: Set<String>,
        callIdPrefix: String,
    ): ParsedToolCall? {
        val fnObj = obj.optJSONObject("function")
        val name = (fnObj?.optString("name", "") ?: obj.optString("name", "")).trim()
        if (name.isEmpty() || name !in allowedNames) return null
        val rawArgs = fnObj?.opt("arguments") ?: obj.opt("arguments")
        val argumentsJson = when (rawArgs) {
            is JSONObject -> rawArgs.toString()
            is String -> {
                val trimmed = rawArgs.trim()
                if (trimmed.startsWith("{") && runCatching { JSONObject(trimmed) }.isSuccess) {
                    JSONObject(trimmed).toString()
                } else {
                    "{}"
                }
            }
            else -> "{}"
        }
        val id = obj.optString("id", "").ifBlank {
            "$callIdPrefix${UUID.randomUUID().toString().replace("-", "").take(16)}"
        }
        return ParsedToolCall(id = id, name = name, argumentsJson = argumentsJson)
    }

    private fun buildSystemInstruction(
        tools: List<OpenAiToolDefinition>,
        toolChoice: OpenAiToolChoice,
        responseFormat: OpenAiResponseFormat,
    ): String? {
        val parts = mutableListOf<String>()
        if (tools.isNotEmpty() && toolChoice !is OpenAiToolChoice.None) {
            val toolArray = JSONArray().apply {
                tools.forEach { tool ->
                    put(
                        JSONObject().apply {
                            put("name", tool.name)
                            if (tool.description.isNotBlank()) put("description", tool.description)
                            put("parameters", tool.parameters)
                        },
                    )
                }
            }
            val requirement = when (toolChoice) {
                is OpenAiToolChoice.Required -> "You MUST call at least one tool."
                is OpenAiToolChoice.Named -> "You MUST call the tool named \"${toolChoice.name}\"."
                else -> "Call a tool only when needed, otherwise reply normally."
            }
            parts += buildString {
                appendLine("Available tools (JSON):")
                appendLine(toolArray.toString())
                appendLine(requirement)
                append("When calling tools, respond ONLY with JSON: {\"tool_calls\":[{\"name\":\"<tool>\",\"arguments\":{...}}]}")
            }
        }
        when (responseFormat) {
            is OpenAiResponseFormat.JsonObject ->
                parts += "Respond ONLY with a valid JSON object."
            is OpenAiResponseFormat.JsonSchema ->
                parts += "Respond ONLY with a valid JSON value conforming to schema \"${responseFormat.name}\": ${responseFormat.schema}"
            is OpenAiResponseFormat.Text -> Unit
        }
        return parts.takeIf { it.isNotEmpty() }?.joinToString("\n\n")
    }

    private class JsonSchemaGbnfCompiler(
        private val rootSchema: JSONObject,
        private val rootRuleName: String = "root",
    ) {
        private val rules = linkedMapOf<String, String>()
        private var ruleCounter = 0

        fun compile(): String {
            val body = compileRulesOnly()
            return buildString {
                append(body)
                append(STANDARD_JSON_GBNF_RULES)
            }
        }

        fun compileRulesOnly(): String {
            val rootExpr = visit(rootSchema, depth = 0, visitedRefs = emptySet())
            val sb = StringBuilder()
            sb.appendLine("$rootRuleName ::= ws ($rootExpr) ws")
            rules.forEach { (name, expr) ->
                sb.appendLine("$name ::= $expr")
            }
            return sb.toString()
        }

        private fun nextRuleName(prefix: String): String = "$prefix-${ruleCounter++}"

        private fun resolveRef(ref: String): JSONObject? {
            if (!ref.startsWith("#/")) return null
            val parts = ref.removePrefix("#/").split('/')
            var current: Any? = rootSchema
            for (part in parts) {
                val unescaped = part.replace("~1", "/").replace("~0", "~")
                current = (current as? JSONObject)?.opt(unescaped) ?: return null
            }
            return current as? JSONObject
        }

        private fun visit(schema: JSONObject, depth: Int, visitedRefs: Set<String>): String {
            if (depth > MAX_SCHEMA_DEPTH) return "value"

            if (schema.has("\$ref")) {
                val ref = schema.optString("\$ref", "")
                if (ref.isNotBlank() && ref !in visitedRefs) {
                    val target = resolveRef(ref)
                        ?: throw ApiRequestException(ApiFailureCode.INVALID_REQUEST, "unresolved schema \$ref: $ref")
                    return visit(target, depth + 1, visitedRefs + ref)
                }
                return "value"
            }

            if (schema.has("const")) {
                return gbnfJsonLiteral(schema.opt("const"))
            }

            val enumArr = schema.optJSONArray("enum")
            if (enumArr != null && enumArr.length() > 0) {
                val alts = (0 until enumArr.length()).map { i -> gbnfJsonLiteral(enumArr.opt(i)) }
                val ruleName = nextRuleName("enum")
                rules[ruleName] = alts.joinToString(" | ")
                return ruleName
            }

            val anyOf = schema.optJSONArray("anyOf") ?: schema.optJSONArray("oneOf")
            if (anyOf != null && anyOf.length() > 0) {
                val alts = mutableListOf<String>()
                for (i in 0 until anyOf.length()) {
                    val branch = anyOf.optJSONObject(i) ?: continue
                    alts += visit(branch, depth + 1, visitedRefs)
                }
                if (alts.isNotEmpty()) {
                    val ruleName = nextRuleName("union")
                    rules[ruleName] = alts.joinToString(" | ")
                    return ruleName
                }
            }

            val typeValue = schema.opt("type")
            if (typeValue is JSONArray) {
                val alts = (0 until typeValue.length()).mapNotNull { i ->
                    primitiveOrCompositeRule(typeValue.optString(i), schema, depth, visitedRefs)
                }
                if (alts.isNotEmpty()) {
                    val ruleName = nextRuleName("type-union")
                    rules[ruleName] = alts.joinToString(" | ")
                    return ruleName
                }
            }

            val type = schema.optString("type", "").ifBlank {
                if (schema.has("properties")) "object" else if (schema.has("items")) "array" else ""
            }
            return primitiveOrCompositeRule(type, schema, depth, visitedRefs) ?: "value"
        }

        private fun primitiveOrCompositeRule(
            type: String,
            schema: JSONObject,
            depth: Int,
            visitedRefs: Set<String>,
        ): String? = when (type) {
            "string" -> "string"
            "number" -> "number"
            "integer" -> "integer"
            "boolean" -> "boolean"
            "null" -> "null"
            "array" -> compileArray(schema, depth, visitedRefs)
            "object" -> compileObject(schema, depth, visitedRefs)
            "" -> null
            else -> throw ApiRequestException(
                ApiFailureCode.INVALID_REQUEST,
                "unsupported JSON schema type: $type",
            )
        }

        private fun compileArray(schema: JSONObject, depth: Int, visitedRefs: Set<String>): String {
            val itemsObj = schema.optJSONObject("items")
            val itemRule = if (itemsObj != null) {
                visit(itemsObj, depth + 1, visitedRefs)
            } else {
                "value"
            }
            val ruleName = nextRuleName("arr")
            rules[ruleName] = "\"[\" ws ($itemRule (ws \",\" ws $itemRule)*)? ws \"]\""
            return ruleName
        }

        private fun compileObject(schema: JSONObject, depth: Int, visitedRefs: Set<String>): String {
            val properties = schema.optJSONObject("properties")
            if (properties == null || properties.length() == 0) {
                return "object"
            }
            val requiredSet = buildSet {
                val reqArr = schema.optJSONArray("required")
                if (reqArr != null) {
                    for (i in 0 until reqArr.length()) add(reqArr.optString(i))
                }
            }
            val propKeys = properties.keys().asSequence().toList().sorted()
            val ruleName = nextRuleName("obj")
            val requiredKeys = propKeys.filter { it in requiredSet }
            val optionalKeys = propKeys.filter { it !in requiredSet }

            val propRules = mutableMapOf<String, String>()
            propKeys.forEach { key ->
                val propSchema = properties.optJSONObject(key) ?: JSONObject()
                val valRule = visit(propSchema, depth + 1, visitedRefs)
                val kvRule = nextRuleName("kv")
                rules[kvRule] = "${gbnfStringLiteral(key)} ws \":\" ws $valRule"
                propRules[key] = kvRule
            }

            if (optionalKeys.isEmpty()) {
                val seq = requiredKeys.joinToString(" ws \",\" ws ") { propRules.getValue(it) }
                rules[ruleName] = "\"{\" ws $seq ws \"}\""
            } else if (requiredKeys.isEmpty()) {
                // Avoid dangling leading commas when all properties are optional.
                return "object"
            } else {
                val reqSeq = requiredKeys.joinToString(" ws \",\" ws ") { propRules.getValue(it) }
                val optSeq = optionalKeys.joinToString(" ") { "(ws \",\" ws ${propRules.getValue(it)})?" }
                rules[ruleName] = "\"{\" ws $reqSeq $optSeq ws \"}\""
            }
            return ruleName
        }
    }

    private fun gbnfJsonLiteral(value: Any?): String = when (value) {
        null, JSONObject.NULL -> "\"null\""
        is Boolean -> "\"$value\""
        is Number -> "\"$value\""
        is String -> gbnfStringLiteral(value)
        else -> gbnfStringLiteral(value.toString())
    }

    private fun gbnfStringLiteral(value: String): String {
        val jsonQuoted = JSONObject.quote(value)
        val escaped = jsonQuoted
            .replace("\\", "\\\\")
            .replace("\"", "\\\"")
        return "\"$escaped\""
    }

    private const val STANDARD_JSON_GBNF_RULES = """value ::= object | array | string | number | boolean | null
object ::= "{" ws (string ":" ws value ("," ws string ":" ws value)*)? "}" ws
array ::= "[" ws (value ("," ws value)*)? "]" ws
string ::= "\"" ([^"\\\x7F\x00-\x1F] | "\\" (["\\/bfnrt] | "u" [0-9a-fA-F]{4}))* "\"" ws
number ::= ("-"? ([0-9] | [1-9] [0-9]*)) ("." [0-9]+)? ([eE] [-+]? [0-9]+)? ws
integer ::= ("-"? ([0-9] | [1-9] [0-9]*)) ws
boolean ::= ("true" | "false") ws
null ::= "null" ws
ws ::= ([ \t\n\r])*
"""
}
