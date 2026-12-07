import Foundation

// Compile this entry point together with the Foundation-only Office and OCR sources.
@main struct OfficeSmoke {
    static func line(_ value: String, _ x: Double, _ y: Double, _ w: Double) -> OCRLine {
        OCRLine(text: value, boundingBox: CGRect(x: x, y: y, width: w, height: 0.04), confidence: 0.95)
    }

    static func main() throws {
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let prose = OCRResult(lines: [
            line("申请人已核对本合同中的全部", 0.1, 0.85, 0.8),
            line("交付事项与履行日期。", 0.1, 0.8, 0.6),
            line("一、付款说明", 0.1, 0.70, 0.3)
        ])
        precondition(prose.readableText == "申请人已核对本合同中的全部交付事项与履行日期。\n\n一、付款说明")
        var form = OCRResult(lines: [
            line("项目", 0.1, 0.8, 0.1), line("编码", 0.4, 0.8, 0.1), line("金额", 0.7, 0.8, 0.1),
            line("设备 & 配件", 0.1, 0.65, 0.2), line("00123", 0.4, 0.65, 0.1), line("89.00", 0.7, 0.65, 0.1),
            line("工时", 0.1, 0.50, 0.1), line("45.00", 0.7, 0.50, 0.1)
        ])
        let suggested = OfficeLayout.cells(in: form.lines)
        precondition(suggested[2] == ["工时", "", "45.00"])
        form.tableOverride = suggested + [["=1+1", "a,\"b\"\n第二行", "_x0041_"]]
        let pages = [OfficePage(result: prose, imageAspectRatio: 0.706), OfficePage(result: form, imageAspectRatio: 1.3)]
        for format in OfficeFormat.allCases {
            let data = try OfficeWriter.data(format: format, pages: pages)
            try data.write(to: output.appendingPathComponent("中文校对.\(format.rawValue)"), options: .atomic)
        }
        let legacy = try JSONDecoder().decode(OCRResult.self, from: Data(#"{"lines":[]}"#.utf8))
        precondition(legacy.lines.isEmpty && legacy.tableOverride == nil)
        let restored = try JSONDecoder().decode(OCRResult.self, from: JSONEncoder().encode(form))
        precondition(restored.tableOverride == form.tableOverride)
        print("PASS: Chinese reflow, old OCR decode, table coordinates, reviewed cells and five exports")
    }
}
