import Foundation
import WebKit

@MainActor
final class TranscriptionEngine: NSObject, ObservableObject {
    static let shared = TranscriptionEngine()

    @Published private(set) var isReady = false
    @Published private(set) var backend = "—"
    @Published var progress: Double = 0

    private var webView: WKWebView?
    private let scheme = WorkerScheme()
    private var workerRoot: URL?
    private var readyWaiters: [CheckedContinuation<Void, Error>] = []
    private var jobWaiters: [CheckedContinuation<[String: Any], Error>] = []
    private var generation = 0
    private var recoveringFromCrash = false
    private var terminationTimes: [Date] = []

    private override init() {
        super.init()
    }

    func attach(to webView: WKWebView) {
        self.webView = webView
    }

    func makeWebView() -> WKWebView {
        if let webView { return webView }
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(scheme, forURLScheme: "melograph")
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        if config.responds(to: Selector(("setAllowUniversalAccessFromFileURLs:"))) {
            config.setValue(true, forKey: "allowUniversalAccessFromFileURLs")
        }
        let user = WKUserContentController()
        for name in ["ready", "progress", "result", "fail", "log"] {
            user.add(self, name: name)
        }
        config.userContentController = user
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs

        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = self
        if #available(macOS 13.3, *) {
            view.isInspectable = true
        }
        workerRoot = try? prepareWorkerRoot()
        view.load(URLRequest(url: URL(string: "melograph://worker/index.html")!))
        self.webView = view
        return view
    }

    private func prepareWorkerRoot() throws -> URL {
        if let workerRoot { return workerRoot }
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Melograph/worker", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("model"), withIntermediateDirectories: true)
        guard let source = WorkerScheme.fileURL(for: "index.html")?.deletingLastPathComponent() else {
            throw MelographError.engineUnavailable
        }
        for name in ["index.html", "worker.js", "infer-worker.js"] {
            let from = source.appendingPathComponent(name)
            let to = root.appendingPathComponent(name)
            if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
            try fm.copyItem(at: from, to: to)
        }
        for name in ["model.json", "group1-shard1of1.bin"] {
            let from = source.appendingPathComponent("model").appendingPathComponent(name)
            let to = root.appendingPathComponent("model").appendingPathComponent(name)
            if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
            try fm.copyItem(at: from, to: to)
        }
        let wasmFrom = source.appendingPathComponent("wasm", isDirectory: true)
        if fm.fileExists(atPath: wasmFrom.path) {
            let wasmTo = root.appendingPathComponent("wasm", isDirectory: true)
            if fm.fileExists(atPath: wasmTo.path) { try fm.removeItem(at: wasmTo) }
            try fm.copyItem(at: wasmFrom, to: wasmTo)
        }
        workerRoot = root
        return root
    }

    func waitUntilReady() async throws {
        if isReady { return }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            readyWaiters.append(cont)
        }
    }

    func transcribe(wav: Data, settings: TranscriptionSettings, redecodeOnly: Bool) async throws -> (notes: [NoteEvent], duration: TimeInterval, backend: String) {
        try await waitUntilReady()
        guard let webView else { throw MelographError.engineUnavailable }

        generation += 1
        let token = generation
        if !redecodeOnly {
            progress = 0
            scheme.wavData = wav
            if let root = workerRoot {
                try wav.write(to: root.appendingPathComponent("input.wav"))
            }
        }

        let opts = settings.jsonObject()
        let json = try JSONSerialization.data(withJSONObject: opts)
        guard let jsonText = String(data: json, encoding: .utf8) else {
            throw MelographError.transcriptionFailed("Couldn’t encode settings.")
        }
        let kind = redecodeOnly ? "redecode" : "transcribe"
        let script = "void window.__melograph.run(\(kind.debugDescription), \(jsonText))"

        let payload: [String: Any] = try await withCheckedThrowingContinuation { cont in
            failStaleJobs()
            jobWaiters.append(cont)
            webView.evaluateJavaScript(script) { _, error in
                guard let error else { return }
                Task { @MainActor in
                    guard token == self.generation else { return }
                    if self.isWebProcessDeath(error) {
                        self.webProcessDied()
                    } else if !self.jobWaiters.isEmpty {
                        self.failJobs(error)
                    }
                }
            }
        }

        if token != generation { throw MelographError.cancelled }

        let duration = number(payload["duration"])
        let backendName = (payload["backend"] as? String) ?? backend
        backend = backendName
        let rawNotes = payload["notes"] as? [[String: Any]] ?? []
        var notes: [NoteEvent] = []
        notes.reserveCapacity(rawNotes.count)
        for (index, row) in rawNotes.enumerated() {
            let start = number(row["start"])
            let dur = number(row["duration"])
            let pitchNum = number(row["pitch"])
            let amp = number(row["amplitude"], fallback: 0.7)
            let pitch = UInt8(min(127, max(0, pitchNum.rounded())))
            guard dur > 0.01 else { continue }
            notes.append(
                NoteEvent(
                    id: index,
                    start: max(0, start),
                    duration: dur,
                    pitch: pitch,
                    amplitude: amp
                )
            )
        }
        progress = 1
        return (notes, duration, backendName)
    }

    func cancel() {
        generation += 1
        failJobs(MelographError.cancelled)
    }

    private func failStaleJobs() {
        let leftover = jobWaiters
        jobWaiters.removeAll()
        leftover.forEach { $0.resume(throwing: MelographError.cancelled) }
    }

    private func failJobs(_ error: Error) {
        let leftover = jobWaiters
        jobWaiters.removeAll()
        leftover.forEach { $0.resume(throwing: error) }
    }

    private func isWebProcessDeath(_ error: Error) -> Bool {
        if let wk = error as? WKError, wk.code == .webContentProcessTerminated {
            return true
        }
        let ns = error as NSError
        if ns.domain == WKError.errorDomain && ns.code == WKError.Code.webContentProcessTerminated.rawValue {
            return true
        }
        let text = ns.localizedDescription.lowercased()
        return text.contains("web content process") || text.contains("process terminated")
    }

    /// WebKit killed the page (the 8 GB web-process limit) and would otherwise
    /// reload it without telling the Swift continuation, which left the bar stuck.
    private func webProcessDied() {
        guard !recoveringFromCrash else { return }
        recoveringFromCrash = true
        WorkerScheme.appendLog("web content process terminated")
        let now = Date()
        terminationTimes = terminationTimes.filter { now.timeIntervalSince($0) < 8 }
        terminationTimes.append(now)
        isReady = false
        let error = MelographError.transcriptionFailed("Transcription ran out of memory. Open the file again.")
        failJobs(error)
        let waiters = readyWaiters
        readyWaiters.removeAll()
        waiters.forEach { $0.resume(throwing: error) }
        guard terminationTimes.count < 3, let webView else { return }
        webView.load(URLRequest(url: URL(string: "melograph://worker/index.html")!))
    }

    private func number(_ value: Any?, fallback: Double = 0) -> Double {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        return fallback
    }
}

