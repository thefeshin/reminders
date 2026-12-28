package me.thefeshin.reminders.core

import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets

/**
 * File-level UTF-8 and line-ending utilities for `reminders.tsv` and `completed.tsv`.
 *
 * Implements `docs/FORMAT.md` §1.2 (Encoding & BOM) and §1.3 (Line Endings & Trailing Newline).
 */
public object FileCodec {
    private const val BOM: Char = '\uFEFF'

    /**
     * Decodes raw file bytes as strict UTF-8.
     *
     * Throws [CharacterCodingException] if [bytes] contains any invalid UTF-8 byte sequence,
     * ensuring callers abort reads/writes rather than corrupting files (`docs/FORMAT.md` §1.2).
     */
    @Throws(CharacterCodingException::class)
    public fun decodeUtf8Strict(bytes: ByteArray): String {
        val decoder = StandardCharsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
        return decoder.decode(ByteBuffer.wrap(bytes)).toString()
    }

    /**
     * Encodes [text] as UTF-8 bytes without a BOM (`docs/FORMAT.md` §1.2).
     */
    public fun encodeUtf8(text: String): ByteArray = text.toByteArray(StandardCharsets.UTF_8)

    /**
     * Canonical line splitter (`docs/FORMAT.md` §1.2–§1.3):
     * - Strips at most one leading UTF-8 BOM (`U+FEFF`).
     * - Splits on `\r\n`, `\r`, and `\n` (`\r\n` is one break, never two).
     * - Drops the single trailing empty element produced by a final line terminator.
     */
    public fun splitLines(text: String): List<String> {
        val start = if (text.isNotEmpty() && text[0] == BOM) 1 else 0
        if (start >= text.length) return emptyList()

        val lines = ArrayList<String>()
        var lineStart = start
        var i = start
        val len = text.length

        while (i < len) {
            val ch = text[i]
            if (ch == '\r') {
                lines.add(text.substring(lineStart, i))
                i = if (i + 1 < len && text[i + 1] == '\n') i + 2 else i + 1
                lineStart = i
            } else if (ch == '\n') {
                lines.add(text.substring(lineStart, i))
                i += 1
                lineStart = i
            } else {
                i += 1
            }
        }

        if (lineStart < len) {
            lines.add(text.substring(lineStart, len))
        }
        return lines
    }

    /**
     * Joins [lines] with Unix LF (`\n`) and a single trailing LF when non-empty,
     * or returns `""` (0 bytes) when [lines] is empty (`docs/FORMAT.md` §1.3).
     */
    public fun joinLines(lines: List<String>): String {
        if (lines.isEmpty()) return ""
        return lines.joinToString(separator = "\n", postfix = "\n")
    }
}

/**
 * Matches Swift's `Character.isWhitespace` / `CharacterSet.whitespacesAndNewlines`:
 * ASCII control whitespace (`\t`, `\n`, `\u000B`, `\f`, `\r`, `\u0085`) and Unicode
 * General Categories Zs (space separator, including NBSP `U+00A0`), Zl, and Zp.
 */
internal fun isUnicodeWhitespace(codePoint: Int): Boolean {
    if (codePoint == 0x20 || codePoint == 0x09 || codePoint == 0x0A ||
        codePoint == 0x0B || codePoint == 0x0C || codePoint == 0x0D || codePoint == 0x85
    ) {
        return true
    }
    return when (Character.getType(codePoint).toByte()) {
        Character.SPACE_SEPARATOR,
        Character.LINE_SEPARATOR,
        Character.PARAGRAPH_SEPARATOR -> true
        else -> false
    }
}

internal fun isUnicodeWhitespace(ch: Char): Boolean = isUnicodeWhitespace(ch.code)

/**
 * Matches Swift's `CharacterSet.whitespaces` (horizontal whitespace: `\t` and Unicode category Zs).
 */
internal fun isHorizontalWhitespace(ch: Char): Boolean {
    if (ch == ' ' || ch == '\t') return true
    return Character.getType(ch).toByte() == Character.SPACE_SEPARATOR
}

internal fun trimHorizontalWhitespace(s: String): String {
    var start = 0
    var end = s.length
    while (start < end && isHorizontalWhitespace(s[start])) start++
    while (end > start && isHorizontalWhitespace(s[end - 1])) end--
    return if (start == 0 && end == s.length) s else s.substring(start, end)
}

internal fun trimTrailingUnicodeWhitespace(s: String): String {
    var end = s.length
    while (end > 0) {
        val cp = Character.codePointBefore(s, end)
        if (!isUnicodeWhitespace(cp)) break
        end -= Character.charCount(cp)
    }
    return if (end == s.length) s else s.substring(0, end)
}

/**
 * Compares two strings in Unicode scalar (code-point) / UTF-8 byte order,
 * matching Swift's `String.<` and `docs/FORMAT.md` §1.5 & §4.3.
 */
internal fun compareByCodePoints(a: String, b: String): Int {
    var ia = 0
    var ib = 0
    val la = a.length
    val lb = b.length
    while (ia < la && ib < lb) {
        val cpa = a.codePointAt(ia)
        val cpb = b.codePointAt(ib)
        if (cpa != cpb) return cpa.compareTo(cpb)
        ia += Character.charCount(cpa)
        ib += Character.charCount(cpb)
    }
    return (la - ia).compareTo(lb - ib)
}
