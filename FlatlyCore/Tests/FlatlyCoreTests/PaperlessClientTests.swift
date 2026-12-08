import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import FlatlyCore

struct PaperlessClientTests {
    private actor Mock: PaperlessTransport {
        struct Call: Sendable { let request: URLRequest; let file: URL?; let body: Data? }
        let response: Data
        let status: Int
        var calls: [Call] = []

        init(_ body: String, status: Int = 200) { response = Data(body.utf8); self.status = status }
        func send(_ request: URLRequest, uploadBody: URL?) throws -> (Data, Int) {
            calls.append(Call(request: request, file: uploadBody, body: try uploadBody.map { try Data(contentsOf: $0) }))
            return (response, status)
        }
    }

    @Test func pathsAndCredentials() throws {
        let server = try PaperlessServer("https://HOST.example:443/资料/office")
        #expect(server.base.host == "host.example")
        #expect(server.base.path.hasSuffix("/资料/office/") || server.base.path.hasSuffix("/资料/office"))
        for url in ["http://test.invalid", "https://a:b@test.invalid", "https://test.invalid/a?x=1",
                    "https://test.invalid/a%2Fb", "https://test.invalid/%2e%2e/secret", "https://test.invalid/a#b"] {
            #expect(throws: PaperlessError.self) { try PaperlessServer(url) }
        }
        #expect(throws: PaperlessError.self) { try PaperlessClient(server: server, token: "bad\r\nX:header") }
    }

    @Test func uploadUsesOwnMultipartFileAndOnlyReturnsTask() async throws {
        let id = UUID()
        let mock = Mock("\"\(id.uuidString)\"")
        let server = try PaperlessServer("https://example.invalid/prefix/")
        let client = try PaperlessClient(server: server, token: "mock-token", transport: mock)
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: input) }
        let payload = Data("%PDF-1.7\n".utf8) + Data(repeating: 165, count: 512 * 1024 + 13)
        try payload.write(to: input)
        let result = try await client.submit(pdf: input, title: "资料验收")
        #expect(result == id)
        let calls = await mock.calls
        let call = try #require(calls.first)
        #expect(calls.count == 1)
        #expect(call.request.httpMethod == "POST")
        #expect(call.request.url?.absoluteString == "https://example.invalid/prefix/api/documents/post_document/")
        #expect(call.request.value(forHTTPHeaderField: "Authorization") == "Token mock-token")
        let body = try #require(call.body)
        #expect(body.range(of: Data("name=\"title\"\r\n\r\n资料验收".utf8)) != nil)
        #expect(body.range(of: Data("name=\"document\"; filename=\"scan.pdf\"".utf8)) != nil)
        #expect(body.range(of: payload) != nil)
        let staged = try #require(call.file)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(FileManager.default.fileExists(atPath: input.path))
    }

    @Test func legacyPagedAndFinalStates() async throws {
        let id = UUID()
        let server = try PaperlessServer("https://example.invalid/path/")
        let cases: [(String, PaperlessTaskState)] = [
            ("[{\"task_id\":\"\(id)\",\"status\":\"PENDING\"}]", .waiting),
            ("{\"results\":[{\"task_id\":\"\(id)\",\"status\":\"started\"}]}", .processing),
            ("[{\"task_id\":\"\(id)\",\"status\":\"SUCCESS\",\"related_document\":\"73\"}]", .archived(73)),
            ("{\"results\":[{\"task_id\":\"\(id)\",\"status\":\"success\",\"result_data\":{\"document_id\":21}}]}", .archived(21)),
            ("[{\"task_id\":\"\(id)\",\"status\":\"SUCCESS\"}]", .completedWithoutDocumentID),
            ("[{\"task_id\":\"\(id)\",\"status\":\"failure\",\"result_data\":{\"duplicate_of\":12}}]", .duplicate(12)),
            ("[{\"task_id\":\"\(id)\",\"status\":\"FAILURE\",\"duplicate_documents\":[{\"id\":50}]}]", .duplicate(50)),
            ("[{\"task_id\":\"\(id)\",\"status\":\"FAILURE\"}]", .failed),
            ("[{\"task_id\":\"\(id)\",\"status\":\"REVOKED\"}]", .revoked),
            ("[{\"task_id\":\"\(UUID())\",\"status\":\"success\",\"related_document\":64}]", .notFound)
        ]
        for (response, expected) in cases {
            let mock = Mock(response)
            let client = try PaperlessClient(server: server, token: "dummy", transport: mock)
            let actual = try await client.taskState(id: id)
            #expect(actual == expected)
            let calls = await mock.calls
            let call = try #require(calls.first)
            #expect(call.file == nil)
            #expect(call.request.url?.absoluteString == "https://example.invalid/path/api/tasks/?task_id=\(id.uuidString.lowercased())")
        }
        let redirect = Mock("", status: 307)
        let redirected = try PaperlessClient(server: server, token: "dummy", transport: redirect)
        await #expect(throws: PaperlessError.self) { try await redirected.taskState(id: id) }
    }
}
