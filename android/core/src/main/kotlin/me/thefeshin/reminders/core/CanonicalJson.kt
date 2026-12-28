package me.thefeshin.reminders.core

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull

/**
 * Arbitrary JSON value used to preserve unknown top-level keys in [ReminderMeta]
 * across read-modify-write cycles.
 *
 * Implements `docs/FORMAT.md` §4.1, §4.3, and §4.4 (`MetaJSONValue`).
 */
public sealed interface MetaJsonValue {
    public data object Null : MetaJsonValue
    public data class Bool(public val value: Boolean) : MetaJsonValue
    public data class IntValue(public val value: Long) : MetaJsonValue
    public data class DoubleValue(public val value: Double) : MetaJsonValue
    public data class StringValue(public val value: String) : MetaJsonValue
    public data class ArrayValue(public val values: List<MetaJsonValue>) : MetaJsonValue
    public data class ObjectValue(public val entries: Map<String, MetaJsonValue>) : MetaJsonValue

    public companion object {
        /**
         * Converts a parsed [JsonElement] into a [MetaJsonValue].
         */
        public fun fromJsonElement(element: JsonElement): MetaJsonValue = when (element) {
            is JsonNull -> Null
            is JsonPrimitive -> {
                if (element.isString) {
                    StringValue(element.content)
                } else {
                    val boolVal = element.booleanOrNull
                    if (boolVal != null) {
                        Bool(boolVal)
                    } else {
                        val raw = element.content
                        val longVal = raw.toLongOrNull()
                        if (longVal != null) {
                            IntValue(longVal)
                        } else {
                            val doubleVal = raw.toDoubleOrNull()
                            if (doubleVal != null) {
                                // Match Swift's MetaJSONValue decoder which attempts Int64 before Double.
                                DoubleValue(doubleVal)
                            } else {
                                StringValue(raw)
                            }
                        }
                    }
                }
            }
            is JsonArray -> ArrayValue(element.map(::fromJsonElement))
            is JsonObject -> ObjectValue(element.mapValues { (_, v) -> fromJsonElement(v) })
        }
    }
}

/**
 * Byte-exact canonical JSON writer for `ReminderMeta` (`docs/FORMAT.md` §4.3).
 *
 * Guarantees:
 * - No insignificant whitespace.
 * - Object keys sorted in Unicode code-point ascending order at every nesting level.
 * - Forward slash `/` is never escaped.
 * - Control characters escaped as `\b`, `\f`, `\n`, `\r`, `\t`, or lowercase `\u00xx`.
 * - Non-ASCII Unicode characters emitted as raw UTF-8 (never `\uXXXX`).
 */
public object CanonicalJson {
    private val HEX_LOWER: CharArray = "0123456789abcdef".toCharArray()

    public fun writeValue(value: MetaJsonValue): String = buildString {
        appendValue(value)
    }

    public fun writeObject(entries: Map<String, MetaJsonValue>): String = buildString {
        appendObject(entries)
    }

    internal fun StringBuilder.appendValue(value: MetaJsonValue) {
        when (value) {
            MetaJsonValue.Null -> append("null")
            is MetaJsonValue.Bool -> append(if (value.value) "true" else "false")
            is MetaJsonValue.IntValue -> append(value.value)
            is MetaJsonValue.DoubleValue -> appendDouble(value.value)
            is MetaJsonValue.StringValue -> appendJsonString(value.value)
            is MetaJsonValue.ArrayValue -> appendArray(value.values)
            is MetaJsonValue.ObjectValue -> appendObject(value.entries)
        }
    }

    internal fun StringBuilder.appendArray(values: List<MetaJsonValue>) {
        append('[')
        for (i in values.indices) {
            if (i > 0) append(',')
            appendValue(values[i])
        }
        append(']')
    }

    internal fun StringBuilder.appendObject(entries: Map<String, MetaJsonValue>) {
        append('{')
        val sortedKeys = entries.keys.sortedWith(::compareByCodePoints)
        for (i in sortedKeys.indices) {
            if (i > 0) append(',')
            val key = sortedKeys[i]
            appendJsonString(key)
            append(':')
            appendValue(entries.getValue(key))
        }
        append('}')
    }

    internal fun StringBuilder.appendJsonString(value: String) {
        append('"')
        for (i in 0 until value.length) {
            val ch = value[i]
            when (ch) {
                '"' -> append("\\\"")
                '\\' -> append("\\\\")
                '\b' -> append("\\b")
                '\u000C' -> append("\\f")
                '\n' -> append("\\n")
                '\r' -> append("\\r")
                '\t' -> append("\\t")
                else -> {
                    val code = ch.code
                    if (code in 0x00..0x1F) {
                        append("\\u00")
                        append(HEX_LOWER[(code ushr 4) and 0xF])
                        append(HEX_LOWER[code and 0xF])
                    } else {
                        append(ch)
                    }
                }
            }
        }
        append('"')
    }

    private fun StringBuilder.appendDouble(value: Double) {
        if (!value.isFinite()) {
            append("null")
            return
        }
        if (value == 0.0) {
            append('0')
            return
        }
        val text = value.toString()
        if (text.endsWith(".0")) {
            append(text, 0, text.length - 2)
        } else {
            append(text)
        }
    }
}
