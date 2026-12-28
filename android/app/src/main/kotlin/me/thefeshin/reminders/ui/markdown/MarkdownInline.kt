package me.thefeshin.reminders.ui.markdown

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle

data class MarkdownInlineColors(
    val text: Color,
    val accent: Color,
    val codeText: Color,
    val codeBackground: Color
)

/**
 * Lightweight, allocation-conscious inline Markdown parser producing a Compose [AnnotatedString]
 * with support for:
 * - `` `inline code` ``
 * - `[label](url)` clickable links
 * - `**bold**` and `__bold__`
 * - `~~strikethrough~~`
 * - `*italic*` and `_italic_`
 * - Bare `http://` and `https://` URLs
 * - Backslash escapes (`\*`, `\_`, `` \` ``, `\[`, `\\`, `\~`)
 */
object MarkdownInline {
    private val BARE_URL_REGEX = Regex("""https?://[^\s<>()\[\]"']+""")

    fun parseParagraph(lines: List<String>, colors: MarkdownInlineColors): AnnotatedString =
        buildAnnotatedString {
            lines.forEachIndexed { index, line ->
                if (index > 0) append('\n')
                appendInline(line, colors)
            }
        }

    fun parse(text: String, colors: MarkdownInlineColors): AnnotatedString =
        buildAnnotatedString {
            appendInline(text, colors)
        }

    private fun AnnotatedString.Builder.appendInline(
        input: String,
        colors: MarkdownInlineColors,
        allowLinks: Boolean = true
    ) {
        val len = input.length
        var i = 0
        val plainBuffer = StringBuilder()

        fun flushPlain() {
            if (plainBuffer.isNotEmpty()) {
                val chunk = plainBuffer.toString()
                plainBuffer.setLength(0)
                if (allowLinks) {
                    appendWithBareUrls(chunk, colors)
                } else {
                    append(chunk)
                }
            }
        }

        while (i < len) {
            val ch = input[i]

            // Backslash escape for punctuation
            if (ch == '\\' && i + 1 < len && input[i + 1] in "\\`*_{}[]()#+-.!~|") {
                plainBuffer.append(input[i + 1])
                i += 2
                continue
            }

            // Inline code: `code`
            if (ch == '`') {
                val close = input.indexOf('`', startIndex = i + 1)
                if (close > i + 1) {
                    flushPlain()
                    withStyle(
                        SpanStyle(
                            fontFamily = FontFamily.Monospace,
                            color = colors.codeText,
                            background = colors.codeBackground
                        )
                    ) {
                        append(input.substring(i + 1, close))
                    }
                    i = close + 1
                    continue
                }
            }

            // Markdown link: [label](url)
            if (allowLinks && ch == '[') {
                val linkMatch = matchLink(input, i)
                if (linkMatch != null) {
                    flushPlain()
                    val (label, url, nextIndex) = linkMatch
                    val linkAnnotation = LinkAnnotation.Url(
                        url = url,
                        styles = TextLinkStyles(
                            style = SpanStyle(
                                color = colors.accent,
                                textDecoration = TextDecoration.Underline
                            )
                        )
                    )
                    withLink(linkAnnotation) {
                        appendInline(label, colors, allowLinks = false)
                    }
                    i = nextIndex
                    continue
                }
            }

            // Strikethrough: ~~text~~
            if (ch == '~' && i + 1 < len && input[i + 1] == '~') {
                val close = findClosingDelimiter(input, "~~", i + 2)
                if (close > i + 2) {
                    flushPlain()
                    withStyle(SpanStyle(textDecoration = TextDecoration.LineThrough)) {
                        appendInline(input.substring(i + 2, close), colors, allowLinks = allowLinks)
                    }
                    i = close + 2
                    continue
                }
            }

            // Bold: **text** or __text__
            if ((ch == '*' || ch == '_') && i + 1 < len && input[i + 1] == ch) {
                val delim = if (ch == '*') "**" else "__"
                val boundaryOk = ch == '*' || isWordBoundaryBefore(input, i)
                if (boundaryOk) {
                    val close = findClosingDelimiter(input, delim, i + 2, requireBoundaryAfter = (ch == '_'))
                    if (close > i + 2) {
                        flushPlain()
                        withStyle(SpanStyle(fontWeight = FontWeight.Bold)) {
                            appendInline(input.substring(i + 2, close), colors, allowLinks = allowLinks)
                        }
                        i = close + 2
                        continue
                    }
                }
            }

            // Italic: *text* or _text_
            if (ch == '*' || ch == '_') {
                val delim = ch.toString()
                val boundaryOk = ch == '*' || isWordBoundaryBefore(input, i)
                if (boundaryOk && i + 1 < len && !input[i + 1].isWhitespace()) {
                    val close = findClosingSingleDelimiter(input, ch, i + 1, requireBoundaryAfter = (ch == '_'))
                    if (close > i + 1) {
                        flushPlain()
                        withStyle(SpanStyle(fontStyle = FontStyle.Italic)) {
                            appendInline(input.substring(i + 1, close), colors, allowLinks = allowLinks)
                        }
                        i = close + 1
                        continue
                    }
                }
            }

            plainBuffer.append(ch)
            i++
        }

        flushPlain()
    }

