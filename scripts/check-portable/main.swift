import Foundation

func check(_ condition: Bool, _ name: String) {
    guard condition else { fatalError("FAIL: \(name)") }
    print("PASS: " + name)
}

let normalPages = try PDFPageSelection.parse("１–3，6、5-4", pages: 7)
check(normalPages == [0, 1, 2, 5, 4, 3], "physical order and Chinese comma")
check(try PDFPageSelection.parse("2,2,2-3", pages: 3) == [1, 2], "overlapping ranges")
check(try PDFPageSelection.parse("", pages: 8) == Array(0..<8), "whole PDF")
for invalid in ["0", "2-", "-1", "1,,2", "七", "1-9", "2-4-5"] {
    do { _ = try PDFPageSelection.parse(invalid, pages: 8); fatalError("invalid range accepted") }
    catch { print("PASS: rejected " + invalid) }
}
let receipt = ReceiptFields.suggest(from: "发票号码：00001849\n商户名称：林园书店\n开票日期：2026年12月07日\n价税合计（小写）￥1,617.35")
check(receipt.date == "2026年12月07日", "Chinese receipt date")
check(receipt.reference == "00001849", "leading zero receipt number")
check(receipt.merchant == "林园书店", "merchant")
check(receipt.total == "1,617.35", "labelled total")
check(ReceiptFields.suggest(from: "subtotal 25").total.isEmpty, "subtotal excluded")
var injection = receipt
injection.merchant = "=FORMULA(\"X\")"
check(injection.csv.contains("'=FORMULA(\"\"X\"\")"), "CSV escaping and formula neutralization")
check(ReceiptFields.suggest(from: "2026-02-28\n产品介绍\n编号不详").reference.isEmpty, "missing invoice number stays empty")

let tags = DocumentTags.parse(" 合同，合同、Ａ区,ａ区\n票据\r\n")
check(tags == ["合同", "Ａ区", "票据"], "normalize tags while preserving display spelling")
check(DocumentTags.parse(tags.joined(separator: "\n")) == tags, "stable persistence of user tags")
check(DocumentTags.unique(tags + ["a区", "差旅"]) == tags + ["差旅"], "merge without dropping tags")
