import Foundation
import XCTest

func fixture(_ path: String) -> Data {
    let url = Bundle.module.url(forResource: "Fixtures/" + path, withExtension: nil)!
    return try! Data(contentsOf: url)
}

func ms(_ iso: String) -> Int64 {
    let f = ISO8601DateFormatter()
    return Int64(f.date(from: iso)!.timeIntervalSince1970 * 1000)
}

/// Answers URLSession requests from a closure (stands in for MockWebServer).
final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        let (code, data) = Self.handler?(request) ?? (404, Data())
        let resp = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: c)
    }
}
