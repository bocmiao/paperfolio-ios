import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import FlatlyCore

private actor MockDAV: DAVTransport {
    struct Reply: Sendable {
        let code: Int
        var payload: String?
        var tag: String?
        var cancelBeforeReturning = false
    }
    private var replies: [Reply]
    private var requests: [URLRequest] = []
    init(_ replies: [Reply]) { self.replies = replies }

    func send(_ request: URLRequest, body: DAVBody) async throws -> DAVReply {
        requests.append(request)
        guard !replies.isEmpty else { throw WebDAVError.invalid("unexpected request") }
        let reply = replies.removeFirst()
        if reply.cancelBeforeReturning { withUnsafeCurrentTask { $0?.cancel() } }
        var file: URL?
        if let payload = reply.payload {
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try Data(payload.utf8).write(to: temp)
            file = temp
        }
        return DAVReply(status: reply.code, etag: reply.tag, file: file)
    }

    func sent() -> [URLRequest] { requests }
}

struct WebDAVTransferTests {
    private let root = "https://box.example.invalid/dav/档案/"
    private let stubPDF = FileManager.default.temporaryDirectory.appendingPathComponent("sample.pdf")

    @Test func directoryScopeRejectsAmbiguousAndForeignURLs() throws {
        let dir = try WebDAVDirectory(root)
        let valid = try #require(dir.file(href: "一月.pdf", bytes: 5))
        #expect(valid.name == "一月.pdf")
        #expect(valid.url == (try dir.fileURL("一月.pdf")))
        #expect(dir.file(href: "https://BOX.example.invalid:443/dav/档案/ok.pdf", bytes: nil) != nil)
        for path in ["../secret.pdf", "%2e%2e/secret.pdf", "a%2Fb.pdf", "a%252fb.pdf", "//other.invalid/a.pdf",
                     "https://other.invalid/dav/档案/a.pdf", "https://box.example.invalid:444/dav/档案/a.pdf",
                     "https://a:b@box.example.invalid/dav/档案/a.pdf", "child/file.pdf", "aaa.pdf?q=1", "aaa.pdf#p", "a\\b.pdf"] {
            #expect(dir.file(href: path, bytes: nil) == nil, "\(path)")
        }
        for address in ["http://box.invalid/dav/", "https://user:secret@box.invalid/a", "https://box.invalid/a/?token=1"] {
            #expect(throws: WebDAVError.self) { try WebDAVDirectory(address) }
        }
    }

    @Test func propfindFiltersNonFilesAndErroredProperties() async throws {
        let listed = """
        <?xml version="1.0"?><D:multistatus xmlns:D="DAV:">
        <D:response><D:href>ok.pdf</D:href><D:propstat><D:prop><D:getcontentlength>51</D:getcontentlength><D:resourcetype/></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
        <D:response><D:href>folder.pdf</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
        <D:response><D:href>denied.pdf</D:href><D:propstat><D:prop/><D:status>HTTP/1.1 403 Forbidden</D:status></D:propstat></D:response>
        </D:multistatus>
        """
        let fake = MockDAV([.init(code: 207, payload: listed)])
        let dir = try WebDAVDirectory(root)
        let dav = try WebDAVClient(directory: dir, username: "member", password: "demo", transport: fake)
        let files = try await dav.list()
        #expect(files.map(\.name) == ["ok.pdf"])
        #expect(files.first?.bytes == 51)
        let req = try #require(await fake.sent().first)
        #expect(req.httpMethod == "PROPFIND")
        #expect(req.value(forHTTPHeaderField: "Depth") == "1")
        #expect(req.url == dir.url)
        #expect(throws: WebDAVError.self) { try dir.files(in: Data("<!DOCTYPE x><x/>".utf8)) }
    }

