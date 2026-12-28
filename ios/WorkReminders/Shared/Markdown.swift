import Foundation

// MARK: - Markdown AST

enum MDAlignment: Equatable, Hashable, Sendable {
    case leading
    case center
    case trailing
}

enum MDListKind: Equatable, Hashable, Sendable {
    case unordered
    case ordered(start: Int)
}

struct MDListItem: Equatable, Hashable, Sendable {
    let text: String
    let isTask: Bool
    let isChecked: Bool
    let children: [MDBlock]

    init(
        text: String,
        isTask: Bool = false,
        isChecked: Bool = false,
        children: [MDBlock] = []
    ) {
        self.text = text
        self.isTask = isTask
        self.isChecked = isChecked
        self.children = children
    }
}

struct MDTable: Equatable, Hashable, Sendable {
    let headers: [String]
    let alignments: [MDAlignment]
    let rows: [[String]]
}

indirect enum MDBlock: Equatable, Hashable, Sendable {
    case heading(level: Int, text: String)
    case paragraph([String])
    case command(String)
    case codeBlock(language: String?, code: String)
    case list(kind: MDListKind, items: [MDListItem])
    case quote([MDBlock])
    case rule
    case table(MDTable)
    case image(alt: String, url: String)
}

// MARK: - Markdown Parser

enum MDParser {
    static func parse(_ notes: String) -> [MDBlock] {
        guard !notes.isEmpty else { return [] }
        let normalized = notes
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        return parseBlocks(lines)
    }

    static func codeCommands(in blocks: [MDBlock]) -> [String] {
        var result: [String] = []
        collectCodeCommands(from: blocks, into: &result)
        return result
    }

    private static func collectCodeCommands(from blocks: [MDBlock], into result: inout [String]) {
        for block in blocks {
            switch block {
            case .command(let cmd):
                result.append(cmd)
            case .codeBlock(_, let code):
                if !code.isEmpty {
                    result.append(code)
                }
            case .quote(let inner):
                collectCodeCommands(from: inner, into: &result)
            case .list(_, let items):
                for item in items {
                    collectCodeCommands(from: item.children, into: &result)
                }
            case .heading, .paragraph, .rule, .table, .image:
                break
            }
        }
    }

    // MARK: - Block Parsing

    private static func parseBlocks(_ lines: [String]) -> [MDBlock] {
        var blocks: [MDBlock] = []
        var i = 0

        while i < lines.count {
            let line = lines[i]

            if isBlank(line) {
                i += 1
                continue
            }

            if let fence = parseFenceOpen(line) {
                let (block, nextIndex) = parseFencedCode(lines, from: i, open: fence)
                blocks.append(block)
                i = nextIndex
                continue
            }

            if let heading = parseHeading(line) {
                blocks.append(heading)
                i += 1
                continue
            }

            if let (table, nextIndex) = parseTable(lines, from: i) {
                blocks.append(.table(table))
                i = nextIndex
                continue
            }

            if isHorizontalRule(line) {
                blocks.append(.rule)
                i += 1
                continue
            }

            if isQuoteLine(line) {
                let (block, nextIndex) = parseQuote(lines, from: i)
                blocks.append(block)
                i = nextIndex
                continue
            }

            if parseListMarker(line) != nil {
                let (block, nextIndex) = parseList(lines, from: i)
                blocks.append(block)
                i = nextIndex
                continue
            }

            if let cmd = parseLegacyCommand(line) {
                blocks.append(.command(cmd))
                i += 1
                continue
            }

            if let image = parseImageLine(line) {
                blocks.append(image)
                i += 1
                continue
            }

            // Paragraph: consume lines until blank line or the start of another block construct.
            var paragraphLines: [String] = [line]
            i += 1
            while i < lines.count {
                let candidate = lines[i]
                if isBlank(candidate) || startsBlock(lines, at: i) {
                    break
                }
                paragraphLines.append(candidate)
                i += 1
            }
            blocks.append(.paragraph(paragraphLines))
        }

        return blocks
    }

