import Foundation

// MARK: - Errors

enum BiBiASRError: Error, LocalizedError, Equatable, TerminalASRError {
    case invalidConfig
    case invalidResponse
    case handshakeTimedOut
    case closedBeforeReady(code: Int, reason: String?)
    case serverError(code: Int, message: String?)
    case healthCheckFailed(statusCode: Int, message: String?)

    var isTerminalServerError: Bool {
        switch self {
        case .serverError(let code, _):
            return code == 401 || code == 403 || code == 409
        case .healthCheckFailed(let code, _):
            return code == 401 || code == 403 || code == 409
        default:
            return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidConfig:
            return L("说点啥联动配置无效，请检查服务地址", "Invalid BiBi Remote configuration. Check the server URL.")
        case .invalidResponse:
            return L("无法解析说点啥服务端返回的数据", "Unable to parse the response from the BiBi server.")
        case .handshakeTimedOut:
            return L("连接说点啥流式服务超时，请确认手机端服务已启动", "Timed out waiting for BiBi streaming handshake. Make sure the phone server is running.")
        case .closedBeforeReady(let code, let reason):
            if let reason, !reason.isEmpty {
                return L("说点啥服务关闭了连接（\(code)：\(reason)）", "BiBi server closed the connection (\(code): \(reason))")
            }
            return L("说点啥服务关闭了连接（\(code)）", "BiBi server closed the connection (\(code))")
        case .serverError(let code, let message):
            if code == 401 {
                return L("访问令牌无效或未授权（401）", "Unauthorized access token (401)")
            }
            if code == 408 {
                return L("说点啥流式会话超时（408）", "BiBi streaming session timed out (408)")
            }
            if code == 409 {
                return L("手机端说点啥正在识别中，请稍后重试（409）", "BiBi-Keyboard on the phone is busy with another session (409)")
            }
            if code == 503 {
                return L("手机端说点啥服务暂不可用（503）", "BiBi server is temporarily unavailable (503)")
            }
            if let message, !message.isEmpty {
                return L("说点啥服务错误（\(code)）：\(message)", "BiBi server error (\(code)): \(message)")
            }
            return L("说点啥服务错误（\(code)）", "BiBi server error (\(code))")
        case .healthCheckFailed(let statusCode, let message):
            if statusCode == 401 {
                return L("访问令牌无效（HTTP 401）", "Invalid access token (HTTP 401)")
            }
            if statusCode == 409 {
                return L("手机端当前正忙（HTTP 409）", "Phone server is currently busy (HTTP 409)")
            }
            if statusCode == 503 {
                return L("手机端说点啥服务暂不可用（HTTP 503）", "BiBi server is temporarily unavailable (HTTP 503)")
            }
            if let message, !message.isEmpty {
                return L("说点啥服务异常（HTTP \(statusCode)）：\(message)", "BiBi server error (HTTP \(statusCode)): \(message)")
            }
            return L("说点啥服务异常（HTTP \(statusCode)）", "BiBi server error (HTTP \(statusCode))")
        }
    }
}

// MARK: - Protocol Models

enum BiBiPostProcessMode: String, Equatable, Sendable {
    case serverDefault = "server_default"
    case none = "none"
}

struct BiBiClientInfo: Equatable, Sendable {
    let name: String
    let version: String
    let platform: String

    static var current: BiBiClientInfo {
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? "0.0.0"
        return BiBiClientInfo(name: "type4me", version: version, platform: "macos")
    }
}

struct BiBiAppContext: Equatable, Sendable {
    let id: String?
    let name: String?

    var isEmpty: Bool {
        let trimmedID = id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmedID.isEmpty && trimmedName.isEmpty
    }

    func toJSONObject() -> [String: Any]? {
        var dict: [String: Any] = [:]
        if let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            dict["id"] = id
        }
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            dict["name"] = name
        }
        return dict.isEmpty ? nil : dict
    }
}

struct BiBiTextContext: Equatable, Sendable {
    static let maxBeforeChars = 500
    static let maxAfterChars = 200
    static let maxSelectedChars = 500

    let before: String?
    let after: String?
    let selected: String?