    @Test func uploadIsConditionalAndReportsOnlyCreation() async throws {
        let fake = MockDAV([.init(code: 404), .init(code: 201, tag: "v1")])
        let dir = try WebDAVDirectory(root)
        let dav = try WebDAVClient(directory: dir, username: "owner", password: "test", transport: fake)
        let receipt = try await dav.upload(pdf: stubPDF, named: "合同.pdf")
        #expect(receipt.status == 201 && receipt.etag == "v1")
        let requests = await fake.sent()
        #expect(requests.map(\.httpMethod) == ["HEAD", "PUT"])
        #expect(requests[1].value(forHTTPHeaderField: "If-None-Match") == "*")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
        #expect(requests[1].value(forHTTPHeaderField: "Content-Type") == "application/pdf")
    }

    @Test func duplicateRaceRedirectAndAcceptedOnlyNeverReportSuccess() async throws {
        let dir = try WebDAVDirectory(root)
        for responses in [[200], [307], [404, 412], [404, 202], [404, 204]] {
            let fake = MockDAV(responses.map { MockDAV.Reply(code: $0) })
            let dav = try WebDAVClient(directory: dir, username: "", password: "", transport: fake)
            do {
                _ = try await dav.upload(pdf: stubPDF, named: "one.pdf")
                Issue.record("Unexpected success for \(responses)")
            } catch {
                #expect(error is WebDAVError)
            }
            #expect(await fake.sent().count == responses.count)
        }
    }

    @Test func downloadValidatesPayloadAndFileOriginBeforeIssuingRequest() async throws {
        let dir = try WebDAVDirectory(root)
        let file = try #require(dir.file(href: "a.pdf", bytes: 24))
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let fake = MockDAV([.init(code: 200, payload: "%PDF-1.7\nsample"), .init(code: 200, payload: "<html>Login</html>")])
        let dav = try WebDAVClient(directory: dir, username: "", password: "", transport: fake)
        let url = try await dav.download(file, into: rootURL)
        #expect(try Data(contentsOf: url) == Data("%PDF-1.7\nsample".utf8))
        do { _ = try await dav.download(file, into: rootURL); Issue.record("Accepted HTML") } catch { #expect(error is WebDAVError) }
        let foreign = try #require(WebDAVDirectory("https://other.invalid/").file(href: "a.pdf", bytes: 3))
        do { _ = try await dav.download(foreign, into: rootURL); Issue.record("Accepted foreign directory") } catch { #expect(error is WebDAVError) }
        #expect(await fake.sent().count == 2)
    }

    @Test func cancellationBetweenPreflightAndUploadSendsNoBytes() async throws {
        let fake = MockDAV([.init(code: 404, cancelBeforeReturning: true)])
        let dav = try WebDAVClient(directory: WebDAVDirectory(root), username: "", password: "", transport: fake)
        let task = Task { try await dav.upload(pdf: stubPDF, named: "cancel.pdf") }
        do { _ = try await task.value; Issue.record("Cancelled transfer completed") }
        catch { #expect(error is CancellationError) }
        #expect(await fake.sent().map(\.httpMethod) == ["HEAD"])
    }

    @Test func sessionDelegateNeverFollowsRedirectEvenIfPresentedWithCredentials() async throws {
        let source = try #require(URL(string: "https://box.example.invalid/a"))
        let foreign = try #require(URL(string: "https://elsewhere.example.invalid/b"))
        let response = try #require(HTTPURLResponse(url: source, statusCode: 307, httpVersion: "HTTP/1.1", headerFields: ["Location": foreign.absoluteString]))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        // This task remains suspended. Exercise the production redirect decision without starting I/O.
        let suspended = session.dataTask(with: source)
        var proposed = URLRequest(url: foreign)
        proposed.setValue("Basic test-only", forHTTPHeaderField: "Authorization")
        let followed: URLRequest? = await withCheckedContinuation { continuation in
            NoDAVRedirects().urlSession(session, task: suspended, willPerformHTTPRedirection: response, newRequest: proposed) {
                continuation.resume(returning: $0)
            }
        }
        #expect(followed == nil)
    }
}
