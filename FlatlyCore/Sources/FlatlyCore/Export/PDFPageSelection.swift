import Foundation

/// Converts one-based human page ranges to zero-based indices, preserving explicit order.
public enum PDFPageSelection {
    public enum SelectionError: LocalizedError {
        case invalid
        public var errorDescription: String? { "页码无效，请输入如 1–3,5 的范围或留空选择全部。" }
    }

    public static func parse(_ input: String, pages: Int) throws -> [Int] {
        guard pages > 0 else { throw SelectionError.invalid }
        let value = input.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return Array(0..<pages) }
        var result: [Int] = []
        var seen = Set<Int>()
        for term in value.replacingOccurrences(of: "、", with: ",").split(separator: ",", omittingEmptySubsequences: false) {
            let parts = term.replacingOccurrences(of: "–", with: "-")
                .split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard (1...2).contains(parts.count), let first = Int(parts[0]), let last = Int(parts.last ?? ""),
                  first >= 1, last >= 1, first <= pages, last <= pages else { throw SelectionError.invalid }
            for number in stride(from: first, through: last, by: first <= last ? 1 : -1) {
                if seen.insert(number).inserted { result.append(number - 1) }
            }
        }
        return result
    }
}