extension TranscriptionEngine: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failReady(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failReady(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webProcessDied()
    }

    private func failReady(_ error: Error) {
        guard !isReady else { return }
        let waiters = readyWaiters
        readyWaiters.removeAll()
        waiters.forEach { $0.resume(throwing: error) }
    }
}

extension TranscriptionEngine: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        switch message.name {
        case "ready":
            recoveringFromCrash = false
            isReady = true
            if let body = message.body as? [String: Any], let name = body["backend"] as? String {
                backend = name
            }
            let waiters = readyWaiters
            readyWaiters.removeAll()
            waiters.forEach { $0.resume() }
        case "progress":
            if let body = message.body as? [String: Any] {
                let value = number(body["percent"])
                progress = min(1, max(0, value))
            }
        case "result":
            if let body = message.body as? [String: Any] {
                let count = (body["notes"] as? [Any])?.count ?? -1
                WorkerScheme.appendLog("result notes=\(count)")
                let waiters = jobWaiters
                jobWaiters.removeAll()
                waiters.forEach { $0.resume(returning: body) }
            } else {
                failJobs(MelographError.transcriptionFailed("Empty transcription result."))
            }
        case "fail":
            let text: String
            if let body = message.body as? [String: Any], let error = body["error"] as? String {
                text = error
            } else {
                text = String(describing: message.body)
            }
            let error = MelographError.transcriptionFailed(text)
            WorkerScheme.appendLog("fail: \(text)")
            if !isReady {
                failReady(error)
            }
            failJobs(error)
        case "log":
            let text: String
            if let body = message.body as? [String: Any] {
                text = (body["error"] as? String) ?? (body["message"] as? String) ?? String(describing: body)
            } else {
                text = String(describing: message.body)
            }
            WorkerScheme.appendLog("js: \(text)")
        default:
            break
        }
    }
}

