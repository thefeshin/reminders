import Foundation
#if os(macOS)
import AppKit
#endif
import SwiftUI

// MARK: - MDStyle

struct MDStyle {
    var bodyFont: Font
    var h1Font: Font
    var h2Font: Font
    var h3Font: Font
    var h4Font: Font
    var codeFont: Font
    var inlineCodeFont: Font
    var captionFont: Font

    var textColor: Color
    var mutedTextColor: Color
    var headingColor: Color
    var accentColor: Color
    var codeTextColor: Color
    var codeBackground: Color
    var copyButtonFill: Color
    var copyCopiedFill: Color
    var quoteBarColor: Color
    var hairlineColor: Color

    var blockSpacing: CGFloat
    var paragraphLineSpacing: CGFloat
    var listItemSpacing: CGFloat
    var nestedIndent: CGFloat
    var codeCornerRadius: CGFloat
    var tableCornerRadius: CGFloat
    var imageCornerRadius: CGFloat
    var codeBorderColor: Color
    var codeHorizontalPadding: CGFloat
    var codeVerticalPadding: CGFloat
    var copyButtonHorizontalPadding: CGFloat
    var copyButtonVerticalPadding: CGFloat
    var tableHorizontalPadding: CGFloat
    var tableVerticalPadding: CGFloat

    init(
        bodyFont: Font = .subheadline,
        h1Font: Font = .title3.bold(),
        h2Font: Font = .headline.bold(),
        h3Font: Font = .subheadline.bold(),
        h4Font: Font = .subheadline.weight(.semibold),
        codeFont: Font = .footnote.monospaced(),
        inlineCodeFont: Font = .subheadline.monospaced(),
        captionFont: Font = .caption,
        textColor: Color = .primary,
        mutedTextColor: Color = .secondary,
        headingColor: Color = .primary,
        accentColor: Color = .accentColor,
        codeTextColor: Color = .primary,
        codeBackground: Color = Color.secondary.opacity(0.12),
        copyButtonFill: Color = Color.primary.opacity(0.06),
        copyCopiedFill: Color = Color.accentColor.opacity(0.14),
        quoteBarColor: Color = Color.secondary.opacity(0.4),
        hairlineColor: Color = Color.secondary.opacity(0.25),
        blockSpacing: CGFloat = 10,
        paragraphLineSpacing: CGFloat = 3,
        listItemSpacing: CGFloat = 5,
        nestedIndent: CGFloat = 18,
        codeCornerRadius: CGFloat = 12,
        tableCornerRadius: CGFloat = 10,
        imageCornerRadius: CGFloat = 12,
        codeBorderColor: Color = .clear,
        codeHorizontalPadding: CGFloat = 12,
        codeVerticalPadding: CGFloat = 10,
        copyButtonHorizontalPadding: CGFloat = 10,
        copyButtonVerticalPadding: CGFloat = 6,
        tableHorizontalPadding: CGFloat = 11,
        tableVerticalPadding: CGFloat = 7
    ) {
        self.bodyFont = bodyFont
        self.h1Font = h1Font
        self.h2Font = h2Font
        self.h3Font = h3Font
        self.h4Font = h4Font
        self.codeFont = codeFont
        self.inlineCodeFont = inlineCodeFont
        self.captionFont = captionFont
        self.textColor = textColor
        self.mutedTextColor = mutedTextColor
        self.headingColor = headingColor
        self.accentColor = accentColor
        self.codeTextColor = codeTextColor
        self.codeBackground = codeBackground
        self.copyButtonFill = copyButtonFill
        self.copyCopiedFill = copyCopiedFill
        self.quoteBarColor = quoteBarColor
        self.hairlineColor = hairlineColor
        self.blockSpacing = blockSpacing
        self.paragraphLineSpacing = paragraphLineSpacing
        self.listItemSpacing = listItemSpacing
        self.nestedIndent = nestedIndent
        self.codeCornerRadius = codeCornerRadius
        self.tableCornerRadius = tableCornerRadius
        self.imageCornerRadius = imageCornerRadius
        self.codeBorderColor = codeBorderColor
        self.codeHorizontalPadding = codeHorizontalPadding
        self.codeVerticalPadding = codeVerticalPadding
        self.copyButtonHorizontalPadding = copyButtonHorizontalPadding
        self.copyButtonVerticalPadding = copyButtonVerticalPadding
        self.tableHorizontalPadding = tableHorizontalPadding
        self.tableVerticalPadding = tableVerticalPadding
    }

