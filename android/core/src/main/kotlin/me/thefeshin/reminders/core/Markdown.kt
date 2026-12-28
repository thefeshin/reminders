package me.thefeshin.reminders.core

/**
 * Column alignment in a GFM table (`docs/FORMAT.md` §11.2.3 & §11.4).
 */
public enum class MDAlignment(public val wireValue: String) {
    LEADING("leading"),
    CENTER("center"),
    TRAILING("trailing")
}

/**
 * List kind (`docs/FORMAT.md` §11.2.6 & §11.4).
 */
public sealed interface MDListKind {
    public data object Unordered : MDListKind
    public data class Ordered(public val start: Int) : MDListKind
}

/**
 * Single item inside an [MDBlock.ListBlock] (`docs/FORMAT.md` §11.2.6 & §11.4).
 */
public data class MDListItem(
    val text: String,
    val isTask: Boolean = false,
    val isChecked: Boolean = false,
    val children: List<MDBlock> = emptyList()
)

/**
 * Parsed GFM table (`docs/FORMAT.md` §11.2.3 & §11.4).
 */
public data class MDTable(
    val headers: List<String>,
    val alignments: List<MDAlignment>,
    val rows: List<List<String>>
)

/**
 * Canonical block-level markdown AST (`docs/FORMAT.md` §11).
 */
public sealed interface MDBlock {
    public data class Heading(public val level: Int, public val text: String) : MDBlock
    public data class Paragraph(public val lines: List<String>) : MDBlock
    public data class Command(public val command: String) : MDBlock
    public data class CodeBlock(public val language: String?, public val code: String) : MDBlock
    public data class ListBlock(public val kind: MDListKind, public val items: List<MDListItem>) : MDBlock
    public data class Quote(public val blocks: List<MDBlock>) : MDBlock
    public data object Rule : MDBlock
    public data class Table(public val table: MDTable) : MDBlock
    public data class Image(public val alt: String, public val url: String) : MDBlock
}

/**
 * Canonical block-only markdown parser for reminder notes.
 *
 * Implements `docs/FORMAT.md` §11 (`MDParser`) in full, including strict priority order,
 * indentation/dedent rules, GFM tables, legacy standalone command lines, and explicit HTTP(S)
 * image URL validation.
 */
public object MDParser {

    /**
     * Parses decoded markdown [notes] into a list of canonical [MDBlock]s (`docs/FORMAT.md` §11.1–§11.2).
     */
    public fun parse(notes: String): List<MDBlock> {
        if (notes.isEmpty()) return emptyList()
        val normalized = notes
            .replace("\r\n", "\n")
            .replace("\r", "\n")
        val lines = normalized.split('\n')
        return parseBlocks(lines)
    }

    /**
     * Extracts runnable commands and non-empty fenced code blocks in pre-order depth-first order
     * (`docs/FORMAT.md` §11.3).
     */
    public fun codeCommands(inBlocks: List<MDBlock>): List<String> {
        val result = ArrayList<String>()
        collectCodeCommands(inBlocks, result)
        return result
    }

    private fun collectCodeCommands(blocks: List<MDBlock>, result: MutableList<String>) {
        for (block in blocks) {
            when (block) {
                is MDBlock.Command -> result.add(block.command)
                is MDBlock.CodeBlock -> if (block.code.isNotEmpty()) result.add(block.code)
                is MDBlock.Quote -> collectCodeCommands(block.blocks, result)
                is MDBlock.ListBlock -> {
                    for (item in block.items) {
                        collectCodeCommands(item.children, result)
                    }
                }
                is MDBlock.Heading,
                is MDBlock.Paragraph,
                MDBlock.Rule,
                is MDBlock.Table,
                is MDBlock.Image -> Unit
            }
        }
    }

    // MARK: - Block Parsing

