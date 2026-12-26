import ApplicationServices
import Foundation
import os
import Type4MeIntelliSenseCore

/// Metadata captured from a completed BiBi streaming session for optional async edit feedback.
struct BiBiSessionReceipt: Equatable, Sendable {
    let config: BiBiASRConfig
    let sessionId: String?
    let capabilities: [String]
    let serverFinalText: String
    let appContext: BiBiAppContext?
}

/// Bridges Type4Me's session/edit-observation lifecycle with BiBi's proprietary protocol
/// while keeping upstream file touches minimal.
final class BiBiSessionBridge: Sendable {
    static let shared = BiBiSessionBridge()

    typealias FeedbackSender = @Sendable (BiBiFeedbackPayload, BiBiASRConfig) async -> Void

    private struct State: Sendable {
        var latestReceipt: BiBiSessionReceipt?
        var receiptsByRecordID: [String: BiBiSessionReceipt] = [:]
        var recordOrder: [String] = []
    }

    private let maxStoredRecords = 10
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let sender: FeedbackSender

    init(sender: @escaping FeedbackSender = { payload, config in
        await BiBiASRProtocol.sendFeedback(payload: payload, config: config)
    }) {
        self.sender = sender
    }

    // MARK: - Start Options & Context Capture

    /// Builds per-session BiBi start options:
    /// - Fast Mode (`ProcessingMode.directId`): `postProcess = "server_default"` + best-effort input context.
    /// - Non-Fast Mode (Type4Me handles post-processing): `postProcess = "none"` and omit `context`.
    static func makeStartOptions(
        isFastMode: Bool,
        target: TargetApplicationContext,
        settingsLoader: @Sendable () async -> IntelliSenseSettings
    ) async -> BiBiSessionStartOptions {
        guard isFastMode else {
            return BiBiSessionStartOptions(postProcess: .none, context: nil)
        }

        let userSettings = await settingsLoader()
        if userSettings.isBlacklisted(bundleIdentifier: target.bundleIdentifier) {
            return BiBiSessionStartOptions(postProcess: .serverDefault, context: nil)
        }

        var captureSettings = userSettings
        captureSettings.applicationAwarenessEnabled = true
        captureSettings.contextAwarenessEnabled = true

        let snapshot = await IntelliSenseContextCapturer.capture(
            target: target,
            settings: captureSettings,
            timeout: .milliseconds(200)
        )
        if snapshot.availability == .blacklisted || snapshot.availability == .sensitive {
            return BiBiSessionStartOptions(postProcess: .serverDefault, context: nil)
        }

        let selectedText = captureSelectedTextAXOnly(pid: target.processIdentifier)
        let safeSelected: String?
        if let selectedText, !selectedText.isEmpty,
           !IntelliSenseSensitiveTextScanner.containsSensitiveContent(selectedText) {
            safeSelected = selectedText
        } else {
            safeSelected = nil
        }

        let appContext = BiBiAppContext(id: target.bundleIdentifier, name: target.displayName)
        let textContext = BiBiTextContext(
            before: snapshot.contextBeforeCursor.isEmpty ? nil : snapshot.contextBeforeCursor,
            after: snapshot.contextAfterCursor.isEmpty ? nil : snapshot.contextAfterCursor,
            selected: safeSelected
        )
        let startContext = BiBiStartContext(
            app: appContext.isEmpty ? nil : appContext,
            text: textContext.isEmpty ? nil : textContext
        )

        return BiBiSessionStartOptions(
            postProcess: .serverDefault,
            context: startContext.isEmpty ? nil : startContext
        )
    }

    /// Reads selected text directly from AX without touching the clipboard (never synthesizes Cmd+C).
    private static func captureSelectedTextAXOnly(pid: pid_t?) -> String? {
        guard let pid, AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)

        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef,
              CFGetTypeID(focusedRef) == AXUIElementGetTypeID()
        else {
            return nil
        }
        let element = unsafeBitCast(focusedRef, to: AXUIElement.self)

