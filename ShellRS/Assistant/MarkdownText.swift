import SwiftUI
import UIKit

/// A model's answer in Markdown, as the desktop shows answers: paragraphs,
/// headings, lists, quotes and code blocks, the inline marks within them.
/// No image is loaded; a link goes through the environment's `openURL`,
/// which the panel has ask first; code can be copied.
struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, block in
                view(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func view(_ block: MarkdownBlock) -> some View {
        switch block {
        case .paragraph(let text):
            Self.inline(text)
                .textSelection(.enabled)
        case .heading(let level, let text):
            Self.inline(text)
                .font(level <= 1 ? .title3.bold() : level == 2 ? .headline : .subheadline.bold())
                .textSelection(.enabled)
        case .item(let marker, let text, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: marker)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Self.inline(text)
                    .textSelection(.enabled)
            }
            .padding(.leading, CGFloat(depth) * 16)
        case .quote(let text):
            Self.inline(text)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(.tertiary)
                        .frame(width: 3)
                }
        case .code(let code):
            CodeBlock(code: code)
        case .rule:
            Divider()
        }
    }

    /// Bold, italics, code, links and strikethrough within a block, its
    /// line breaks kept: models break lines where they mean to.
    static func inline(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        guard var parsed = try? AttributedString(markdown: text, options: options) else {
            return Text(verbatim: text)
        }
        // Only web links: anything else a model writes stays text.
        for run in parsed.runs {
            if let link = run.link, !["http", "https"].contains(link.scheme?.lowercased()) {
                parsed[run.range].link = nil
            }
        }
        return Text(parsed)
    }
}

/// A block of code, in the terminal's face, with 复制.
struct CodeBlock: View {
    let code: String

    var body: some View {
        let shown = code.trimmingTrailingWhitespace
        ScrollView(.horizontal) {
            Text(verbatim: shown)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .padding(.vertical, 10)
                .padding(.leading, 12)
                .padding(.trailing, 40)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .topTrailing) {
            Button("复制", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = shown
            }
            .labelStyle(.iconOnly)
            .font(.footnote)
            .padding(8)
        }
    }
}

/// The blocks of a Markdown text, as far as answers use them.
enum MarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, String)
    /// A list item: its bullet or number, its text, how deep it is nested.
    case item(marker: String, String, depth: Int)
    case quote(String)
    case code(String)
    case rule

    static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        var fence: (marker: String, lines: [String])?

        func endParagraph() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph = []
            }
            if !quote.isEmpty {
                blocks.append(.quote(quote.joined(separator: "\n")))
                quote = []
            }
        }

        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if var open = fence {
                if trimmed.hasPrefix(open.marker), trimmed.allSatisfy({ $0 == open.marker.first }) {
                    blocks.append(.code(open.lines.joined(separator: "\n")))
                    fence = nil
                } else {
                    open.lines.append(line)
                    fence = open
                }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                endParagraph()
                let marker = String(trimmed.prefix(while: { $0 == trimmed.first }))
                fence = (marker, [])
                continue
            }
            if trimmed.isEmpty {
                endParagraph()
                continue
            }
            if let heading = heading(trimmed) {
                endParagraph()
                blocks.append(heading)
                continue
            }
            if isRule(trimmed) {
                endParagraph()
                blocks.append(.rule)
                continue
            }
            if trimmed.hasPrefix(">") {
                if !paragraph.isEmpty {
                    endParagraph()
                }
                quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
                continue
            }
            if let item = item(line) {
                endParagraph()
                blocks.append(item)
                continue
            }
            // A table keeps its columns lined up, as a block of code would.
            if trimmed.hasPrefix("|"), trimmed.hasSuffix("|") {
                endParagraph()
                if case .code(let table)? = blocks.last, table.hasPrefix("|") {
                    blocks[blocks.count - 1] = .code(table + "\n" + trimmed)
                } else {
                    blocks.append(.code(trimmed))
                }
                continue
            }
            if !quote.isEmpty {
                endParagraph()
            }
            // A line under a list item goes on with it.
            if paragraph.isEmpty, case .item(let marker, let text, let depth)? = blocks.last,
                line.first?.isWhitespace == true
            {
                blocks[blocks.count - 1] = .item(marker: marker, text + "\n" + trimmed, depth: depth)
                continue
            }
            paragraph.append(line)
        }
        // An answer still streaming may stop inside a block of code.
        if let open = fence {
            blocks.append(.code(open.lines.joined(separator: "\n")))
        }
        endParagraph()
        return blocks
    }

    private static func heading(_ line: String) -> MarkdownBlock? {
        let hashes = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        return .heading(
            level: hashes,
            rest.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                .trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else {
            return false
        }
        return marks.allSatisfy { $0 == first }
    }

    private static func item(_ line: String) -> MarkdownBlock? {
        let indent = line.prefix(while: { $0 == " " || $0 == "\t" })
        let depth = indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2
        let rest = line.dropFirst(indent.count)
        if let bullet = rest.first, "-*+".contains(bullet), rest.dropFirst().first == " " {
            var text = String(rest.dropFirst(2))
            var marker = "•"
            // Task lists, as GitHub writes them.
            if text.hasPrefix("[ ] ") {
                marker = "☐"
                text.removeFirst(4)
            } else if text.lowercased().hasPrefix("[x] ") {
                marker = "☑"
                text.removeFirst(4)
            }
            return .item(marker: marker, text, depth: depth)
        }
        let digits = rest.prefix(while: \.isNumber)
        let after = rest.dropFirst(digits.count)
        if !digits.isEmpty, digits.count <= 9, let dot = after.first, dot == "." || dot == ")",
            after.dropFirst().first == " "
        {
            return .item(marker: "\(digits).", String(after.dropFirst(2)), depth: depth)
        }
        return nil
    }
}

extension String {
    /// Without the spaces and line breaks at its end.
    var trimmingTrailingWhitespace: String {
        String(reversed().drop(while: \.isWhitespace).reversed())
    }
}
