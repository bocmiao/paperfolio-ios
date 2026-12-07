import Foundation

public enum DeliveryLayout: String, Codable, CaseIterable, Sendable {
    case pages, identityCard

    public var label: String { self == .pages ? "逐页输出" : "证件正反面 · A4" }
}

public struct DeliveryItem: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var required: Bool
    public var layout: DeliveryLayout
    public var pages: [UUID]

    public init(id: UUID = UUID(), name: String, required: Bool = true, layout: DeliveryLayout = .pages, pages: [UUID] = []) {
        self.id = id
        self.name = name
        self.required = required
        self.layout = layout
        self.pages = pages
    }
}

public struct DeliverySheet: Equatable, Sendable {
    public let layout: DeliveryLayout
    public let pages: [UUID]
}

public struct DeliveryEntry: Equatable, Sendable {
    public let name: String
    /// Absolute, one-based page numbers including the cover(s).
    public let first: Int
    public let last: Int
}

public struct DeliveryPlan: Equatable, Sendable {
    public static let entriesPerCover = 19
    public let coverCount: Int
    public let entries: [DeliveryEntry]
    public let sheets: [DeliverySheet]
    public var pageCount: Int { coverCount + sheets.count }
}

public enum DeliveryError: LocalizedError, Equatable {
    case invalid(String)

    public var errorDescription: String? {
        switch self { case let .invalid(message): message }
    }
}

public struct DeliveryDraft: Codable, Equatable, Sendable {
    public var items: [DeliveryItem]
    public var namingRule: String
    public var watermark: String
    public var limitMB: Int
    public var quality: CompressionLevel

    public init(items: [DeliveryItem], namingRule: String = "{文档} - {日期}", watermark: String = "", limitMB: Int = 10, quality: CompressionLevel = .medium) {
        self.items = items
        self.namingRule = namingRule
        self.watermark = watermark
        self.limitMB = limitMB
        self.quality = quality
    }

    public mutating func assign(_ page: UUID, to itemID: UUID?) {
        if let itemID, !items.contains(where: { $0.id == itemID }) { return }
        for i in items.indices { items[i].pages.removeAll { $0 == page } }
        if let itemID, let i = items.firstIndex(where: { $0.id == itemID }) { items[i].pages.append(page) }
    }

    /// Reconcile with pages still present in the source document while preserving user order.
    public mutating func reconcile(with available: Set<UUID>) {
        var used = Set<UUID>()
        for i in items.indices {
            items[i].pages = items[i].pages.filter { available.contains($0) && used.insert($0).inserted }
        }
    }

    public func plan(available: Set<UUID>) throws -> DeliveryPlan {
        guard (0...10000).contains(limitMB) else { throw DeliveryError.invalid("体积上限可填 0 至 10,000 MB。") }
        guard watermark.count <= 48 else { throw DeliveryError.invalid("用途水印请控制在 48 个字符以内。") }
        var names = Set<String>()
        var used = Set<UUID>()
        var sheets: [DeliverySheet] = []
        var entries: [DeliveryEntry] = []
        let included = items.filter { !$0.pages.isEmpty }.count
        let covers = max(1, (included + DeliveryPlan.entriesPerCover - 1) / DeliveryPlan.entriesPerCover)
        for item in items {
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw DeliveryError.invalid("请给每项材料填写名称。") }
            guard names.insert(name).inserted else { throw DeliveryError.invalid("材料「\(name)」重名，请修改其中一项。") }
            if item.pages.isEmpty {
                if item.required { throw DeliveryError.invalid("缺少必交材料「\(name)」。") }
                continue
            }
            guard item.pages.allSatisfy({ available.contains($0) && used.insert($0).inserted }) else {
                throw DeliveryError.invalid("有页面已移除或重复分配，请重新检查清单。")
            }
            let first = covers + sheets.count + 1
            switch item.layout {
            case .pages:
                sheets.append(contentsOf: item.pages.map { DeliverySheet(layout: .pages, pages: [$0]) })
            case .identityCard:
                guard item.pages.count <= 2 else { throw DeliveryError.invalid("「\(name)」只能放一张正面和一张背面。") }
                sheets.append(DeliverySheet(layout: .identityCard, pages: item.pages))
            }
            entries.append(DeliveryEntry(name: name, first: first, last: covers + sheets.count))
        }
        guard !sheets.isEmpty else { throw DeliveryError.invalid("请至少为一项材料选择页面。") }
        guard !namingRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DeliveryError.invalid("请填写交付文件名。") }
        return DeliveryPlan(coverCount: covers, entries: entries, sheets: sheets)
    }

    public func fileName(documentTitle: String, pageCount: Int, date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let title = namingRule
            .replacingOccurrences(of: "{日期}", with: formatter.string(from: date))
            .replacingOccurrences(of: "{页数}", with: String(pageCount))
            .replacingOccurrences(of: "{文档}", with: documentTitle)
        return DocumentNaming.fileName(for: title, pathExtension: "pdf", fallback: "交付材料")
    }

    public var byteLimit: Int64? { limitMB > 0 ? Int64(min(limitMB, 10000)) * 1_000_000 : nil }
}

public struct DeliveryTemplate: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var settings: DeliveryDraft

    /// Keep the reusable structure, never the original document's page identifiers.
    public init(id: UUID = UUID(), name: String, draft: DeliveryDraft) {
        self.id = id
        self.name = name
        self.settings = draft
        for i in settings.items.indices { settings.items[i].pages = [] }
    }

    public func applying(to draft: DeliveryDraft) -> DeliveryDraft {
        var result = settings
        var available = draft.items
        for i in result.items.indices {
            result.items[i].pages = []
            if let index = available.firstIndex(where: { $0.name == result.items[i].name }) {
                result.items[i].pages = available.remove(at: index).pages
            }
        }
        return result
    }
}
