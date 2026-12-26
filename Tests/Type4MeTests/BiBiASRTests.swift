import Foundation
import os
import XCTest
@testable import Type4Me

final class BiBiASRTests: XCTestCase {

    private func makeAddress(_ scheme: String, _ hostPort: String, _ path: String = "") -> String {
        scheme + "://" + hostPort + path
    }

    // MARK: - Config & URL Normalization

    func testConfigDefaultsToStreamingProprietaryProtocolAndPort16482() throws {
        XCTAssertEqual(BiBiASRConfig.defaultPort, 16482)
        let config = try XCTUnwrap(BiBiASRConfig(credentials: [
            "serverURL": "192.168.1.100:16482",
        ]))

        XCTAssertEqual(config.recognitionMode, .streaming)
        XCTAssertEqual(config.serverURL, makeAddress("http", "192.168.1.100:16482"))
        XCTAssertEqual(config.token, "")
        XCTAssertTrue(config.isValid)
        XCTAssertEqual(config.healthURL?.absoluteString, makeAddress("http", "192.168.1.100:16482", "/health"))
        XCTAssertEqual(config.modelsURL?.absoluteString, makeAddress("http", "192.168.1.100:16482", "/v1/models"))
        XCTAssertEqual(config.transcriptionURL?.absoluteString, makeAddress("http", "192.168.1.100:16482", "/v1/audio/transcriptions"))
        XCTAssertEqual(config.webSocketURL?.absoluteString, makeAddress("ws", "192.168.1.100:16482", "/v1/bibi/ws"))
        XCTAssertEqual(config.feedbackURL?.absoluteString, makeAddress("http", "192.168.1.100:16482", "/v1/bibi/feedback"))
    }

    func testConfigNormalizesWebSocketAndEndpointSuffixes() throws {
        let wsConfig = try XCTUnwrap(BiBiASRConfig(credentials: [
            "serverURL": makeAddress("ws", "100.64.0.2:16482", "/v1/bibi/ws/"),
            "token": "  secret-token  ",
            ASRRecognitionMode.credentialKey: ASRRecognitionMode.batch.rawValue,
        ]))

        XCTAssertEqual(wsConfig.serverURL, makeAddress("http", "100.64.0.2:16482"))
        XCTAssertEqual(wsConfig.token, "secret-token")
        XCTAssertEqual(wsConfig.recognitionMode, .batch)
        XCTAssertEqual(wsConfig.webSocketURL?.absoluteString, makeAddress("ws", "100.64.0.2:16482", "/v1/bibi/ws"))

        let feedbackConfig = try XCTUnwrap(BiBiASRConfig(credentials: [
            "serverURL": makeAddress("http", "100.64.0.2:16482", "/v1/bibi/feedback"),
        ]))
        XCTAssertEqual(feedbackConfig.serverURL, makeAddress("http", "100.64.0.2:16482"))

        let tlsConfig = try XCTUnwrap(BiBiASRConfig(credentials: [
            "serverURL": makeAddress("https", "bibi.local:8443", "/proxy/v1/audio/transcriptions"),
        ]))
        XCTAssertEqual(tlsConfig.serverURL, makeAddress("https", "bibi.local:8443", "/proxy"))
        XCTAssertEqual(tlsConfig.healthURL?.absoluteString, makeAddress("https", "bibi.local:8443", "/proxy/health"))
        XCTAssertEqual(tlsConfig.modelsURL?.absoluteString, makeAddress("https", "bibi.local:8443", "/proxy/v1/models"))
        XCTAssertEqual(tlsConfig.webSocketURL?.absoluteString, makeAddress("wss", "bibi.local:8443", "/proxy/v1/bibi/ws"))
        XCTAssertEqual(tlsConfig.feedbackURL?.absoluteString, makeAddress("https", "bibi.local:8443", "/proxy/v1/bibi/feedback"))
    }

    func testConfigRejectsEmptyOrUnsupportedScheme() {
        XCTAssertNil(BiBiASRConfig(credentials: [:]))
        XCTAssertNil(BiBiASRConfig(credentials: ["serverURL": "   "]))
        XCTAssertNil(BiBiASRConfig(credentials: ["serverURL": makeAddress("ftp", "192.168.1.100:16482")]))
    }

