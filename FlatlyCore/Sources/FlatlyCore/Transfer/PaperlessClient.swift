import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum PaperlessError: LocalizedError {
    case address, token, response(Int), invalidReceipt, invalidTasks, cannotStage

    public var errorDescription: String? {
        switch self {
        case .address: "请填写完整的 HTTPS 服务地址。可包含安装路径，不含用户名、密码、查询参数或片段。"
        case .token: "请填写有效的 API 令牌，避免空格或换行。"
        case .response(let code) where (300..<400).contains(code): "服务器要求重定向（HTTP \(code)）。请直接填写最终 HTTPS 服务地址。"
        case .response(401), .response(403): "服务器拒绝访问，请检查令牌以及添加文稿或查看任务的权限。"
        case .response(let code): "服务器返回 HTTP \(code)。"
        case .invalidReceipt: "响应中没有有效任务编号。请先到服务器核对投递记录。"
        case .invalidTasks: "服务器返回了无法读取的任务列表。"
        case .cannotStage: "无法暂存上传的 PDF。"
        }
    }
}

public struct PaperlessServer: Equatable, Sendable {
    public let base: URL

    public init(_ input: String) throws {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.contains("\\"), var parts = URLComponents(string: raw),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true else { throw PaperlessError.address }
        let segments = parts.percentEncodedPath.split(separator: "/")
        for segment in segments {
            guard let decoded = String(segment).removingPercentEncoding, decoded != ".", decoded != "..",
                  decoded.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\%").union(.controlCharacters)) == nil
            else { throw PaperlessError.address }
        }
        parts.scheme = "https"
        parts.host = host.lowercased()
        if parts.port == 443 { parts.port = nil }
        parts.percentEncodedPath = "/" + (segments.isEmpty ? "" : segments.joined(separator: "/") + "/")
        guard let canonical = parts.url else { throw PaperlessError.address }
        self.base = canonical
    }
}

public enum PaperlessTaskState: Equatable, Sendable {
    case waiting, processing, archived(Int), completedWithoutDocumentID, duplicate(Int), failed, revoked, notFound, unknown
}

protocol PaperlessTransport: Sendable {
    func send(_ request: URLRequest, uploadBody: URL?) async throws -> (Data, Int)
}

private struct PaperlessURLTransport: PaperlessTransport {
    func send(_ request: URLRequest, uploadBody: URL?) async throws -> (Data, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: NoDAVRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let reply: (Data, URLResponse)
        if let uploadBody {
            reply = try await session.upload(for: request, fromFile: uploadBody)
        } else {
            reply = try await session.data(for: request)
        }
        guard let http = reply.1 as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (reply.0, http.statusCode)
    }
}

/// One-way submission of a PDF. A task UUID means accepted. A later task result confirms archiving.
public struct PaperlessClient: Sendable {
    public let server: PaperlessServer
    private let token: String
    private let transport: any PaperlessTransport

    public init(server: PaperlessServer, token: String) throws {
        try self.init(server: server, token: token, transport: PaperlessURLTransport())
    }

    init(server: PaperlessServer, token: String, transport: any PaperlessTransport) throws {
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw PaperlessError.token }
        self.server = server
        self.token = token
        self.transport = transport
    }

    private func request(_ url: URL, method: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Token " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    public func submit(pdf: URL, title: String) async throws -> UUID {
        try Task.checkCancellation()
        let boundary = "Paperfolio-" + UUID().uuidString
        let body = FileManager.default.temporaryDirectory.appendingPathComponent("PaperfolioUpload-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: body) }
        try await Self.writeMultipart(pdf: pdf, to: body, title: title, boundary: boundary)
        try Task.checkCancellation()
        var upload = request(server.base.appendingPathComponent("api/documents/post_document", isDirectory: true), method: "POST")
        upload.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        let (data, code) = try await transport.send(upload, uploadBody: body)
        guard code == 200 else { throw PaperlessError.response(code) }
        let value = (try? JSONDecoder().decode(String.self, from: data))
            ?? String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value, let id = UUID(uuidString: value) else { throw PaperlessError.invalidReceipt }
        return id
    }

    #if hasAttribute(concurrent)
    @concurrent
    #endif
    private static func writeMultipart(pdf: URL, to file: URL, title: String, boundary: String) async throws {
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw PaperlessError.cannotStage }
        let input = try FileHandle(forReadingFrom: pdf)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        // Keep the HTTP filename ASCII. The optional UTF-8 title field preserves the real title.
        let header = "--\(boundary)\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\n\(title)\r\n"
            + "--\(boundary)\r\nContent-Disposition: form-data; name=\"document\"; filename=\"scan.pdf\"\r\nContent-Type: application/pdf\r\n\r\n"
        try output.write(contentsOf: Data(header.utf8))
        while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            try output.write(contentsOf: chunk)
        }
        try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        try output.synchronize()
    }

    public func taskState(id: UUID) async throws -> PaperlessTaskState {
        let endpoint = server.base.appendingPathComponent("api/tasks", isDirectory: true)
        guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { throw PaperlessError.address }
        parts.queryItems = [URLQueryItem(name: "task_id", value: id.uuidString.lowercased())]
        guard let url = parts.url else { throw PaperlessError.address }
        let (data, code) = try await transport.send(request(url, method: "GET"), uploadBody: nil)
        guard code == 200 else { throw PaperlessError.response(code) }
        let decoder = JSONDecoder()
        let items: [RemoteTask]
        if let page = try? decoder.decode(TaskPage.self, from: data) {
            items = page.results
        } else if let legacy = try? decoder.decode([RemoteTask].self, from: data) {
            items = legacy
        } else { throw PaperlessError.invalidTasks }
        guard let match = items.first(where: { UUID(uuidString: $0.task_id) == id }) else { return .notFound }
        if let duplicate = match.result_data?.duplicate_of?.value ?? match.duplicate_documents?.first?.id?.value {
            return .duplicate(duplicate)
        }
        if match.result?.lowercased().hasPrefix("not consuming: it is a duplicate of document #") == true,
           let duplicate = match.related_document?.value { return .duplicate(duplicate) }
        switch match.status.lowercased() {
        case "pending", "queued": return .waiting
        case "started", "progress", "retry": return .processing
        case "success":
            if let documentID = match.result_data?.document_id?.value ?? match.related_document?.value ?? match.related_document_ids?.first?.value {
                return .archived(documentID)
            }
            return .completedWithoutDocumentID
        case "failure": return .failed
        case "revoked": return .revoked
        default: return .unknown
        }
    }

    private struct TaskPage: Decodable { let results: [RemoteTask] }
    private struct RemoteTask: Decodable {
        let task_id: String
        let status: String
        let result: String?
        let duplicate_documents: [DuplicateDocument]?
        let related_document: DocumentID?
        let related_document_ids: [DocumentID]?
        let result_data: ResultData?
    }
    private struct DuplicateDocument: Decodable { let id: DocumentID? }
    private struct ResultData: Decodable {
        let document_id: DocumentID?
        let duplicate_of: DocumentID?
    }
    private struct DocumentID: Decodable {
        let value: Int?
        init(from decoder: Decoder) throws {
            let field = try decoder.singleValueContainer()
            let id = (try? field.decode(Int.self)) ?? (try? field.decode(String.self)).flatMap(Int.init)
            value = id.flatMap { $0 > 0 ? $0 : nil }
        }
    }
}
