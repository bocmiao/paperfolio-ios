import Foundation
import Testing
@testable import FlatlyCore

struct DeliveryPlanTests {
    @Test func tableOfContentsCountsOutputSheetsAndPaginatesItself() throws {
        let scans = (0..<21).map { _ in UUID() }
        var items = scans.prefix(19).enumerated().map { DeliveryItem(name: "材料 \($0.offset)", pages: [$0.element]) }
        items.append(DeliveryItem(name: "身份证", layout: .identityCard, pages: Array(scans.suffix(2))))
        let plan = try DeliveryDraft(items: items).plan(available: Set(scans))
        #expect(plan.coverCount == 2)
        #expect(plan.pageCount == 22)
        #expect(plan.entries.first?.first == 3)
        #expect(plan.entries.last?.first == 22)
        #expect(plan.entries.last?.last == 22)
        #expect(plan.sheets.last?.pages == Array(scans.suffix(2)))
    }

    @Test func assignmentsStayUniqueAndRequiredAndOptionalDiffer() throws {
        let a = UUID(), b = UUID()
        var draft = DeliveryDraft(items: [DeliveryItem(name: "申请", pages: [a, b]), DeliveryItem(name: "附件")])
        #expect(throws: DeliveryError.self) { try draft.plan(available: [a,b]) }
        draft.assign(a, to: draft.items[1].id)
        #expect(draft.items[0].pages == [b])
        #expect(draft.items[1].pages == [a])
        #expect(try draft.plan(available: [a,b]).sheets.map(\.pages) == [[b], [a]])
        draft.items[1].required = false
        draft.reconcile(with: [b])
        #expect(try draft.plan(available: [b]).entries.count == 1)
        draft.items[0].pages.append(b)
        #expect(throws: DeliveryError.self) { try draft.plan(available: [a,b]) }
    }

    @Test func invalidCardCountsSizeLimitsAndMissingSourcesBlockExport() throws {
        let ids = [UUID(), UUID(), UUID()]
        var draft = DeliveryDraft(items: [DeliveryItem(name: "证件", layout: .identityCard, pages: ids)])
        #expect(throws: DeliveryError.self) { try draft.plan(available: Set(ids)) }
        draft.items[0].pages.removeLast()
        #expect(throws: DeliveryError.self) { try draft.plan(available: [ids[0]]) }
        draft.limitMB = -1
        #expect(throws: DeliveryError.self) { try draft.plan(available: Set(ids)) }
        draft.limitMB = 0
        #expect(draft.byteLimit == nil)
        #expect(try draft.plan(available: Set(ids)).pageCount == 2)
    }

    @Test func templatesReuseStructureAndNeverCopyPagesFromAnotherDocument() throws {
        let oldID = UUID(), newID = UUID()
        let saved = DeliveryDraft(items: [DeliveryItem(name: "单位公函", pages: [oldID])], namingRule: "{日期}-{文档}-{页数}", limitMB: 3)
        let template = DeliveryTemplate(name: "公函", draft: saved)
        let decoded = try JSONDecoder().decode(DeliveryTemplate.self, from: JSONEncoder().encode(template))
        #expect(decoded.settings.items.first?.pages.isEmpty == true)
        let next = decoded.applying(to: DeliveryDraft(items: [DeliveryItem(name: "单位公函", pages: [newID])]))
        #expect(next.items[0].pages == [newID])
        #expect(next.fileName(documentTitle: "A/B", pageCount: 2, date: Date(timeIntervalSince1970: 0), timeZone: TimeZone(secondsFromGMT: 0)!) == "1970-01-01-A-B-2.pdf")
        #expect(next.byteLimit == 3_000_000)
    }
}
