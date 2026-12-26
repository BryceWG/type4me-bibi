import Foundation

/// Configuration for connecting Type4Me to BiBi-Keyboard's remote ASR server on Android.
///
/// Supports two protocols controlled by `recognitionMode` (default `.streaming`):
/// - `.streaming` (proprietary protocol ON): WebSocket `/v1/bibi/ws` with live full-replacement preview.
/// - `.batch` (proprietary protocol OFF): OpenAI-compatible `POST /v1/audio/transcriptions`.
struct BiBiASRConfig: ASRRecognitionModeConfigurable, Equatable, Sendable {
    static let provider: ASRProvider = .bibi
    static var displayName: String { ASRProvider.bibi.displayName }

    static let defaultPort = 16482

    let serverURL: String
    let token: String
    let recognitionMode: ASRRecognitionMode

    static var credentialFields: [CredentialField] {
        [
            ASRRecognitionMode.credentialField,
            CredentialField(
                key: "serverURL",
                label: L("服务地址", "Server URL"),
                placeholder: "192.168.1.100:16482",
                isSecure: false,
                isOptional: false,
                defaultValue: "",
                hint: L(
                    "手机端说点啥的局域网或 Tailscale 地址（默认端口 16482，支持直接填 IP:端口）",
                    "LAN or Tailscale address of BiBi-Keyboard on your phone (default port 16482; IP:port accepted)"
                )
            ),
            CredentialField(
                key: "token",
                label: L("访问令牌 (Token)", "Access Token"),
                placeholder: L("未开启鉴权可留空", "Optional if auth is disabled"),
                isSecure: true,
                isOptional: true,
                defaultValue: "",
                hint: L(
                    "若手机端开启了 Token 校验，请填写一致的令牌",
                    "Required only when token authentication is enabled on the phone"
                )
            ),
        ]
    }

    init?(credentials: [String: String]) {
        guard let rawURL = credentials["serverURL"],
              let normalized = Self.normalizeBaseURL(rawURL)
        else {
            return nil
        }

        self.serverURL = normalized
        self.token = (credentials["token"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.recognitionMode = ASRRecognitionMode(credentials: credentials)
    }

    func toCredentials() -> [String: String] {
        var result: [String: String] = [
            "serverURL": serverURL,
            ASRRecognitionMode.credentialKey: recognitionMode.rawValue,
        ]
        if !token.isEmpty {
            result["token"] = token
        }
        return result
    }

    var isValid: Bool {
        healthURL != nil && modelsURL != nil && transcriptionURL != nil && webSocketURL != nil && feedbackURL != nil
    }

    /// `GET <base>/health`
    var healthURL: URL? {
        appendingEndpointPath("/health", webSocket: false)
    }

    /// `GET <base>/v1/models`
    var modelsURL: URL? {
        appendingEndpointPath("/v1/models", webSocket: false)
    }

    /// `POST <base>/v1/audio/transcriptions`
    var transcriptionURL: URL? {
        appendingEndpointPath("/v1/audio/transcriptions", webSocket: false)
    }

    /// `WS(S) <base>/v1/bibi/ws`
    var webSocketURL: URL? {
        appendingEndpointPath("/v1/bibi/ws", webSocket: true)
    }

    /// `POST <base>/v1/bibi/feedback`
    var feedbackURL: URL? {
        appendingEndpointPath("/v1/bibi/feedback", webSocket: false)
    }

    /// Normalizes user input (such as bare `host:port`, `http`/`https`, or `ws`/`wss`
    /// with optional endpoint suffixes) into a clean `http` or `https` base URL
    /// without trailing slashes or endpoint paths.
    static func normalizeBaseURL(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if !trimmed.contains("://") {
            trimmed = "http://" + trimmed
        }

        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host,
              !host.isEmpty
        else {
            return nil
        }

        switch scheme {
        case "http", "ws":
            components.scheme = "http"
        case "https", "wss":
            components.scheme = "https"
        default:
            return nil
        }

        components.query = nil
        components.fragment = nil

        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }

        let knownSuffixes = [
            "/v1/bibi/ws",
            "/v1/bibi/feedback",
            "/v1/audio/transcriptions",
            "/v1/models",
            "/health",
            "/v1",
        ]
        for suffix in knownSuffixes where path.lowercased().hasSuffix(suffix) {
            path.removeLast(suffix.count)
            break
        }
        while path.hasSuffix("/") {
            path.removeLast()
        }

        components.path = path
        return components.url?.absoluteString
    }

    private func appendingEndpointPath(_ endpointPath: String, webSocket: Bool) -> URL? {
        guard var components = URLComponents(string: serverURL),
              let scheme = components.scheme?.lowercased(),
              let host = components.host,
              !host.isEmpty
        else {
            return nil
        }

        if webSocket {
            components.scheme = (scheme == "https" || scheme == "wss") ? "wss" : "ws"
        } else {
            components.scheme = (scheme == "https" || scheme == "wss") ? "https" : "http"
        }

        var basePath = components.path
        while basePath.hasSuffix("/") {
            basePath.removeLast()
        }
        components.path = basePath + endpointPath
        return components.url
    }
}
