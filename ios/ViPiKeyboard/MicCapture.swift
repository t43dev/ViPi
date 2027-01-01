import UIKit
import WebKit

@MainActor
final class MicCapture: NSObject {
    var onStart: (() -> Void)?
    var onSamples: (([Float]) -> Void)?
    var onFail: ((String) -> Void)?

    private static let host = "voice.vipi.invalid"
    private let web: WKWebView
    private var heartbeat: Timer?

    init(in view: UIView) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
        super.init()
        configuration.userContentController.add(Relay(self), name: "voice")
        web.uiDelegate = self
        web.navigationDelegate = self
        web.alpha = 0.01
        web.isUserInteractionEnabled = false
        web.accessibilityElementsHidden = true
        view.insertSubview(web, at: 0)
        web.loadHTMLString(Self.page, baseURL: URL(string: "https://\(Self.host)/"))
        heartbeat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.web.evaluateJavaScript("beat = performance.now(); 0") }
        }
    }

    func close() {
        heartbeat?.invalidate()
        heartbeat = nil
        onStart = nil
        onSamples = nil
        onFail = nil
        let web = web
        web.configuration.userContentController.removeScriptMessageHandler(forName: "voice")
        web.evaluateJavaScript("halt(); 0") { _, _ in web.removeFromSuperview() }
    }

    fileprivate func receive(_ body: Any) {
        guard let message = body as? [String: String] else { return }
        if let audio = message["audio"], let data = Data(base64Encoded: audio) {
            onSamples?(data.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } })
        } else if message["started"] != nil {
            onStart?()
        } else if let reason = message["failed"] {
            onFail?(reason)
        }
    }

    #if DEBUG
    private static var testClip: String {
        guard let path = Prefs.shared.string(forKey: "voiceTestClip"), let data = FileManager.default.contents(atPath: path) else { return "" }
        return data.base64EncodedString()
    }
    #else
    private static let testClip = ""
    #endif

    private static var page: String {
        """
        <!doctype html><script>
        const clip = "\(testClip)";
        const post = message => webkit.messageHandlers.voice.postMessage(message);
        let beat = performance.now(), halt = () => {};
        const listen = async context => {
          if (!clip) return navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false } });
          const bytes = Uint8Array.from(atob(clip), c => c.charCodeAt(0));
          const player = context.createBufferSource(), out = context.createMediaStreamDestination();
          player.buffer = await context.decodeAudioData(bytes.buffer);
          player.connect(out);
          player.start();
          return out.stream;
        };
        (async () => {
          let stream, context, watch, ended = false;
          const session = navigator.audioSession;
          halt = () => {
            if (ended) return;
            ended = true;
            clearInterval(watch);
            stream?.getTracks().forEach(track => track.stop());
            context?.close().catch(() => {});
            try { session.type = 'auto'; } catch {}
          };
          const fail = reason => { if (!ended) { halt(); post({ failed: reason }); } };
          try {
            try { session.type = 'play-and-record'; } catch {}
            if (!clip) stream = await listen();
            context = new AudioContext();
            await context.resume();
            if (clip) stream = await listen(context);
            if (ended) { stream.getTracks().forEach(track => track.stop()); return; }
            stream.getAudioTracks()[0].onended = () => fail('ended');
            const tap = context.createScriptProcessor(4096, 1, 1), mute = context.createGain();
            mute.gain.value = 0;
            const step = context.sampleRate / 16000;
            let phase = 0, sum = 0, count = 0;
            tap.onaudioprocess = event => {
              const input = event.inputBuffer.getChannelData(0), output = new Int16Array(Math.ceil(input.length / step) + 1);
              let n = 0;
              for (const sample of input) {
                sum += sample; count++; phase++;
                if (phase >= step) {
                  output[n++] = Math.max(-1, Math.min(1, sum / count)) * 32767;
                  phase -= step; sum = 0; count = 0;
                }
              }
              post({ audio: btoa(String.fromCharCode(...new Uint8Array(output.buffer, 0, n * 2))) });
            };
            context.createMediaStreamSource(stream).connect(tap);
            tap.connect(mute);
            mute.connect(context.destination);
            context.onstatechange = () => { if (context.state !== 'running') fail('context ' + context.state); };
            if (session) session.onstatechange = () => { if (session.state === 'interrupted') fail('interrupted'); };
            beat = performance.now();
            watch = setInterval(() => { if (performance.now() - beat > 3000) fail('no heartbeat'); }, 500);
            post({ started: '1' });
          } catch (error) { fail(error.name); }
        })();
        </script>
        """
    }

    private final class Relay: NSObject, WKScriptMessageHandler {
        weak var capture: MicCapture?
        init(_ capture: MicCapture) { self.capture = capture }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated { capture?.receive(message.body) }
        }
    }
}

extension MicCapture: WKUIDelegate, WKNavigationDelegate {
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(type == .microphone && origin.host == Self.host ? .grant : .deny)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onFail?("web process ended")
    }
}
