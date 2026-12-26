import AVFoundation
import Foundation
import UIKit
import WebKit

/// Captures 16 kHz mono Int16 PCM microphone audio **directly inside the Keyboard Extension**
/// using an invisible 1×1 `WKWebView` running `navigator.mediaDevices.getUserMedia`.
///
/// Why this works (same technique used by Wispr Flow, Raycast & `ios-keyboard-dictation`):
/// - WebKit executes audio capture in its own isolated WebContent/GPU XPC processes, bypassing
///   the keyboard sandbox block on `AVAudioEngine`/`AVAudioRecorder`.
/// - **Zero app switching** — users never leave Messages, WhatsApp, Safari, etc.
/// - **Immediate hardware shutoff** — calling `stop()` stops all media tracks & closes the
///   `AudioContext`, removing the iOS Dynamic Island orange mic dot immediately after dictation.
@MainActor
final class WebAudioCapture: NSObject {
    static let sampleRate: Double = 16_000

    var onStarted: (() -> Void)?
    var onAudioChunk: ((Data) -> Void)?
    var onFailed: ((String) -> Void)?
    var onInterrupted: ((String) -> Void)?

    private(set) var isReady = false
    private(set) var isCapturing = false
    private var isAttached = false
    private var pendingStart = false

    private let webView: WKWebView
    private var heartbeat: Timer?
    private var resumeAudioTask: Task<Void, Never>?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
        super.init()

