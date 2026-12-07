import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct WebDAVReceipt: Equatable, Sendable {
    public let name: String
    public let status: Int
    public let etag: String?
}

enum DAVBody: Sendable { case none, upload(URL), responseFile(limit: Int64) }

struct DAVReply: Sendable {
    let status: Int
    let etag: String?
    /// If present, owned by the caller and always removed or moved.
    let file: URL?
}

protocol DAVTransport: Sendable {
    func send(_ request: URLRequest, body: DAVBody) async throws -> DAVReply
}

final class NoDAVRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct DAVSession: DAVTransport {
    func send(_ request: URLRequest, body: DAVBody) async throws -> DAVReply {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: NoDAVRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let response: URLResponse
        var downloaded: URL?
        switch body {
        case .none: (_, response) = try await session.data(for: request)
        case let .upload(url): (_, response) = try await session.upload(for: request, fromFile: url)
        case let .responseFile(limit):
            let (local, reply) = try await session.download(for: request)
            response = reply
            do {
                guard let n = try local.resourceValues(forKeys: [.fileSizeKey]).fileSize, Int64(n) <= limit else {
                    throw WebDAVError.invalid("服务器文件超过本次传输上限。")
                }
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent("DAV-\(UUID().uuidString)")
                try FileManager.default.moveItem(at: local, to: dest)
                downloaded = dest
            } catch {
                try? FileManager.default.removeItem(at: local)
                throw error
            }
        }
        guard let http = response as? HTTPURLResponse else {
            if let downloaded { try? FileManager.default.removeItem(at: downloaded) }
            throw WebDAVError.invalid("服务器没有返回 HTTP 回执。")
        }
        return DAVReply(status: http.statusCode, etag: http.value(forHTTPHeaderField: "ETag"), file: downloaded)
    }
}

public struct WebDAVClient: Sendable {
    public let directory: WebDAVDirectory
    private let auth: String?
    private let transport: any DAVTransport
    private static let downloadLimit: Int64 = 256 * 1024 * 1024

    public init(directory: WebDAVDirectory, username: String, password: String) throws {
        try self.init(directory: directory, username: username, password: password, transport: DAVSession())
    }

    init(directory: WebDAVDirectory, username: String, password: String, transport: any DAVTransport) throws {
        guard !username.contains(":"), !username.contains(where: \.isNewline),
              !password.contains(where: \.isNewline), !username.isEmpty || password.isEmpty else {
            throw WebDAVError.invalid("请检查帐号和密码格式。")
        }
        self.directory = directory
        self.transport = transport
        self.auth = username.isEmpty ? nil : "Basic " + Data((username + ":" + password).utf8).base64EncodedString()
    }

    private func request(_ url: URL, method: String) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        r.httpMethod = method
        if let auth { r.setValue(auth, forHTTPHeaderField: "Authorization") }
        return r
    }

    public func list() async throws -> [WebDAVFile] {
        try Task.checkCancellation()
        var r = request(directory.url, method: "PROPFIND")
        r.setValue("1", forHTTPHeaderField: "Depth")
        r.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(#"<D:propfind xmlns:D="DAV:"><D:prop><D:resourcetype/><D:getcontentlength/></D:prop></D:propfind>"#.utf8)
        let reply = try await transport.send(r, body: .responseFile(limit: 2_000_000))
        defer { if let file = reply.file { try? FileManager.default.removeItem(at: file) } }
        try Task.checkCancellation()
        guard reply.status == 207 else { throw WebDAVError.response(reply.status) }
        guard let file = reply.file else { throw WebDAVError.invalid("目录响应缺少内容。") }
        return try directory.files(in: Data(contentsOf: file))
    }

    /// HEAD protects against an already occupied name. Conditional PUT protects the race between
    /// checking and writing on a conforming server. A 201 is the creation receipt for a new file.
    public func upload(pdf: URL, named name: String) async throws -> WebDAVReceipt {
        try Task.checkCancellation()
        let target = try directory.fileURL(name)
        let before = try await transport.send(request(target, method: "HEAD"), body: .none)
        if (200..<300).contains(before.status) { throw WebDAVError.conflict(name) }
        guard before.status == 404 else { throw WebDAVError.response(before.status) }
        try Task.checkCancellation()
        var put = request(target, method: "PUT")
        put.setValue("*", forHTTPHeaderField: "If-None-Match")
        put.setValue("application/pdf", forHTTPHeaderField: "Content-Type")
        let result = try await transport.send(put, body: .upload(pdf))
        if result.status == 412 { throw WebDAVError.conflict(name) }
        guard result.status == 201 else { throw WebDAVError.response(result.status) }
        return WebDAVReceipt(name: name, status: result.status, etag: result.etag)
    }

    public func download(_ file: WebDAVFile, into destination: URL) async throws -> URL {
        let target = try directory.fileURL(file.name)
        guard target == file.url else { throw WebDAVError.invalid("文件不在选定目录中。") }
        if let size = file.bytes, size > Self.downloadLimit { throw WebDAVError.invalid("单次下载上限为 256 MiB。") }
        try Task.checkCancellation()
        let reply = try await transport.send(request(target, method: "GET"), body: .responseFile(limit: Self.downloadLimit))
        defer { if let file = reply.file { try? FileManager.default.removeItem(at: file) } }
        guard reply.status == 200 else { throw WebDAVError.response(reply.status) }
        guard let local = reply.file else { throw WebDAVError.invalid("服务器返回了空文件。") }
        let stream = try FileHandle(forReadingFrom: local)
        let header: Data
        do {
            defer { try? stream.close() }
            header = try stream.read(upToCount: 1024) ?? Data()
        }
        guard header.range(of: Data("%PDF-".utf8)) != nil else { throw WebDAVError.invalid("下载内容不是 PDF 文件。") }
        try Task.checkCancellation()
        let job = destination.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
        let result = job.appendingPathComponent(file.name)
        do {
            try FileManager.default.moveItem(at: local, to: result)
            try Task.checkCancellation()
            return result
        } catch {
            try? FileManager.default.removeItem(at: job)
            throw error
        }
    }
}