    private fun parseBlocks(lines: List<String>): List<MDBlock> {
        val blocks = ArrayList<MDBlock>()
        var i = 0

        while (i < lines.size) {
            val line = lines[i]

            if (isBlank(line)) {
                i++
                continue
            }

            val fence = parseFenceOpen(line)
            if (fence != null) {
                val (block, nextIndex) = parseFencedCode(lines, i, fence)
                blocks.add(block)
                i = nextIndex
                continue
            }

            val heading = parseHeading(line)
            if (heading != null) {
                blocks.add(heading)
                i++
                continue
            }

            val tableResult = parseTable(lines, i)
            if (tableResult != null) {
                blocks.add(MDBlock.Table(tableResult.first))
                i = tableResult.second
                continue
            }

            if (isHorizontalRule(line)) {
                blocks.add(MDBlock.Rule)
                i++
                continue
            }

            if (isQuoteLine(line)) {
                val (block, nextIndex) = parseQuote(lines, i)
                blocks.add(block)
                i = nextIndex
                continue
            }

            if (parseListMarker(line) != null) {
                val (block, nextIndex) = parseList(lines, i)
                blocks.add(block)
                i = nextIndex
                continue
            }

            val cmd = parseLegacyCommand(line)
            if (cmd != null) {
                blocks.add(MDBlock.Command(cmd))
                i++
                continue
            }

            val image = parseImageLine(line)
            if (image != null) {
                blocks.add(image)
                i++
                continue
            }

            val paragraphLines = ArrayList<String>()
            paragraphLines.add(line)
            i++
            while (i < lines.size) {
                val candidate = lines[i]
                if (isBlank(candidate) || startsBlock(lines, i)) {
                    break
                }
                paragraphLines.add(candidate)
                i++
            }
            blocks.add(MDBlock.Paragraph(paragraphLines))
        }

        return blocks
    }

    private fun startsBlock(lines: List<String>, index: Int): Boolean {
        val line = lines[index]
        if (parseFenceOpen(line) != null) return true
        if (parseHeading(line) != null) return true
        if (parseTable(lines, index) != null) return true
        if (isHorizontalRule(line)) return true
        if (isQuoteLine(line)) return true
        if (parseListMarker(line) != null) return true
        if (parseLegacyCommand(line) != null) return true
        if (parseImageLine(line) != null) return true
        return false
    }

    // MARK: - Helpers

    private fun isBlank(line: String): Boolean {
        var i = 0
        while (i < line.length) {
            val cp = line.codePointAt(i)
            if (!isUnicodeWhitespace(cp)) return false
            i += Character.charCount(cp)
        }
        return true
    }

    private fun leadingIndent(line: String): Int {
        var count = 0
        for (i in 0 until line.length) {
            when (line[i]) {
                ' ' -> count += 1
                '\t' -> count += 4
                else -> return count
            }
        }
        return count
    }

    private fun stripIndent(line: String, columns: Int): String {
        if (columns <= 0) return line
        var remaining = columns
        var idx = 0
        while (idx < line.length && remaining > 0) {
            when (line[idx]) {
                ' ' -> {
                    remaining -= 1
                    idx += 1
                }
                '\t' -> {
                    if (remaining >= 4) {
                        remaining -= 4
                        idx += 1
                    } else {
                        val leftoverSpaces = " ".repeat(4 - remaining)
                        return leftoverSpaces + line.substring(idx + 1)
                    }
                }
                else -> break
            }
        }
        return line.substring(idx)
    }

    // MARK: - Fenced Code (§11.2.1)

    private data class FenceOpen(
        val char: Char,
        val count: Int,
        val indent: Int,
        val language: String?
    )

    private fun parseFenceOpen(line: String): FenceOpen? {
        val indent = leadingIndent(line)
        if (indent > 3) return null
        val stripped = line.dropWhile { it == ' ' }
        if (stripped.isEmpty()) return null
        val first = stripped[0]
        if (first != '`' && first != '~') return null
        var fenceCount = 0
        while (fenceCount < stripped.length && stripped[fenceCount] == first) {
            fenceCount++
        }
        if (fenceCount < 3) return null
        val rest = stripped.substring(fenceCount)
        if (first == '`' && '`' in rest) return null
        val info = trimHorizontalWhitespace(rest)
        return FenceOpen(
            char = first,
            count = fenceCount,
            indent = indent,
            language = info.ifEmpty { null }
        )
    }