    private fun AnnotatedString.Builder.appendWithBareUrls(
        text: String,
        colors: MarkdownInlineColors
    ) {
        if (!text.contains("http://") && !text.contains("https://")) {
            append(text)
            return
        }
        var cursor = 0
        for (match in BARE_URL_REGEX.findAll(text)) {
            val rawUrl = match.value
            val trimmedUrl = trimTrailingUrlPunctuation(rawUrl)
            if (trimmedUrl.length <= "https://".length) continue

            val start = match.range.first
            val end = start + trimmedUrl.length
            if (start > cursor) {
                append(text.substring(cursor, start))
            }
            val linkAnnotation = LinkAnnotation.Url(
                url = trimmedUrl,
                styles = TextLinkStyles(
                    style = SpanStyle(
                        color = colors.accent,
                        textDecoration = TextDecoration.Underline
                    )
                )
            )
            withLink(linkAnnotation) {
                append(trimmedUrl)
            }
            cursor = end
        }
        if (cursor < text.length) {
            append(text.substring(cursor))
        }
    }

    private fun trimTrailingUrlPunctuation(url: String): String {
        var end = url.length
        while (end > 0 && url[end - 1] in ".,;:!?") {
            end--
        }
        return url.substring(0, end)
    }

    private data class LinkMatch(val label: String, val url: String, val nextIndex: Int)

    private fun matchLink(input: String, openBracket: Int): LinkMatch? {
        var i = openBracket + 1
        var depth = 0
        while (i < input.length) {
            val ch = input[i]
            if (ch == '\\' && i + 1 < input.length) {
                i += 2
                continue
            }
            if (ch == '[') {
                depth++
            } else if (ch == ']') {
                if (depth == 0) break
                depth--
            }
            i++
        }
        if (i >= input.length || input[i] != ']') return null
        if (i + 1 >= input.length || input[i + 1] != '(') return null

        val label = input.substring(openBracket + 1, i)
        val urlStart = i + 2
        var j = urlStart
        var parenDepth = 0
        while (j < input.length) {
            val ch = input[j]
            if (ch == '(') {
                parenDepth++
            } else if (ch == ')') {
                if (parenDepth == 0) break
                parenDepth--
            } else if (ch.isWhitespace()) {
                return null
            }
            j++
        }
        if (j >= input.length || input[j] != ')') return null
        val url = input.substring(urlStart, j).trim()
        if (url.isEmpty()) return null
        return LinkMatch(label = label, url = url, nextIndex = j + 1)
    }

    private fun isWordBoundaryBefore(input: String, index: Int): Boolean {
        if (index == 0) return true
        return !input[index - 1].isLetterOrDigit()
    }

    private fun isWordBoundaryAfter(input: String, afterEndIndex: Int): Boolean {
        if (afterEndIndex >= input.length) return true
        return !input[afterEndIndex].isLetterOrDigit()
    }

    private fun findClosingDelimiter(
        input: String,
        delim: String,
        startIndex: Int,
        requireBoundaryAfter: Boolean = false
    ): Int {
        var idx = startIndex
        while (idx <= input.length - delim.length) {
            val found = input.indexOf(delim, startIndex = idx)
            if (found < 0) return -1
            if (found > startIndex &&
                !input[found - 1].isWhitespace() &&
                (!requireBoundaryAfter || isWordBoundaryAfter(input, found + delim.length))
            ) {
                return found
            }
            idx = found + 1
        }
        return -1
    }

    private fun findClosingSingleDelimiter(
        input: String,
        delim: Char,
        startIndex: Int,
        requireBoundaryAfter: Boolean
    ): Int {
        var idx = startIndex
        while (idx < input.length) {
            val ch = input[idx]
            if (ch == '\\' && idx + 1 < input.length) {
                idx += 2
                continue
            }
            if (ch == delim) {
                val isDouble = (idx + 1 < input.length && input[idx + 1] == delim)
                if (!isDouble &&
                    idx > startIndex &&
                    !input[idx - 1].isWhitespace() &&
                    (!requireBoundaryAfter || isWordBoundaryAfter(input, idx + 1))
                ) {
                    return idx
                }
            }
            idx++
        }
        return -1
    }
}
