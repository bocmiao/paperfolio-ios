import Foundation
#if canImport(FlatlyCore)
import FlatlyCore
#endif

struct OfficePage: Sendable {
    let result: OCRResult
    let imageAspectRatio: Double
    var table: [[String]] { result.tableOverride ?? OfficeLayout.cells(in: result.lines) }
}

enum OfficeLayout {
    /// Older saved tables can have rows of different lengths. The review grid needs an
    /// addressable cell at every column, including an empty first row.
    static func editableCells(_ rows: [[String]]) -> [[String]] {
        let width = max(1, rows.map(\.count).max() ?? 1)
        if rows.isEmpty { return [[""]] }
        return rows.map { $0 + Array(repeating: "", count: width - $0.count) }
    }

    // Cluster observations by vertical overlap. A well-populated row supplies column anchors
    // so a missing middle entry does not pull later cells into the wrong column.
    static func cells(in lines: [OCRLine]) -> [[String]] {
        let items = lines.filter { !$0.text.isEmpty && !$0.boundingBox.isEmpty }
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        var groups: [[OCRLine]] = []
        for line in items {
            if let previous = groups.last?.first,
               abs(previous.boundingBox.midY - line.boundingBox.midY) <=
                min(previous.boundingBox.height, line.boundingBox.height) * 0.56 {
                groups[groups.count - 1].append(line)
            } else {
                groups.append([line])
            }
        }
        let rows = groups.map { $0.sorted { $0.boundingBox.minX < $1.boundingBox.minX } }
        guard let template = rows.max(by: { $0.count < $1.count }) else { return [[""]] }
        let anchors = template.map(\.boundingBox.midX)
        return rows.map { row in
            if row.count == anchors.count { return row.map(\.text) }
            var cells = Array(repeating: "", count: anchors.count)
            var start = 0
            for (offset, line) in row.enumerated() {
                let end = anchors.count - (row.count - offset)
                let index = (start...end).min {
                    abs(anchors[$0] - line.boundingBox.midX) < abs(anchors[$1] - line.boundingBox.midX)
                } ?? start
                cells[index] = line.text
                start = index + 1
            }
            return cells
        }
    }
}

enum OfficeFormat: String, CaseIterable, Identifiable, Sendable {
    case docx, xlsx, pptx, txt, csv
    var id: Self { self }
    var title: String {
        switch self {
        case .docx: "Word 文稿"
        case .xlsx: "Excel 工作簿"
        case .pptx: "PowerPoint 幻灯片"
        case .txt: "纯文本"
        case .csv: "CSV 表格"
        }
    }
}