    private fun isFenceClose(line: String, open: FenceOpen): Boolean {
        if (leadingIndent(line) > 3) return false
        val stripped = line.dropWhile { it == ' ' }
        var fenceCount = 0
        while (fenceCount < stripped.length && stripped[fenceCount] == open.char) {
            fenceCount++
        }
        if (fenceCount < open.count) return false
        val rest = stripped.substring(fenceCount)
        return isBlank(rest)
    }

    private fun parseFencedCode(
        lines: List<String>,
        startIndex: Int,
        open: FenceOpen
    ): Pair<MDBlock, Int> {
        val body = ArrayList<String>()
        var i = startIndex + 1
        while (i < lines.size) {
            if (isFenceClose(lines[i], open)) {
                i++
                break
            }
            val contentLine = if (open.indent > 0) stripIndent(lines[i], open.indent) else lines[i]
            body.add(contentLine)
            i++
        }
        return MDBlock.CodeBlock(language = open.language, code = body.joinToString("\n")) to i
    }

    // MARK: - Headings (§11.2.2)

    private fun parseHeading(line: String): MDBlock? {
        if (leadingIndent(line) > 3) return null
        val stripped = line.dropWhile { it == ' ' }
        var hashes = 0
        while (hashes < stripped.length && stripped[hashes] == '#') {
            hashes++
        }
        if (hashes !in 1..6) return null
        val afterHashes = stripped.substring(hashes)
        if (afterHashes.isNotEmpty() && afterHashes[0] != ' ' && afterHashes[0] != '\t') {
            return null
        }
        var text = trimHorizontalWhitespace(afterHashes)
        if (text.endsWith('#')) {
            val candidate = text.dropLastWhile { it == '#' }
            if (candidate.isEmpty() || candidate.last() == ' ' || candidate.last() == '\t') {
                text = trimHorizontalWhitespace(candidate)
            }
        }
        return MDBlock.Heading(level = hashes, text = text)
    }

    // MARK: - Horizontal Rule (§11.2.4)

    private fun isHorizontalRule(line: String): Boolean {
        if (leadingIndent(line) > 3) return false
        val trimmed = trimHorizontalWhitespace(line)
        if (trimmed.isEmpty()) return false
        val marker = trimmed[0]
        if (marker != '-' && marker != '*' && marker != '_') return false
        var markerCount = 0
        for (i in 0 until trimmed.length) {
            val ch = trimmed[i]
            if (ch == marker) {
                markerCount++
            } else if (ch != ' ' && ch != '\t') {
                return false
            }
        }
        return markerCount >= 3
    }

    // MARK: - Block Quotes (§11.2.5)

    private fun isQuoteLine(line: String): Boolean {
        if (leadingIndent(line) > 3) return false
        val stripped = line.dropWhile { it == ' ' }
        return stripped.isNotEmpty() && stripped[0] == '>'
    }

    private fun stripQuotePrefix(line: String): String {
        val stripped = line.dropWhile { it == ' ' }
        if (stripped.isEmpty() || stripped[0] != '>') return line
        val afterArrow = stripped.substring(1)
        return if (afterArrow.isNotEmpty() && afterArrow[0] == ' ') {
            afterArrow.substring(1)
        } else {
            afterArrow
        }
    }

    private fun parseQuote(lines: List<String>, startIndex: Int): Pair<MDBlock, Int> {
        val innerLines = ArrayList<String>()
        var i = startIndex
        while (i < lines.size && isQuoteLine(lines[i])) {
            innerLines.add(stripQuotePrefix(lines[i]))
            i++
        }
        return MDBlock.Quote(parseBlocks(innerLines)) to i
    }

    // MARK: - Lists (§11.2.6)