final class WorkerScheme: NSObject, WKURLSchemeHandler {
    private var _wavData: Data?
    private let lock = NSLock()

    var wavData: Data? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _wavData
        }
        set {
            lock.lock()
            _wavData = newValue
            lock.unlock()
        }
    }

    static func appendLog(_ line: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("melograph-worker.log")
        let stamp = ISO8601DateFormatter().string(from: Date())
        let text = "\(stamp) \(line)\n"
        if let data = text.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: url.path) {
                if let handle = try? FileHandle(forWritingTo: url) {
                    handle.seekToEndOfFile()
                    handle.write(data)
                    try? handle.close()
                }
            } else {
                try? data.write(to: url)
            }
        }
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(MelographError.engineUnavailable)
            return
        }
        if url.path.contains("input.wav") {
            WorkerScheme.appendLog("scheme \(url.path)")
        }

        var path = url.path
        if path.hasPrefix("/") { path.removeFirst() }
        if path.isEmpty { path = "index.html" }

        let data: Data
        let mime: String
        if path == "input.wav" {
            guard let wav = wavData else {
                urlSchemeTask.didFailWithError(MelographError.emptyAudio)
                return
            }
            data = wav
            mime = "audio/wav"
        } else {
            guard let file = WorkerScheme.fileURL(for: path),
                  let bytes = try? Data(contentsOf: file)
            else {
                urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            data = bytes
            mime = WorkerScheme.mime(for: path)
        }

        // TensorFlow.js inspects HTTP status; a plain URLResponse reports status 0 and loadGraphModel fails.
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": mime,
                "Content-Length": "\(data.count)",
                "Access-Control-Allow-Origin": "*",
                "Cache-Control": "no-cache",
            ]
        )!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    static func fileURL(for path: String) -> URL? {
        let trimmed = path.hasPrefix("Web/") ? String(path.dropFirst(4)) : path
        var candidates: [URL] = []
        // Do not call Bundle.module here. SwiftPM's generated accessor traps when the
        // resource bundle was not copied into a hand-assembled .app. The app build
        // also copies Web directly into Contents/Resources, so Bundle.main is the
        // reliable lookup path for packaged builds.
        if let root = Bundle.main.resourceURL {
            candidates.append(root.appendingPathComponent("Web").appendingPathComponent(trimmed))
            candidates.append(root.appendingPathComponent("Melograph_Melograph.bundle/Web").appendingPathComponent(trimmed))
            candidates.append(root.appendingPathComponent("Melograph_Melograph.bundle").appendingPathComponent(trimmed))
        }
        let source = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Sources/Melograph/Web")
            .appendingPathComponent(trimmed)
        candidates.append(source)
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func mime(for path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "html": return "text/html"
        case "js": return "text/javascript"
        case "json": return "application/json"
        case "bin": return "application/octet-stream"
        case "wasm": return "application/wasm"
        case "wav": return "audio/wav"
        case "css": return "text/css"
        default: return "application/octet-stream"
        }
    }
}
