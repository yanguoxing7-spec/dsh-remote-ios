import Foundation
import UIKit

enum HTTP {
    static func post(_ url: URL, body: [String: Any]) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: req).resume()
    }

    static func getImage(_ url: URL, completion: @escaping (UIImage?) -> Void) {
        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data, let img = UIImage(data: data) else { completion(nil); return }
            completion(img)
        }.resume()
    }
}

final class SSEClient: NSObject, URLSessionDataDelegate {
    private var session: URLSession?
    private var buffer = Data()
    var onOpen: (() -> Void)?
    var onDisconnect: (() -> Void)?
    var onFrame: ((Frame) -> Void)?

    init(url: URL) {
        super.init()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let s = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        session = s
        var req = URLRequest(url: url)
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        s.dataTask(with: req).resume()
    }

    func stop() { session?.invalidateAndCancel(); session = nil }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        DispatchQueue.main.async { self.onOpen?() }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        let delim = Data("\n\n".utf8)
        while let range = buffer.range(of: delim) {
            let chunk = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
            buffer.removeSubrange(buffer.startIndex...range.lowerBound)
            handle(chunk)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        DispatchQueue.main.async { self.onDisconnect?() }
    }

    private func handle(_ chunk: Data) {
        guard let text = String(data: chunk, encoding: .utf8) else { return }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw)
            if line.hasPrefix("data:") { line = String(line.dropFirst(5)) }
            line = line.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, let data = line.data(using: .utf8) else { continue }
            guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            guard let frame = Frame(json: obj) else { continue }
            DispatchQueue.main.async { self.onFrame?(frame) }
        }
    }
}

final class MJPEGClient: NSObject, URLSessionDataDelegate {
    private var session: URLSession?
    private var buffer = Data()
    var onFrame: ((UIImage) -> Void)?
    var onError: (() -> Void)?

    init(url: URL) {
        super.init()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let s = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        session = s
        s.dataTask(with: url).resume()
    }

    func stop() { session?.invalidateAndCancel(); session = nil }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        parse()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error != nil { DispatchQueue.main.async { self.onError?() } }
    }

    private func parse() {
        let marker = Data("--frame".utf8)
        let headerEndMarker = Data("\r\n\r\n".utf8)
        while true {
            guard let b = buffer.range(of: marker) else { return }
            let afterMarker = b.upperBound
            guard afterMarker + 2 <= buffer.endIndex else { return }
            let headerStart = afterMarker + 2
            guard let he = buffer.range(of: headerEndMarker, in: headerStart..<buffer.endIndex) else { return }
            let headerData = buffer.subdata(in: headerStart..<he.lowerBound)
            guard let headerText = String(data: headerData, encoding: .utf8) else { return }
            var contentLength = 0
            for raw in headerText.split(separator: "\r\n") {
                let line = raw.lowercased()
                if line.hasPrefix("content-length:") {
                    contentLength = Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) ?? 0
                }
            }
            guard contentLength > 0 else { return }
            let bodyStart = he.upperBound
            guard bodyStart + contentLength <= buffer.endIndex else { return }
            let body = buffer.subdata(in: bodyStart..<(bodyStart + contentLength))
            if let img = UIImage(data: body) {
                DispatchQueue.main.async { self.onFrame?(img) }
            }
            buffer.removeSubrange(buffer.startIndex..<(bodyStart + contentLength))
        }
    }
}