        webView.configuration.userContentController.add(WeakCaptureMessageHandler(self), name: "capture")
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.alpha = 0.01
        webView.isUserInteractionEnabled = false
        webView.accessibilityElementsHidden = true
    }

    func attachIfNeeded(to view: UIView) {
        if isAttached {
            reattach(to: view)
            return
        }
        isAttached = true
        view.addSubview(webView)
        view.sendSubviewToBack(webView)
        // Secure https origin is required by WebKit for navigator.mediaDevices.getUserMedia
        webView.loadHTMLString(Self.captureHTML, baseURL: URL(string: "https://talkflow-dictation.invalid/"))
    }

    /// Moves the live invisible WKWebView into a new superview (e.g. after screen rotation recreates UIInputViewController)
    /// without interrupting the active getUserMedia capture stream.
    func reattach(to view: UIView) {
        guard isAttached, webView.superview !== view else { return }
        view.addSubview(webView)
        view.sendSubviewToBack(webView)
    }

    func start() {
        resumeAudioTask?.cancel()
        resumeAudioTask = nil
        guard !isCapturing else { return }
        if !isReady {
            pendingStart = true
            return
        }
        pendingStart = false
        isCapturing = true
        heartbeat?.invalidate()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.webView.evaluateJavaScript("window.captureHeartbeat && window.captureHeartbeat(); 0")
            }
        }
        webView.evaluateJavaScript("window.startCapture(); 0") { [weak self] _, error in
            if let error {
                let message = error.localizedDescription
                Task { @MainActor [weak self] in
                    self?.stopLocally()
                    self?.onFailed?(message)
                }
            }
        }
    }

    func stop() {
        pendingStart = false
        guard isCapturing else { return }
        stopLocally()
        webView.evaluateJavaScript("window.stopCapture && window.stopCapture(); 0") { _, _ in
            Self.notifyBackgroundAudioToResume()
        }
    }

    func tearDown() {
        isAttached = false
        isReady = false
        stop()
        webView.uiDelegate = nil
        webView.navigationDelegate = nil
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "capture")
        webView.removeFromSuperview()
        scheduleBackgroundAudioResume()
    }

    private func scheduleBackgroundAudioResume() {
        Self.notifyBackgroundAudioToResume()
        resumeAudioTask?.cancel()
        resumeAudioTask = Task { @MainActor [weak self] in
            // Follow-up once WebKit's GPU/WebContent process finishes releasing the mic hardware
            try? await Task.sleep(for: .milliseconds(240))
            guard !Task.isCancelled else { return }
            if self?.isCapturing != true {
                Self.notifyBackgroundAudioToResume()
            }
        }
    }

    private nonisolated static func notifyBackgroundAudioToResume() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func stopLocally() {
        heartbeat?.invalidate()
        heartbeat = nil
        isCapturing = false
    }

    fileprivate func handleMessage(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        switch type {
        case "ready":
            isReady = true
            if pendingStart {
                start()
            }
        case "started":
            onStarted?()
        case "audio":
            guard isCapturing,
                  let base64 = message["data"] as? String,
                  let pcmChunk = Data(base64Encoded: base64),
                  !pcmChunk.isEmpty
            else {
                return
            }
            onAudioChunk?(pcmChunk)
        case "interrupted":
            let reason = (message["reason"] as? String) ?? "interrupted"
            guard isCapturing else { return }
            stopLocally()
            onInterrupted?(reason)
        case "failed":
            let reason = (message["reason"] as? String) ?? "mic failed"
            stopLocally()
            onFailed?(reason)
        default:
            break
        }
    }

    private static let captureHTML = """
    <!doctype html><html><head><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; connect-src 'none'"></head><body><script>
    const targetRate = 16000;
    const post = msg => window.webkit.messageHandlers.capture.postMessage(msg);
    const encodeInt16 = samples => {
      const bytes = new Uint8Array(samples.buffer, 0, samples.length * 2);
      let binary = '';
      for (let i = 0; i < bytes.length; i += 0x8000) {
        binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
      }
      return btoa(binary);
    };
    let lastHeartbeat = performance.now();
    window.captureHeartbeat = () => { lastHeartbeat = performance.now(); };
    let activeCleanup = () => {};
    window.stopCapture = () => { activeCleanup(); };
    window.startCapture = async () => {
      activeCleanup();
      let stopping = false, stream, context, source, processor, sink, watchdog;
      const audioSession = navigator.audioSession;
      const previousType = audioSession?.type ?? 'auto';
      const cleanup = () => {
        if (stopping) return;
        stopping = true;
        clearInterval(watchdog);
        if (processor) { processor.onaudioprocess = null; processor.disconnect(); }
        try { source?.disconnect(); } catch (_) {}
        try { sink?.disconnect(); } catch (_) {}
        try { stream?.getTracks().forEach(t => t.stop()); } catch (_) {}
        try { context?.close().catch(() => {}); } catch (_) {}
        try { if (audioSession) audioSession.type = previousType; } catch (_) {}
      };
      const interrupted = reason => {
        if (!stopping) {
          cleanup();
          post({ type: 'interrupted', reason });
        }
      };
      activeCleanup = cleanup;
      try {
        try { if (audioSession) audioSession.type = 'play-and-record'; } catch (_) {}
        stream = await navigator.mediaDevices.getUserMedia({
          audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true }
        });
        if (stopping) {
          stream.getTracks().forEach(t => t.stop());
          return;
        }
        const track = stream.getAudioTracks()[0];
        if (track) track.onended = () => interrupted('track-ended');
        try {
          context = new AudioContext({ sampleRate: targetRate, latencyHint: 'interactive' });
        } catch (_) {
          context = new AudioContext({ latencyHint: 'interactive' });
        }
        await context.resume();
        const isNativeTargetRate = context.sampleRate === targetRate;
        // ~85-128 ms per callback across the WebKit IPC bridge.
        const bufferSize = isNativeTargetRate ? 2048 : 4096;
        processor = context.createScriptProcessor(bufferSize, 1, 1);
        sink = context.createGain();
        sink.gain.value = 0;
        processor.connect(sink);
        sink.connect(context.destination);
        source = context.createMediaStreamSource(stream);
        source.connect(processor);
        context.onstatechange = () => {
          if (context.state !== 'running') interrupted('context-' + context.state);
        };
        if (audioSession) {
          audioSession.onstatechange = () => {
            if (audioSession.state === 'interrupted') interrupted('audio-session-interrupted');
          };
        }
        lastHeartbeat = performance.now();
        watchdog = setInterval(() => {
          if (performance.now() - lastHeartbeat > 3500) interrupted('heartbeat-expired');
        }, 500);
        const step = context.sampleRate / targetRate;
        let nextIndex = 0;
        let prevSample = 0;
        processor.onaudioprocess = event => {
          if (stopping) return;
          const input = event.inputBuffer.getChannelData(0);
          const len = input.length;
          if (len === 0) return;
          if (isNativeTargetRate) {
            const output = new Int16Array(len);
            for (let i = 0; i < len; i++) {
              const clamped = Math.max(-1, Math.min(1, input[i]));
              output[i] = clamped < 0 ? clamped * 32768 : clamped * 32767;
            }
            post({ type: 'audio', data: encodeInt16(output) });
            return;
          }
          const output = new Int16Array(Math.ceil(len / step) + 2);
          let written = 0;
          while (nextIndex < len - 1) {
            let sample;
            if (nextIndex < 0) {
              const frac = nextIndex + 1;
              sample = prevSample + (input[0] - prevSample) * frac;
            } else {
              const idx = Math.floor(nextIndex);
              const frac = nextIndex - idx;
              const s0 = input[idx];
              sample = s0 + (input[idx + 1] - s0) * frac;
            }
            const clamped = Math.max(-1, Math.min(1, sample));
            output[written++] = clamped < 0 ? clamped * 32768 : clamped * 32767;
            nextIndex += step;
          }
          prevSample = input[len - 1];
          nextIndex -= len;
          if (written > 0) {
            post({ type: 'audio', data: encodeInt16(output.subarray(0, written)) });
          }
        };
        post({ type: 'started' });
      } catch (error) {
        if (stopping) return;
        cleanup();
        post({ type: 'failed', reason: (error?.name || 'Error') + ': ' + (error?.message || '') });
      }
    };
    post({ type: 'ready' });
    </script></body></html>
    """
}

extension WebAudioCapture: WKUIDelegate, WKNavigationDelegate {
    @objc(webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:)
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        let isTrustedOrigin = origin.protocol == "https" && origin.host == "talkflow-dictation.invalid"
        decisionHandler((type == .microphone && isTrustedOrigin) ? .grant : .deny)
    }

    @objc
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let allowed = url.absoluteString == "about:blank"
            || (url.scheme == "https" && url.host == "talkflow-dictation.invalid")
        decisionHandler(allowed ? .allow : .cancel)
    }

    @objc
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isReady = false
        let wasCapturing = isCapturing
        stopLocally()
        if wasCapturing {
            onInterrupted?("web-process-terminated")
        }
        guard isAttached else { return }
        webView.loadHTMLString(Self.captureHTML, baseURL: URL(string: "https://talkflow-dictation.invalid/"))
    }
}

@MainActor
private final class WeakCaptureMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WebAudioCapture?

    init(_ target: WebAudioCapture) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.handleMessage(message.body)
    }
}