    init(before: String? = nil, after: String? = nil, selected: String? = nil) {
        self.before = Self.truncateTail(before, limit: Self.maxBeforeChars)
        self.after = Self.truncateHead(after, limit: Self.maxAfterChars)
        self.selected = Self.truncateHead(selected, limit: Self.maxSelectedChars)
    }

    var isEmpty: Bool {
        (before?.isEmpty ?? true) && (after?.isEmpty ?? true) && (selected?.isEmpty ?? true)
    }

    func toJSONObject() -> [String: Any]? {
        var dict: [String: Any] = [:]
        if let before, !before.isEmpty { dict["before"] = before }
        if let after, !after.isEmpty { dict["after"] = after }
        if let selected, !selected.isEmpty { dict["selected"] = selected }
        return dict.isEmpty ? nil : dict
    }

    private static func truncateTail(_ value: String?, limit: Int) -> String? {
        guard let value, !value.isEmpty else { return nil }
        guard value.count > limit else { return value }
        return String(value.suffix(limit))
    }

    private static func truncateHead(_ value: String?, limit: Int) -> String? {
        guard let value, !value.isEmpty else { return nil }
        guard value.count > limit else { return value }
        return String(value.prefix(limit))
    }
}

struct BiBiStartContext: Equatable, Sendable {
    let app: BiBiAppContext?
    let text: BiBiTextContext?

    var isEmpty: Bool {
        (app?.isEmpty ?? true) && (text?.isEmpty ?? true)
    }

    func toJSONObject() -> [String: Any]? {
        var dict: [String: Any] = [:]
        if let appObj = app?.toJSONObject() {
            dict["app"] = appObj
        }
        if let textObj = text?.toJSONObject() {
            dict["text"] = textObj
        }
        return dict.isEmpty ? nil : dict
    }
}

struct BiBiSessionStartOptions: Equatable, Sendable {
    let postProcess: BiBiPostProcessMode
    let context: BiBiStartContext?
    let client: BiBiClientInfo

    init(
        postProcess: BiBiPostProcessMode = .serverDefault,
        context: BiBiStartContext? = nil,
        client: BiBiClientInfo = .current
    ) {
        self.postProcess = postProcess
        self.context = context
        self.client = client
    }
}

struct BiBiHealthInfo: Equatable, Sendable {
    let status: String
    let busy: Bool
    let version: String?
    let protocolVersion: Int?
    let capabilities: [String]
}

struct BiBiFeedbackPayload: Equatable, Sendable {
    let version: Int
    let sessionId: String?
    let event: String
    let originalText: String
    let editedText: String
    let app: BiBiAppContext?
    let timestampMs: Int64

    init(
        version: Int = BiBiASRProtocol.protocolVersion,
        sessionId: String?,
        event: String = "user_edit",
        originalText: String,
        editedText: String,
        app: BiBiAppContext? = nil,
        timestampMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.version = version
        self.sessionId = sessionId
        self.event = event
        self.originalText = originalText
        self.editedText = editedText
        self.app = app
        self.timestampMs = timestampMs
    }

    func toJSONObject() -> [String: Any] {
        var dict: [String: Any] = [
            "version": version,
            "event": event,
            "originalText": originalText,
            "editedText": editedText,
            "timestampMs": timestampMs,
        ]
        if let sessionId, !sessionId.isEmpty {
            dict["sessionId"] = sessionId
        }
        if let appObj = app?.toJSONObject() {
            dict["app"] = appObj
        }
        return dict
    }
}

// MARK: - WebSocket Wire Protocol (/v1/bibi/ws)

enum BiBiServerEvent: Equatable, Sendable {
    case ready(
        sessionId: String?,
        vendor: String?,
        capabilities: [String],
        effectivePostProcess: String?
    )
    case state(state: String, message: String?)
    case amplitude(Float)
    case partial(text: String, stage: String?)
    case final(
        sessionId: String?,
        text: String,
        rawText: String?,
        polished: Bool?,
        durationMs: Int?
    )
    case error(code: Int, message: String?)
}

enum BiBiASRProtocol {
    static let protocolVersion = 1
    static let sampleRate = 16_000
    static let channels = 1
    static let audioFormat = "pcm_s16le"
    static let maxFeedbackBodyBytes = 65_536