    private static func startsBlock(_ lines: [String], at index: Int) -> Bool {
        let line = lines[index]
        if parseFenceOpen(line) != nil { return true }
        if parseHeading(line) != nil { return true }
        if parseTable(lines, from: index) != nil { return true }
        if isHorizontalRule(line) { return true }
        if isQuoteLine(line) { return true }
        if parseListMarker(line) != nil { return true }
        if parseLegacyCommand(line) != nil { return true }
        if parseImageLine(line) != nil { return true }
        return false
    }

    // MARK: - Helpers

    private static func isBlank(_ line: String) -> Bool {
        line.allSatisfy(\.isWhitespace)
    }

    private static func leadingIndent(_ line: String) -> Int {
        var count = 0
        for ch in line {
            if ch == " " {
                count += 1
            } else if ch == "\t" {
                count += 4
            } else {
                break
            }
        }
        return count
    }

    private static func stripIndent(_ line: String, columns: Int) -> String {
        guard columns > 0 else { return line }
        var remaining = columns
        var idx = line.startIndex
        while idx < line.endIndex && remaining > 0 {
            let ch = line[idx]
            if ch == " " {
                remaining -= 1
                idx = line.index(after: idx)
            } else if ch == "\t" {
                if remaining >= 4 {
                    remaining -= 4
                    idx = line.index(after: idx)
                } else {
                    let leftoverSpaces = String(repeating: " ", count: 4 - remaining)
                    idx = line.index(after: idx)
                    return leftoverSpaces + String(line[idx...])
                }
            } else {
                break
            }
        }
        return String(line[idx...])
    }

    // MARK: - Fenced Code

    private struct FenceOpen {
        let char: Character
        let count: Int
        let indent: Int
        let language: String?
    }

    private static func parseFenceOpen(_ line: String) -> FenceOpen? {
        let indent = leadingIndent(line)
        guard indent <= 3 else { return nil }
        let stripped = line.drop(while: { $0 == " " })
        guard let first = stripped.first, first == "`" || first == "~" else { return nil }
        let fenceChars = stripped.prefix(while: { $0 == first })
        guard fenceChars.count >= 3 else { return nil }
        let rest = stripped.dropFirst(fenceChars.count)
        // Backtick fences cannot contain backticks in their info string.
        if first == "`" && rest.contains("`") {
            return nil
        }
        let info = rest.trimmingCharacters(in: .whitespaces)
        return FenceOpen(
            char: first,
            count: fenceChars.count,
            indent: indent,
            language: info.isEmpty ? nil : info
        )
    }

    private static func isFenceClose(_ line: String, open: FenceOpen) -> Bool {
        guard leadingIndent(line) <= 3 else { return false }
        let stripped = line.drop(while: { $0 == " " })
        let fenceChars = stripped.prefix(while: { $0 == open.char })
        guard fenceChars.count >= open.count else { return false }
        let rest = stripped.dropFirst(fenceChars.count)
        return rest.allSatisfy(\.isWhitespace)
    }

    private static func parseFencedCode(
        _ lines: [String],
        from startIndex: Int,
        open: FenceOpen
    ) -> (MDBlock, Int) {
        var body: [String] = []
        var i = startIndex + 1
        while i < lines.count {
            if isFenceClose(lines[i], open: open) {
                i += 1
                break
            }
            let contentLine = open.indent > 0 ? stripIndent(lines[i], columns: open.indent) : lines[i]
            body.append(contentLine)
            i += 1
        }
        return (.codeBlock(language: open.language, code: body.joined(separator: "\n")), i)
    }

    // MARK: - Headings

    private static func parseHeading(_ line: String) -> MDBlock? {
        guard leadingIndent(line) <= 3 else { return nil }
        let stripped = line.drop(while: { $0 == " " })
        let hashes = stripped.prefix(while: { $0 == "#" })
        guard (1...6).contains(hashes.count) else { return nil }
        let afterHashes = stripped.dropFirst(hashes.count)
        guard afterHashes.isEmpty || afterHashes.first == " " || afterHashes.first == "\t" else {
            return nil
        }
        var text = afterHashes.trimmingCharacters(in: .whitespaces)
        // Strip optional closing ATX hashes preceded by whitespace.
        if text.hasSuffix("#") {
            let withoutTrailingHashes = text.reversed().drop(while: { $0 == "#" }).reversed()
            let candidate = String(withoutTrailingHashes)
            if candidate.isEmpty || candidate.last == " " || candidate.last == "\t" {
                text = candidate.trimmingCharacters(in: .whitespaces)
            }
        }
        return .heading(level: hashes.count, text: text)
    }

