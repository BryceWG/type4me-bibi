import Foundation
import os

protocol BiBiWebSocketTransport: Sendable {
    func start() async
    func sendText(_ message: String) async throws
    func sendBinary(_ data: Data) async throws
    func receive() async throws -> Data
    func close() async
}

typealias BiBiWebSocketTransportFactory = @Sendable (
    URLRequest,
    URLSessionConfiguration,
    BiBiSessionReadinessGate
) -> any BiBiWebSocketTransport

/// Streaming ASR client speaking BiBi-Keyboard's proprietary WebSocket protocol (`WS /v1/bibi/ws`).
///
/// Protocol lifecycle per session:
/// 1. Connect WebSocket (with optional `Authorization: Bearer <token>`).
/// 2. Send JSON `start` frame (with client metadata, post-process mode, and optional context), wait for `ready`.
/// 3. Stream raw 16kHz mono PCM16LE chunks as Binary frames.
/// 4. Receive `partial` frames (full-replacement preview text, with optional `stage`).
/// 5. Send JSON `stop` on `endAudio()`, receive `final` and complete.
/// 6. If disconnected before `stop`/`final`, send JSON `cancel` best-effort.
actor BiBiASRClient: SpeechRecognizer {

    private let logger = Logger(
        subsystem: "com.type4me.asr",
        category: "BiBiASRClient"
    )

    private let transportFactory: BiBiWebSocketTransportFactory
    private let handshakeTimeout: Duration
    private let sessionBridge: BiBiSessionBridge
    private var transport: (any BiBiWebSocketTransport)?
    private var receiveTask: Task<Void, Never>?
    private var readinessGate: BiBiSessionReadinessGate?

    private var eventContinuation: AsyncStream<RecognitionEvent>.Continuation?
    private var stream: AsyncStream<RecognitionEvent>?
    private var lastTranscript: RecognitionTranscript = .empty
    private var didRequestStop = false
    private var didComplete = false
    private var didEmitPolishingLabel = false

    private var activeConfig: BiBiASRConfig?
    private var activeAppContext: BiBiAppContext?
    private var activeSessionId: String?
    private var activeCapabilities: [String] = []

    init(
        handshakeTimeout: Duration = .seconds(5),
        sessionBridge: BiBiSessionBridge = .shared,
        transportFactory: @escaping BiBiWebSocketTransportFactory = { request, configuration, gate in
            BiBiURLSessionWebSocketTransport(
                request: request,
                configuration: configuration,
                readinessGate: gate
            )
        }
    ) {
        self.handshakeTimeout = handshakeTimeout
        self.sessionBridge = sessionBridge
        self.transportFactory = transportFactory
    }

    var events: AsyncStream<RecognitionEvent> {
        if let stream { return stream }
        let (stream, continuation) = AsyncStream<RecognitionEvent>.makeStream()
        self.stream = stream
        eventContinuation = continuation
        return stream
    }

    func connect(config: any ASRProviderConfig, options: ASRRequestOptions = ASRRequestOptions()) async throws {
        guard let config = config as? BiBiASRConfig,
              let wsURL = config.webSocketURL
        else {
            throw BiBiASRError.invalidConfig
        }

        let startOptions = options.bibiStartOptions ?? BiBiSessionStartOptions()
        let (stream, continuation) = AsyncStream<RecognitionEvent>.makeStream()
        self.stream = stream
        eventContinuation = continuation
        lastTranscript = .empty
        didRequestStop = false
        didComplete = false
        didEmitPolishingLabel = false
        activeConfig = config
        activeAppContext = startOptions.context?.app
        activeSessionId = nil
        activeCapabilities = []
        sessionBridge.clearLatestSession()

        var request = URLRequest(url: wsURL)
        if !config.token.isEmpty {
            request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        }

        let gate = BiBiSessionReadinessGate()
        let transport = transportFactory(
            request,
            options.urlSessionConfiguration,
            gate
        )

        readinessGate = gate
        self.transport = transport
        await transport.start()
        startReceiveLoop()

        try await transport.sendText(BiBiASRProtocol.buildStartMessage(startOptions: startOptions))
        try await gate.waitUntilReady(timeout: handshakeTimeout)
        logger.info("BiBi streaming ASR session ready")
    }

    func sendAudio(_ data: Data) async throws {
        guard let transport, !data.isEmpty else { return }
        try await transport.sendBinary(data)
    }

    func endAudio() async throws {
        guard let transport, !didRequestStop else { return }
        didRequestStop = true
        try await transport.sendText(BiBiASRProtocol.buildStopMessage())
    }

    func disconnect() async {
        await readinessGate?.markFailure(CancellationError())
        let activeTransport = transport
        let shouldSendCancel = activeTransport != nil && !didRequestStop && !didComplete

        receiveTask?.cancel()
        receiveTask = nil
        transport = nil
        readinessGate = nil

        if shouldSendCancel, let activeTransport {
            try? await activeTransport.sendText(BiBiASRProtocol.buildCancelMessage())
        }
        await activeTransport?.close()

        eventContinuation?.finish()
        eventContinuation = nil
        stream = nil
        lastTranscript = .empty
        didRequestStop = false
        didComplete = false
        didEmitPolishingLabel = false
        activeConfig = nil
        activeAppContext = nil
        activeSessionId = nil
        activeCapabilities = []
        logger.info("BiBi streaming ASR disconnected")
    }

    private func startReceiveLoop() {
        receiveTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    guard let transport = await self.transport else { break }
                    let data = try await transport.receive()
                    await self.handle(data)
                } catch {
                    if Task.isCancelled { break }
                    await self.handleReceiveFailure(error)
                    break
                }
            }
            let continuation = await self.eventContinuation
            continuation?.finish()
        }
    }

    private func handle(_ data: Data) async {
        do {
            guard let event = try BiBiASRProtocol.parseServerEvent(from: data) else { return }
            switch event {
            case .ready(let sessionId, _, let capabilities, _):
                activeSessionId = sessionId
                activeCapabilities = capabilities
                await readinessGate?.markReady()
                eventContinuation?.yield(.ready)

            case .state, .amplitude:
                break

            case .partial(let text, let stage):
                await readinessGate?.markReady()
                if stage == "post_process", !didEmitPolishingLabel {
                    didEmitPolishingLabel = true
                    eventContinuation?.yield(.processingLabelOverride(L("润色中…", "Polishing…")))
                }
                // Full-replacement semantics: replaces the entire live preview.
                let transcript = RecognitionTranscript(
                    confirmedSegments: [],
                    partialText: text,
                    authoritativeText: text,
                    isFinal: false
                )
                guard transcript != lastTranscript else { return }
                lastTranscript = transcript
                eventContinuation?.yield(.transcript(transcript))

            case .final(let finalSessionId, let text, _, _, _):
                await readinessGate?.markReady()
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if let config = activeConfig, !trimmed.isEmpty {
                    sessionBridge.recordCompletedSession(BiBiSessionReceipt(
                        config: config,
                        sessionId: finalSessionId ?? activeSessionId,
                        capabilities: activeCapabilities,
                        serverFinalText: trimmed,
                        appContext: activeAppContext
                    ))
                }
                let transcript = RecognitionTranscript(
                    confirmedSegments: trimmed.isEmpty ? [] : [trimmed],
                    partialText: "",
                    authoritativeText: trimmed,
                    isFinal: true
                )
                lastTranscript = transcript
                eventContinuation?.yield(.transcript(transcript))
                finishRecognition()

            case .error(let code, let message):
                let error = BiBiASRError.serverError(code: code, message: message)
                await readinessGate?.markFailure(error)
                eventContinuation?.yield(.error(error))
                finishRecognition()
            }
        } catch {
            await readinessGate?.markFailure(error)
            eventContinuation?.yield(.error(error))
            if didRequestStop {
                finishRecognition()
            }
        }
    }

    private func handleReceiveFailure(_ error: Error) async {
        let isReady = await readinessGate?.isReady ?? false
        if !isReady {
            await readinessGate?.markFailure(error)
            return
        }
        if !didComplete {
            eventContinuation?.yield(.error(error))
            finishRecognition()
        }
    }

    private func finishRecognition() {
        guard !didComplete else { return }
        didComplete = true
        eventContinuation?.yield(.completed)
    }
}

