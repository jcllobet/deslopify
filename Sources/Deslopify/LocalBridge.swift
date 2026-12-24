import DeslopCore
import Foundation
import Network

/// Loopback-only (`127.0.0.1:47821`) HTTP bridge for the companion Chrome extension.
///
/// Accepts heartbeats so the macOS app automatically pauses in Chrome while the extension is active,
/// and serves `/rewrite` requests through the user's local Claude Code CLI + Humanizer skill.
final class LocalBridge {
    static let port: UInt16 = 47821
    private static let leaseDuration: TimeInterval = 35

    var providerPicker: () -> RewriteProvider = { .auto }
    var modelProvider: () -> ClaudeModel = { .sonnet }
    var onExtensionStateChanged: (Bool) -> Void = { _ in }
    var onIgnoredChanged: () -> Void = {}

    private let queue = DispatchQueue(label: "com.jcllobet.deslopify.bridge", qos: .userInitiated)
    private var listener: NWListener?
    private var leaseTimer: DispatchSourceTimer?
    private(set) var extensionActive = false

    func start() {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host.ipv4(.loopback),
            port: NWEndpoint.Port(rawValue: Self.port)!
        )
        guard let listener = try? NWListener(using: params) else { return }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            if error != nil { connection.cancel(); return }
            var acc = buffer
            if let data { acc.append(data) }
            if let parsed = self.parseHTTP(acc) {
                self.route(parsed, on: connection)
            } else if isComplete || acc.count > 512_000 {
                connection.cancel()
            } else {
                self.receiveRequest(on: connection, buffer: acc)
            }
        }
    }

    private struct HTTPRequest {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private func parseHTTP(_ data: Data) -> HTTPRequest? {
        let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let headerRange = data.range(of: sep) else { return nil }
        let headerData = data[..<headerRange.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }
        let expectedLen = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = headerRange.upperBound
        guard data.count - bodyStart >= expectedLen else { return nil }
        let body = data.subdata(in: bodyStart..<(bodyStart + expectedLen))
        return HTTPRequest(method: String(parts[0]), path: String(parts[1]), headers: headers, body: body)
    }

    private func route(_ req: HTTPRequest, on connection: NWConnection) {
        let origin = req.headers["origin"]
        let allowedOrigin = origin?.hasPrefix("chrome-extension://") == true ? origin : nil

        if req.method == "OPTIONS" {
            send(status: 204, body: Data(), allowedOrigin: allowedOrigin, on: connection)
            return
        }

        guard allowedOrigin != nil || req.headers["x-deslopify"] == "1" else {
            sendJSON(status: 403, object: ["error": "Forbidden"], allowedOrigin: nil, on: connection)
            return
        }

        switch (req.method, req.path) {
        case ("GET", "/status"):
            sendJSON(status: 200, object: ["ok": true, "extensionActive": extensionActive, "ignored": IgnoreList.shared.phrases], allowedOrigin: allowedOrigin, on: connection)

        case ("GET", "/ignored"):
            sendJSON(status: 200, object: ["ignored": IgnoreList.shared.phrases], allowedOrigin: allowedOrigin, on: connection)

        case ("POST", "/ignore"):
            struct IgnoreReq: Decodable { let phrase: String }
            if let payload = try? JSONDecoder().decode(IgnoreReq.self, from: req.body) {
                IgnoreList.shared.add(payload.phrase)
                DispatchQueue.main.async { self.onIgnoredChanged() }
            }
            sendJSON(status: 200, object: ["ok": true, "ignored": IgnoreList.shared.phrases], allowedOrigin: allowedOrigin, on: connection)

        case ("POST", "/heartbeat"):
            struct Heartbeat: Decodable { let active: Bool }
            let active = (try? JSONDecoder().decode(Heartbeat.self, from: req.body))?.active ?? true
            updateExtensionActive(active)
            sendJSON(status: 200, object: ["ok": true, "extensionActive": active], allowedOrigin: allowedOrigin, on: connection)

        case ("POST", "/rewrite"):
            struct RewriteReq: Decodable {
                let text: String
                let scope: String?
                let flaggedPhrases: [String]?
                let surroundingContext: String?
            }
            guard let payload = try? JSONDecoder().decode(RewriteReq.self, from: req.body),
                  !payload.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                sendJSON(status: 400, object: ["error": "Missing text"], allowedOrigin: allowedOrigin, on: connection)
                return
            }
            let scope = RewriteScope(rawValue: payload.scope ?? "sentence") ?? .sentence
            let provider = providerPicker()
            let model = modelProvider()
            Humanizer.standard.rewrite(
                text: payload.text,
                scope: scope,
                flaggedPhrases: payload.flaggedPhrases ?? [],
                surroundingContext: payload.surroundingContext,
                provider: provider,
                model: model,
                deliverOn: queue
            ) { result in
                switch result {
                case .success(let suggestion):
                    var response: [String: Any] = ["text": suggestion.text]
                    if let reason = suggestion.reason { response["reason"] = reason }
                    self.sendJSON(status: 200, object: response, allowedOrigin: allowedOrigin, on: connection)
                case .failure(let error):
                    self.sendJSON(status: 500, object: ["error": error.localizedDescription], allowedOrigin: allowedOrigin, on: connection)
                }
            }

        default:
            sendJSON(status: 404, object: ["error": "Not found"], allowedOrigin: allowedOrigin, on: connection)
        }
    }

    private func updateExtensionActive(_ active: Bool) {
        leaseTimer?.cancel()
        leaseTimer = nil
        if active {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.leaseDuration)
            timer.setEventHandler { [weak self] in
                self?.setExtensionActive(false)
            }
            timer.resume()
            leaseTimer = timer
        }
        setExtensionActive(active)
    }

    private func setExtensionActive(_ active: Bool) {
        guard extensionActive != active else { return }
        extensionActive = active
        DispatchQueue.main.async { [weak self] in
            self?.onExtensionStateChanged(active)
        }
    }

    private func sendJSON(status: Int, object: [String: Any], allowedOrigin: String?, on connection: NWConnection) {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        send(status: status, body: data, allowedOrigin: allowedOrigin, on: connection)
    }

    private func send(status: Int, body: Data, allowedOrigin: String?, on connection: NWConnection) {
        let reason = switch status {
        case 200: "OK"
        case 204: "No Content"
        case 400: "Bad Request"
        case 403: "Forbidden"
        case 404: "Not Found"
        default: "Error"
        }
        var header = "HTTP/1.1 \(status) \(reason)\r\n"
        header += "Content-Type: application/json; charset=utf-8\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Connection: close\r\n"
        if let allowedOrigin {
            header += "Access-Control-Allow-Origin: \(allowedOrigin)\r\n"
            header += "Access-Control-Allow-Headers: Content-Type, X-Deslopify\r\n"
            header += "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
        }
        header += "\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