    static func buildStartMessage(
        sampleRate: Int = sampleRate,
        channels: Int = channels,
        format: String = audioFormat,
        startOptions: BiBiSessionStartOptions = BiBiSessionStartOptions()
    ) -> String {
        var payload: [String: Any] = [
            "type": "start",
            "version": protocolVersion,
            "sampleRate": sampleRate,
            "channels": channels,
            "format": format,
            "client": [
                "name": startOptions.client.name,
                "version": startOptions.client.version,
                "platform": startOptions.client.platform,
            ],
            "options": [
                "postProcess": startOptions.postProcess.rawValue,
            ],
        ]
        if let contextObj = startOptions.context?.toJSONObject() {
            payload["context"] = contextObj
        }
        return encodeJSON(payload)
    }

    static func buildStopMessage() -> String {
        encodeJSON(["type": "stop"])
    }

    static func buildCancelMessage() -> String {
        encodeJSON(["type": "cancel"])
    }

    static func parseServerEvent(from data: Data) throws -> BiBiServerEvent? {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = root["type"] as? String
        else {
            throw BiBiASRError.invalidResponse
        }

        switch type {
        case "ready":
            let sessionId = parseSessionId(root["sessionId"])
            let vendor = root["vendor"] as? String
            let capabilities = (root["capabilities"] as? [String]) ?? []
            let effectiveOptions = root["effectiveOptions"] as? [String: Any]
            let effectivePostProcess = effectiveOptions?["postProcess"] as? String
            return .ready(
                sessionId: sessionId,
                vendor: vendor,
                capabilities: capabilities,
                effectivePostProcess: effectivePostProcess
            )

        case "state":
            let state = root["state"] as? String ?? ""
            let message = root["message"] as? String
            return .state(state: state, message: message)

        case "amplitude":
            if let value = root["value"] as? Double {
                return .amplitude(Float(value))
            }
            if let value = root["value"] as? Int {
                return .amplitude(Float(value))
            }
            return .amplitude(0)

        case "partial":
            let text = root["text"] as? String ?? ""
            let stage = root["stage"] as? String
            return .partial(text: text, stage: stage)

        case "final":
            let sessionId = parseSessionId(root["sessionId"])
            let text = root["text"] as? String ?? ""
            let rawText = root["rawText"] as? String
            let polished = root["polished"] as? Bool
            let durationMs = root["durationMs"] as? Int
            return .final(
                sessionId: sessionId,
                text: text,
                rawText: rawText,
                polished: polished,
                durationMs: durationMs
            )

        case "error":
            let code = (root["code"] as? Int) ?? 500
            let message = root["message"] as? String
            return .error(code: code, message: message)

        default:
            return nil
        }
    }

    /// Validates connectivity via `GET /health` and verifies access-token auth via `GET /v1/models`
    /// without triggering a real ASR session.
    @discardableResult
    static func validateHealth(
        config: BiBiASRConfig,
        options: ASRRequestOptions = ASRRequestOptions(),
        session: URLSession? = nil
    ) async throws -> BiBiHealthInfo {
        guard let healthURL = config.healthURL,
              let modelsURL = config.modelsURL
        else {
            throw BiBiASRError.invalidConfig
        }

        let ownedSession: URLSession?
        let activeSession: URLSession
        if let session {
            ownedSession = nil
            activeSession = session
        } else {
            let created = URLSession(configuration: options.urlSessionConfiguration)
            ownedSession = created
            activeSession = created
        }
        defer { ownedSession?.finishTasksAndInvalidate() }

        var healthRequest = URLRequest(url: healthURL)
        healthRequest.httpMethod = "GET"
        healthRequest.timeoutInterval = 5

        let (healthData, healthResponse) = try await activeSession.data(for: healthRequest)
        guard let healthHTTP = healthResponse as? HTTPURLResponse else {
            throw BiBiASRError.invalidResponse
        }
        guard healthHTTP.statusCode == 200 else {
            throw BiBiASRError.healthCheckFailed(
                statusCode: healthHTTP.statusCode,
                message: BatchASRHTTP.errorMessage(from: healthData)
            )
        }

        let healthInfo: BiBiHealthInfo
        if !healthData.isEmpty,
           let root = try? JSONSerialization.jsonObject(with: healthData) as? [String: Any] {
            let status = (root["status"] as? String) ?? "ok"
            if status.lowercased() != "ok" {
                throw BiBiASRError.healthCheckFailed(statusCode: healthHTTP.statusCode, message: status)
            }
            healthInfo = BiBiHealthInfo(
                status: status,
                busy: (root["busy"] as? Bool) ?? false,
                version: root["version"] as? String,
                protocolVersion: root["protocolVersion"] as? Int,
                capabilities: (root["capabilities"] as? [String]) ?? []
            )
        } else {
            healthInfo = BiBiHealthInfo(
                status: "ok",
                busy: false,
                version: nil,
                protocolVersion: nil,
                capabilities: []
            )
        }

        var modelsRequest = URLRequest(url: modelsURL)
        modelsRequest.httpMethod = "GET"
        modelsRequest.timeoutInterval = 5
        if !config.token.isEmpty {
            modelsRequest.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        }

        let (modelsData, modelsResponse) = try await activeSession.data(for: modelsRequest)
        guard let modelsHTTP = modelsResponse as? HTTPURLResponse else {
            throw BiBiASRError.invalidResponse
        }
        guard modelsHTTP.statusCode == 200 else {
            throw BiBiASRError.healthCheckFailed(
                statusCode: modelsHTTP.statusCode,
                message: BatchASRHTTP.errorMessage(from: modelsData)
            )
        }

        return healthInfo
    }

