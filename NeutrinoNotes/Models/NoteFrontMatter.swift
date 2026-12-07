import Foundation
import Yams

// MARK: - FrontMatter

/// A note's YAML front matter (issue #22): its YAML, and the line that closed it.
///
/// A note is Markdown, and a `---` block at its very top holds structured properties — what
/// Obsidian, Jekyll and Hugo write, and what the web app's Properties panel edits. The block is
/// recognised exactly as the web app (`web/apps/web/src/lib/noteFrontMatterBlock.ts`) and the Atlas
/// spec (§4.1) recognise one: `---` as the first line, closed by `---` or `...`, read as YAML 1.1.
struct FrontMatter: Equatable {

    enum Close: String {
        case dashes = "---"
        case dots = "..."
    }

    /// The lines between the fences, joined with `\n`, fences excluded.
    var yaml: String
    /// Kept so a block closed with `...` is written back that way.
    var close: Close = .dashes
}

// MARK: - NoteProperty

/// One property of a front matter, as the Properties panel shows it.
struct NoteProperty: Equatable, Identifiable {

    enum Kind: Equatable {
        case text, list, number, checkbox, date, datetime
        /// A mapping, or anything else there is no field for — edited as YAML.
        case other
    }

    enum Value: Equatable {
        case text(String)
        case list([String])
        case number(Double)
        case checkbox(Bool)
        /// `date` as `yyyy-MM-dd`, `datetime` as an ISO 8601 timestamp.
        case date(String)
        case none
    }

    let key: String
    let kind: Kind
    let value: Value

    var id: String { key }
}

/// What an edit writes: the editor's value for a property of a given kind.
enum PropertyInput: Equatable {
    case text(String)
    case list([String])
    case number(Double)
    case checkbox(Bool)
    /// `yyyy-MM-dd`.
    case date(String)
    case datetime(Date)
}

/// The meaning of a front matter's known keys. Anything unreadable contributes nothing.
struct NoteMeta: Equatable {
    var title: String?
    var tags: [String] = []
    var aliases: [String] = []
    var created: String?
    var updated: String?
}

// MARK: - NoteFrontMatter

/// Reads and edits note front matter, matching the web app's `noteFrontMatter.ts` so a note
/// edited on either client stays consistent.
///
/// **Untouched front matter is written back byte for byte.** That is a promise to whatever else
/// edits the note — the web app, Obsidian — so nothing here ever re-serialises the whole block. An
/// edit replaces only the source text of the one property it changes; every other line, comments
/// and key order included, is left as it was. Unreadable YAML is never an error: the note opens,
/// its properties read as empty, and the block is kept exactly as it was.
enum NoteFrontMatter {

    /// The keys that mean something, in the order they are offered first.
    static let knownKeys = ["title", "aliases", "tags", "created", "updated"]

    /// What a known key is edited as, whatever it currently holds — tags given as one string still
    /// edit as a list.
    static func knownKind(of key: String) -> NoteProperty.Kind? {
        switch key {
        case "title":              return .text
        case "tags", "aliases":    return .list
        case "created", "updated": return .date
        default:                   return nil
        }
    }

    // MARK: - Splitting

    /// Splits a stored note into its front matter and the Markdown body under it.
    ///
    /// Walks Unicode scalars rather than `Character`s: Swift reads `\r\n` as one character, and a
    /// note with Windows line endings has to split on the `\n` exactly as the web app's does.
    static func split(_ note: String) -> (frontMatter: FrontMatter?, body: String) {
        let scalars = note.unicodeScalars
        var lineStart = scalars.startIndex
        if lineStart < scalars.endIndex, scalars[lineStart] == "\u{FEFF}" {
            lineStart = scalars.index(after: lineStart)
        }

        var yamlLines: [String] = []
        var isFirstLine = true
        while true {
            let newline = scalars[lineStart...].firstIndex(of: "\n")
            let lineEnd = newline ?? scalars.endIndex
            var line = String(Substring(scalars[lineStart..<lineEnd]))
            if line.unicodeScalars.last == "\r" { line.unicodeScalars.removeLast() }

            if isFirstLine {
                guard isFence(line, marks: ["---"]) else { return (nil, note) }
                isFirstLine = false
            } else if isFence(line, marks: ["---", "..."]) {
                var body = newline.map { String(Substring(scalars[scalars.index(after: $0)...])) } ?? ""
                if body.unicodeScalars.first == "\n" { body.unicodeScalars.removeFirst() }
                let close: FrontMatter.Close = isFence(line, marks: ["..."]) ? .dots : .dashes
                return (FrontMatter(yaml: yamlLines.joined(separator: "\n"), close: close), body)
            } else {
                yamlLines.append(line)
            }

            // An unclosed fence is not front matter: the note is read as it always was.
            guard let newline else { return (nil, note) }
            lineStart = scalars.index(after: newline)
        }
    }

