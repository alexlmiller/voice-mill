import os
import UIKit
import WebKit

/// Records the microphone from inside the keyboard. A keyboard cannot open the microphone
/// itself, but a web view it shows can, so a web view with nothing to see captures the audio
/// and hands it over as mono Float32 samples at the microphone's sample rate.
@MainActor
final class KeyboardMicrophoneCapture: NSObject {
    // Development timing markers carry no audio, text or microphone identifiers.
    private static let timing = OSLog(subsystem: "VoiceMill", category: .pointsOfInterest)
    static func mark(_ event: StaticString) {
        #if DEBUG
        os_signpost(.event, log: timing, name: event)
        #endif
    }
    private var sawFirstAudio = false

    private enum MessageType: String {
        case ready
        case started
        case audio
        case stopped
        case interrupted
        case busy
        case failed
    }

    private static let messageHandlerName = "capture"
    // Reuse one non-persistent data store across keyboard view controllers so
    // WebKit does not accumulate a separate ephemeral process pool per host app.
    private static let sharedDataStore = WKWebsiteDataStore.nonPersistent()

    var onFirstAudio: (() -> Void)?
    var useShortPackets: (() -> Bool)?
    var onStarted: ((_ openMS: Int, _ setupMS: Int, _ frames: Int, _ rate: Int) -> Void)?
    var onAudio: ((_ samples: Data, _ sampleRate: Double) -> Void)?
    var onStopped: (() -> Void)?
    /// Called when a call or another app's audio cut the capture off; the audio handed over
    /// before then is all there is.
    var onInterrupted: (() -> Void)?
    /// Called when a capture cannot start because a call holds the microphone.
    var onBusy: (() -> Void)?
    var onFailure: (() -> Void)?

    private let mount: (UIView) -> Void
    private var webView: WKWebView?
    private var isPageReady = false
    private var isLoadingPage = false
    private var startsWhenPageIsReady = false
    private(set) var captureID: String?
    private var provisional = false
    private var pressTimeout: Task<Void, Never>?
    private var pendingMessages: [[String: Any]] = []
    private var pendingLimit = 48
    fileprivate func owns(_ page: WKWebView?) -> Bool { page != nil && page === webView }

    deinit {
        pressTimeout?.cancel()
        let page = webView
        webView = nil
        if let page {
            if Thread.isMainThread {
                MainActor.assumeIsolated { Self.dispose(page) }
            } else {
                DispatchQueue.main.async { Self.dispose(page) }
            }
        }
    }

