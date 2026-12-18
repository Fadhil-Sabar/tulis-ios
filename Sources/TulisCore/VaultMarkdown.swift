import Foundation

public enum VaultMarkdown {
    public static let beginMarker = "%% tulis:begin %%"
    public static let endMarker = "%% tulis:end %%"

    private static let fence = "---"
    private static let fieldId = "tulis-id"
    private static let fieldUpdated = "tulis-updated"
    private static let fieldPages = "tulis-pages"
    private static let fieldFolder = "tulis-folder"
    private static let fieldHash = "tulis-hash"
    private static let emptyTitle = "Tanpa judul"
    private static let maxNameChars = 80
    private static let idPrefixLength = 6

    public enum MergeResult: Equatable, Sendable {
        case ok(String)
        case broken(String)
        case notOurs
    }

    public static func fileStem(_ title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "\\/:*?\"<>|#^[]").union(.controlCharacters)
        let collapsed = title
            .unicodeScalars
            .filter { !forbidden.contains($0) }
            .map(Character.init)
        let clean = String(collapsed)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        var stem = ""
        for character in clean.prefix(maxNameChars) {
            guard stem.utf8.count + character.utf8.count <= 200 else { break }
            stem.append(character)
        }
        let trimmed = stem.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return trimmed.isEmpty ? emptyTitle : trimmed
    }

    public static func fileName(_ title: String, id: String, disambiguate: Bool) -> String {
        let stem = fileStem(title)
        return disambiguate ? "\(stem) ~\(id.prefix(idPrefixLength)).md" : "\(stem).md"
    }

    public static func create(
        id: String,
        title: String,
        updatedAt: Int64,
        pageCount: Int,
        folderPath: String,
        hash: String,
        embeds: [String]
    ) -> String {
        _ = title
        var fields = [
            "\(fieldId): \(id)",
            "\(fieldUpdated): \(stamp(updatedAt))",
            "\(fieldPages): \(pageCount)",
        ]
        if !folderPath.isEmpty {
            fields.append("\(fieldFolder): \(quote(folderPath))")
        }
        fields.append("\(fieldHash): \(hash)")

        var out = fence + "\n"
        for field in fields {
            out += field + "\n"
        }
        out += fence + "\n\n"
        out += beginMarker + "\n"
        for embed in embeds {
            out += embed + "\n"
        }
        out += endMarker + "\n"
        return out
    }

    public static func merge(
        existing: String,
        id: String,
        updatedAt: Int64,
        pageCount: Int,
        folderPath: String,
        hash: String,
        embeds: [String]
    ) -> MergeResult {
        guard ownerId(existing) == id else { return .notOurs }
        let lines = splitLines(existing)
        guard let close = closeIndex(lines) else { return .notOurs }

        let wantedOrder = [fieldUpdated, fieldPages, fieldFolder, fieldHash]
        let wantedValues: [String: String?] = [
            fieldUpdated: stamp(updatedAt),
            fieldPages: "\(pageCount)",
            fieldFolder: folderPath.isEmpty ? nil : quote(folderPath),
            fieldHash: hash,
        ]

        var seen = Set<String>()
        var front: [String] = []
        for line in lines[1..<close] {
            let k = keyOf(line)
            guard wantedValues.keys.contains(k) else {
                front.append(line)
                continue
            }
            seen.insert(k)
            if let value = wantedValues[k] ?? nil {
                front.append("\(k): \(value)\(eolOf(line))")
            }
        }
        let eol = eolOf(lines[0])
        for k in wantedOrder where !seen.contains(k) {
            if let value = wantedValues[k] ?? nil {
                front.append("\(k): \(value)\(eol)")
            }
        }

        let body = Array(lines[(close + 1)...])
        let begins = body.indices.filter { body[$0].trimmingCharacters(in: .whitespacesAndNewlines) == beginMarker }
        let ends = body.indices.filter { body[$0].trimmingCharacters(in: .whitespacesAndNewlines) == endMarker }
        if begins.isEmpty && ends.isEmpty {
            return .broken("Penanda tidak ditemukan")
        }
        if begins.count != 1 || ends.count != 1 || ends[0] < begins[0] {
            return .broken("Penanda rusak")
        }
        let b = begins[0]
        let e = ends[0]
        let markerEol = eolOf(body[b])
        let newBody = Array(body[0...b]) + embeds.map { $0 + markerEol } + Array(body[e...])
        let resultLines = [lines[0]] + front + [lines[close]] + newBody
        return .ok(resultLines.joined(separator: "\n"))
    }

    public static func ownerId(_ existing: String) -> String? {
        let lines = splitLines(existing)
        guard let close = closeIndex(lines) else { return nil }
        for line in lines[1..<close] where keyOf(line) == fieldId {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let raw = String(line[line.index(after: colon)...])
            let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"' \r"))
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    public static func render(_ note: NotebookMeta, folder: String, hash: String, existing: String? = nil) throws -> String {
        let embeds = (0..<note.pageCount).map { "![](_assets/\(note.id)/\(imageName($0)))" }
        guard let existing else {
            return create(
                id: note.id,
                title: note.title,
                updatedAt: note.updatedAt,
                pageCount: note.pageCount,
                folderPath: folder,
                hash: hash,
                embeds: embeds
            )
        }
        switch merge(
            existing: existing,
            id: note.id,
            updatedAt: note.updatedAt,
            pageCount: note.pageCount,
            folderPath: folder,
            hash: hash,
            embeds: embeds
        ) {
        case .ok(let text):
            return text
        case .broken, .notOurs:
            throw CocoaError(.fileWriteFileExists)
        }
    }

    public static func imageName(_ index: Int) -> String {
        String(format: "p%03d.png", index + 1)
    }

    private static func splitLines(_ text: String) -> [String] {
        text.unicodeScalars
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String(String.UnicodeScalarView($0)) }
    }

    private static func closeIndex(_ lines: [String]) -> Int? {
        guard let first = lines.first, trimCR(first) == fence else { return nil }
        return (1..<lines.count).first { trimCR(lines[$0]) == fence }
    }

    private static func trimCR(_ s: String) -> String {
        s.unicodeScalars.last == "\r" ? String(String.UnicodeScalarView(s.unicodeScalars.dropLast())) : s
    }

    private static func keyOf(_ line: String) -> String {
        if let colon = line.firstIndex(of: ":") {
            return String(line[..<colon]).trimmingCharacters(in: .whitespaces)
        }
        return line.trimmingCharacters(in: .whitespaces)
    }

    private static func eolOf(_ line: String) -> String {
        line.unicodeScalars.last == "\r" ? "\r" : ""
    }

    private static func stamp(_ ms: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }

    private static func quote(_ s: String) -> String {
        let escaped = s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