    private data class ListMarker(
        val indent: Int,
        val isOrdered: Boolean,
        val startNumber: Int,
        val isTask: Boolean,
        val isChecked: Boolean,
        val text: String
    )

    private fun isAsciiDigit(ch: Char): Boolean = ch in '0'..'9'

    private fun parseListMarker(line: String): ListMarker? {
        if (isHorizontalRule(line)) return null
        val indent = leadingIndent(line)
        val rest = stripIndent(line, indent)
        if (rest.isEmpty()) return null
        val first = rest[0]

        if (first == '-' || first == '*' || first == '+') {
            if (rest.length < 2) return null
            val space = rest[1]
            if (space != ' ' && space != '\t') return null
            val content = trimHorizontalWhitespace(rest.substring(2))
            val (isTask, isChecked, text) = extractTaskPrefix(content)
            return ListMarker(
                indent = indent,
                isOrdered = false,
                startNumber = 1,
                isTask = isTask,
                isChecked = isChecked,
                text = text
            )
        }

        if (isAsciiDigit(first)) {
            var digitCount = 0
            while (digitCount < rest.length && isAsciiDigit(rest[digitCount])) {
                digitCount++
            }
            if (digitCount !in 1..9) return null
            val number = rest.substring(0, digitCount).toIntOrNull() ?: return null
            if (digitCount + 1 >= rest.length) return null
            val punct = rest[digitCount]
            if (punct != '.' && punct != ')') return null
            val space = rest[digitCount + 1]
            if (space != ' ' && space != '\t') return null
            val content = trimHorizontalWhitespace(rest.substring(digitCount + 2))
            val (isTask, isChecked, text) = extractTaskPrefix(content)
            return ListMarker(
                indent = indent,
                isOrdered = true,
                startNumber = number,
                isTask = isTask,
                isChecked = isChecked,
                text = text
            )
        }

        return null
    }

    private fun extractTaskPrefix(content: String): Triple<Boolean, Boolean, String> {
        if (content.length < 3 || content[0] != '[') {
            return Triple(false, false, content)
        }
        val mark = content[1]
        if (content[2] != ']' || (mark != ' ' && mark != 'x' && mark != 'X')) {
            return Triple(false, false, content)
        }
        if (content.length == 3) {
            return Triple(true, mark != ' ', "")
        }
        val after = content[3]
        if (after != ' ' && after != '\t') {
            return Triple(false, false, content)
        }
        val remainder = trimHorizontalWhitespace(content.substring(4))
        return Triple(true, mark != ' ', remainder)
    }

    private fun parseList(lines: List<String>, startIndex: Int): Pair<MDBlock, Int> {
        val firstMarker = parseListMarker(lines[startIndex])
            ?: return MDBlock.Paragraph(listOf(lines[startIndex])) to (startIndex + 1)
        val baseIndent = firstMarker.indent
        val listIsOrdered = firstMarker.isOrdered
        val kind: MDListKind = if (listIsOrdered) {
            MDListKind.Ordered(start = firstMarker.startNumber)
        } else {
            MDListKind.Unordered
        }

        val items = ArrayList<MDListItem>()
        var i = startIndex

        while (i < lines.size) {
            if (isBlank(lines[i])) {
                var lookahead = i + 1
                while (lookahead < lines.size && isBlank(lines[lookahead])) {
                    lookahead++
                }
                if (lookahead < lines.size) {
                    val nextMarker = parseListMarker(lines[lookahead])
                    if (nextMarker != null &&
                        nextMarker.isOrdered == listIsOrdered &&
                        nextMarker.indent >= baseIndent &&
                        nextMarker.indent < baseIndent + 2
                    ) {
                        i = lookahead
                    } else {
                        break
                    }
                } else {
                    break
                }
            }

            val marker = parseListMarker(lines[i])
            if (marker == null ||
                marker.isOrdered != listIsOrdered ||
                marker.indent < baseIndent ||
                marker.indent >= baseIndent + 2
            ) {
                break
            }

            i++

            val childLines = ArrayList<String>()
            while (i < lines.size) {
                val candidate = lines[i]
                if (isBlank(candidate)) {
                    var lookahead = i + 1
                    while (lookahead < lines.size && isBlank(lines[lookahead])) {
                        lookahead++
                    }
                    if (lookahead < lines.size && leadingIndent(lines[lookahead]) >= baseIndent + 2) {
                        childLines.add("")
                        i++
                        continue
                    } else {
                        break
                    }
                }
                if (leadingIndent(candidate) >= baseIndent + 2) {
                    childLines.add(candidate)
                    i++
                } else {
                    break
                }
            }

            val children: List<MDBlock> = if (childLines.isEmpty()) {
                emptyList()
            } else {
                val minChildIndent = childLines
                    .asSequence()
                    .filter { !isBlank(it) }
                    .map(::leadingIndent)
                    .minOrNull() ?: (baseIndent + 2)
                val dedented = childLines.map { childLine ->
                    if (isBlank(childLine)) "" else stripIndent(childLine, minChildIndent)
                }
                parseBlocks(dedented)
            }

            items.add(
                MDListItem(
                    text = marker.text,
                    isTask = marker.isTask,
                    isChecked = marker.isChecked,
                    children = children
                )
            )
        }

        return MDBlock.ListBlock(kind = kind, items = items) to i
    }