    // MARK: - Horizontal Rule

    private static func isHorizontalRule(_ line: String) -> Bool {
        guard leadingIndent(line) <= 3 else { return false }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let marker = trimmed.first, marker == "-" || marker == "*" || marker == "_" else {
            return false
        }
        var markerCount = 0
        for ch in trimmed {
            if ch == marker {
                markerCount += 1
            } else if ch != " " && ch != "\t" {
                return false
            }
        }
        return markerCount >= 3
    }

    // MARK: - Block Quotes

    private static func isQuoteLine(_ line: String) -> Bool {
        guard leadingIndent(line) <= 3 else { return false }
        let stripped = line.drop(while: { $0 == " " })
        return stripped.first == ">"
    }

    private static func stripQuotePrefix(_ line: String) -> String {
        let stripped = line.drop(while: { $0 == " " })
        guard stripped.first == ">" else { return line }
        let afterArrow = stripped.dropFirst()
        if afterArrow.first == " " {
            return String(afterArrow.dropFirst())
        }
        return String(afterArrow)
    }

    private static func parseQuote(_ lines: [String], from startIndex: Int) -> (MDBlock, Int) {
        var innerLines: [String] = []
        var i = startIndex
        while i < lines.count && isQuoteLine(lines[i]) {
            innerLines.append(stripQuotePrefix(lines[i]))
            i += 1
        }
        return (.quote(parseBlocks(innerLines)), i)
    }

    // MARK: - Lists

    private struct ListMarker {
        let indent: Int
        let isOrdered: Bool
        let startNumber: Int
        let isTask: Bool
        let isChecked: Bool
        let text: String
    }

    private static func parseListMarker(_ line: String) -> ListMarker? {
        if isHorizontalRule(line) { return nil }
        let indent = leadingIndent(line)
        let rest = stripIndent(line, columns: indent)
        guard let first = rest.first else { return nil }

        if first == "-" || first == "*" || first == "+" {
            let afterMarker = rest.dropFirst()
            guard let space = afterMarker.first, space == " " || space == "\t" else {
                return nil
            }
            let content = String(afterMarker.dropFirst()).trimmingCharacters(in: .whitespaces)
            let (isTask, isChecked, text) = extractTaskPrefix(content)
            return ListMarker(
                indent: indent,
                isOrdered: false,
                startNumber: 1,
                isTask: isTask,
                isChecked: isChecked,
                text: text
            )
        }

        if first.isASCII && first.isNumber {
            let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
            guard digits.count >= 1, digits.count <= 9, let number = Int(digits) else {
                return nil
            }
            let afterDigits = rest.dropFirst(digits.count)
            guard let punct = afterDigits.first, punct == "." || punct == ")" else {
                return nil
            }
            let afterPunct = afterDigits.dropFirst()
            guard let space = afterPunct.first, space == " " || space == "\t" else {
                return nil
            }
            let content = String(afterPunct.dropFirst()).trimmingCharacters(in: .whitespaces)
            let (isTask, isChecked, text) = extractTaskPrefix(content)
            return ListMarker(
                indent: indent,
                isOrdered: true,
                startNumber: number,
                isTask: isTask,
                isChecked: isChecked,
                text: text
            )
        }

        return nil
    }

    private static func extractTaskPrefix(_ content: String) -> (isTask: Bool, isChecked: Bool, text: String) {
        guard content.count >= 3, content.hasPrefix("[") else {
            return (false, false, content)
        }
        let chars = Array(content)
        let mark = chars[1]
        guard chars[2] == "]", mark == " " || mark == "x" || mark == "X" else {
            return (false, false, content)
        }
        if chars.count == 3 {
            return (true, mark != " ", "")
        }
        guard chars[3] == " " || chars[3] == "\t" else {
            return (false, false, content)
        }
        let remainder = String(chars[4...]).trimmingCharacters(in: .whitespaces)
        return (true, mark != " ", remainder)
    }