    // MARK: - Registry & Recommended Group

    func testBiBiIsInRecommendedProvidersAndSupportsDualModes() {
        XCTAssertTrue(ModelSettingsHelpers.recommendedASRProviders.contains(.bibi))
        XCTAssertTrue(ModelSettingsHelpers.asrProviders(in: .recommended).contains(.bibi))
        XCTAssertTrue(ASRProviderRegistry.supportsRecognitionModeSelection(for: .bibi))

        let streamingCaps = ASRProviderRegistry.capabilities(for: .bibi, mode: .streaming)
        XCTAssertTrue(streamingCaps.isAvailable)
        XCTAssertTrue(streamingCaps.isStreaming)
        XCTAssertTrue(streamingCaps.supportsRealtimeRecognition)

        let batchCaps = ASRProviderRegistry.capabilities(for: .bibi, mode: .batch)
        XCTAssertTrue(batchCaps.isAvailable)
        XCTAssertFalse(batchCaps.isStreaming)
        XCTAssertFalse(batchCaps.supportsRealtimeRecognition)
    }

    // MARK: - Protocol Encoding & Decoding

    func testStartMessageEncodesFastModeWithContextAndTruncation() throws {
        let longBefore = "A" + String(repeating: "前", count: 550)
        let longAfter = String(repeating: "后", count: 250) + "Z"
        let longSelected = String(repeating: "选", count: 520) + "X"

        let startOptions = BiBiSessionStartOptions(
            postProcess: .serverDefault,
            context: BiBiStartContext(
                app: BiBiAppContext(id: "com.apple.Notes", name: "Notes"),
                text: BiBiTextContext(before: longBefore, after: longAfter, selected: longSelected)
            ),
            client: BiBiClientInfo(name: "type4me", version: "1.2.3", platform: "macos")
        )
        let startData = Data(BiBiASRProtocol.buildStartMessage(startOptions: startOptions).utf8)
        let startJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: startData) as? [String: Any])

        XCTAssertEqual(startJSON["type"] as? String, "start")
        XCTAssertEqual(startJSON["version"] as? Int, 1)
        XCTAssertEqual(startJSON["sampleRate"] as? Int, 16_000)
        XCTAssertEqual(startJSON["channels"] as? Int, 1)
        XCTAssertEqual(startJSON["format"] as? String, "pcm_s16le")

        let client = try XCTUnwrap(startJSON["client"] as? [String: Any])
        XCTAssertEqual(client["name"] as? String, "type4me")
        XCTAssertEqual(client["version"] as? String, "1.2.3")
        XCTAssertEqual(client["platform"] as? String, "macos")

        let options = try XCTUnwrap(startJSON["options"] as? [String: Any])
        XCTAssertEqual(options["postProcess"] as? String, "server_default")

        let context = try XCTUnwrap(startJSON["context"] as? [String: Any])
        let app = try XCTUnwrap(context["app"] as? [String: Any])
        XCTAssertEqual(app["id"] as? String, "com.apple.Notes")
        XCTAssertEqual(app["name"] as? String, "Notes")

        let text = try XCTUnwrap(context["text"] as? [String: Any])
        let before = try XCTUnwrap(text["before"] as? String)
        let after = try XCTUnwrap(text["after"] as? String)
        let selected = try XCTUnwrap(text["selected"] as? String)
        XCTAssertEqual(before.count, 500)
        XCTAssertFalse(before.hasPrefix("A")) // tail preserved
        XCTAssertEqual(after.count, 200)
        XCTAssertFalse(after.hasSuffix("Z")) // head preserved
        XCTAssertEqual(selected.count, 500)
        XCTAssertFalse(selected.hasSuffix("X")) // head preserved
    }

    func testStartMessageEncodesNonFastModeWithoutContext() throws {
        let startOptions = BiBiSessionStartOptions(postProcess: .none, context: nil)
        let startData = Data(BiBiASRProtocol.buildStartMessage(startOptions: startOptions).utf8)
        let startJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: startData) as? [String: Any])

        let options = try XCTUnwrap(startJSON["options"] as? [String: Any])
        XCTAssertEqual(options["postProcess"] as? String, "none")
        XCTAssertNil(startJSON["context"])

        let stopData = Data(BiBiASRProtocol.buildStopMessage().utf8)
        let stopJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: stopData) as? [String: Any])
        XCTAssertEqual(stopJSON["type"] as? String, "stop")

        let cancelData = Data(BiBiASRProtocol.buildCancelMessage().utf8)
        let cancelJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: cancelData) as? [String: Any])
        XCTAssertEqual(cancelJSON["type"] as? String, "cancel")
    }

    func testParseServerEventsMatchesFinalizedSpec() throws {
        let readyStringId = try BiBiASRProtocol.parseServerEvent(
            from: Data(#"{"type":"ready","sessionId":"sess_1700000000_1","vendor":"Volc","capabilities":["post_process_control","context_text","edit_feedback"],"effectiveOptions":{"postProcess":"full"}}"#.utf8)
        )
        XCTAssertEqual(
            readyStringId,
            .ready(
                sessionId: "sess_1700000000_1",
                vendor: "Volc",
                capabilities: ["post_process_control", "context_text", "edit_feedback"],
                effectivePostProcess: "full"
            )
        )

        let readyIntId = try BiBiASRProtocol.parseServerEvent(
            from: Data(#"{"type":"ready","sessionId":7,"vendor":"Volc"}"#.utf8)
        )
        XCTAssertEqual(
            readyIntId,
            .ready(sessionId: "7", vendor: "Volc", capabilities: [], effectivePostProcess: nil)
        )

        let partialAsr = try BiBiASRProtocol.parseServerEvent(
            from: Data(#"{"type":"partial","text":"你好世界","stage":"asr"}"#.utf8)
        )
        XCTAssertEqual(partialAsr, .partial(text: "你好世界", stage: "asr"))

        let partialPolish = try BiBiASRProtocol.parseServerEvent(
            from: Data(#"{"type":"partial","text":"你好，世界。","stage":"post_process"}"#.utf8)
        )
        XCTAssertEqual(partialPolish, .partial(text: "你好，世界。", stage: "post_process"))

        let finalEvent = try BiBiASRProtocol.parseServerEvent(
            from: Data(#"{"type":"final","sessionId":"sess_1700000000_1","text":"你好，世界。","rawText":"你好世界","polished":true,"durationMs":2350}"#.utf8)
        )
        XCTAssertEqual(
            finalEvent,
            .final(
                sessionId: "sess_1700000000_1",
                text: "你好，世界。",
                rawText: "你好世界",
                polished: true,
                durationMs: 2350
            )
        )

        let errEvent = try BiBiASRProtocol.parseServerEvent(
            from: Data(#"{"type":"error","code":408,"message":"idle timeout"}"#.utf8)
        )
        XCTAssertEqual(errEvent, .error(code: 408, message: "idle timeout"))

        let unknown = try BiBiASRProtocol.parseServerEvent(
            from: Data(#"{"type":"future_event"}"#.utf8)
        )
        XCTAssertNil(unknown)
    }

    // MARK: - Streaming Client Lifecycle

    func testStreamingClientHandlesStagePolishingAndRecordsSessionReceipt() async throws {
        let mockTransport = MockBiBiWebSocketTransport(incoming: [
            #"{"type":"ready","sessionId":"sess_42","vendor":"Doubao","capabilities":["edit_feedback"],"effectiveOptions":{"postProcess":"full"}}"#,
            #"{"type":"partial","text":"测试一下","stage":"asr"}"#,
            #"{"type":"partial","text":"测试一下，回溯修正","stage":"post_process"}"#,
            #"{"type":"final","sessionId":"sess_42","text":"测试一下，回溯修正。","rawText":"测试一下回溯修正","polished":true,"durationMs":1200}"#,
        ])

        let capturedPayload = OSAllocatedUnfairLock<BiBiFeedbackPayload?>(initialState: nil)
        let bridge = BiBiSessionBridge { payload, _ in
            capturedPayload.withLock { $0 = payload }
        }

        let capturedRequest = OSAllocatedUnfairLock<URLRequest?>(initialState: nil)
        let client = BiBiASRClient(handshakeTimeout: .seconds(2), sessionBridge: bridge) { request, _, _ in
            capturedRequest.withLock { $0 = request }
            return mockTransport
        }

        let config = try XCTUnwrap(BiBiASRConfig(credentials: [
            "serverURL": "192.168.1.50:16482",
            "token": "abc123",
        ]))
        var options = ASRRequestOptions()
        options.bibiStartOptions = BiBiSessionStartOptions(
            postProcess: .serverDefault,
            context: BiBiStartContext(
                app: BiBiAppContext(id: "com.apple.Notes", name: "Notes"),
                text: BiBiTextContext(before: "前面的话")
            )
        )

        try await client.connect(config: config, options: options)
        let request = capturedRequest.withLock { $0 }
        XCTAssertEqual(request?.url?.absoluteString, makeAddress("ws", "192.168.1.50:16482", "/v1/bibi/ws"))
        XCTAssertEqual(request?.value(forHTTPHeaderField: "Authorization"), "Bearer abc123")

        let events = await client.events
        let pcm = Data(repeating: 0x2A, count: 1280)
        try await client.sendAudio(pcm)
        try await client.endAudio()

        var transcripts: [RecognitionTranscript] = []
        var labelOverrides: [String] = []
        var completed = false
        for await event in events {
            switch event {
            case .transcript(let t):
                transcripts.append(t)
            case .processingLabelOverride(let label):
                labelOverrides.append(label)
            case .completed:
                completed = true
            default:
                break
            }
            if completed { break }
        }

        await client.disconnect()

        XCTAssertTrue(completed)
        XCTAssertEqual(labelOverrides.count, 1)
        XCTAssertEqual(transcripts.count, 3)
        XCTAssertEqual(transcripts[2].authoritativeText, "测试一下，回溯修正。")

        // Bind to a history record and verify edit feedback triggers on effective edit.
        bridge.bindLatestSession(to: "rec-42")
        bridge.reportEffectiveEditIfNeeded(
            recordID: "rec-42",
            originalText: "测试一下，回溯修正。",
            editedText: "测试一下，回溯修改。",
            status: .edited,
            bundleIdentifier: "com.apple.Notes"
        )

        // Wait briefly for detached feedback task
        try await Task.sleep(for: .milliseconds(100))
        let sent = capturedPayload.withLock { $0 }
        XCTAssertEqual(sent?.sessionId, "sess_42")
        XCTAssertEqual(sent?.event, "user_edit")
        XCTAssertEqual(sent?.originalText, "测试一下，回溯修正。")
        XCTAssertEqual(sent?.editedText, "测试一下，回溯修改。")
        XCTAssertEqual(sent?.app?.id, "com.apple.Notes")
        XCTAssertEqual(sent?.app?.name, "Notes")

        let sentTexts = await mockTransport.sentTexts
        let sentBinaries = await mockTransport.sentBinaries
        XCTAssertEqual(sentBinaries, [pcm])
        XCTAssertTrue(sentTexts.first?.contains(#""postProcess":"server_default""#) == true)
        XCTAssertTrue(sentTexts.first?.contains(#""before":"前面的话""#) == true)
        XCTAssertTrue(sentTexts.contains { $0.contains(#""type":"stop""#) })
    }

    func testStreamingClientSendsCancelWhenDisconnectedBeforeStop() async throws {
        let mockTransport = MockBiBiWebSocketTransport(incoming: [
            #"{"type":"ready","sessionId":"sess_2","vendor":"Doubao"}"#,
        ], keepOpen: true)

        let client = BiBiASRClient(handshakeTimeout: .seconds(2)) { _, _, _ in mockTransport }
        let config = try XCTUnwrap(BiBiASRConfig(credentials: [
            "serverURL": "192.168.1.50:16482",
        ]))

        try await client.connect(config: config)
        await client.disconnect()

        let sentTexts = await mockTransport.sentTexts
        XCTAssertTrue(sentTexts.contains { $0.contains(#""type":"cancel""#) })
    }

    // MARK: - Feedback Filtering & Request Building

    func testEffectiveEditFilterOnlyReportsValidEditsWithCapability() {
        let caps = ["post_process_control", "edit_feedback"]

        XCTAssertEqual(
            BiBiSessionBridge.effectiveEditedTextToReport(
                status: .edited,
                originalText: "说点啥测试",
                editedText: "说点啥正式测试",
                capabilities: caps
            ),
            "说点啥正式测试"
        )
        XCTAssertEqual(
            BiBiSessionBridge.effectiveEditedTextToReport(
                status: .clearedAfterEdit,
                originalText: "说点啥测试",
                editedText: "说点啥正式测试",
                capabilities: caps
            ),
            "说点啥正式测试"
        )
        // Unchanged or full deletion -> must NOT send feedback
        XCTAssertNil(BiBiSessionBridge.effectiveEditedTextToReport(
            status: .unchanged,
            originalText: "说点啥测试",
            editedText: "说点啥测试",
            capabilities: caps
        ))
        XCTAssertNil(BiBiSessionBridge.effectiveEditedTextToReport(
            status: .edited,
            originalText: "说点啥测试",
            editedText: "   ",
            capabilities: caps
        ))
        XCTAssertNil(BiBiSessionBridge.effectiveEditedTextToReport(
            status: .edited,
            originalText: "说点啥测试",
            editedText: nil,
            capabilities: caps
        ))
        // Missing server capability -> must NOT send feedback
        XCTAssertNil(BiBiSessionBridge.effectiveEditedTextToReport(
            status: .edited,
            originalText: "说点啥测试",
            editedText: "说点啥正式测试",
            capabilities: ["post_process_control"]
        ))
    }

    func testFeedbackRequestEncodesExpectedJSONAndAuth() throws {
        let config = try XCTUnwrap(BiBiASRConfig(credentials: [
            "serverURL": "192.168.1.50:16482",
            "token": "tok-fb",
        ]))
        let payload = BiBiFeedbackPayload(
            sessionId: "sess_9",
            originalText: "旧文本",
            editedText: "新文本",
            app: BiBiAppContext(id: "com.apple.Notes", name: "Notes"),
            timestampMs: 1_700_000_000_000
        )
        let request = try BiBiASRProtocol.makeFeedbackRequest(payload: payload, config: config)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, makeAddress("http", "192.168.1.50:16482", "/v1/bibi/feedback"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok-fb")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, 1)
        XCTAssertEqual(json["sessionId"] as? String, "sess_9")
        XCTAssertEqual(json["event"] as? String, "user_edit")
        XCTAssertEqual(json["originalText"] as? String, "旧文本")
        XCTAssertEqual(json["editedText"] as? String, "新文本")
        XCTAssertEqual(json["timestampMs"] as? Int64, 1_700_000_000_000)
    }

    // MARK: - Batch Transcriber (OpenAI Non-Streaming)

    func testBatchTranscriberBuildsMultipartWAVRequestAndParsesText() throws {
        let transcriber = BiBiBatchTranscriber()
        let config = try XCTUnwrap(BiBiASRConfig(credentials: [
            "serverURL": "192.168.1.50:16482",
            "token": "tok-999",
            ASRRecognitionMode.credentialKey: ASRRecognitionMode.batch.rawValue,
        ]))

        let request = try transcriber.makeRequest(
            pcmData: Data(count: 3200),
            config: config,
            options: ASRRequestOptions()
        )
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, makeAddress("http", "192.168.1.50:16482", "/v1/audio/transcriptions"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok-999")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)

        let bodyString = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertTrue(bodyString.contains("name=\"model\"\r\n\r\nbibi-default"))
        XCTAssertTrue(bodyString.contains("name=\"file\"; filename=\"audio.wav\""))
        XCTAssertTrue(bodyString.contains("name=\"response_format\""))
        XCTAssertTrue(bodyString.contains("RIFF"))

        let parsed = try transcriber.parseTranscript(
            from: Data(#"{"text":"  非流式识别结果  "}"#.utf8),
            options: ASRRequestOptions()
        )
        XCTAssertEqual(parsed, "非流式识别结果")
    }

    func testValidateHealthChecksModelsTokenAndParsesCapabilities() async throws {
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [MockBiBiHTTPProtocol.self]
        let session = URLSession(configuration: sessionConfig)
        defer {
            MockBiBiHTTPProtocol.setHandler(nil)
            session.invalidateAndCancel()
        }

        MockBiBiHTTPProtocol.setHandler { request in
            let url = try XCTUnwrap(request.url)
            if url.path == "/health" {
                let data = Data(#"{"status":"ok","busy":false,"version":"4.7.2","protocolVersion":1,"capabilities":["post_process_control","context_text","edit_feedback"]}"#.utf8)
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, data)
            }
            if url.path == "/v1/models" {
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer valid-token" {
                    let data = Data(#"{"object":"list","data":[{"id":"bibi-default"}]}"#.utf8)
                    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (response, data)
                }
                let data = Data(#"{"error":{"message":"Invalid API key","type":"invalid_request_error","code":"invalid_api_key"}}"#.utf8)
                let response = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!
                return (response, data)
            }
            XCTFail("Unexpected path: \(url.path)")
            let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        let validConfig = try XCTUnwrap(BiBiASRConfig(credentials: [
            "serverURL": "100.111.175.35:16483",
            "token": "valid-token",
        ]))
        let info = try await BiBiASRProtocol.validateHealth(config: validConfig, session: session)
        XCTAssertEqual(info.status, "ok")
        XCTAssertEqual(info.version, "4.7.2")
        XCTAssertEqual(info.protocolVersion, 1)
        XCTAssertEqual(info.capabilities, ["post_process_control", "context_text", "edit_feedback"])

        let invalidConfig = try XCTUnwrap(BiBiASRConfig(credentials: [
            "serverURL": "100.111.175.35:16483",
            "token": "wrong-token",
        ]))
        do {
            _ = try await BiBiASRProtocol.validateHealth(config: invalidConfig, session: session)
            XCTFail("Expected 401 error for invalid token")
        } catch let error as BiBiASRError {
            XCTAssertEqual(error, .healthCheckFailed(statusCode: 401, message: "Invalid API key"))
            XCTAssertTrue(error.isTerminalServerError)
        }
    }

    func testTerminalServerErrorsMatchAuthAndBusyCodes() {
        XCTAssertTrue(BiBiASRError.serverError(code: 401, message: "unauthorized").isTerminalServerError)
        XCTAssertTrue(BiBiASRError.serverError(code: 409, message: "busy").isTerminalServerError)
        XCTAssertFalse(BiBiASRError.serverError(code: 408, message: "timeout").isTerminalServerError)
        XCTAssertFalse(BiBiASRError.serverError(code: 503, message: "unavailable").isTerminalServerError)
        XCTAssertFalse(BiBiASRError.serverError(code: 500, message: "internal").isTerminalServerError)
    }
}

// MARK: - Mock HTTP Protocol

private final class MockBiBiHTTPProtocol: URLProtocol, @unchecked Sendable {
    private static let handlerLock = OSAllocatedUnfairLock<(@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?>(initialState: nil)

    static func setHandler(_ handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?) {
        handlerLock.withLock { $0 = handler }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handlerLock.withLock({ $0 }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

// MARK: - Mock Transport

private actor MockBiBiWebSocketTransport: BiBiWebSocketTransport {
    private var incoming: [Data]
    private let keepOpen: Bool
    private(set) var sentTexts: [String] = []
    private(set) var sentBinaries: [Data] = []
    private var closed = false

    init(incoming: [String], keepOpen: Bool = false) {
        self.incoming = incoming.map { Data($0.utf8) }
        self.keepOpen = keepOpen
    }

    func start() async {}

    func sendText(_ message: String) async throws {
        sentTexts.append(message)
    }

    func sendBinary(_ data: Data) async throws {
        sentBinaries.append(data)
    }

    func receive() async throws -> Data {
        if !incoming.isEmpty {
            return incoming.removeFirst()
        }
        if keepOpen && !closed {
            try await Task.sleep(for: .seconds(10))
        }
        throw CancellationError()
    }

    func close() async {
        closed = true
    }
}
