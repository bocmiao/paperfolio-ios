import Foundation

/// An index of saved OCR lines in document and reading order. Building it never reads an image.
public struct OCRLineSearchIndex: Sendable {
    public struct SavedPage: Equatable, Sendable {
        public let id: UUID
        public let data: Data?
        public let plainText: String
        public init(id: UUID, data: Data?, plainText: String) {
            self.id = id
            self.data = data
            self.plainText = plainText
        }
    }

    public struct Hit: Sendable {
        public let pageID: UUID
        public let pageNumber: Int
        public let lineNumber: Int
        public let text: String
        /// Clipped, bottom-left-origin Vision coordinates. Nil if the old text has no usable box.
        public let box: CGRect?
    }
    public struct Group: Identifiable, Sendable {
        public let id: UUID
        public let pageNumber: Int
        public let range: Range<Int>
    }
    public struct Matches: Sendable {
        public let hits: [Hit]
        public let groups: [Group]
    }
    private struct IndexedLine: Sendable {
        let key: String
        let hit: Hit
    }
    private let entries: [[IndexedLine]]
    public let revision = UUID()
    public let searchablePages: Int

    private static func key(_ text: String) -> String {
        DocumentTags.key(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    #if hasAttribute(concurrent)
    @concurrent
    #endif
    public static func build(_ pages: [SavedPage]) async throws -> Self {
        let decoder = JSONDecoder()
        var entries: [[IndexedLine]] = []
        for (index, page) in pages.enumerated() {
            try Task.checkCancellation()
            let values: [(String, CGRect?)]
            if let data = page.data, let saved = try? decoder.decode(OCRResult.self, from: data) {
                guard saved.recognitionFailed != true else { continue }
                values = saved.lines.map { ($0.text, clippedBox($0.boundingBox)) }
            } else {
                // Older libraries can carry the transcript without line geometry.
                let plain = page.plainText.replacingOccurrences(of: "\r\n", with: "\n")
                values = plain.components(separatedBy: .newlines).map { ($0, nil) }
            }
            var lines: [IndexedLine] = []
            for (offset, value) in values.enumerated() {
                if offset.isMultiple(of: 64) { try Task.checkCancellation() }
                let normalized = key(value.0)
                guard !normalized.isEmpty else { continue }
                let hit = Hit(pageID: page.id, pageNumber: index + 1, lineNumber: offset + 1,
                              text: value.0, box: value.1)
                lines.append(IndexedLine(key: normalized, hit: hit))
            }
            if !lines.isEmpty { entries.append(lines) }
        }
        try Task.checkCancellation()
        return Self(entries: entries, searchablePages: entries.count)
    }

    /// A term repeated several times on one line still corresponds to just one physical line.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    public func matches(_ query: String) async throws -> Matches {
        try Task.checkCancellation()
        let term = Self.key(query)
        guard !term.isEmpty else { return Matches(hits: [], groups: []) }
        var hits: [Hit] = [], groups: [Group] = []
        for page in entries {
            let start = hits.count
            for (index, line) in page.enumerated() {
                if index.isMultiple(of: 64) { try Task.checkCancellation() }
                if line.key.contains(term) { hits.append(line.hit) }
            }
            if hits.count > start {
                let first = hits[start]
                groups.append(Group(id: first.pageID, pageNumber: first.pageNumber, range: start..<hits.count))
            }
        }
        return Matches(hits: hits, groups: groups)
    }

    public static func clippedBox(_ input: CGRect) -> CGRect? {
        guard [input.origin.x, input.origin.y, input.size.width, input.size.height].allSatisfy(\.isFinite),
              input.width > 0, input.height > 0 else { return nil }
        let box = input.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return box.isEmpty || box.isNull ? nil : box
    }

    /// The same aspect-fit image rectangle as the page preview, including any letterboxing.
    public static func pageRect(pixels: CGSize, viewport: CGRect) -> CGRect {
        guard pixels.width > 0, pixels.height > 0, viewport.width > 0, viewport.height > 0 else { return .zero }
        let factor = min(viewport.width / pixels.width, viewport.height / pixels.height)
        let width = pixels.width * factor, height = pixels.height * factor
        return CGRect(x: viewport.midX - width / 2, y: viewport.midY - height / 2, width: width, height: height)
    }

    public static func displayRect(_ box: CGRect, on page: CGRect) -> CGRect? {
        guard let box = clippedBox(box), page.width > 0, page.height > 0 else { return nil }
        return CGRect(x: page.minX + box.minX * page.width, y: page.minY + (1 - box.maxY) * page.height,
                      width: box.width * page.width, height: box.height * page.height)
    }
}