    // MARK: - Tables (§11.2.3)

    private fun splitTableCells(line: String): List<String> {
        var trimmed = trimHorizontalWhitespace(line)
        if (trimmed.startsWith('|')) {
            trimmed = trimmed.substring(1)
        }
        if (trimmed.endsWith('|') && !trimmed.endsWith("\\|")) {
            trimmed = trimmed.substring(0, trimmed.length - 1)
        }

        val cells = ArrayList<String>()
        val current = StringBuilder()
        var escaped = false
        for (i in 0 until trimmed.length) {
            val ch = trimmed[i]
            if (escaped) {
                if (ch == '|') {
                    current.append('|')
                } else {
                    current.append('\\')
                    current.append(ch)
                }
                escaped = false
            } else if (ch == '\\') {
                escaped = true
            } else if (ch == '|') {
                cells.add(trimHorizontalWhitespace(current.toString()))
                current.setLength(0)
            } else {
                current.append(ch)
            }
        }
        if (escaped) {
            current.append('\\')
        }
        cells.add(trimHorizontalWhitespace(current.toString()))
        return cells
    }

    private fun parseTableAlignments(line: String): List<MDAlignment>? {
        if ('|' !in line) return null
        val rawCells = splitTableCells(line)
        if (rawCells.isEmpty()) return null

        val alignments = ArrayList<MDAlignment>(rawCells.size)
        for (cell in rawCells) {
            if (cell.isEmpty()) return null
            val startsColon = cell.startsWith(':')
            val endsColon = cell.endsWith(':')
            var start = if (startsColon) 1 else 0
            var end = cell.length
            if (endsColon && end > start) {
                end -= 1
            }
            if (start >= end) return null
            for (k in start until end) {
                if (cell[k] != '-') return null
            }
            alignments.add(
                when {
                    startsColon && endsColon -> MDAlignment.CENTER
                    endsColon -> MDAlignment.TRAILING
                    else -> MDAlignment.LEADING
                }
            )
        }
        return alignments
    }

    private fun parseTable(lines: List<String>, startIndex: Int): Pair<MDTable, Int>? {
        if (startIndex + 1 >= lines.size) return null
        val headerLine = lines[startIndex]
        val delimiterLine = lines[startIndex + 1]
        if ('|' !in headerLine) return null
        val alignments = parseTableAlignments(delimiterLine) ?: return null

        val headers = splitTableCells(headerLine)
        if (headers.size != alignments.size || headers.isEmpty()) return null

        val rows = ArrayList<List<String>>()
        var i = startIndex + 2
        while (i < lines.size) {
            val line = lines[i]
            if (isBlank(line) || '|' !in line) break
            if (parseFenceOpen(line) != null ||
                parseHeading(line) != null ||
                isHorizontalRule(line) ||
                isQuoteLine(line)
            ) {
                break
            }
            val raw = splitTableCells(line)
            val normalizedRow = when {
                raw.size < headers.size -> raw + List(headers.size - raw.size) { "" }
                raw.size > headers.size -> raw.subList(0, headers.size).toList()
                else -> raw
            }
            rows.add(normalizedRow)
            i++
        }

        return MDTable(headers = headers, alignments = alignments, rows = rows) to i
    }