    /// The stored note for a front matter and a Markdown body.
    static func join(_ frontMatter: FrontMatter?, body: String) -> String {
        guard let frontMatter else { return body }
        let block = frontMatter.yaml.isEmpty
            ? "---\n\(frontMatter.close.rawValue)\n"
            : "---\n\(frontMatter.yaml)\n\(frontMatter.close.rawValue)\n"
        return body.isEmpty ? block : "\(block)\n\(body)"
    }

    private static func isFence(_ line: String, marks: [String]) -> Bool {
        var scalars = line.unicodeScalars[...]
        while let last = scalars.last, last == " " || last == "\t" { scalars.removeLast() }
        return marks.contains(String(Substring(scalars)))
    }

    // MARK: - Reading

    /// The parsed root of `yaml`: `.success(nil)` for an empty document, a failure for YAML that
    /// doesn't parse — or that repeats a key, which the web's parser rejects as well.
    private static func compose(_ yaml: String) -> Result<Node?, Error> {
        do {
            let node = try Yams.compose(yaml: yaml)
            if let mapping = node?.mapping {
                var seen = Set<String>()
                for (key, _) in mapping {
                    if let name = stringKey(key), !seen.insert(name).inserted {
                        return .failure(DuplicateKey(key: name))
                    }
                }
            }
            return .success(node)
        } catch {
            return .failure(error)
        }
    }

    private struct DuplicateKey: Error { let key: String }

    /// The root mapping of `yaml`, or nil when it is empty, unreadable, or not a mapping.
    private static func rootMapping(_ yaml: String) -> Node.Mapping? {
        guard case .success(let node) = compose(yaml) else { return nil }
        return node?.mapping
    }

    /// Whether `yaml` reads as a mapping (or is empty): anything else has no properties to show.
    static func isReadable(_ yaml: String) -> Bool {
        if yaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        guard case .success(let node) = compose(yaml) else { return false }
        return node == nil || node?.mapping != nil
    }

    /// A key that is a plain string. Keys that aren't (`1:`, `? [a, b]: x`) can't be edited here,
    /// and stay in the block untouched.
    private static func stringKey(_ node: Node) -> String? {
        guard case .scalar(let scalar) = node, node.tagName == .str else { return nil }
        return scalar.string
    }

    /// The properties in a front matter, in the order they are written.
    static func readProperties(_ yaml: String) -> [NoteProperty] {
        guard let mapping = rootMapping(yaml) else { return [] }
        return mapping.compactMap { key, value in
            guard let name = stringKey(key) else { return nil }
            let (kind, read) = kindOf(value)
            return NoteProperty(key: name, kind: kind, value: read)
        }
    }

    private static func kindOf(_ node: Node) -> (NoteProperty.Kind, NoteProperty.Value) {
        switch node {
        case .scalar:
            switch node.tagName {
            case .null:
                return (.text, .text(""))
            case .bool:
                return (.checkbox, .checkbox(node.bool ?? false))
            case .int, .float:
                if let number = number(node) { return (.number, .number(number)) }
                return (.text, .text(node.string ?? ""))
            case .timestamp:
                guard let date = node.timestamp else { return (.text, .text(node.string ?? "")) }
                return isDateOnly(date) ? (.date, .date(dateString(date))) : (.datetime, .date(isoString(date)))
            default:
                return (.text, .text(node.string ?? ""))
            }
        case .sequence(let sequence):
            let items = sequence.map(listItem)
            guard items.allSatisfy({ $0 != nil }) else { return (.other, .none) }
            return (.list, .list(items.compactMap { $0 }))
        default:
            return (.other, .none)
        }
    }

    /// A list item as text: a string or a number, as the web app reads one. Anything else (a date,
    /// a null, a nested list) makes the whole list a nested value.
    private static func listItem(_ node: Node) -> String? {
        guard case .scalar(let scalar) = node else { return nil }
        switch node.tagName {
        case .str:          return scalar.string
        case .int, .float:  return number(node).map(numberText)
        default:            return nil
        }
    }

    private static func number(_ node: Node) -> Double? {
        node.tagName == .int ? node.int.map(Double.init) : node.float
    }