    private static func parseList(_ lines: [String], from startIndex: Int) -> (MDBlock, Int) {
        guard let firstMarker = parseListMarker(lines[startIndex]) else {
            return (.paragraph([lines[startIndex]]), startIndex + 1)
        }
        let baseIndent = firstMarker.indent
        let listIsOrdered = firstMarker.isOrdered
        let kind: MDListKind = listIsOrdered ? .ordered(start: firstMarker.startNumber) : .unordered

        var items: [MDListItem] = []
        var i = startIndex

        while i < lines.count {
            // Skip blank lines if the next non-blank line continues this list.
            if isBlank(lines[i]) {
                var lookahead = i + 1
                while lookahead < lines.count && isBlank(lines[lookahead]) {
                    lookahead += 1
                }
                if lookahead < lines.count,
                   let nextMarker = parseListMarker(lines[lookahead]),
                   nextMarker.isOrdered == listIsOrdered,
                   nextMarker.indent >= baseIndent,
                   nextMarker.indent < baseIndent + 2 {
                    i = lookahead
                } else {
                    break
                }
            }

            guard let marker = parseListMarker(lines[i]),
                  marker.isOrdered == listIsOrdered,
                  marker.indent >= baseIndent,
                  marker.indent < baseIndent + 2 else {
                break
            }

            i += 1

            // Collect child lines indented 2+ spaces deeper than the parent marker.
            var childLines: [String] = []
            while i < lines.count {
                let candidate = lines[i]
                if isBlank(candidate) {
                    var lookahead = i + 1
                    while lookahead < lines.count && isBlank(lines[lookahead]) {
                        lookahead += 1
                    }
                    if lookahead < lines.count && leadingIndent(lines[lookahead]) >= baseIndent + 2 {
                        childLines.append("")
                        i += 1
                        continue
                    } else {
                        break
                    }
                }
                if leadingIndent(candidate) >= baseIndent + 2 {
                    childLines.append(candidate)
                    i += 1
                } else {
                    break
                }
            }

            let children: [MDBlock]
            if childLines.isEmpty {
                children = []
            } else {
                let minChildIndent = childLines
                    .filter { !isBlank($0) }
                    .map(leadingIndent)
                    .min() ?? (baseIndent + 2)
                let dedented = childLines.map { line -> String in
                    isBlank(line) ? "" : stripIndent(line, columns: minChildIndent)
                }
                children = parseBlocks(dedented)
            }

            items.append(MDListItem(
                text: marker.text,
                isTask: marker.isTask,
                isChecked: marker.isChecked,
                children: children
            ))
        }

        return (.list(kind: kind, items: items), i)
    }

    // MARK: - Tables (GFM)