    /// Builds a `POST /v1/bibi/feedback` HTTP request for reporting effective user edits.
    static func makeFeedbackRequest(
        payload: BiBiFeedbackPayload,
        config: BiBiASRConfig
    ) throws -> URLRequest {
        guard let url = config.feedbackURL else {
            throw BiBiASRError.invalidConfig
        }
        let body = try JSONSerialization.data(
            withJSONObject: payload.toJSONObject(),
            options: [.sortedKeys]
        )
        guard body.count <= maxFeedbackBodyBytes else {
            throw BiBiASRError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.token.isEmpty {
            request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body
        return request
    }

    /// Sends async edit feedback best-effort without surfacing network failures to the user.
    static func sendFeedback(
        payload: BiBiFeedbackPayload,
        config: BiBiASRConfig,
        session: URLSession? = nil
    ) async {
        do {
            let request = try makeFeedbackRequest(payload: payload, config: config)
            let ownedSession: URLSession?
            let activeSession: URLSession
            if let session {
                ownedSession = nil
                activeSession = session
            } else {
                let created = URLSession(configuration: .default)
                ownedSession = created
                activeSession = created
            }
            defer { ownedSession?.finishTasksAndInvalidate() }

            let (_, response) = try await activeSession.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                DebugFileLogger.log("bibi feedback rejected status=\(http.statusCode)")
            }
        } catch {
            DebugFileLogger.log("bibi feedback failed: \(error.localizedDescription)")
        }
    }

    private static func parseSessionId(_ value: Any?) -> String? {
        if let text = value as? String, !text.isEmpty {
            return text
        }
        if let number = value as? Int {
            return String(number)
        }
        return nil
    }

    private static func encodeJSON(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return text
    }
}

// MARK: - OpenAI-Compatible Non-Streaming Transcriber (/v1/audio/transcriptions)

/// Synchronous batch client used when the BiBi proprietary streaming toggle is OFF.
struct BiBiBatchTranscriber: BatchASRTranscriber {
    let providerName = L("说点啥联动", "BiBi Remote")
    let maxDuration: TimeInterval? = nil

    func makeRequest(pcmData: Data, config: any ASRProviderConfig, options: ASRRequestOptions) throws -> URLRequest {
        guard let config = config as? BiBiASRConfig,
              let url = config.transcriptionURL
        else {
            throw BatchASRError.invalidConfig(provider: providerName)
        }

        let wavData = WAVEncoder.encode(pcmData: pcmData)
        var form = MultipartFormBody()
        form.append(name: "model", value: "bibi-default")
        form.append(name: "response_format", value: "json")
        form.append(name: "file", filename: "audio.wav", mimeType: "audio/wav", fileData: wavData)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        if !config.token.isEmpty {
            request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        }
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = BatchASRHTTP.requestTimeout
        request.httpBody = form.finalized()
        return request
    }

    func parseTranscript(from data: Data, options: ASRRequestOptions) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = root["text"] as? String
        else {
            throw BatchASRError.invalidResponse(provider: providerName)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
