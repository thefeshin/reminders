package me.thefeshin.reminders.core

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Test

class MarkdownEditingTest {

    @Test
    fun `inline wrapping wraps selection and preserves inner selection`() {
        val bold = MarkdownEditing.apply(MarkdownEditAction.BOLD, "hello world", 6, 11)
        assertEquals("hello **world**", bold.text)
        assertEquals(8, bold.selectionStart)
        assertEquals(13, bold.selectionEnd)

        val italic = MarkdownEditing.apply(MarkdownEditAction.ITALIC, "hello", 5, 5)
        assertEquals("hello__", italic.text)
        assertEquals(6, italic.selectionStart)
        assertEquals(6, italic.selectionEnd)

        val strike = MarkdownEditing.apply(MarkdownEditAction.STRIKETHROUGH, "old", 0, 3)
        assertEquals("~~old~~", strike.text)
        assertEquals(2, strike.selectionStart)
        assertEquals(5, strike.selectionEnd)

        val code = MarkdownEditing.apply(MarkdownEditAction.INLINE_CODE, "cmd", 0, 3)
        assertEquals("`cmd`", code.text)
        assertEquals(1, code.selectionStart)
        assertEquals(4, code.selectionEnd)
    }

    @Test
    fun `link inserts placeholder and positions cursor or selects url`() {
        val empty = MarkdownEditing.apply(MarkdownEditAction.LINK, "see ", 4, 4)
        assertEquals("see [](url)", empty.text)
        assertEquals(5, empty.selectionStart)
        assertEquals(5, empty.selectionEnd)

        val selected = MarkdownEditing.apply(MarkdownEditAction.LINK, "open docs", 5, 9)
        assertEquals("open [docs](url)", selected.text)
        assertEquals(12, selected.selectionStart)
        assertEquals(15, selected.selectionEnd)
    }

    @Test
    fun `line prefixes handle single cursor and multi-line selections`() {
        val heading = MarkdownEditing.apply(MarkdownEditAction.HEADING, "Title", 3, 3)
        assertEquals("## Title", heading.text)
        assertEquals(6, heading.selectionStart)
        assertEquals(6, heading.selectionEnd)

        val numbered = MarkdownEditing.apply(MarkdownEditAction.NUMBERED_LIST, "alpha\nbeta\ngamma", 2, 12)
        assertEquals("1. alpha\n2. beta\n3. gamma", numbered.text)
        assertEquals(0, numbered.selectionStart)
        assertEquals(numbered.text.length, numbered.selectionEnd)

        val checkbox = MarkdownEditing.apply(MarkdownEditAction.CHECKBOX, "a\nb\n", 0, 2)
        assertEquals("- [ ] a\nb\n", checkbox.text)

        val bullet = MarkdownEditing.apply(MarkdownEditAction.BULLET_LIST, "item", 0, 0)
        assertEquals("- item", bullet.text)

        val quote = MarkdownEditing.apply(MarkdownEditAction.QUOTE, "note", 0, 4)
        assertEquals("> note", quote.text)
    }

    @Test
    fun `code block inserts surrounding newlines when needed`() {
        val middle = MarkdownEditing.apply(MarkdownEditAction.CODE_BLOCK, "before x after", 7, 8)
        assertEquals("before \n```\nx\n```\n after", middle.text)
        assertEquals("x", middle.text.substring(middle.selectionStart, middle.selectionEnd))

        val empty = MarkdownEditing.apply(MarkdownEditAction.CODE_BLOCK, "", 0, 0)
        assertEquals("```\n\n```", empty.text)
        assertEquals(4, empty.selectionStart)
        assertEquals(4, empty.selectionEnd)
    }
}
