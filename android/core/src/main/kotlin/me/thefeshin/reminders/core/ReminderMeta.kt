package me.thefeshin.reminders.core

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import java.security.SecureRandom

/**
 * A flat, single-level subtask stored inside `ReminderMeta.subtasks`.
 *
 * Implements `docs/FORMAT.md` §7 (`Subtask`).
 */
public data class Subtask(
    val id: String,
    val title: String,
    val done: Boolean = false
) {
    internal fun toMetaJsonValue(): MetaJsonValue.ObjectValue = MetaJsonValue.ObjectValue(
        mapOf(
            "done" to MetaJsonValue.Bool(done),
            "id" to MetaJsonValue.StringValue(id),
            "title" to MetaJsonValue.StringValue(title)
        )
    )

    public companion object {
        private const val ID_ALPHABET: String = "abcdefghijklmnopqrstuvwxyz0123456789"
        private const val ID_LENGTH: Int = 6
        private val secureRandom = SecureRandom()

        /**
         * Generates a 6-character lowercase ASCII alphanumeric ID not in [existing]
         * (`docs/FORMAT.md` §7).
         */
        public fun makeID(existing: Set<String>): String {
            while (true) {
                val candidate = buildString(ID_LENGTH) {
                    repeat(ID_LENGTH) {
                        append(ID_ALPHABET[secureRandom.nextInt(ID_ALPHABET.length)])
                    }
                }
                if (candidate !in existing) return candidate
            }
        }
    }
}

/**
 * Structured 5th-column JSON metadata for a reminder (`docs/FORMAT.md` §4 & §12).
 *
 * Decodes leniently per key, preserves unknown top-level keys across round-trips,
 * and encodes byte-identically to Swift via [CanonicalJson].
 */
public data class ReminderMeta(
    val repeatRule: RepeatRule? = null,
    val subtasks: List<Subtask> = emptyList(),
    val completedAt: String? = null,
    val unknownFields: Map<String, MetaJsonValue> = emptyMap()
) {
    public val normalizedCompletedAt: String?
        get() = completedAt?.takeIf { it.isNotEmpty() }

    /**
     * Active-reminder metadata emptiness check (`docs/FORMAT.md` §4.2):
     * intentionally ignores [completedAt] and [unknownFields].
     */
    public val isEmpty: Boolean
        get() = repeatRule == null && subtasks.isEmpty()

    /**
     * Compact canonical JSON string for column 5, or `""` when all known and unknown fields are empty
     * (`docs/FORMAT.md` §4.2–§4.3).
     */
    public val encodedField: String
        get() {
            val cleanCompletedAt = normalizedCompletedAt
            val filteredUnknown = unknownFields.filterKeys { it !in KNOWN_KEYS }
            if (repeatRule == null && subtasks.isEmpty() && cleanCompletedAt == null && filteredUnknown.isEmpty()) {
                return ""
            }
            val map = LinkedHashMap<String, MetaJsonValue>(filteredUnknown.size + 3)
            map.putAll(filteredUnknown)
            if (cleanCompletedAt != null) {
                map["completedAt"] = MetaJsonValue.StringValue(cleanCompletedAt)
            }
            if (repeatRule != null) {
                map["repeat"] = repeatRule.toMetaJsonValue()
            }
            if (subtasks.isNotEmpty()) {
                map["subtasks"] = MetaJsonValue.ArrayValue(subtasks.map { it.toMetaJsonValue() })
            }
            return CanonicalJson.writeObject(map)
        }

    public fun normalized(): ReminderMeta = copy(
        completedAt = normalizedCompletedAt,
        unknownFields = unknownFields.filterKeys { it !in KNOWN_KEYS }
    )

    public companion object {
        public val EMPTY: ReminderMeta = ReminderMeta()
        private val KNOWN_KEYS: Set<String> = setOf("completedAt", "repeat", "subtasks")
        private val json = Json { ignoreUnknownKeys = true }

        /**
         * Leniently decodes a 5th-column JSON string into [ReminderMeta] (`docs/FORMAT.md` §4.4).
         *
         * Empty, malformed, or non-object JSON returns [EMPTY]. Individual invalid known keys
         * degrade without discarding sibling keys. Unknown top-level keys are preserved verbatim.
         */
        public fun decode(field: String): ReminderMeta {
            if (field.isEmpty()) return EMPTY
            val root = try {
                json.parseToJsonElement(field)
            } catch (_: Exception) {
                return EMPTY
            }
            if (root !is JsonObject) return EMPTY

            val completedAt = decodeCompletedAt(root["completedAt"])
            val repeatRule = decodeRepeatRule(root["repeat"])
            val subtasks = decodeSubtasks(root["subtasks"])

            val unknown = LinkedHashMap<String, MetaJsonValue>()
            for ((key, value) in root) {
                if (key !in KNOWN_KEYS) {
                    unknown[key] = MetaJsonValue.fromJsonElement(value)
                }
            }

            return ReminderMeta(
                repeatRule = repeatRule,
                subtasks = subtasks,
                completedAt = completedAt,
                unknownFields = unknown
            )
        }

        private fun decodeCompletedAt(element: JsonElement?): String? {
            val prim = element as? JsonPrimitive ?: return null
            if (!prim.isString) return null
            return prim.content.takeIf { it.isNotEmpty() }
        }

        private fun decodeStrictInt(element: JsonElement?): Int? {
            val prim = element as? JsonPrimitive ?: return null
            if (prim.isString) return null
            if (prim.booleanOrNull != null) return null
            return prim.content.toIntOrNull()
        }

        private fun decodeRepeatRule(element: JsonElement?): RepeatRule? {
            val obj = element as? JsonObject ?: return null
            val unitPrim = obj["unit"] as? JsonPrimitive ?: return null
            if (!unitPrim.isString) return null
            val unit = RepeatUnit.fromWireValue(unitPrim.content) ?: return null

            val every = decodeStrictInt(obj["every"]) ?: return null
            if (every < 1) return null

            val weekend: List<Int>? = if (unit == RepeatUnit.WEEKDAY) {
                decodeWeekend(obj["weekend"])
            } else {
                null
            }

            return RepeatRule.fromDecoded(unit = unit, every = every, strictWeekend = weekend)
        }

        private fun decodeWeekend(element: JsonElement?): List<Int>? {
            val arr = element as? JsonArray ?: return null
            val ints = ArrayList<Int>(arr.size)
            for (item in arr) {
                val v = decodeStrictInt(item) ?: return null
                ints.add(v)
            }
            return RepeatRule.parseStrictWeekend(ints)
        }

        private fun decodeSubtasks(element: JsonElement?): List<Subtask> {
            val arr = element as? JsonArray ?: return emptyList()
            val result = ArrayList<Subtask>(arr.size)
            for (item in arr) {
                val obj = item as? JsonObject ?: continue
                val idPrim = obj["id"] as? JsonPrimitive ?: continue
                val titlePrim = obj["title"] as? JsonPrimitive ?: continue
                val donePrim = obj["done"] as? JsonPrimitive ?: continue
                if (!idPrim.isString || !titlePrim.isString || donePrim.isString) continue
                val done = donePrim.booleanOrNull ?: continue
                val id = idPrim.content
                val title = titlePrim.content
                if (id.isNotEmpty() && title.isNotEmpty()) {
                    result.add(Subtask(id = id, title = title, done = done))
                }
            }
            return result
        }
    }
}
