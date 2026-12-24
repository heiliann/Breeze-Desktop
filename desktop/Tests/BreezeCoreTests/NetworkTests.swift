import Testing
import Foundation
@testable import BreezeCore

private final class MockProtocol: URLProtocol {
    static func body(_ request: URLRequest) -> Data {
        if let bytes = request.httpBody { return bytes }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(contentsOf: buffer.prefix(count)) }
        return data
    }
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try Self.handler!(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
@Suite(.serialized)
final class NetworkTests {
    func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [MockProtocol.self]
        return URLSession(configuration: config)
    }
    deinit { MockProtocol.handler = nil }
    @Test
    func testRealRequestShapeAndMultiTurnReplyParsing() async throws {
        MockProtocol.handler = { request in
            expectEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-only")
            expectEqual(request.url?.absoluteString, "https://api.deepseek.com/chat/completions")
            let json = try JSONSerialization.jsonObject(with: MockProtocol.body(request)) as! [String: Any]
            expectEqual((json["messages"] as? [[String: String]])?.count, 4)
            expectNotNil(json["thinking"])
            return (200, Data("{\"choices\":[{\"message\":{\"content\":\"你好\"}}]}".utf8))
        }
        let reply = try await LLMClient(session: session()).reply(provider: Provider(), key: "test-only", messages: [Message(role: "user", content: "一"), Message(role: "assistant", content: "二"), Message(role: "user", content: "三")], system: "测试")
        expectEqual(reply, "你好")
    }
    @Test
    func testCustomConsentBlocksNetworkAndNoVendorFields() async throws {
        var provider = Provider(); provider.kind = .custom; provider.baseURL = "https://example.com/v1"
        let client = LLMClient(session: session())
        MockProtocol.handler = { _ in failTest("Unapproved target must never be contacted"); return (500, Data()) }
        do { _ = try await client.reply(provider: provider, key: "test", messages: [], system: ""); failTest() } catch { }
        provider.approvedOrigin = try provider.origin()
        let request = try client.request(provider: provider, key: "test", messages: [], system: "")
        expectEqual(request.url?.absoluteString, "https://example.com/v1/chat/completions")
        let body = try JSONSerialization.jsonObject(with: MockProtocol.body(request)) as! [String: Any]
        expectNil(body["thinking"])
    }
    @Test
    func testFailuresAreClearAndDoNotEchoSecrets() async throws {
        for status in [401, 429, 500, 302] {
            MockProtocol.handler = { _ in (status, Data("secret-from-upstream".utf8)) }
            do { _ = try await LLMClient(session: session()).reply(provider: Provider(), key: "test-only", messages: [], system: ""); failTest() }
            catch { expectTrue(error.localizedDescription.contains(String(status))); expectFalse(error.localizedDescription.contains("secret-from-upstream")) }
        }
        MockProtocol.handler = { _ in throw URLError(.timedOut) }
        do { _ = try await LLMClient(session: session()).reply(provider: Provider(), key: "test-only", messages: [], system: ""); failTest() }
        catch { expectEqual((error as? URLError)?.code, .timedOut) }
    }
    @Test
    func testEmptyReplyAndInvalidAudioRejected() async throws {
        MockProtocol.handler = { _ in (200, Data("{\"choices\":[{\"message\":{\"content\":\"\"}}]}".utf8)) }
        do { _ = try await LLMClient(session: session()).reply(provider: Provider(), key: "test", messages: [], system: ""); failTest() } catch { }
        MockProtocol.handler = { _ in (200, Data("not wav".utf8)) }
        do { _ = try await InferenceService(session: session()).synthesize(base: URL(string: "http://127.0.0.1:9876")!, model: "/model", text: "你好", preset: VoicePreset(), references: URL(fileURLWithPath: "/tmp")); failTest() } catch { }
    }
    @Test
    func testRedirectDelegateNeverForwardsAuthorization() {
        let delegate = NoRedirect(), session = HTTP.session()
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: "https://evil.example")!); request.setValue("Bearer test", forHTTPHeaderField: "Authorization")
        let response = HTTPURLResponse(url: URL(string: "https://original.example")!, statusCode: 302, httpVersion: nil, headerFields: ["Location": "https://evil.example"])!
        delegate.urlSession(session, task: session.dataTask(with: request), willPerformHTTPRedirection: response, newRequest: request) { expectNil($0) }
    }
}