    /// A number as JavaScript's `String(n)` spells it: `4`, not `4.0`.
    static func numberText(_ value: Double) -> String {
        if value.rounded() == value, abs(value) < 1e15 { return String(Int64(value)) }
        return String(value)
    }

    // MARK: - Meaning

    /// Tags and aliases are read as the Atlas spec (§6) reads them — a list, or a string of comma-
    /// or space-separated tags; a tag's leading `#` is not part of its name — so a note means the
    /// same thing here, on the web, and in an Atlas vault.
    static func meta(_ frontMatter: FrontMatter?) -> NoteMeta {
        guard let frontMatter, let mapping = rootMapping(frontMatter.yaml) else { return NoteMeta() }
        var values: [String: Node] = [:]
        for (key, value) in mapping {
            if let name = stringKey(key) { values[name] = value }
        }

        var meta = NoteMeta()
        if let title = values["title"], title.tagName == .str,
           let text = title.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            meta.title = text
        }
        meta.tags = unique(strings(values["tags"], separators: ",\u{20}\t\n\r")
            .map { tag in
                let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
            })
        meta.aliases = unique(strings(values["aliases"], separators: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        meta.created = when(values["created"])
        meta.updated = when(values["updated"])
        return meta
    }

    private static func strings(_ node: Node?, separators: String) -> [String] {
        guard let node else { return [] }
        switch node {
        case .sequence(let sequence):
            return sequence.compactMap(listItem)
        case .scalar(let scalar) where node.tagName == .str:
            return scalar.string.components(separatedBy: CharacterSet(charactersIn: separators))
        default:
            return []
        }
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    private static func when(_ node: Node?) -> String? {
        guard let node else { return nil }
        if node.tagName == .timestamp, let date = node.timestamp {
            return isDateOnly(date) ? dateString(date) : isoString(date)
        }
        guard node.tagName == .str,
              let text = node.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
        else { return nil }
        return text
    }

    // MARK: - Dates

    private static let utc = TimeZone(identifier: "UTC")!

    static func isDateOnly(_ date: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let parts = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        return parts.hour == 0 && parts.minute == 0 && parts.second == 0 && (parts.nanosecond ?? 0) < 1_000_000
    }

    /// `yyyy-MM-dd`, in UTC — a YAML date is a UTC midnight.
    static func dateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = utc
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// The date a `yyyy-MM-dd` string names, at UTC midnight.
    static func date(fromDateString string: String) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = utc
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: string)
    }

    /// JavaScript's `toISOString()`: `2024-01-05T10:30:00.000Z`, which is what the web app reports.
    static func isoString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    static func date(fromISOString string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }

    // MARK: - Editing

    /// `yaml` with `key` set to `input`. Only that property's text changes: from its key to the end
    /// of its value is replaced, so an inline comment after it, and every other line, stay as
    /// written. A key that is not there yet is added at the end. A flow list (`[a, b]`) stays a
    /// flow list, and a block list keeps its indentation.
    ///
    /// Returns nil when `yaml` is not a readable mapping — the caller then leaves the block alone
    /// rather than guess at it.
    static func setProperty(_ yaml: String, key: String, _ input: PropertyInput) -> String? {
        guard isReadable(yaml) else { return nil }
        guard let mapping = rootMapping(yaml),
              let index = mapping.firstIndex(where: { stringKey($0.key) == key }) else {
            let line = render(key: key, input, flowList: false, listIndent: "  ")
            let trimmed = trimmingTrailingWhitespace(yaml)
            return trimmed.isEmpty ? line : "\(trimmed)\n\(line)"
        }
        guard let span = pairSpan(in: yaml, mapping: mapping, at: index) else { return nil }
        let value = mapping[index].value
        let flow: Bool
        if case .sequence = value, let mark = value.mark { flow = scalar(at: mark, in: yaml) == "[" } else { flow = false }
        let listIndent = blockListIndent(in: yaml, span: span.range) ?? "  "
        let rendered = render(key: key, input, flowList: flow, listIndent: listIndent)
        return yaml.replacingCharacters(in: span.range, with: rendered)
    }

    /// `yaml` without `key`: its lines go, everything else stays as written.
    static func deleteProperty(_ yaml: String, key: String) -> String? {
        guard isReadable(yaml) else { return nil }
        guard let mapping = rootMapping(yaml),
              let index = mapping.firstIndex(where: { stringKey($0.key) == key }) else { return yaml }
        guard let span = pairSpan(in: yaml, mapping: mapping, at: index) else { return nil }

        // Whole lines: from the start of the key's line to the end of the value's, newline included.
        let lines = lineRanges(of: yaml)
        let start = lines[span.firstLine].lowerBound
        let lastLine = lines[span.lastLine]
        let end = lastLine.upperBound < yaml.endIndex ? yaml.index(after: lastLine.upperBound) : yaml.endIndex
        var result = yaml
        result.removeSubrange(start..<end)
        if result.unicodeScalars.last == "\n" { result.unicodeScalars.removeLast() }
        return result
    }

