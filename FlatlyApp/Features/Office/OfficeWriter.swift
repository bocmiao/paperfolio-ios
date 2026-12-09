import Foundation

enum OfficeWriter {
    static let relationship = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let drawing = "http://schemas.openxmlformats.org/drawingml/2006/main"
    static let sheet = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let word = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

    static func data(format: OfficeFormat, pages: [OfficePage], compressPackage: Bool = true) throws -> Data {
        guard !pages.isEmpty else { throw OfficeWriteError.noPages }
        switch format {
        case .txt:
            return Data(pages.map(\.result.readableText).joined(separator: "\n\u{000C}\n").utf8)
        case .csv:
            var records: [String] = []
            for (i, page) in pages.enumerated() {
                for row in page.table {
                    let cells = pages.count > 1 ? [String(i + 1)] + row : row
                    records.append(cells.map(csvCell).joined(separator: ","))
                }
            }
            return Data(("\u{FEFF}" + records.joined(separator: "\r\n") + "\r\n").utf8)
        case .docx: return try document(pages, compress: compressPackage)
        case .xlsx: return try workbook(pages, compress: compressPackage)
        case .pptx: return try presentation(pages, compress: compressPackage)
        }
    }

    static func escape(_ text: String) -> String {
        let clean = text.unicodeScalars.filter {
            let v = $0.value
            return v == 9 || v == 10 || v == 13 || (32...0xD7FF).contains(v)
                || (0xE000...0xFFFD).contains(v) || (0x10000...0x10FFFF).contains(v)
        }
        return String(clean).replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func csvCell(_ value: String) -> String {
        // Quoting is RFC 4180 escaping. Prefix formula-like strings as well, since Excel
        // interprets a quoted CSV field as a formula after it removes the CSV quotes.
        var literal = value
        if let initial = value.trimmingCharacters(in: .whitespacesAndNewlines).first,
           "=+-@".contains(initial), Double(value) == nil { literal = "'" + value }
        return "\"" + literal.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func rels(_ entries: [(String, String)]) -> String {
        let rows = entries.enumerated().map { index, entry in
            "<Relationship Id=\"rId\(index + 1)\" Type=\"\(relationship)/\(entry.0)\" Target=\"\(entry.1)\"/>"
        }.joined()
        return "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(rows)</Relationships>"
    }

    static func package(_ main: String, parts: [(path: String, type: String, xml: String)], links: [(String, String)] = [],
                        compress: Bool) throws -> Data {
        var zip = OfficeArchive(compress: compress)
        let overrides = parts.map {
            "<Override PartName=\"/\($0.path)\" ContentType=\"application/vnd.openxmlformats-officedocument.\($0.type)+xml\"/>"
        }.joined()
        try zip.add("[Content_Types].xml", xml: """
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/>\(overrides)</Types>
        """)
        try zip.add("_rels/.rels", xml: rels([("officeDocument", main)]))
        for part in parts { try zip.add(part.path, xml: part.xml) }
        for link in links { try zip.add(link.0, xml: link.1) }
        return try zip.finish()
    }

    private static func document(_ pages: [OfficePage], compress: Bool) throws -> Data {
        let paragraphs = pages.enumerated().map { index, page in
            let pageBreak = index == 0 ? "" : "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>"
            let body = page.result.readableText.components(separatedBy: "\n").map { paragraph in
                "<w:p><w:r><w:rPr><w:rFonts w:ascii=\"Calibri\" w:hAnsi=\"Calibri\" w:eastAsia=\"Microsoft YaHei\"/><w:lang w:eastAsia=\"zh-CN\"/></w:rPr><w:t xml:space=\"preserve\">\(escape(paragraph))</w:t></w:r></w:p>"
            }.joined()
            return pageBreak + body
        }.joined()
        let xml = "<w:document xmlns:w=\"\(word)\"><w:body>\(paragraphs)<w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/><w:pgMar w:top=\"1134\" w:bottom=\"1134\" w:left=\"1134\" w:right=\"1134\"/></w:sectPr></w:body></w:document>"
        return try package("word/document.xml", parts: [("word/document.xml", "wordprocessingml.document.main", xml)], compress: compress)
    }

    private static func workbook(_ pages: [OfficePage], compress: Bool) throws -> Data {
        var parts: [(String, String, String)] = []
        var relationships: [(String, String)] = []
        var names = ""
        for (index, page) in pages.enumerated() {
            let n = index + 1
            let table = page.table
            guard table.count <= 1_048_576 else { throw OfficeWriteError.sizeLimit }
            var rows = ""
            for (row, cells) in table.enumerated() {
                guard cells.count <= 16_384 else { throw OfficeWriteError.sizeLimit }
                var values = ""
                for (column, value) in cells.enumerated() where !value.isEmpty {
                    guard value.utf16.count <= 32_767 else { throw OfficeWriteError.sizeLimit }
                    // SpreadsheetML reserves _xHHHH_ escapes. Protect literal matches.
                    let literal = value.replacingOccurrences(of: #"_(?=[xX][0-9a-fA-F]{4}_)"#, with: "_x005F_", options: .regularExpression)
                    values += "<c r=\"\(columnName(column))\(row + 1)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escape(literal))</t></is></c>"
                }
                rows += "<row r=\"\(row + 1)\">\(values)</row>"
            }
            names += "<sheet name=\"第\(n)页\" sheetId=\"\(n)\" r:id=\"rId\(n)\"/>"
            relationships.append(("worksheet", "worksheets/sheet\(n).xml"))
            parts.append(("xl/worksheets/sheet\(n).xml", "spreadsheetml.worksheet", "<worksheet xmlns=\"\(sheet)\"><sheetData>\(rows)</sheetData></worksheet>"))
        }
        let xml = "<workbook xmlns=\"\(sheet)\" xmlns:r=\"\(relationship)\"><sheets>\(names)</sheets></workbook>"
        parts.append(("xl/workbook.xml", "spreadsheetml.sheet.main", xml))
        return try package("xl/workbook.xml", parts: parts, links: [("xl/_rels/workbook.xml.rels", rels(relationships))], compress: compress)
    }

    static func columnName(_ index: Int) -> String {
        var n = index + 1
        var label = ""
        while n > 0 {
            n -= 1
            label = String(UnicodeScalar(65 + n % 26)!) + label
            n /= 26
        }
        return label
    }
}