    #if os(iOS)
    static var phone: MDStyle {
        MDStyle(
            bodyFont: .subheadline,
            h1Font: .title3.bold(),
            h2Font: .headline.bold(),
            h3Font: .subheadline.bold(),
            h4Font: .subheadline.weight(.semibold),
            codeFont: .footnote.monospaced(),
            inlineCodeFont: .subheadline.monospaced(),
            captionFont: .caption,
            textColor: Color.wrInk.opacity(0.9),
            mutedTextColor: Color.wrMuted,
            headingColor: Color.wrInk,
            accentColor: Color.wrAccent,
            codeTextColor: Color.wrInk,
            codeBackground: Color.wrRaised,
            copyButtonFill: Color.wrCard,
            copyCopiedFill: Color.wrAccent.opacity(0.14),
            quoteBarColor: Color.wrMuted.opacity(0.45),
            hairlineColor: Color.wrHairline,
            blockSpacing: 10,
            paragraphLineSpacing: 3,
            listItemSpacing: 5,
            nestedIndent: 18
        )
    }
    #endif

    #if os(macOS)
    private static let macAccentColor = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0x8D / 255.0, green: 0x96 / 255.0, blue: 0xFF / 255.0, alpha: 1)
            : NSColor(srgbRed: 0x4C / 255.0, green: 0x55 / 255.0, blue: 0xD9 / 255.0, alpha: 1)
    })

    static var mac: MDStyle {
        MDStyle(
            bodyFont: .system(size: 12),
            h1Font: .system(size: 14, weight: .bold),
            h2Font: .system(size: 13, weight: .bold),
            h3Font: .system(size: 12.5, weight: .semibold),
            h4Font: .system(size: 12, weight: .semibold),
            codeFont: .system(size: 11.5, design: .monospaced),
            inlineCodeFont: .system(size: 11.5, design: .monospaced),
            captionFont: .system(size: 10.5),
            textColor: Color.primary.opacity(0.9),
            mutedTextColor: Color.secondary,
            headingColor: Color.primary,
            accentColor: macAccentColor,
            codeTextColor: Color.primary,
            codeBackground: Color.primary.opacity(0.06),
            copyButtonFill: Color.primary.opacity(0.07),
            copyCopiedFill: macAccentColor.opacity(0.16),
            quoteBarColor: Color.secondary.opacity(0.45),
            hairlineColor: Color.primary.opacity(0.10),
            blockSpacing: 6,
            paragraphLineSpacing: 2,
            listItemSpacing: 3,
            nestedIndent: 14,
            codeCornerRadius: 6,
            tableCornerRadius: 6,
            imageCornerRadius: 8,
            codeBorderColor: Color.primary.opacity(0.08),
            codeHorizontalPadding: 8,
            codeVerticalPadding: 6,
            copyButtonHorizontalPadding: 7,
            copyButtonVerticalPadding: 3,
            tableHorizontalPadding: 8,
            tableVerticalPadding: 5
        )
    }
    #endif
}

// MARK: - MarkdownNotesView

struct MarkdownNotesView: View {
    let notes: String
    let style: MDStyle
    let onCopy: (String) -> Void

    private var blocks: [MDBlock] {
        MDParser.parse(notes)
    }

    var body: some View {
        MDBlocksView(blocks: blocks, style: style, listDepth: 0, onCopy: onCopy)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }
}

// MARK: - Block Stack

private struct MDBlocksView: View {
    let blocks: [MDBlock]
    let style: MDStyle
    let listDepth: Int
    let onCopy: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: style.blockSpacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: MDBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            MDHeadingView(level: level, text: text, style: style)

        case .paragraph(let lines):
            MDParagraphView(lines: lines, style: style)

        case .command(let cmd):
            MDCommandBox(command: cmd, style: style, onCopy: onCopy)

        case .codeBlock(let language, let code):
            MDCodeBox(language: language, code: code, style: style, onCopy: onCopy)

        case .list(let kind, let items):
            MDListView(kind: kind, items: items, depth: listDepth, style: style, onCopy: onCopy)

        case .quote(let inner):
            MDQuoteView(blocks: inner, listDepth: listDepth, style: style, onCopy: onCopy)

        case .rule:
            Rectangle()
                .fill(style.hairlineColor)
                .frame(height: 1)
                .padding(.vertical, 3)

        case .table(let table):
            MDTableView(table: table, style: style)

        case .image(let alt, let url):
            MDImageView(alt: alt, urlString: url, style: style)
        }
    }
}

// MARK: - Heading & Paragraph

private struct MDHeadingView: View {
    let level: Int
    let text: String
    let style: MDStyle