    /// Whether `key` can name a new property: a plain, unused key.
    static func canAddKey(_ yaml: String, key: String) -> Bool {
        let name = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.rangeOfCharacter(from: CharacterSet(charactersIn: ":#\n")) == nil
        else { return false }
        return !readProperties(yaml).contains { $0.key == name }
    }

    // MARK: - Spans

    private struct PairSpan {
        let range: Range<String.Index>
        let firstLine: Int
        let lastLine: Int
    }

    /// The character a Yams mark points at.
    ///
    /// How a collection is written (`[a, b]` or a block list) is read from the source rather than
    /// from `Node.Sequence.style`: Yams 5 takes that style from the collection's *end* event, which
    /// carries none, so it is never `.flow` for a parsed node.
    private static func scalar(at mark: Mark, in text: String) -> Unicode.Scalar? {
        let lines = lineRanges(of: text)
        guard lines.indices.contains(mark.line - 1) else { return nil }
        let line = text.unicodeScalars[lines[mark.line - 1]]
        guard mark.column - 1 < line.count else { return nil }
        return line[line.index(line.startIndex, offsetBy: mark.column - 1)]
    }

    /// Every line of `text`, newline excluded.
    private static func lineRanges(of text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        let scalars = text.unicodeScalars
        var start = scalars.startIndex
        while true {
            guard let newline = scalars[start...].firstIndex(of: "\n") else {
                ranges.append(start..<scalars.endIndex)
                return ranges
            }
            ranges.append(start..<newline)
            start = scalars.index(after: newline)
        }
    }

    /// The text a property's key and value run over.
    ///
    /// Yams reports where a node starts but not where it ends, so the end is found from the lines:
    /// a property runs until the next key's line, less the blank and comment-only lines before it
    /// (comments between properties are kept). On its last line an inline comment is left out by
    /// asking the parser itself: the value ends at the first ` #` whose cut still reads back as the
    /// same value — so `title: "a # b" # note` keeps the quoted `#` and drops the comment.
    private static func pairSpan(in yaml: String, mapping: Node.Mapping, at index: Node.Mapping.Index) -> PairSpan? {
        // A root written as a flow mapping (`{a: 1}`) has no lines to replace.
        if let mark = mapping.mark, scalar(at: mark, in: yaml) == "{" { return nil }
        let pairs = Array(mapping)
        let position = mapping.distance(from: mapping.startIndex, to: index)
        let (key, value) = pairs[position]
        guard let keyMark = key.mark else { return nil }

        let lines = lineRanges(of: yaml)
        let firstLine = keyMark.line - 1
        guard lines.indices.contains(firstLine) else { return nil }

        // The key's column, as a string index; only indentation may come before it.
        let firstLineRange = lines[firstLine]
        let lineScalars = yaml.unicodeScalars[firstLineRange]
        guard keyMark.column - 1 <= lineScalars.count else { return nil }
        let start = yaml.unicodeScalars.index(firstLineRange.lowerBound, offsetBy: keyMark.column - 1)
        guard yaml.unicodeScalars[firstLineRange.lowerBound..<start].allSatisfy({ $0 == " " || $0 == "\t" })
        else { return nil }

        var nextLine = lines.count
        if position + 1 < pairs.count {
            guard let nextMark = pairs[position + 1].key.mark else { return nil }
            nextLine = nextMark.line - 1
        }

        let isBlockScalar: Bool
        if case .scalar(let scalar) = value {
            isBlockScalar = scalar.style == .literal || scalar.style == .folded
        } else {
            isBlockScalar = false
        }

        var lastLine = max(firstLine, nextLine - 1)
        while lastLine > firstLine {
            let text = yaml[lines[lastLine]].trimmingCharacters(in: .whitespaces)
            if text.isEmpty || (!isBlockScalar && text.hasPrefix("#")) {
                lastLine -= 1
            } else {
                break
            }
        }

        var end = lines[lastLine].upperBound
        if !isBlockScalar {
            let lineStart = lastLine == firstLine ? start : lines[lastLine].lowerBound
            for cut in commentStarts(in: yaml, from: lineStart, to: end) {
                let candidate = trimmedEnd(of: yaml, before: cut, notBefore: start)
                let text = String(yaml[lines[firstLine].lowerBound..<candidate])
                if let parsed = rootMapping(text), parsed.count == 1,
                   let only = parsed.first, only.key == key, only.value == value {
                    end = candidate
                    break
                }
            }
        }
        end = trimmedEnd(of: yaml, before: end, notBefore: start)
        return PairSpan(range: start..<end, firstLine: firstLine, lastLine: lastLine)
    }