actor BiBiSessionReadinessGate {

    private var continuation: CheckedContinuation<Void, Error>?
    private(set) var isReady = false
    private var failure: Error?

    func waitUntilReady(timeout: Duration) async throws {
        let timeoutTask = Task {
            try? await Task.sleep(for: timeout)
            self.markFailure(BiBiASRError.handshakeTimedOut)
        }
        defer { timeoutTask.cancel() }
        try await wait()
    }

    func markReady() {
        guard !isReady, failure == nil else { return }
        isReady = true
        continuation?.resume()
        continuation = nil
    }

    func markFailure(_ error: Error) {
        guard !isReady, failure == nil else { return }
        failure = error
        continuation?.resume(throwing: error)
        continuation = nil
    }

    private func wait() async throws {
        if isReady { return }
        if let failure { throw failure }
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }
}

private final class BiBiURLSessionWebSocketTransport: BiBiWebSocketTransport, @unchecked Sendable {

    private let session: URLSession
    private let task: URLSessionWebSocketTask
    private let delegate: BiBiWebSocketDelegate

    init(
        request: URLRequest,
        configuration: URLSessionConfiguration,
        readinessGate: BiBiSessionReadinessGate
    ) {
        let delegate = BiBiWebSocketDelegate(readinessGate: readinessGate)
        let session = URLSession(
            configuration: configuration,
            delegate: delegate,
            delegateQueue: nil
        )
        self.delegate = delegate
        self.session = session
        self.task = session.webSocketTask(with: request)
    }

    func start() async {
        task.resume()
    }

    func sendText(_ message: String) async throws {
        try await task.send(.string(message))
    }

    func sendBinary(_ data: Data) async throws {
        try await task.send(.data(data))
    }

    func receive() async throws -> Data {
        switch try await task.receive() {
        case .data(let data):
            return data
        case .string(let text):
            return Data(text.utf8)
        @unknown default:
            throw BiBiASRError.invalidResponse
        }
    }

    func close() async {
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}

private final class BiBiWebSocketDelegate: NSObject, URLSessionWebSocketDelegate, URLSessionTaskDelegate {

    private let readinessGate: BiBiSessionReadinessGate

    init(readinessGate: BiBiSessionReadinessGate) {
        self.readinessGate = readinessGate
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let reasonText = reason.flatMap { String(data: $0, encoding: .utf8) }
        Task {
            guard await !readinessGate.isReady else { return }
            await readinessGate.markFailure(
                BiBiASRError.closedBeforeReady(
                    code: Int(closeCode.rawValue),
                    reason: reasonText
                )
            )
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        Task {
            await readinessGate.markFailure(error)
        }
    }
}
