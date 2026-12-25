import EchoelCore
import Foundation

/// One ephemeral foreground session per approved source. No ambient credentials,
/// outgoing audio or project data. No redirects, subresources or media segments.
final class StudioReaderTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            return (.performDefaultHandling, nil)
        }
        return (.cancelAuthenticationChallenge, nil)
    }

    static func fetch(_ source: StudioReadSource) async throws -> StudioProbe.Reply {
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.allowsCellularAccess = false
        config.allowsExpensiveNetworkAccess = false
        config.allowsConstrainedNetworkAccess = false
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config, delegate: StudioReaderTransport(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: source.url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.httpShouldHandleCookies = false
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("EchoelStudio-Read/1", forHTTPHeaderField: "User-Agent")
        // Foundation handles cancellation until the headers arrive. Register
        // the body handler only after the data task exists, so cancellation
        // can never invalidate the session before task creation.
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        let transfer = bytes.task
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url == source.url else { throw StudioProbe.Problem.http }
            guard http.expectedContentLength <= Int64(StudioProbe.limit) else {
                throw StudioProbe.Problem.tooLarge
            }
            guard let mime = http.mimeType,
                  (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity"
            else { throw StudioProbe.Problem.format }
            var body = Data()
            for try await byte in bytes {
                if body.count.isMultiple(of: 4096) { try Task.checkCancellation() }
                guard body.count < StudioProbe.limit else { throw StudioProbe.Problem.tooLarge }
                body.append(byte)
            }
            try Task.checkCancellation()
            return StudioProbe.Reply(mime: mime, data: body)
        } onCancel: {
            transfer.cancel()
        }
    }
}
