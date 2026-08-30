import SwiftUI
import WebKit

struct WorkerWebView: NSViewRepresentable {
    let engine: TranscriptionEngine

    func makeNSView(context: Context) -> WKWebView {
        engine.makeWebView()
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
