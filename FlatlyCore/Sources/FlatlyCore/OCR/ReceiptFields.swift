import Foundation

public struct ReceiptFields: Codable, Equatable, Sendable {
    public var date = ""
    public var total = ""
    public var reference = ""
    public var merchant = ""

    public init() {}

    public static func suggest(from input: String) -> Self {
        var result = Self()
        let normalized = input.precomposedStringWithCompatibilityMapping
        let lines = normalized.components(separatedBy: .newlines)
        let amountPattern = #"(?i)(?:价税合计|支付金额|实付金额|实付|实收|总金额|总计|amount\s+(?:due|paid)|grand\s+total|(?<!sub)total)\s*[:：]?\s*(?:\([^)]{0,8}\))?\s*(?:[¥￥$]|RMB|CNY|USD)?\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)"#
        result.total = first(amountPattern, in: normalized) ?? ""
        result.date = first(#"(?<!\d)(20\d{2}\s*[-/.年]\s*(?:0?[1-9]|1[0-2])\s*[-/.月]\s*(?:0?[1-9]|[12]\d|3[01])日?)(?!\d)"#, in: normalized) ?? ""
        result.reference = first(#"(?i)(?:发票号码|票据号码|发票号|订单编号|订单号|流水号|invoice\s*(?:no\.?|number|#))\s*[:：#]?\s*([A-Z0-9][A-Z0-9-]{3,35})"#, in: normalized) ?? ""
        for (index, line) in lines.enumerated() {
            if let merchant = first(#"(?:销售方名称|商户名称|商家名称|收款方|商户)\s*[:：]?\s*(.{2,60})"#, in: line) {
                result.merchant = merchant
                break
            }
            if line.contains("销售方") && index + 1 < lines.count,
               let merchant = first(#"名称\s*[:：]?\s*(.{2,60})"#, in: lines[index + 1]) {
                result.merchant = merchant
                break
            }
        }
        return result
    }

    private static func first(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var csv: String {
        let cells = [date, merchant, reference, total].map { value in
            let first = value.trimmingCharacters(in: .whitespacesAndNewlines).first
            let guarded = first.map { "=+-@".contains($0) } == true ? "'" + value : value
            return "\"" + guarded.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return "\u{feff}日期,商户,票据号码,总金额\r\n" + cells.joined(separator: ",") + "\r\n"
    }
}
