import Foundation
import Network

struct SharedClipboardSnapshot: Sendable {
    let text: String
    let timestampEpoch: Double
    let source: String
}

/// Lightweight Bonjour-advertised local HTTP server (_speakeasy._tcp) running inside SpeakEasy Mac.
/// Allows the iPhone app to auto-discover this MacBook over Wi-Fi, push voice clips / lab sessions,
/// and sync the latest clipboard payload with zero idle CPU usage.
final class MacSyncServer: @unchecked Sendable {
    static let defaultPort: UInt16 = 48732
    static let serviceType = "_speakeasy._tcp"

    private let queue = DispatchQueue(label: "com.speakeasy.syncserver", qos: .utility)
    private var listener: NWListener?

    var onGetLatestClipboard: (@Sendable () async -> SharedClipboardSnapshot)?
    var onReceiveClip: (@Sendable (Data) async -> (ok: Bool, text: String, category: String))?
    var onReceiveSessionChunk: (@Sendable (Data) async -> (ok: Bool, received: Int))?
    var onReceiveSession: (@Sendable (Data) async -> (ok: Bool, title: String, category: String, reportMarkdown: String, fullTranscript: String))?

    func start() {
        queue.async { [weak self] in
            self?.startOnQueue(port: Self.defaultPort)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.listener?.cancel()
            self?.listener = nil
        }
    }

    private func startOnQueue(port: UInt16) {
        listener?.cancel()
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.includePeerToPeer = true
            let nwPort = NWEndpoint.Port(rawValue: port) ?? .any
            let newListener = try NWListener(using: params, on: nwPort)
            let hostTitle = Host.current().localizedName ?? "SpeakEasy Mac"
            newListener.service = NWListener.Service(name: hostTitle, type: Self.serviceType)

            newListener.stateUpdateHandler = { [weak self] state in
                if case .failed = state, port != 0 {
                    // Retry with OS-assigned ephemeral port if fixed port is occupied
                    self?.startOnQueue(port: 0)
                }
            }
            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            newListener.start(queue: queue)
            listener = newListener
        } catch {
            NSLog("SpeakEasy MacSyncServer start error: \(error.localizedDescription)")
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, accumulated: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var buffer = accumulated
            if let chunk, !chunk.isEmpty {
                buffer.append(chunk)
            }

            if let parsed = Self.parseCompleteHTTPRequest(from: buffer) {
                Task {
                    let responseData = await self.dispatch(
                        method: parsed.method,
                        path: parsed.path,
                        body: parsed.body
                    )
                    self.sendHTTPResponse(responseData, on: connection)
                }
                return
            }

            // Cap single upload at 64 MB
            if error != nil || isComplete || buffer.count > 64 * 1024 * 1024 {
                connection.cancel()
                return
            }
            self.receiveHTTPRequest(on: connection, accumulated: buffer)
        }
    }

    private func dispatch(method: String, path: String, body: Data) async -> Data {
        switch (method, path) {
        case ("GET", "/ping"):
            let obj: [String: Any] = [
                "ok": true,
                "app": "SpeakEasyMac",
                "host": Host.current().localizedName ?? "MacBook"
            ]
            return makeJSONResponse(status: "200 OK", object: obj)

        case ("GET", "/latest-clipboard"):
            if let handler = onGetLatestClipboard {
                let snap = await handler()
                return makeJSONResponse(status: "200 OK", object: [
                    "ok": true,
                    "text": snap.text,
                    "timestamp": snap.timestampEpoch,
                    "source": snap.source
                ])
            }
            return makeJSONResponse(status: "200 OK", object: ["ok": true, "text": "", "timestamp": 0, "source": "mac"])

        case ("POST", "/sync-clip"):
            guard let handler = onReceiveClip else {
                return makeJSONResponse(status: "503 Service Unavailable", object: ["ok": false])
            }
            let res = await handler(body)
            return makeJSONResponse(status: res.ok ? "200 OK" : "400 Bad Request", object: [
                "ok": res.ok,
                "text": res.text,
                "category": res.category
            ])

        case ("POST", "/upload-session-chunk"):
            guard let handler = onReceiveSessionChunk else {
                return makeJSONResponse(status: "503 Service Unavailable", object: ["ok": false])
            }
            let res = await handler(body)
            return makeJSONResponse(status: res.ok ? "200 OK" : "400 Bad Request", object: [
                "ok": res.ok,
                "received": res.received
            ])

        case ("POST", "/sync-session"):
            guard let handler = onReceiveSession else {
                return makeJSONResponse(status: "503 Service Unavailable", object: ["ok": false])
            }
            let res = await handler(body)
            return makeJSONResponse(status: res.ok ? "200 OK" : "400 Bad Request", object: [
                "ok": res.ok,
                "title": res.title,
                "category": res.category,
                "reportMarkdown": res.reportMarkdown,
                "fullTranscript": res.fullTranscript
            ])

        default:
            return makeJSONResponse(status: "404 Not Found", object: ["ok": false, "error": "Not found"])
        }
    }

    private func sendHTTPResponse(_ data: Data, on connection: NWConnection) {
        connection.send(content: data, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func makeJSONResponse(status: String, object: [String: Any]) -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var out = Data(header.utf8)
        out.append(body)
        return out
    }

    private static func parseCompleteHTTPRequest(from data: Data) -> (method: String, path: String, body: Data)? {
        let delimiter = Data("\r\n\r\n".utf8)
        guard let headerRange = data.range(of: delimiter),
              let headerText = String(data: data[..<headerRange.lowerBound], encoding: .utf8) else {
            return nil
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let path = String(parts[1].split(separator: "?").first ?? parts[1])

        var contentLength = 0
        for line in lines.dropFirst() {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                let val = lower.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                contentLength = Int(val) ?? 0
            }
        }

        let bodyStart = headerRange.upperBound
        let available = data.count - bodyStart
        guard available >= contentLength else { return nil }
        let bodyEnd = bodyStart + contentLength
        return (method, path, data.subdata(in: bodyStart..<bodyEnd))
    }
}
