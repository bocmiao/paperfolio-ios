import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(FoundationXML)
import FoundationXML
#endif

public enum WebDAVError: LocalizedError, Equatable {
    case invalid(String)
    case conflict(String)
    case response(Int)

    public var errorDescription: String? {
        switch self {
        case let .invalid(message): message
        case let .conflict(name): "服务器已存在「\(name)」，请修改文件名后重试。"
        case let .response(code) where (300..<400).contains(code): "服务器要求重定向。请填写最终 HTTPS 目录，再输入凭据。"
        case .response(401), .response(403): "服务器拒绝访问，请检查目录、帐号和应用专用密码。"
        case let .response(code): "服务器返回 HTTP \(code)，操作未获确认。"
        }
    }
}

public struct WebDAVFile: Identifiable, Equatable, Sendable {
    public let url: URL
    public let name: String
    public let bytes: Int64?
    public var id: URL { url }
}

public struct WebDAVDirectory: Equatable, Sendable {
    public let url: URL
    private let parts: [String]

    public init(_ text: String) throws {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var c = URLComponents(string: value), c.scheme?.lowercased() == "https",
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil, (1...65535).contains(c.port ?? 443),
              let segments = Self.pathParts(c.percentEncodedPath) else {
            throw WebDAVError.invalid("填写完整 HTTPS 目录地址。用户名和密码请分别输入。")
        }
        c.path = "/" + segments.joined(separator: "/") + (segments.isEmpty ? "" : "/")
        guard let url = c.url else { throw WebDAVError.invalid("目录地址无效。") }
        self.url = url
        self.parts = segments
    }

    private static func pathParts(_ path: String) -> [String]? {
        var parts: [String] = []
        for segment in path.split(separator: "/", omittingEmptySubsequences: true) {
            guard let decoded = String(segment).removingPercentEncoding, safeComponent(decoded) else { return nil }
            parts.append(decoded)
        }
        return parts
    }

    private static func safeComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.hasPrefix(".") &&
            name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\%?#").union(.controlCharacters)) == nil
    }

    public func fileURL(_ name: String) throws -> URL {
        guard Self.safeComponent(name), name.utf8.count <= 240, name.lowercased().hasSuffix(".pdf") else {
            throw WebDAVError.invalid("请填写以 .pdf 结尾的文件名，避免斜杠、百分号或隐藏文件名。")
        }
        return url.appendingPathComponent(name, isDirectory: false)
    }

    /// Accept exactly one immediate child. Reject redirects, foreign origins, credentials, queries,
    /// encoded slashes, traversal, second-round encoding and links into subdirectories.
    func file(href: String, bytes: Int64?) -> WebDAVFile? {
        let raw = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.hasPrefix("//"), !raw.hasSuffix("/"),
              let input = URLComponents(string: raw), input.user == nil, input.password == nil,
              input.query == nil, input.fragment == nil, Self.pathParts(input.percentEncodedPath) != nil,
              let absolute = URL(string: raw, relativeTo: url)?.absoluteURL,
              let c = URLComponents(url: absolute, resolvingAgainstBaseURL: true),
              c.scheme?.lowercased() == "https", c.host?.lowercased() == url.host?.lowercased(),
              (c.port ?? 443) == (url.port ?? 443), let tokens = Self.pathParts(c.percentEncodedPath),
              tokens.count == parts.count + 1, Array(tokens.dropLast()) == parts, let name = tokens.last,
              let canonical = try? fileURL(name) else { return nil }
        return WebDAVFile(url: canonical, name: name, bytes: bytes)
    }

    public func files(in data: Data) throws -> [WebDAVFile] {
        guard data.count <= 2_000_000, let xml = String(data: data, encoding: .utf8),
              !xml.localizedCaseInsensitiveContains("<!DOCTYPE") else {
            throw WebDAVError.invalid("目录响应过大或 XML 编码不受支持。")
        }
        let delegate = DAVListingParser(directory: self)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), delegate.rootIsMultistatus else { throw WebDAVError.invalid("服务器没有返回有效的 WebDAV 目录。") }
        return delegate.files.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

private final class DAVListingParser: NSObject, XMLParserDelegate {
    let directory: WebDAVDirectory
    var files: [WebDAVFile] = []
    var rootIsMultistatus = false
    private var names = Set<String>()
    private var path: [String] = []
    private var content = ""
    private var href = ""
    private var collection = false
    private var length: Int64?
    private var propertyStatus = 0
    private var responseStatus: Int?
    private var validProperties = false
    private var pendingLength: Int64?
    private var pendingCollection = false

    init(directory: WebDAVDirectory) { self.directory = directory }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        path.append(namespaceURI == "DAV:" ? elementName : "")
        content = ""
        if path.count == 1 { rootIsMultistatus = path == ["multistatus"] }
        if path == ["multistatus", "response"] {
            href = ""; collection = false; length = nil; responseStatus = nil; validProperties = false
        }
        if path == ["multistatus", "response", "propstat"] {
            pendingLength = nil; pendingCollection = false; propertyStatus = 0
        }
        if path.suffix(3).elementsEqual(["prop", "resourcetype", "collection"]) { pendingCollection = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { content += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = content.trimmingCharacters(in: .whitespacesAndNewlines)
        switch path {
        case ["multistatus", "response", "href"]: href = value
        case ["multistatus", "response", "status"]: responseStatus = Self.status(value)
        case ["multistatus", "response", "propstat", "status"]: propertyStatus = Self.status(value) ?? 0
        case ["multistatus", "response", "propstat", "prop", "getcontentlength"]: pendingLength = Int64(value)
        case ["multistatus", "response", "propstat"]:
            if (200..<300).contains(propertyStatus) {
                validProperties = true
                collection = collection || pendingCollection
                if let size = pendingLength, size >= 0 { length = size }
            }
        case ["multistatus", "response"]:
            if !collection, validProperties, (200..<300).contains(responseStatus ?? 200),
               let item = directory.file(href: href, bytes: length), names.insert(item.name).inserted { files.append(item) }
        default: break
        }
        if !path.isEmpty { path.removeLast() }
        content = ""
    }

    private static func status(_ value: String) -> Int? {
        let tokens = value.split(separator: " ")
        guard tokens.count > 1 else { return nil }
        return Int(tokens[1])
    }
}