    func primePress() {
        // Only a mic gesture may open the stream. Buffer from the first packet
        // until the touch resolves to either a tap, a hold, or a cancellation.
        guard captureID == nil, !startsWhenPageIsReady else { return }
        provisional = true
        captureID = UUID().uuidString
        pressTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.cancelPress()
        }
        if isPageReady {
            evaluate(startCaptureCall())
        } else {
            startsWhenPageIsReady = true
            loadPageIfNeeded()
        }
    }

    func cancelPress() {
        guard provisional else { return }
        cancel()
    }

    private func clearPress() {
        pressTimeout?.cancel()
        pressTimeout = nil
        pendingMessages.removeAll(keepingCapacity: false)
        provisional = false
    }

    /// - Parameters:
    ///   - mount: Adds the web view to the keyboard's view tree, where it must live to capture.
    init(mount: @escaping (UIView) -> Void) {
        self.mount = mount
    }

    /// Loads the capture page ahead of a tap. The page asks for the microphone only when a
    /// capture starts.
    func prepare() {
        guard !isPageReady else { return }
        loadPageIfNeeded()
    }

    func commitPress() {
        // A timed-out or interrupted press must never start a new stream
        // halfway through the user's sentence.
        guard provisional, captureID != nil else { onFailure?(); return }
        let messages = pendingMessages
        clearPress()
        for message in messages { handleMessage(message) }
    }

    func stop() {
        startsWhenPageIsReady = false
        guard isPageReady else {
            onStopped?()
            return
        }
        evaluate("stopCapture()")
    }

    /// Stops any capture without reporting back.
    func cancel() {
        clearPress()
        captureID = nil
        startsWhenPageIsReady = false
        guard isPageReady else { return }
        webView?.evaluateJavaScript("cancelCapture(); 0")
    }

    /// Destroys the hidden web view so idle or offscreen keyboard instances do
    /// not hold WebKit WebContent, GPU, and Networking helper processes in RAM.
    func teardown() {
        let shouldCancelJS = isPageReady && (captureID != nil || startsWhenPageIsReady || provisional)
        clearPress()
        captureID = nil
        startsWhenPageIsReady = false
        isPageReady = false
        isLoadingPage = false
        sawFirstAudio = false
        guard let page = webView else { return }
        webView = nil
        if shouldCancelJS {
            page.evaluateJavaScript("cancelCapture(); 0")
        }
        Self.dispose(page)
    }

    private static func dispose(_ page: WKWebView) {
        page.stopLoading()
        page.configuration.userContentController.removeScriptMessageHandler(forName: messageHandlerName)
        page.navigationDelegate = nil
        page.uiDelegate = nil
        page.removeFromSuperview()
    }

    private func loadPageIfNeeded() {
        guard !isLoadingPage else { return }
        Self.mark("Load capture page")
        isLoadingPage = true
        (webView ?? makeWebView()).load(URLRequest(url: KeyboardMicrophoneCaptureSchemeHandler.pageURL))
    }

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = Self.sharedDataStore
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.setURLSchemeHandler(
            KeyboardMicrophoneCaptureSchemeHandler(),
            forURLScheme: KeyboardMicrophoneCaptureSchemeHandler.scheme
        )
        configuration.userContentController.add(
            KeyboardMicrophoneCaptureMessageRelay(self),
            name: Self.messageHandlerName
        )
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isUserInteractionEnabled = false
        webView.isAccessibilityElement = false
        webView.alpha = 0.02
        self.webView = webView
        mount(webView)
        return webView
    }

    private func startCaptureCall() -> String {
        guard let captureID else { return "void 0" }
        sawFirstAudio = false
        Self.mark("Request microphone")
        let small = useShortPackets?() == true
        return "startCapture(null, '\(captureID)', \(small))"
    }

    private func evaluate(_ call: String) {
        let issuedFor = captureID
        webView?.evaluateJavaScript("\(call); 0") { [weak self] _, error in
            guard error != nil, self?.captureID == issuedFor else { return }
            self?.fail()
        }
    }

    private func fail() {
        isLoadingPage = false
        if provisional { cancelPress(); return }
        captureID = nil
        startsWhenPageIsReady = false
        onFailure?()
    }

    func handleMessage(_ body: Any) {
        guard let message = body as? [String: Any],
              let rawType = message["type"] as? String,
              let type = MessageType(rawValue: rawType) else {
            return
        }

        if type != .ready {
            guard let captureID, message["id"] as? String == captureID else { return }
            if type == .started {
                // Keep the same provisional audio budget at either packet size.
                pendingLimit = (message["frames"] as? Int) == 1024 ? 96 : 48
            }
            if type == .audio && !sawFirstAudio {
                sawFirstAudio = true
                Self.mark("First audio buffer")
                onFirstAudio?()
            }
            if provisional {
                // Hard cap in addition to the timer, even if the UI thread stalls.
                guard pendingMessages.count < pendingLimit else { cancelPress(); return }
                pendingMessages.append(message)
                return
            }
        }
        switch type {
        case .ready:
            Self.mark("Capture page ready")
            isPageReady = true
            isLoadingPage = false
            if startsWhenPageIsReady {
                startsWhenPageIsReady = false
                evaluate(startCaptureCall())
            }
        case .started:
            if let open = message["openMS"] as? Int, (0...10000).contains(open),
               let setup = message["setupMS"] as? Int, (0...10000).contains(setup),
               let frames = message["frames"] as? Int, [1024, 2048].contains(frames),
               let rate = message["sampleRate"] as? Int, (8000...96000).contains(rate) {
                onStarted?(open, setup, frames, rate)
            }
        case .audio:
            guard let encodedSamples = message["samples"] as? String,
                  let samples = Data(base64Encoded: encodedSamples),
                  let sampleRate = message["sampleRate"] as? Double else {
                return
            }
            onAudio?(samples, sampleRate)
        case .stopped:
            captureID = nil
            onStopped?()
        case .interrupted:
            captureID = nil
            onInterrupted?()
        case .busy:
            captureID = nil
            isLoadingPage = false
            startsWhenPageIsReady = false
            onBusy?()
        case .failed:
            fail()
        }
    }
}

extension KeyboardMicrophoneCapture: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url == KeyboardMicrophoneCaptureSchemeHandler.pageURL ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        if owns(webView) { fail() }
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        if owns(webView) { fail() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard owns(webView) else { return }
        isPageReady = false
        fail()
        teardown()
    }
}

extension KeyboardMicrophoneCapture: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        Self.mark("Capture permission decision")
        let requested = owns(webView) && captureID != nil && frame.isMainFrame
            && webView.url == KeyboardMicrophoneCaptureSchemeHandler.pageURL && type == .microphone
        decisionHandler(requested ? .grant : .deny)
    }
}

/// Keeps the web view's message handler from retaining the capture that owns the web view.
private final class KeyboardMicrophoneCaptureMessageRelay: NSObject, WKScriptMessageHandler {
    private weak var capture: KeyboardMicrophoneCapture?

    init(_ capture: KeyboardMicrophoneCapture) {
        self.capture = capture
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let capture, capture.owns(message.webView) else { return }
        capture.handleMessage(message.body)
    }
}