    /// Where a `#` that follows a space or tab sits between `from` and `to` — every place a YAML
    /// comment could begin.
    private static func commentStarts(in text: String, from: String.Index, to: String.Index) -> [String.Index] {
        var starts: [String.Index] = []
        let scalars = text.unicodeScalars
        var previous: Unicode.Scalar?
        var i = from
        while i < to {
            let scalar = scalars[i]
            if scalar == "#", previous == " " || previous == "\t" { starts.append(i) }
            previous = scalar
            i = scalars.index(after: i)
        }
        return starts
    }

    /// `index`, moved back over whitespace, but never before `floor`.
    private static func trimmedEnd(of text: String, before index: String.Index, notBefore floor: String.Index) -> String.Index {
        let scalars = text.unicodeScalars
        var end = index
        while end > floor {
            let previous = scalars.index(before: end)
            guard CharacterSet.whitespacesAndNewlines.contains(scalars[previous]) else { break }
            end = previous
        }
        return end
    }

    private static func trimmingTrailingWhitespace(_ text: String) -> String {
        String(text[..<trimmedEnd(of: text, before: text.endIndex, notBefore: text.startIndex)])
    }

    /// The indentation of a block list's items in `span`, so a rewritten list keeps it.
    private static func blockListIndent(in yaml: String, span: Range<String.Index>) -> String? {
        let lines = yaml[span].components(separatedBy: "\n").dropFirst()
        for line in lines {
            let indent = line.prefix(while: { $0 == " " || $0 == "\t" })
            if line.dropFirst(indent.count).hasPrefix("-") { return String(indent) }
        }
        return nil
    }

    // MARK: - Rendering

    /// `key: value` as YAML, on as many lines as the value needs, with no trailing newline.
    static func render(key: String, _ input: PropertyInput, flowList: Bool, listIndent: String) -> String {
        let keyText = scalarText(key)
        switch input {
        case .text(let value):
            return emit(.mapping(Node.Mapping([(Node.scalar(key.represented()), Node.scalar(value.represented()))])))
                ?? "\(keyText): \(scalarText(value))"
        case .number(let value):
            return "\(keyText): \(numberText(value))"
        case .checkbox(let value):
            return "\(keyText): \(value ? "true" : "false")"
        case .date(let value):
            // A date that doesn't read as one is written as the text it is.
            guard date(fromDateString: value) != nil else { return render(key: key, .text(value), flowList: false, listIndent: listIndent) }
            return "\(keyText): \(value)"
        case .datetime(let value):
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            return "\(keyText): \(formatter.string(from: value))"
        case .list(let values):
            if values.isEmpty { return "\(keyText): []" }
            if flowList {
                return "\(keyText): [\(values.map(scalarText).joined(separator: ", "))]"
            }
            return "\(keyText):\n" + values.map { "\(listIndent)- \(scalarText($0))" }.joined(separator: "\n")
        }
    }

    /// A string as a single-line YAML scalar that reads back as that string: plain where YAML
    /// allows it, quoted where it doesn't (`true`, `12`, `a: b`, `#tag`).
    static func scalarText(_ value: String) -> String {
        let node = Node.sequence(Node.Sequence([Node.scalar(value.represented())], Tag(.seq), .flow))
        if let flow = emit(node), flow.hasPrefix("["), flow.hasSuffix("]"), !flow.contains("\n") {
            return String(flow.dropFirst().dropLast())
        }
        // A value that can't sit on one line — a line break in it — is double-quoted and escaped.
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }

    private static func emit(_ node: Node) -> String? {
        guard let text = try? Yams.serialize(node: node, width: -1, allowUnicode: true) else { return nil }
        var result = text
        while result.unicodeScalars.last == "\n" { result.unicodeScalars.removeLast() }
        return result
    }
}

// MARK: - Node + Tag

private extension Node {
    /// The node's resolved tag — `Tag.name` is internal to Yams, its raw value is not.
    var tagName: Tag.Name { Tag.Name(rawValue: tag.rawValue) }
}