    private var font: Font {
        switch level {
        case 1: return style.h1Font
        case 2: return style.h2Font
        case 3: return style.h3Font
        default: return style.h4Font
        }
    }

    private var color: Color {
        level <= 3 ? style.headingColor : style.mutedTextColor
    }

    var body: some View {
        Text(MDInlineFormatter.attributed(text, style: style, baseColor: color))
            .font(font)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, level <= 2 ? 2 : 0)
    }
}

private struct MDParagraphView: View {
    let lines: [String]
    let style: MDStyle

    var body: some View {
        Text(MDInlineFormatter.attributedParagraph(lines, style: style))
            .font(style.bodyFont)
            .foregroundStyle(style.textColor)
            .lineSpacing(style.paragraphLineSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Copy Capsule

private struct MDCopyButton: View {
    let textToCopy: String
    let accessibilityLabel: String
    let style: MDStyle
    let onCopy: (String) -> Void

    @State private var copied = false
    @State private var copyTrigger = 0
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button(action: performCopy) {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(style.captionFont.weight(copied ? .semibold : .medium))
                    .contentTransition(.symbolEffect(.replace))
                Text(copied ? "Copied" : "Copy")
                    .font(style.captionFont.weight(copied ? .semibold : .medium))
            }
            .foregroundStyle(copied ? style.accentColor : style.mutedTextColor)
            .padding(.horizontal, style.copyButtonHorizontalPadding)
            .padding(.vertical, style.copyButtonVerticalPadding)
            .background(
                Capsule().fill(copied ? style.copyCopiedFill : style.copyButtonFill)
            )
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .help(accessibilityLabel)
        #endif
        .accessibilityLabel(accessibilityLabel)
        .sensoryFeedback(.success, trigger: copyTrigger)
        .onDisappear {
            resetTask?.cancel()
        }
    }

    private func performCopy() {
        onCopy(textToCopy)
        copyTrigger += 1
        resetTask?.cancel()
        withAnimation(.easeInOut(duration: 0.15)) {
            copied = true
        }
        resetTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                copied = false
            }
        }
    }
}

// MARK: - Command Box (Legacy Single-Line Command)

struct MDCommandBox: View {
    let command: String
    let style: MDStyle
    let onCopy: (String) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(command)
                .font(style.codeFont)
                .foregroundStyle(style.codeTextColor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            MDCopyButton(
                textToCopy: command,
                accessibilityLabel: "Copy command",
                style: style,
                onCopy: onCopy
            )
        }
        .padding(.horizontal, style.codeHorizontalPadding)
        .padding(.vertical, style.codeVerticalPadding)
        .background(
            RoundedRectangle(cornerRadius: style.codeCornerRadius, style: .continuous)
                .fill(style.codeBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.codeCornerRadius, style: .continuous)
                .strokeBorder(style.codeBorderColor, lineWidth: 0.5)
        )
    }
}

// MARK: - Fenced Code Box

struct MDCodeBox: View {
    let language: String?
    let code: String
    let style: MDStyle
    let onCopy: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if let language, !language.isEmpty {
                    Text(language)
                        .font(style.captionFont.monospaced().weight(.medium))
                        .foregroundStyle(style.mutedTextColor)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                MDCopyButton(
                    textToCopy: code,
                    accessibilityLabel: "Copy code",
                    style: style,
                    onCopy: onCopy
                )
            }
            .padding(.horizontal, style.codeHorizontalPadding)
            .padding(.top, max(5, style.codeVerticalPadding - 1))
            .padding(.bottom, max(4, style.codeVerticalPadding - 2))

            Rectangle()
                .fill(style.hairlineColor.opacity(0.75))
                .frame(height: 1)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(style.codeFont)
                    .foregroundStyle(style.codeTextColor)
                    .lineSpacing(3)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.horizontal, style.codeHorizontalPadding)
                    .padding(.vertical, style.codeVerticalPadding)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(
            RoundedRectangle(cornerRadius: style.codeCornerRadius, style: .continuous)
                .fill(style.codeBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: style.codeCornerRadius, style: .continuous)
                .strokeBorder(style.hairlineColor.opacity(0.6), lineWidth: 0.5)
        )
    }
}

// MARK: - Lists

private struct MDListView: View {
    let kind: MDListKind
    let items: [MDListItem]
    let depth: Int
    let style: MDStyle
    let onCopy: (String) -> Void

    private var bulletGlyph: String {
        switch depth {
        case 0: return "•"
        case 1: return "◦"
        default: return "▪"
        }
    }

