import Foundation
import Network

private final class ContinuationOnceBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func finish(with value: T) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: value)
    }
}

struct MacSessionSyncResult: Sendable {
    let title: String
    let category: String
    let reportMarkdown: String
    let fullTranscript: String
}

/// Discovers SpeakEasy Mac on the local Wi-Fi via Bonjour (_speakeasy._tcp) and handles automatic
/// bidirectional syncing of voice clips, lab sessions, and the newest shared clipboard text.
@MainActor
final class MacSyncClient: ObservableObject {
    @Published private(set) var isConnected = false
    @Published private(set) var connectedMacName: String?
    @Published private(set) var latestSharedText: String = ""
    @Published private(set) var latestSharedSource: String = ""
    @Published private(set) var lastStatusNote: String?

    private var browser: NWBrowser?
    private var activeEndpoint: NWEndpoint?
    private var browseTimeoutWorkItem: DispatchWorkItem?
    private let networkQueue = DispatchQueue(label: "com.speakeasy.ios.syncclient", qos: .utility)

    var manualHostPort: String = ""

    var canAttemptMacSync: Bool {
        resolveTargetEndpoint() != nil
    }

    func startBrowsing(timeoutSeconds: Double = 12.0, allowPeerToPeer: Bool = false) {
        stopBrowsing()
        let params = NWParameters.tcp
        // Keep AWDL/Bluetooth P2P disabled during normal/idle browsing so battery isn't drained;
        // only allow a brief on-demand P2P burst when Campus Wi-Fi blocks local Bonjour during active sync.
        params.includePeerToPeer = allowPeerToPeer
        let newBrowser = NWBrowser(for: .bonjour(type: "_speakeasy._tcp", domain: nil), using: params)

        newBrowser.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                Task { @MainActor [weak self] in
                    self?.isConnected = false
                }
            }
        }

        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            let firstResult = results.first
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let result = firstResult {
                    self.activeEndpoint = result.endpoint
                    if case let .service(name: name, type: _, domain: _, interface: _) = result.endpoint {
                        self.connectedMacName = name
                    } else {
                        self.connectedMacName = "MacBook"
                    }
                    self.isConnected = true
                    self.lastStatusNote = "Verbunden mit \(self.connectedMacName ?? "MacBook")"
                    // Endpoint resolved: stop mDNS browser shortly to save Wi-Fi radio battery
                    self.scheduleBrowseStop(after: 3.0)
                } else {
                    self.activeEndpoint = nil
                    self.connectedMacName = nil
                    self.isConnected = false
                }
            }
        }

        newBrowser.start(queue: networkQueue)
        browser = newBrowser
        scheduleBrowseStop(after: timeoutSeconds)
    }

    /// Discovers MacBook before sending: first standard Wi-Fi, and only if unreachable tries a brief 4s on-demand Peer-to-Peer Wi-Fi fallback (no standby drain).
    func ensureEndpointForSync(allowPeerToPeerFallback: Bool = true) async -> Bool {
        if canAttemptMacSync { return true }
        startBrowsing(timeoutSeconds: 4.0, allowPeerToPeer: false)
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(250))
            if canAttemptMacSync { return true }
        }
        if allowPeerToPeerFallback {
            startBrowsing(timeoutSeconds: 5.0, allowPeerToPeer: true)
            for _ in 0..<14 {
                try? await Task.sleep(for: .milliseconds(300))
                if canAttemptMacSync { return true }
            }
            stopBrowsing()
        }
        return canAttemptMacSync
    }

    func stopBrowsing() {
        browseTimeoutWorkItem?.cancel()
        browseTimeoutWorkItem = nil
        browser?.cancel()
        browser = nil
    }

    private func scheduleBrowseStop(after seconds: Double) {
        browseTimeoutWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.browser?.cancel()
                self?.browser = nil
            }
        }
        browseTimeoutWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    func testManualHost(_ raw: String) async -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        manualHostPort = trimmed
        guard let ep = resolveTargetEndpoint() else { return false }
        let respData = await sendHTTPRequest(method: "GET", path: "/ping", body: Data(), to: ep, timeoutSeconds: 4)
        if let respData,
           let obj = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
           (obj["ok"] as? Bool) == true {
            activeEndpoint = ep
            connectedMacName = (obj["host"] as? String) ?? trimmed
            isConnected = true
            return true
        }
        return false
    }

    func fetchLatestMacClipboard() async -> (text: String, timestamp: Double, source: String)? {
        guard let ep = resolveTargetEndpoint() else { return nil }
        guard let data = await sendHTTPRequest(method: "GET", path: "/latest-clipboard", body: Data(), to: ep, timeoutSeconds: 5),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let text = (obj["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let ts = obj["timestamp"] as? Double ?? 0
        let src = obj["source"] as? String ?? "mac"
        if !text.isEmpty {
            latestSharedText = text
            latestSharedSource = src
        }
        return (text, ts, src)
    }

    func sendQuickClip(id: UUID, text: String, audioURL: URL?, duration: Double) async -> String? {
        guard let ep = resolveTargetEndpoint() else { return nil }
        var payload: [String: Any] = [
            "id": id.uuidString,
            "text": text,
            "duration": duration
        ]
        if let audioURL, let audioData = try? Data(contentsOf: audioURL), audioData.count <= 20 * 1024 * 1024 {
            payload["audioBase64"] = audioData.base64EncodedString()
            payload["audioExt"] = audioURL.pathExtension.isEmpty ? "m4a" : audioURL.pathExtension
        }
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        guard let resp = await sendHTTPRequest(method: "POST", path: "/sync-clip", body: body, to: ep, timeoutSeconds: 45),
              let obj = try? JSONSerialization.jsonObject(with: resp) as? [String: Any],
              (obj["ok"] as? Bool) == true else {
            return nil
        }
        let resultText = (obj["text"] as? String ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        if !resultText.isEmpty {
            latestSharedText = resultText
            latestSharedSource = "iphone"
        }
        return resultText
    }

    func uploadSessionChunk(sessionID: UUID, chunkIndex: Int, fileURL: URL) async -> Bool {
        guard let ep = resolveTargetEndpoint(),
              let audioData = try? Data(contentsOf: fileURL),
              !audioData.isEmpty else {
            return false
        }
        let payload: [String: Any] = [
            "sessionId": sessionID.uuidString,
            "chunkIndex": chunkIndex,
            "audioBase64": audioData.base64EncodedString(),
            "ext": fileURL.pathExtension.isEmpty ? "m4a" : fileURL.pathExtension
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let resp = await sendHTTPRequest(method: "POST", path: "/upload-session-chunk", body: body, to: ep, timeoutSeconds: 45),
              let obj = try? JSONSerialization.jsonObject(with: resp) as? [String: Any],
              (obj["ok"] as? Bool) == true else {
            return false
        }
        return true
    }

    func sendLongSession(_ session: LabSession, folderURL: URL) async -> MacSessionSyncResult? {
        guard let ep = resolveTargetEndpoint() else { return nil }

        // Upload compressed .m4a chunks sequentially so Mac performs all Gemma 4 transcription & analysis
        for (idx, relPath) in session.audioChunkRelativePaths.enumerated() {
            let chunkURL = folderURL.appendingPathComponent(relPath)
            guard FileManager.default.fileExists(atPath: chunkURL.path) else { continue }
            let uploaded = await uploadSessionChunk(sessionID: session.id, chunkIndex: idx, fileURL: chunkURL)
            if !uploaded {
                return nil
            }
        }

        let payload: [String: Any] = [
            "id": session.id.uuidString,
            "title": session.title,
            "kind": session.kind.rawValue,
            "institute": session.instituteOrContext,
            "duration": session.durationSeconds,
            "reportMarkdown": session.summaryReportMarkdown,
            "fullTranscript": session.fullTranscriptText
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let resp = await sendHTTPRequest(method: "POST", path: "/sync-session", body: body, to: ep, timeoutSeconds: 180),
              let obj = try? JSONSerialization.jsonObject(with: resp) as? [String: Any],
              (obj["ok"] as? Bool) == true else {
            return nil
        }

        let result = MacSessionSyncResult(
            title: (obj["title"] as? String) ?? session.title,
            category: (obj["category"] as? String) ?? session.kind.rawValue,
            reportMarkdown: (obj["reportMarkdown"] as? String) ?? session.summaryReportMarkdown,
            fullTranscript: (obj["fullTranscript"] as? String) ?? session.fullTranscriptText
        )
        if !result.reportMarkdown.isEmpty {
            latestSharedText = result.reportMarkdown
            latestSharedSource = "iphone"
        }
        return result
    }

    private func resolveTargetEndpoint() -> NWEndpoint? {
        if let activeEndpoint { return activeEndpoint }
        let trimmed = manualHostPort.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "http://", with: "")
            .replacingOccurrences(of: "https://", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":")
        let host = NWEndpoint.Host(String(parts[0]))
        let portVal = UInt16(parts.count > 1 ? String(parts[1]) : "") ?? 48732
        let port = NWEndpoint.Port(rawValue: portVal) ?? NWEndpoint.Port(integerLiteral: 48732)
        return .hostPort(host: host, port: port)
    }

    private func sendHTTPRequest(
        method: String,
        path: String,
        body: Data,
        to endpoint: NWEndpoint,
        timeoutSeconds: Double
    ) async -> Data? {
        let queue = networkQueue
        return await withCheckedContinuation { continuation in
            let box = ContinuationOnceBox<Data?>(continuation)
            let connection = NWConnection(to: endpoint, using: .tcp)

            let header = "\(method) \(path) HTTP/1.1\r\nHost: speakeasy.local\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            let requestData = Data(header.utf8) + body

            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                connection.cancel()
                box.finish(with: nil)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: requestData, completion: .contentProcessed { sendErr in
                        if sendErr != nil {
                            connection.cancel()
                            box.finish(with: nil)
                            return
                        }
                        Self.readHTTPResponse(on: connection, accumulated: Data(), box: box)
                    })
                case .failed, .cancelled:
                    box.finish(with: nil)
                default:
                    break
                }
            }

            connection.start(queue: queue)
        }
    }

    private nonisolated static func readHTTPResponse(
        on connection: NWConnection,
        accumulated: Data,
        box: ContinuationOnceBox<Data?>
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { chunk, _, isComplete, error in
            var buffer = accumulated
            if let chunk, !chunk.isEmpty {
                buffer.append(chunk)
            }
            if isComplete || error != nil {
                connection.cancel()
                let delimiter = Data("\r\n\r\n".utf8)
                if let range = buffer.range(of: delimiter) {
                    box.finish(with: buffer.subdata(in: range.upperBound..<buffer.count))
                } else {
                    box.finish(with: nil)
                }
                return
            }
            Self.readHTTPResponse(on: connection, accumulated: buffer, box: box)
        }
    }
}
