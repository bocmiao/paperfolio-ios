import Foundation
import FlatlyCore

@MainActor
enum DeliveryPersistence {
    private static let templatesKey = "paperfolio.delivery.templates"
    private static func key(_ id: UUID) -> String { "paperfolio.delivery.draft." + id.uuidString }

    static func draft(documentID: UUID) -> DeliveryDraft? {
        read(DeliveryDraft.self, key: key(documentID))
    }

    static func save(_ draft: DeliveryDraft, documentID: UUID) {
        put(draft, key: key(documentID))
    }

    static func removeDraft(documentID: UUID) { UserDefaults.standard.removeObject(forKey: key(documentID)) }

    static func templates() -> [DeliveryTemplate] {
        read([DeliveryTemplate].self, key: templatesKey) ?? []
    }

    static func saveTemplates(_ values: [DeliveryTemplate]) { put(values, key: templatesKey) }

    private static func read<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func put<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }
}