    // MARK: - Legacy Command Line (§11.2.7)

    private fun parseLegacyCommand(line: String): String? {
        val trimmed = trimHorizontalWhitespace(line)
        if (trimmed.length < 3 || !trimmed.startsWith('`') || !trimmed.endsWith('`')) {
            return null
        }
        val inner = trimmed.substring(1, trimmed.length - 1)
        if (inner.isEmpty() || '`' in inner) return null
        return inner
    }

    // MARK: - Standalone Image Line (§11.2.8)

    private fun startsWithAsciiIgnoreCase(s: String, prefix: String): Boolean {
        if (s.length < prefix.length) return false
        for (i in 0 until prefix.length) {
            val sc = s[i]
            val pc = prefix[i]
            val lowerSc = if (sc in 'A'..'Z') (sc.code + 32).toChar() else sc
            if (lowerSc != pc) return false
        }
        return true
    }

    private fun isValidImageURL(urlString: String): Boolean {
        if (urlString.isEmpty()) return false
        var idx = 0
        while (idx < urlString.length) {
            val cp = urlString.codePointAt(idx)
            if (isUnicodeWhitespace(cp) || cp < 0x20 || cp == 0x7F) {
                return false
            }
            idx += Character.charCount(cp)
        }

        val authorityStart = when {
            startsWithAsciiIgnoreCase(urlString, "https://") -> 8
            startsWithAsciiIgnoreCase(urlString, "http://") -> 7
            else -> return false
        }

        val remainder = urlString.substring(authorityStart)
        var authorityEnd = remainder.length
        for (i in 0 until remainder.length) {
            val ch = remainder[i]
            if (ch == '/' || ch == '?' || ch == '#') {
                authorityEnd = i
                break
            }
        }
        var authority = remainder.substring(0, authorityEnd)
        val atIndex = authority.lastIndexOf('@')
        if (atIndex >= 0) {
            authority = authority.substring(atIndex + 1)
        }
        if (authority.isEmpty()) return false

        if (authority.startsWith('[')) {
            val closeBracket = authority.indexOf(']')
            if (closeBracket < 0) return false
            val ipv6Inner = authority.substring(1, closeBracket)
            if (ipv6Inner.isEmpty()) return false
            val afterBracket = authority.substring(closeBracket + 1)
            if (afterBracket.isNotEmpty()) {
                if (!afterBracket.startsWith(':')) return false
                val port = afterBracket.substring(1)
                if (!port.all(::isAsciiDigit)) return false
            }
            return true
        }

        val colonIndex = authority.indexOf(':')
        if (colonIndex >= 0) {
            val host = authority.substring(0, colonIndex)
            val port = authority.substring(colonIndex + 1)
            if (host.isEmpty() || !port.all(::isAsciiDigit)) return false
            return true
        }

        return true
    }

    private fun parseImageLine(line: String): MDBlock? {
        val trimmed = trimHorizontalWhitespace(line)
        if (!trimmed.startsWith("![") || !trimmed.endsWith(')')) return null
        val body = trimmed.substring(2, trimmed.length - 1)
        val splitIdx = body.indexOf("](")
        if (splitIdx < 0) return null
        val alt = body.substring(0, splitIdx)
        val urlString = trimHorizontalWhitespace(body.substring(splitIdx + 2))
        if (']' in alt || ')' in urlString || !isValidImageURL(urlString)) return null
        return MDBlock.Image(alt = alt, url = urlString)
    }
}