    private var orderedMarkerMinWidth: CGFloat {
        guard case .ordered(let start) = kind else { return 14 }
        let maxNumber = start + max(0, items.count - 1)
        let digits = String(maxNumber).count
        return CGFloat(max(2, digits + 1)) * 8
    }

    var body: some View {
        VStack(alignment: .leading, spacing: style.listItemSpacing) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                VStack(alignment: .leading, spacing: style.listItemSpacing) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        markerView(for: item, index: index)

                        itemTextView(for: item)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !item.children.isEmpty {
                        MDBlocksView(
                            blocks: item.children,
                            style: style,
                            listDepth: depth + 1,
                            onCopy: onCopy
                        )
                        .padding(.leading, style.nestedIndent)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func markerView(for item: MDListItem, index: Int) -> some View {
        if item.isTask {
            Image(systemName: item.isChecked ? "checkmark.square.fill" : "square")
                .font(style.bodyFont)
                .foregroundStyle(item.isChecked ? style.accentColor : style.mutedTextColor)
                .accessibilityLabel(item.isChecked ? "Completed task" : "Incomplete task")
        } else {
            switch kind {
            case .unordered:
                Text(bulletGlyph)
                    .font(style.bodyFont.weight(.semibold))
                    .foregroundStyle(style.mutedTextColor)
                    .frame(minWidth: 12, alignment: .center)
            case .ordered(let start):
                Text("\(start + index).")
                    .font(style.bodyFont.monospacedDigit())
                    .foregroundStyle(style.mutedTextColor)
                    .frame(minWidth: orderedMarkerMinWidth, alignment: .trailing)
            }
        }
    }

    private func itemTextView(for item: MDListItem) -> some View {
        let baseColor = (item.isTask && item.isChecked) ? style.mutedTextColor : style.textColor
        return Text(MDInlineFormatter.attributed(item.text, style: style, baseColor: baseColor))
            .font(style.bodyFont)
            .foregroundStyle(baseColor)
            .strikethrough(item.isTask && item.isChecked, color: style.mutedTextColor)
            .lineSpacing(style.paragraphLineSpacing)
    }
}

// MARK: - Block Quote

private struct MDQuoteView: View {
    let blocks: [MDBlock]
    let listDepth: Int
    let style: MDStyle
    let onCopy: (String) -> Void

    private var quoteStyle: MDStyle {
        var copy = style
        copy.textColor = style.mutedTextColor
        copy.headingColor = style.mutedTextColor
        return copy
    }

    var body: some View {
        MDBlocksView(blocks: blocks, style: quoteStyle, listDepth: listDepth, onCopy: onCopy)
            .padding(.leading, 12)
            .padding(.vertical, 2)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(style.quoteBarColor)
                    .frame(width: 3)
            }
    }
}

// MARK: - GFM Table

private struct MDTableView: View {
    let table: MDTable
    let style: MDStyle

    private func horizontalAlignment(for column: Int) -> HorizontalAlignment {
        guard column < table.alignments.count else { return .leading }
        switch table.alignments[column] {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func frameAlignment(for column: Int) -> Alignment {
        guard column < table.alignments.count else { return .leading }
        switch table.alignments[column] {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func textAlignment(for column: Int) -> TextAlignment {
        guard column < table.alignments.count else { return .leading }
        switch table.alignments[column] {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                // Header row
                GridRow {
                    ForEach(Array(table.headers.enumerated()), id: \.offset) { col, header in
                        Text(MDInlineFormatter.attributed(header, style: style, baseColor: style.headingColor))
                            .font(style.bodyFont.weight(.semibold))
                            .foregroundStyle(style.headingColor)
                            .multilineTextAlignment(textAlignment(for: col))
                            .padding(.horizontal, style.tableHorizontalPadding)
                            .padding(.vertical, style.tableVerticalPadding + 1)
                            .frame(maxWidth: .infinity, alignment: frameAlignment(for: col))
                            .gridColumnAlignment(horizontalAlignment(for: col))
                    }
                }
                .background(style.codeBackground.opacity(0.65))

                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                    Rectangle()
                        .fill(style.hairlineColor)
                        .frame(height: 1)
                        .gridCellUnsizedAxes(.horizontal)

                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { col, cell in
                            Text(MDInlineFormatter.attributed(cell, style: style, baseColor: style.textColor))
                                .font(style.bodyFont)
                                .foregroundStyle(style.textColor)
                                .multilineTextAlignment(textAlignment(for: col))
                                .padding(.horizontal, style.tableHorizontalPadding)
                                .padding(.vertical, style.tableVerticalPadding)
                                .frame(maxWidth: .infinity, alignment: frameAlignment(for: col))
                                .gridColumnAlignment(horizontalAlignment(for: col))
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: style.tableCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: style.tableCornerRadius, style: .continuous)
                    .strokeBorder(style.hairlineColor, lineWidth: 1)
            )
        }
    }
}

// MARK: - Image

private struct MDImageView: View {
    let alt: String
    let urlString: String
    let style: MDStyle

    var body: some View {
        if let url = URL(string: urlString) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .empty:
                    RoundedRectangle(cornerRadius: style.imageCornerRadius, style: .continuous)
                        .fill(style.codeBackground)
                        .frame(maxWidth: .infinity)
                        .frame(height: 120)
                        .overlay {
                            ProgressView()
                                .tint(style.mutedTextColor)
                        }
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 220)
                        .clipShape(RoundedRectangle(cornerRadius: style.imageCornerRadius, style: .continuous))
                case .failure:
                    fallbackLink(url: url)
                @unknown default:
                    fallbackLink(url: url)
                }
            }
        } else {
            Text(alt.isEmpty ? urlString : alt)
                .font(style.bodyFont)
                .foregroundStyle(style.mutedTextColor)
        }
    }

