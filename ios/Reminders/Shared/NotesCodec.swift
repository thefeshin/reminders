import Foundation

// MARK: - NotesCodec

enum NotesCodec {
    static let separator = " ;; "

    /// Encodes markdown notes into a single-line TSV field:
    /// - normalises `\r\n` and `\r` to `\n`
    /// - replaces each tab with 4 spaces
    /// - strips trailing whitespace from each line
    /// - drops leading and trailing blank lines
    /// - collapses runs of 2+ blank lines into a single blank line
    /// - preserves leading indentation and internal spaces
    /// - joins lines with `" ;; "`
    static func field(fromNotes notes: String) -> String {
        guard !notes.isEmpty else { return "" }

        let normalized = notes
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var lines = normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { rawLine -> String in
                var line = rawLine.replacingOccurrences(of: "\t", with: "    ")
                while let last = line.last, last.isWhitespace {
                    line.removeLast()
                }
                return line
            }

        while lines.first?.isEmpty == true {
            lines.removeFirst()
        }
        while lines.last?.isEmpty == true {
            lines.removeLast()
        }
        guard !lines.isEmpty else { return "" }

        var collapsed: [String] = []
        collapsed.reserveCapacity(lines.count)
        var previousWasBlank = false
        for line in lines {
            if line.isEmpty {
                if !previousWasBlank {
                    collapsed.append("")
                    previousWasBlank = true
                }
            } else {
                collapsed.append(line)
                previousWasBlank = false
            }
        }

        return collapsed.joined(separator: separator)
    }

    /// Decodes a TSV details field back into markdown notes, keeping empty
    /// chunks as blank lines.
    static func notes(fromField field: String) -> String {
        guard !field.isEmpty else { return "" }
        return field.components(separatedBy: separator).joined(separator: "\n")
    }
}