    private static func splitTableCells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") {
            trimmed.removeFirst()
        }
        if trimmed.hasSuffix("|") && !trimmed.hasSuffix("\\|") {
            trimmed.removeLast()
        }

        var cells: [String] = []
        var current = ""
        var escaped = false
        for ch in trimmed {
            if escaped {
                if ch == "|" {
                    current.append("|")
                } else {
                    current.append("\\")
                    current.append(ch)
                }
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        if escaped {
            current.append("\\")
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func parseTableAlignments(_ line: String) -> [MDAlignment]? {
        guard line.contains("|") else { return nil }
        let rawCells = splitTableCells(line)
        guard !rawCells.isEmpty else { return nil }

        var alignments: [MDAlignment] = []
        alignments.reserveCapacity(rawCells.count)
        for cell in rawCells {
            guard !cell.isEmpty else { return nil }
            let startsColon = cell.hasPrefix(":")
            let endsColon = cell.hasSuffix(":")
            var core = Substring(cell)
            if startsColon { core = core.dropFirst() }
            if endsColon && !core.isEmpty { core = core.dropLast() }
            guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else {
                return nil
            }
            if startsColon && endsColon {
                alignments.append(.center)
            } else if endsColon {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }
        return alignments
    }

    private static func parseTable(_ lines: [String], from startIndex: Int) -> (MDTable, Int)? {
        guard startIndex + 1 < lines.count else { return nil }
        let headerLine = lines[startIndex]
        let delimiterLine = lines[startIndex + 1]
        guard headerLine.contains("|") else { return nil }
        guard let alignments = parseTableAlignments(delimiterLine) else { return nil }

        let headers = splitTableCells(headerLine)
        guard headers.count == alignments.count, !headers.isEmpty else { return nil }

        var rows: [[String]] = []
        var i = startIndex + 2
        while i < lines.count {
            let line = lines[i]
            if isBlank(line) || !line.contains("|") {
                break
            }
            if parseFenceOpen(line) != nil || parseHeading(line) != nil || isHorizontalRule(line) || isQuoteLine(line) {
                break
            }
            var cells = splitTableCells(line)
            if cells.count < headers.count {
                cells.append(contentsOf: repeatElement("", count: headers.count - cells.count))
            } else if cells.count > headers.count {
                cells = Array(cells.prefix(headers.count))
            }
            rows.append(cells)
            i += 1
        }

        return (MDTable(headers: headers, alignments: alignments, rows: rows), i)
    }

    // MARK: - Legacy Command Line

    private static func parseLegacyCommand(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 3, trimmed.hasPrefix("`"), trimmed.hasSuffix("`") else {
            return nil
        }
        let inner = String(trimmed.dropFirst().dropLast())
        guard !inner.isEmpty, !inner.contains("`") else {
            return nil
        }
        return inner
    }

    // MARK: - Standalone Image Line

    private static func isValidImageURL(_ urlString: String) -> Bool {
        guard !urlString.isEmpty else { return false }
        // Reject any whitespace or ASCII control characters explicitly (no URL(string:) leniency).
        for scalar in urlString.unicodeScalars {
            if scalar.properties.isWhitespace || scalar.value < 0x20 || scalar.value == 0x7F {
                return false
            }
        }
        let lower = urlString.lowercased()
        let authorityStart: String.Index
        if lower.hasPrefix("https://") {
            authorityStart = urlString.index(urlString.startIndex, offsetBy: 8)
        } else if lower.hasPrefix("http://") {
            authorityStart = urlString.index(urlString.startIndex, offsetBy: 7)
        } else {
            return false
        }

        let remainder = urlString[authorityStart...]
        let authorityEnd = remainder.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? remainder.endIndex
        var authority = remainder[..<authorityEnd]
        if let atIndex = authority.lastIndex(of: "@") {
            authority = authority[authority.index(after: atIndex)...]
        }
        guard !authority.isEmpty else { return false }

        if authority.hasPrefix("[") {
            guard let closeBracket = authority.firstIndex(of: "]") else { return false }
            let ipv6Inner = authority[authority.index(after: authority.startIndex)..<closeBracket]
            guard !ipv6Inner.isEmpty else { return false }
            let afterBracket = authority[authority.index(after: closeBracket)...]
            if !afterBracket.isEmpty {
                guard afterBracket.hasPrefix(":") else { return false }
                let port = afterBracket.dropFirst()
                guard port.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
            }
            return true
        }

        if let colonIndex = authority.firstIndex(of: ":") {
            let host = authority[..<colonIndex]
            let port = authority[authority.index(after: colonIndex)...]
            guard !host.isEmpty, port.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                return false
            }
            return true
        }

        return true
    }

    private static func parseImageLine(_ line: String) -> MDBlock? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("!["), trimmed.hasSuffix(")") else {
            return nil
        }
        let body = trimmed.dropFirst(2).dropLast()
        guard let splitRange = body.range(of: "](") else {
            return nil
        }
        let alt = String(body[..<splitRange.lowerBound])
        let urlString = String(body[splitRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard !alt.contains("]"), !urlString.contains(")"), isValidImageURL(urlString) else {
            return nil
        }
        return .image(alt: alt, url: urlString)
    }
}