    private func fallbackLink(url: URL) -> some View {
        Link(destination: url) {
            HStack(spacing: 6) {
                Image(systemName: "photo")
                    .font(style.captionFont)
                Text(alt.isEmpty ? urlString : alt)
                    .font(style.bodyFont)
                    .underline()
                    .lineLimit(2)
            }
            .foregroundStyle(style.accentColor)
        }
    }
}

// MARK: - Inline Markdown & Auto-Link Formatter

enum MDInlineFormatter {
    private static let linkDetectorLock = NSLock()
    private static let linkDetector: NSDataDetector? = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
    )

    static func attributedParagraph(_ lines: [String], style: MDStyle) -> AttributedString {
        var combined = AttributedString()
        for (index, line) in lines.enumerated() {
            if index > 0 {
                combined.append(AttributedString("\n"))
            }
            combined.append(attributed(line, style: style))
        }
        return combined
    }

    static func attributed(
        _ line: String,
        style: MDStyle,
        baseColor: Color? = nil
    ) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        var result: AttributedString
        if let parsed = try? AttributedString(markdown: line, options: options) {
            result = parsed
        } else {
            result = AttributedString(line)
        }

        // Style inline code runs and existing markdown links.
        for run in result.runs {
            let range = run.range
            if run.inlinePresentationIntent?.contains(.code) == true {
                result[range].font = style.inlineCodeFont
                result[range].backgroundColor = style.codeBackground
                result[range].foregroundColor = style.codeTextColor
            } else if run.link != nil {
                result[range].foregroundColor = style.accentColor
            } else if let baseColor {
                result[range].foregroundColor = baseColor
            }
        }

        // Auto-link bare http(s):// URLs in non-link, non-code runs.
        applyBareURLs(to: &result, accentColor: style.accentColor)

        return result
    }

    private static func applyBareURLs(to attributed: inout AttributedString, accentColor: Color) {
        let candidateRuns: [Range<AttributedString.Index>] = attributed.runs.compactMap { run in
            guard run.link == nil,
                  run.inlinePresentationIntent?.contains(.code) != true else {
                return nil
            }
            return run.range
        }

        for runRange in candidateRuns {
            let plain = String(attributed[runRange].characters)
            guard plain.contains("http://") || plain.contains("https://") else { continue }

            let matches = detectHTTPMatches(in: plain)
            for (stringRange, url) in matches {
                let startOffset = plain.distance(from: plain.startIndex, to: stringRange.lowerBound)
                let length = plain.distance(from: stringRange.lowerBound, to: stringRange.upperBound)
                let attrStart = attributed.characters.index(runRange.lowerBound, offsetBy: startOffset)
                let attrEnd = attributed.characters.index(attrStart, offsetBy: length)
                let attrRange = attrStart..<attrEnd
                attributed[attrRange].link = url
                attributed[attrRange].foregroundColor = accentColor
            }
        }
    }

    private static func detectHTTPMatches(in text: String) -> [(Range<String.Index>, URL)] {
        linkDetectorLock.lock()
        defer { linkDetectorLock.unlock() }
        guard let detector = linkDetector else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var results: [(Range<String.Index>, URL)] = []
        for match in detector.matches(in: text, options: [], range: nsRange) {
            guard let url = match.url,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let range = Range(match.range, in: text) else {
                continue
            }
            results.append((range, url))
        }
        return results
    }
}
