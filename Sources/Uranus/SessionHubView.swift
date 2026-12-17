import AppKit
import SwiftUI
import WebKit

// The launcher never needs a broad Apple Events or Accessibility grant to
// display a tree. Only the separately installed floating panel uses those APIs.
private enum HubRuntime {
    static var assets: URL {
        #if SWIFT_PACKAGE
        return Bundle.module.resourceURL!.appendingPathComponent("SessionHub")
        #else
        return Bundle.main.resourceURL!.appendingPathComponent("SessionHub")
        #endif
    }

    static let desktop = ["ChatGPT", "Codex"].compactMap { name -> URL? in
        let url = URL(fileURLWithPath: "/Applications").appendingPathComponent(name + ".app")
        guard Bundle(url: url)?.bundleIdentifier == "com.openai.codex" else { return nil }
        return url
    }.first
    static var companion: URL? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/Session Hub.app")
        return Bundle(url: url)?.bundleIdentifier == "local.sessionhub.panel" ? url : nil
    }

    static func executable(_ name: String) -> URL? {
        guard let url = desktop?.appendingPathComponent("Contents/Resources/" + name),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }
}

// One serial pipe per visible Hub page. No listener, shell expansion or logging
// of chat data. Shutdown drains a pending write before closing the child stdin.
private final class HubPipe: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Uranus.sessionHub")
    private var child: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var closed = false

    private func start() throws {
        guard let node = HubRuntime.executable("node"),
              let cli = HubRuntime.executable("codex-cli/bin/codex") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let process = Process()
        let stdin = Pipe(), stdout = Pipe()
        process.executableURL = node
        process.currentDirectoryURL = HubRuntime.assets
        process.arguments = ["--no-warnings", HubRuntime.assets.appendingPathComponent("bridge.mjs").path]
        var env = ProcessInfo.processInfo.environment
        for key in ["NODE_OPTIONS", "NODE_PATH", "CODEX_CLI_PATH"] { env.removeValue(forKey: key) }
        env["SESSION_HUB_CODEX"] = cli.path
        process.environment = env
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        child = process
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
    }

    private func stop() {
        try? input?.close()
        try? output?.close()
        if let child, child.isRunning { child.terminate() }
        input = nil
        output = nil
        child = nil
    }

    func close() {
        queue.async {
            self.closed = true
            self.stop()
        }
    }

    func send(_ request: Data, reply: @escaping (Any?, String?) -> Void) {
        queue.async {
            do {
                guard !self.closed else { throw CancellationError() }
                if self.child?.isRunning != true {
                    self.stop()
                    try self.start()
                }
                guard let child = self.child, let input = self.input, let output = self.output else {
                    throw CocoaError(.fileReadUnknown)
                }
                // A hung CLI must not hold the page or orphan the worker.
                let timeout = DispatchWorkItem { if child.isRunning { child.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timeout)
                defer { timeout.cancel() }
                try input.write(contentsOf: request + Data([10]))
                var line = Data()
                while line.last != 10 {
                    let block = output.availableData
                    guard !block.isEmpty, line.count + block.count <= 32 * 1024 * 1024 else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    line.append(block)
                }
                guard let json = String(data: line, encoding: .utf8) else {
                    throw CocoaError(.fileReadInapplicableStringEncoding)
                }
                DispatchQueue.main.async { reply(json, nil) }
            } catch {
                self.stop()
                DispatchQueue.main.async { reply(nil, "Hub unavailable") }
            }
        }
    }
}

private struct HubWebView: NSViewRepresentable {
    let onOpen: () -> Void

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
        let pipe = HubPipe()
        let onOpen: () -> Void
        init(onOpen: @escaping () -> Void) { self.onOpen = onOpen }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage,
                                   replyHandler: @escaping (Any?, String?) -> Void) {
            guard message.frameInfo.isMainFrame, message.name == "sessionHub",
                  let body = message.body as? [String: Any],
                  let method = body["method"] as? String, ["tree", "archives"].contains(method),
                  let data = try? JSONSerialization.data(withJSONObject: body),
                  data.count <= 65536 else {
                replyHandler(nil, "Invalid Hub request")
                return
            }
            pipe.send(data, reply: replyHandler)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.request.url?.absoluteString == "about:blank", action.navigationType == .other {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            guard action.sourceFrame.isMainFrame, action.navigationType == .linkActivated,
                  let url = action.request.url, url.scheme == "codex", url.host == "threads",
                  let id = UUID(uuidString: url.lastPathComponent),
                  url.absoluteString.lowercased() == "codex://threads/" + id.uuidString.lowercased(),
                  let desktop = HubRuntime.desktop else { return }
            NSWorkspace.shared.open([url], withApplicationAt: desktop, configuration: .init()) { [weak self] app, _ in
                if app != nil { DispatchQueue.main.async { self?.onOpen() } }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onOpen: onOpen) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "sessionHub")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.allowsMagnification = false
        let page = try? String(contentsOf: HubRuntime.assets.appendingPathComponent("tree.html"), encoding: .utf8)
        web.loadHTMLString(page ?? "<p>缺少 Session Hub 资源。</p>", baseURL: nil)
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {}

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.stopLoading()
        web.navigationDelegate = nil
        web.configuration.userContentController.removeScriptMessageHandler(forName: "sessionHub", contentWorld: .page)
        coordinator.pipe.close()
    }
}

struct SessionHubView: View {
    var back: () -> Void
    var dismiss: () -> Void
    @State private var generation = 0
    @State private var companionError = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(action: back) { Image(systemName: "chevron.left") }.help("返回 Uranus")
                Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(UranusTheme.indigo)
                Text("Session Hub").font(.system(size: 14, weight: .semibold))
                Spacer()
                if let companion = HubRuntime.companion, let desktop = HubRuntime.desktop {
                    Button("吸附侧栏") {
                        Task { @MainActor in
                            do {
                                _ = try await NSWorkspace.shared.openApplication(at: desktop, configuration: .init())
                                let config = NSWorkspace.OpenConfiguration()
                                config.activates = false
                                _ = try await NSWorkspace.shared.openApplication(at: companion, configuration: config)
                                dismiss()
                            } catch { companionError = true }
                        }
                    }.font(.system(size: 12)).foregroundStyle(UranusTheme.indigo)
                }
                Button { generation += 1 } label: { Image(systemName: "arrow.clockwise") }.help("重新连接会话树")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .frame(height: 44)
            Divider()
            if companionError { Text("未能打开独立侧栏").font(.caption).foregroundStyle(.secondary) }
            if HubRuntime.executable("node") != nil && HubRuntime.executable("codex-cli/bin/codex") != nil {
                HubWebView(onOpen: dismiss).id(generation)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("未找到 Codex 运行环境", systemImage: "macwindow",
                    description: Text("需要在应用程序目录安装含 Node 和 Codex CLI 的 ChatGPT 或 Codex。"))
            }
        }
        .foregroundStyle(UranusTheme.textPrimary)
    }
}