        var subroleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef) == .success,
           let subrole = subroleRef as? String,
           subrole.localizedCaseInsensitiveContains("secure") {
            return nil
        }

        var selectedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selectedRef) == .success,
              let selected = selectedRef as? String,
              !selected.isEmpty
        else {
            return nil
        }
        return selected
    }

    // MARK: - Session Receipt Binding

    func recordCompletedSession(_ receipt: BiBiSessionReceipt) {
        state.withLock { $0.latestReceipt = receipt }
    }

    func clearLatestSession() {
        state.withLock { $0.latestReceipt = nil }
    }

    func bindLatestSession(to recordID: String) {
        state.withLock { state in
            guard let receipt = state.latestReceipt else { return }
            state.latestReceipt = nil
            storeLocked(receipt: receipt, for: recordID, in: &state)
        }
    }

    func bind(receipt: BiBiSessionReceipt, to recordID: String) {
        state.withLock { state in
            storeLocked(receipt: receipt, for: recordID, in: &state)
        }
    }

    private func storeLocked(receipt: BiBiSessionReceipt, for recordID: String, in state: inout State) {
        state.receiptsByRecordID[recordID] = receipt
        state.recordOrder.removeAll { $0 == recordID }
        state.recordOrder.append(recordID)
        while state.recordOrder.count > maxStoredRecords {
            let evicted = state.recordOrder.removeFirst()
            state.receiptsByRecordID.removeValue(forKey: evicted)
        }
    }

    // MARK: - Effective Edit Feedback

    /// Pure decision helper: returns the sanitized `editedText` to report, or `nil` if no feedback should be sent.
    /// Only effective edits (`edited` / `clearedAfterEdit` with non-empty changed, non-sensitive text) are reported;
    /// unchanged outputs and full deletions are intentionally skipped.
    static func effectiveEditedTextToReport(
        status: UserEditObservationStatus,
        originalText: String,
        editedText: String?,
        capabilities: [String]
    ) -> String? {
        guard capabilities.contains("edit_feedback") else { return nil }
        guard status == .edited || status == .clearedAfterEdit else { return nil }
        let trimmedOriginal = originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOriginal.isEmpty else { return nil }
        guard let trimmedEdited = editedText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmedEdited.isEmpty,
              trimmedEdited != trimmedOriginal
        else {
            return nil
        }
        guard !IntelliSenseSensitiveTextScanner.containsSensitiveContent(trimmedEdited) else {
            return nil
        }
        return trimmedEdited
    }

    /// Reports an effective post-injection user edit to BiBi asynchronously (fire-and-forget).
    func reportEffectiveEditIfNeeded(
        recordID: String,
        originalText: String,
        editedText: String?,
        status: UserEditObservationStatus,
        bundleIdentifier: String
    ) {
        let receipt = state.withLock { $0.receiptsByRecordID.removeValue(forKey: recordID) }
        guard let receipt else { return }

        let baseOriginal = originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? receipt.serverFinalText
            : originalText

        guard let effectiveEdited = Self.effectiveEditedTextToReport(
            status: status,
            originalText: baseOriginal,
            editedText: editedText,
            capabilities: receipt.capabilities
        ) else {
            return
        }

        let appName = receipt.appContext?.id == bundleIdentifier ? receipt.appContext?.name : nil
        let appContext = BiBiAppContext(id: bundleIdentifier, name: appName)
        let payload = BiBiFeedbackPayload(
            sessionId: receipt.sessionId,
            event: "user_edit",
            originalText: baseOriginal.trimmingCharacters(in: .whitespacesAndNewlines),
            editedText: effectiveEdited,
            app: appContext.isEmpty ? nil : appContext
        )

        let send = self.sender
        let config = receipt.config
        Task.detached(priority: .utility) {
            await send(payload, config)
        }
    }
}
