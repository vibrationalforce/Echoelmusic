import EchoelCore
import Foundation

/// One ephemeral GET per explicit action. Neither the song nor a recording is uploaded.
enum OpenverseAudio {
    private typealias Failure = OpenverseRecording.Failure

    static func search(_ query: String) async throws -> [OpenverseRecording] {
        guard let url = OpenverseRecording.searchURL(for: query) else { throw Failure.query }
        let data = try await request(url, preview: false)
        try Task.checkCancellation()
        return try OpenverseRecording.results(from: data)
    }

    /// The caller owns the temporary file until it finishes decoding.
    static func download(_ recording: OpenverseRecording) async throws -> URL {
        let data = try await request(recording.downloadURL, preview: true)
        try Task.checkCancellation()
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("mp3")
        do {
            try data.write(to: file, options: .atomic)
            try Task.checkCancellation()
            return file
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func request(_ url: URL, preview: Bool) async throws -> Data {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              url.host == (preview ? "cdn.freesound.org" : "api.openverse.org") else { throw Failure.response }
        let maxBytes = preview ? OpenverseRecording.previewLimit : OpenverseRecording.searchLimit
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 25
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var message = URLRequest(url: url)
        message.setValue(preview ? "audio/mpeg" : "application/json", forHTTPHeaderField: "Accept")
        message.setValue("Echoelmusic/1.0 (+https://echoelmusic.com)", forHTTPHeaderField: "User-Agent")
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: message)
        guard let http = response as? HTTPURLResponse, http.url == url else { throw Failure.response }
        if http.statusCode == 429 { throw Failure.throttled }
        guard http.statusCode == 200, let mime = http.mimeType?.lowercased(),
              (preview ? ["audio/mpeg", "audio/mp3"].contains(mime) : mime == "application/json")
        else { throw Failure.response }
        guard http.expectedContentLength <= Int64(maxBytes) else { throw Failure.tooLarge }
        // Also bound chunked and decompressed data, regardless of the advertised size.
        var data = Data()
        for try await byte in bytes {
            if data.count.isMultiple(of: 4096) { try Task.checkCancellation() }
            guard data.count < maxBytes else { throw Failure.tooLarge }
            data.append(byte)
        }
        guard !data.isEmpty else { throw Failure.response }
        return data
    }
}
