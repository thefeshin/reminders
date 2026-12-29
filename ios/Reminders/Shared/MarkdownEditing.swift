import Foundation

// MARK: - MarkdownEditAction

enum MarkdownEditAction: Equatable, Hashable, Sendable, CaseIterable {
    case bold
    case italic
    case strikethrough
    case heading
    case bulletList
    case numberedList
    case checkbox
    case quote
    case inlineCode
    case codeBlock
    case link
}

// MARK: - MarkdownEditing

enum MarkdownEditing {
    struct Result: Equatable {
        let text: String
        let selection: Range<String.Index>
    }

    static func apply(
        _ action: MarkdownEditAction,
        to text: String,
        selection: Range<String.Index>
    ) -> Result {
        switch action {
        case .bold:
            return wrap(prefix: "**", suffix: "**", in: text, selection: selection)
        case .italic:
            return wrap(prefix: "_", suffix: "_", in: text, selection: selection)
        case .strikethrough:
            return wrap(prefix: "~~", suffix: "~~", in: text, selection: selection)
        case .inlineCode:
            return wrap(prefix: "`", suffix: "`", in: text, selection: selection)
        case .heading:
            return prefixLines(in: text, selection: selection) { _ in "## " }
        case .bulletList:
            return prefixLines(in: text, selection: selection) { _ in "- " }
        case .numberedList:
            return prefixLines(in: text, selection: selection) { index in "\(index + 1). " }
        case .checkbox:
            return prefixLines(in: text, selection: selection) { _ in "- [ ] " }
        case .quote:
            return prefixLines(in: text, selection: selection) { _ in "> " }
        case .codeBlock:
            return applyCodeBlock(in: text, selection: selection)
        case .link:
            return applyLink(in: text, selection: selection)
        }
    }

    // MARK: - Inline Wrapping

    private static func wrap(
        prefix: String,
        suffix: String,
        in text: String,
        selection: Range<String.Index>
    ) -> Result {
        let lowerOffset = text.distance(from: text.startIndex, to: selection.lowerBound)
        let selected = String(text[selection])
        let replacement = prefix + selected + suffix

        var updated = text
        updated.replaceSubrange(selection, with: replacement)

        let innerStart = updated.index(updated.startIndex, offsetBy: lowerOffset + prefix.count)
        let innerEnd = updated.index(innerStart, offsetBy: selected.count)
        return Result(text: updated, selection: innerStart..<innerEnd)
    }

    // MARK: - Link

    private static func applyLink(
        in text: String,
        selection: Range<String.Index>
    ) -> Result {
        let lowerOffset = text.distance(from: text.startIndex, to: selection.lowerBound)
        let selected = String(text[selection])
        let placeholderURL = "url"

        var updated = text
        if selected.isEmpty {
            let replacement = "[](\(placeholderURL))"
            updated.replaceSubrange(selection, with: replacement)
            // Place cursor inside [] so the user can type the link text.
            let cursor = updated.index(updated.startIndex, offsetBy: lowerOffset + 1)
            return Result(text: updated, selection: cursor..<cursor)
        } else {
            let replacement = "[\(selected)](\(placeholderURL))"
            updated.replaceSubrange(selection, with: replacement)
            // Select the placeholder "url" so the user can paste or type a URL immediately.
            let urlStart = updated.index(updated.startIndex, offsetBy: lowerOffset + 1 + selected.count + 2)
            let urlEnd = updated.index(urlStart, offsetBy: placeholderURL.count)
            return Result(text: updated, selection: urlStart..<urlEnd)
        }
    }

    // MARK: - Line Prefixes

    private static func prefixLines(
        in text: String,
        selection: Range<String.Index>,
        prefixForLine: (Int) -> String
    ) -> Result {
        let lineStart = startOfLine(containing: selection.lowerBound, in: text)

        // When a non-empty selection ends right after a newline, do not prefix the next line.
        let effectiveUpper: String.Index
        if !selection.isEmpty,
           selection.upperBound > selection.lowerBound,
           text[text.index(before: selection.upperBound)] == "\n" {
            effectiveUpper = text.index(before: selection.upperBound)
        } else {
            effectiveUpper = selection.upperBound
        }
        let lineEnd = endOfLine(containing: effectiveUpper, in: text)

        let coveredRange = lineStart..<lineEnd
        let coveredSlice = String(text[coveredRange])
        let lines = coveredSlice.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var prefixedLines: [String] = []
        prefixedLines.reserveCapacity(lines.count)
        var firstPrefixCount = 0
        for (idx, line) in lines.enumerated() {
            let prefix = prefixForLine(idx)
            if idx == 0 {
                firstPrefixCount = prefix.count
            }
            prefixedLines.append(prefix + line)
        }
        let replacement = prefixedLines.joined(separator: "\n")

        let lowerOffset = text.distance(from: text.startIndex, to: selection.lowerBound)
        let coveredStartOffset = text.distance(from: text.startIndex, to: lineStart)

        var updated = text
        updated.replaceSubrange(coveredRange, with: replacement)

        if selection.isEmpty {
            let cursorOffset = lowerOffset + firstPrefixCount
            let cursor = updated.index(updated.startIndex, offsetBy: cursorOffset)
            return Result(text: updated, selection: cursor..<cursor)
        } else {
            let newStart = updated.index(updated.startIndex, offsetBy: coveredStartOffset)
            let newEnd = updated.index(newStart, offsetBy: replacement.count)
            return Result(text: updated, selection: newStart..<newEnd)
        }
    }

    private static func startOfLine(containing index: String.Index, in text: String) -> String.Index {
        var cursor = index
        while cursor > text.startIndex {
            let prev = text.index(before: cursor)
            if text[prev] == "\n" {
                break
            }
            cursor = prev
        }
        return cursor
    }

    private static func endOfLine(containing index: String.Index, in text: String) -> String.Index {
        var cursor = index
        while cursor < text.endIndex {
            if text[cursor] == "\n" {
                break
            }
            cursor = text.index(after: cursor)
        }
        return cursor
    }

    // MARK: - Code Block

    private static func applyCodeBlock(
        in text: String,
        selection: Range<String.Index>
    ) -> Result {
        let needsLeadingNewline = selection.lowerBound > text.startIndex
            && text[text.index(before: selection.lowerBound)] != "\n"
        let needsTrailingNewline = selection.upperBound < text.endIndex
            && text[selection.upperBound] != "\n"

        let lead = needsLeadingNewline ? "\n" : ""
        let trail = needsTrailingNewline ? "\n" : ""
        let openFence = "```\n"
        let closeFence = "\n```"

        let lowerOffset = text.distance(from: text.startIndex, to: selection.lowerBound)
        var selected = String(text[selection])
        if selected.hasSuffix("\n") {
            selected.removeLast()
        }

        let replacement = lead + openFence + selected + closeFence + trail
        var updated = text
        updated.replaceSubrange(selection, with: replacement)

        let contentStartOffset = lowerOffset + lead.count + openFence.count
        let contentStart = updated.index(updated.startIndex, offsetBy: contentStartOffset)
        let contentEnd = updated.index(contentStart, offsetBy: selected.count)
        return Result(text: updated, selection: contentStart..<contentEnd)
    }
}
