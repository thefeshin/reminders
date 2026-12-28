package me.thefeshin.reminders.core

/**
 * Formatting actions supported by the markdown notes toolbar.
 *
 * Ported from `ios/WorkReminders/Shared/MarkdownEditing.swift`.
 */
public enum class MarkdownEditAction {
    BOLD,
    ITALIC,
    STRIKETHROUGH,
    HEADING,
    BULLET_LIST,
    NUMBERED_LIST,
    CHECKBOX,
    QUOTE,
    INLINE_CODE,
    CODE_BLOCK,
    LINK
}

/**
 * Result of applying a [MarkdownEditAction] to a text buffer with a UTF-16 selection range
 * (`start` inclusive, `end` exclusive).
 */
public data class MarkdownEditResult(
    val text: String,
    val selectionStart: Int,
    val selectionEnd: Int
)

/**
 * Pure markdown toolbar transformations matching the iPhone composer behavior.
 */
public object MarkdownEditing {

    public fun apply(
        action: MarkdownEditAction,
        text: String,
        selectionStart: Int,
        selectionEnd: Int
    ): MarkdownEditResult {
        val rawStart = selectionStart.coerceIn(0, text.length)
        val rawEnd = selectionEnd.coerceIn(0, text.length)
        val start = minOf(rawStart, rawEnd)
        val end = maxOf(rawStart, rawEnd)

        return when (action) {
            MarkdownEditAction.BOLD -> wrap("**", "**", text, start, end)
            MarkdownEditAction.ITALIC -> wrap("_", "_", text, start, end)
            MarkdownEditAction.STRIKETHROUGH -> wrap("~~", "~~", text, start, end)
            MarkdownEditAction.INLINE_CODE -> wrap("`", "`", text, start, end)
            MarkdownEditAction.HEADING -> prefixLines(text, start, end) { "## " }
            MarkdownEditAction.BULLET_LIST -> prefixLines(text, start, end) { "- " }
            MarkdownEditAction.NUMBERED_LIST -> prefixLines(text, start, end) { idx -> "${idx + 1}. " }
            MarkdownEditAction.CHECKBOX -> prefixLines(text, start, end) { "- [ ] " }
            MarkdownEditAction.QUOTE -> prefixLines(text, start, end) { "> " }
            MarkdownEditAction.CODE_BLOCK -> applyCodeBlock(text, start, end)
            MarkdownEditAction.LINK -> applyLink(text, start, end)
        }
    }

    private fun wrap(
        prefix: String,
        suffix: String,
        text: String,
        start: Int,
        end: Int
    ): MarkdownEditResult {
        val selected = text.substring(start, end)
        val replacement = prefix + selected + suffix
        val updated = text.replaceRange(start, end, replacement)
        val innerStart = start + prefix.length
        val innerEnd = innerStart + selected.length
        return MarkdownEditResult(updated, innerStart, innerEnd)
    }

    private fun applyLink(text: String, start: Int, end: Int): MarkdownEditResult {
        val selected = text.substring(start, end)
        val placeholderUrl = "url"
        return if (selected.isEmpty()) {
            val replacement = "[]($placeholderUrl)"
            val updated = text.replaceRange(start, end, replacement)
            val cursor = start + 1
            MarkdownEditResult(updated, cursor, cursor)
        } else {
            val replacement = "[$selected]($placeholderUrl)"
            val updated = text.replaceRange(start, end, replacement)
            val urlStart = start + 1 + selected.length + 2
            val urlEnd = urlStart + placeholderUrl.length
            MarkdownEditResult(updated, urlStart, urlEnd)
        }
    }

    private fun prefixLines(
        text: String,
        start: Int,
        end: Int,
        prefixForLine: (Int) -> String
    ): MarkdownEditResult {
        val lineStart = startOfLine(text, start)
        val effectiveEnd = if (end > start && text[end - 1] == '\n') end - 1 else end
        val lineEnd = endOfLine(text, effectiveEnd)

        val covered = text.substring(lineStart, lineEnd)
        val lines = covered.split('\n')

        var firstPrefixLen = 0
        val prefixed = lines.mapIndexed { idx, line ->
            val prefix = prefixForLine(idx)
            if (idx == 0) firstPrefixLen = prefix.length
            prefix + line
        }
        val replacement = prefixed.joinToString("\n")
        val updated = text.replaceRange(lineStart, lineEnd, replacement)

        return if (start == end) {
            val cursor = start + firstPrefixLen
            MarkdownEditResult(updated, cursor, cursor)
        } else {
            MarkdownEditResult(updated, lineStart, lineStart + replacement.length)
        }
    }

    private fun startOfLine(text: String, index: Int): Int {
        var cursor = index
        while (cursor > 0 && text[cursor - 1] != '\n') {
            cursor--
        }
        return cursor
    }

    private fun endOfLine(text: String, index: Int): Int {
        var cursor = index
        while (cursor < text.length && text[cursor] != '\n') {
            cursor++
        }
        return cursor
    }

    private fun applyCodeBlock(text: String, start: Int, end: Int): MarkdownEditResult {
        val needsLeadingNewline = start > 0 && text[start - 1] != '\n'
        val needsTrailingNewline = end < text.length && text[end] != '\n'

        val lead = if (needsLeadingNewline) "\n" else ""
        val trail = if (needsTrailingNewline) "\n" else ""
        val openFence = "```\n"
        val closeFence = "\n```"

        var selected = text.substring(start, end)
        if (selected.endsWith("\n")) {
            selected = selected.dropLast(1)
        }

        val replacement = lead + openFence + selected + closeFence + trail
        val updated = text.replaceRange(start, end, replacement)
        val contentStart = start + lead.length + openFence.length
        val contentEnd = contentStart + selected.length
        return MarkdownEditResult(updated, contentStart, contentEnd)
    }
}
