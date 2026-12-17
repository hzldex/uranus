// Run against the packaged UI with a synthetic reply handler. No Codex installation required.
import AppKit
import WebKit

@MainActor
final class Fixture: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, let data = message.body as? [String: Any] else {
            replyHandler(nil, "Unexpected frame")
            return
        }
        switch data["method"] as? String {
        case "tree":
            replyHandler(#"{"value":{"revision":0,"pins":["lead"],"rows":[{"id":"lead","title":"Lead <b>text</b>","projectName":"Fixture","folder":"local","hub":true,"status":"completed","children":[{"id":"worker","parent":"lead","title":"Child","folder":"local","agent":true,"status":"completed","children":[]}]}]}}"#, nil)
        case "archives":
            replyHandler(#"{"value":[{"id":"other","title":"History","folder":"local","updated":1,"archived":true}]}"#, nil)
        default:
            replyHandler(nil, "Unexpected method")
        }
    }
}

@main
struct WebKitSmoke {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(Fixture(), contentWorld: .page, name: "sessionHub")
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 348, height: 425), configuration: config)
        let page = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        view.loadHTMLString(page, baseURL: nil)
        for _ in 0..<200 {
            try await Task.sleep(nanoseconds: 100_000_000)
            if (try? await view.evaluateJavaScript("!!document.querySelector('#pinned .branch')")) as? Bool == true {
                break
            }
        }
        let interaction = """
        (() => {
          if (document.querySelector('#pinned b') || document.documentElement.scrollWidth > innerWidth) return false;
          window.enableDock();
          window.enableDock();
          if (document.querySelectorAll('#return-projects').length !== 1) return false;
          window.dockSelect('worker');
          if (!$('worker')?.closest('.row').classList.contains('current')) return false;
          window.dockHover([20,80]);
          window.dockHover(null);
          document.querySelector('#pinned .branch').click();
          if (!document.querySelector('#pinned a[data-chat=worker]')) return false;
          $('new-hub').click();
          if (!$('editor').open || $('choices').childElementCount !== 1) return false;
          $('editor').close();
          $('archive').click();
          return true;
        })()
        """
        let ok = try await view.evaluateJavaScript(interaction)
        precondition(ok as? Bool == true, "Hub interaction failed")
        for _ in 0..<50 {
            try await Task.sleep(nanoseconds: 100_000_000)
            let ready = try await view.evaluateJavaScript("!!document.querySelector('.archive-item')")
            if ready as? Bool == true {
                print("WebKit bridge, pinned children, safe text, Hub picker and archives passed")
                return
            }
        }
        fatalError("No archive response")
    }
}
