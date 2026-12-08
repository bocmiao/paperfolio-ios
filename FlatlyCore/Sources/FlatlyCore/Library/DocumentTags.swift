import Foundation

/// Display the first spelling a user entered and compare equivalent spellings across documents.
public enum DocumentTags {
    public static func key(_ tag: String) -> String {
        tag.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }

    public static func parse(_ text: String) -> [String] {
        unique(text.components(separatedBy: CharacterSet(charactersIn: ",，、\n\r")))
    }

    public static func unique(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.compactMap {
            let value = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return !value.isEmpty && seen.insert(key(value)).inserted ? value : nil
        }
    }
}
