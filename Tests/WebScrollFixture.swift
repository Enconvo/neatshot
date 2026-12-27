#if ACCEPTANCE_FIXTURE
import Cocoa
import WebKit

/// A real browser scroll surface for the separate acceptance application. All content is local and static;
/// metadata comes from the laid-out DOM, independently of NeatShot's capture and stitching implementation.
@MainActor
final class WebScrollFixtureView: NSView, WKNavigationDelegate {
    let webView: WKWebView
    private let stickyChrome: Bool
    private let edgeText: Bool
    private let requestedCaptureRect: NSRect?
    private var loaded: ((Result<[String: Any], Error>) -> Void)?
    private var beganLoading = false

    /// `captureRect` uses this view's bottom-left point coordinates. The default matches the native fixture's
    /// 660 × 620 selection when mounted at (20, 20) in a 700 × 640 frame. Mount before waiting for `loaded`.
    init(frame: NSRect, stickyChrome: Bool = false, edgeText: Bool = false, captureRect: NSRect? = nil,
         loaded: @escaping (Result<[String: Any], Error>) -> Void) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: NSRect(origin: .zero, size: frame.size), configuration: configuration)
        self.stickyChrome = stickyChrome
        self.edgeText = edgeText
        requestedCaptureRect = captureRect
        self.loaded = loaded
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        webView.autoresizingMask = [.width, .height]
        webView.underPageBackgroundColor = .white
        webView.navigationDelegate = self
        addSubview(webView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !beganLoading else { return }
        beganLoading = true
        webView.loadHTMLString(Self.html(stickyChrome: stickyChrome, edgeText: edgeText), baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // WebKit's navigation completion precedes font/layout settling. Read the real rectangles after both have
        // finished, and start each run at the page top rather than relying on a remembered scroll position.
        webView.callAsyncJavaScript(Self.measurementScript, arguments: [:], in: nil, in: .page) { [weak self] result in
            guard let self else { return }
            do {
                let metadata = try self.metadata(from: result.get())
                self.finish(.success(metadata))
            } catch { self.finish(.failure(error)) }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.failure(Self.failure("The browser fixture's content process ended."))) }

    private func finish(_ result: Result<[String: Any], Error>) {
        let callback = loaded; loaded = nil
        callback?(result)
    }

    private func metadata(from value: Any?) throws -> [String: Any] {
        guard let window, let dom = value as? [String: Any],
              let documentHeight = (dom["documentHeight"] as? NSNumber)?.doubleValue,
              let viewportHeight = (dom["viewportHeight"] as? NSNumber)?.doubleValue,
              let domRows = dom["rows"] as? [[String: Any]], domRows.count == 60,
              documentHeight >= 6000, viewportHeight > 0 else {
            throw Self.failure("The browser fixture did not produce complete DOM metrics.")
        }
        let capture = (requestedCaptureRect ?? NSRect(x: 4, y: 4, width: bounds.width - 40, height: bounds.height - 20)).intersection(bounds)
        guard capture.width > 40, capture.height > 0 else { throw Self.failure("The browser fixture's capture region is empty.") }
        let screenRect = window.convertToScreen(convert(capture, to: nil))
        let cropTop = bounds.height - capture.maxY
        func longRect(_ value: Any?, additionalY: Double = 0) throws -> [String: Double] {
            guard let rect = value as? [String: Any], let x = (rect["x"] as? NSNumber)?.doubleValue,
                  let y = (rect["y"] as? NSNumber)?.doubleValue, let width = (rect["width"] as? NSNumber)?.doubleValue,
                  let height = (rect["height"] as? NSNumber)?.doubleValue else { throw Self.failure("The browser fixture has an invalid DOM rectangle.") }
            return ["x": x - capture.minX, "y": y - cropTop + additionalY, "width": width, "height": height]
        }
        let rows = try domRows.map { row -> [String: Any] in
            var result = row
            result["fillRect"] = try longRect(row["fillRect"])
            result["labelRect"] = try longRect(row["labelRect"])
            return result
        }
        var metadata: [String: Any] = [
            "version": 1, "mode": "article", "engine": "WebKit", "stickyChrome": stickyChrome,
            "documentHeight": documentHeight, "viewportHeight": viewportHeight,
            "captureRegion": ["x": screenRect.minX, "y": screenRect.minY, "width": screenRect.width, "height": screenRect.height],
            "expectedHeight": capture.height + documentHeight - viewportHeight,
            "rowPitch": 100, "fillHeight": 88, "safeStrip": ["x": capture.width - 32, "width": 8], "rows": rows,
        ]
        // Extra fields are optional for the shared article oracle. They let a sticky-chrome check assert that
        // the header stays at the top and the footer occurs once at the end, without changing the row schema.
        if let chrome = dom["chrome"] as? [[String: Any]], !chrome.isEmpty {
            metadata["chrome"] = try chrome.map { item -> [String: Any] in
                var result = item
                let additionalY = item["role"] as? String == "footer" ? documentHeight - viewportHeight : 0
                result["fillRect"] = try longRect(item["fillRect"], additionalY: additionalY)
                return result
            }
        }
        return metadata
    }

    private static func failure(_ message: String) -> Error {
        NSError(domain: "ENShot.WebScrollFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func html(stickyChrome: Bool, edgeText: Bool) -> String {
        let rows = (0..<60).map { index in
            let token = edgeText ? 131 : index * index + 131
            let text = edgeText ? String(format: "row %03d token %d · ENShot article", index + 1, token)
                : String(format: "ENShot row %03d · token %d", index + 1, token)
            return "<section class=\"row\" data-id=\"\(index + 1)\" data-token=\"\(token)\" style=\"top:\(index * 100 + 6)px\"><span>\(text)</span></section>"
        }.joined(separator: "\n")
        let chrome = stickyChrome ? "<header>ENShot sticky header</header><footer>ENShot sticky footer</footer>" : ""
        let padding = stickyChrome ? "padding-top:36px;padding-bottom:28px;" : ""
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        html{background:#fff;overflow-x:hidden;scroll-behavior:auto}
        body{margin:0;background:#fff;color:#000;\(padding)}
        main{position:relative;height:6000px;width:100%;overflow:hidden}
        .row{position:absolute;left:8px;right:20px;height:88px;background:#fff}
        .row span{position:absolute;left:20px;top:28px;height:32px;line-height:32px;white-space:nowrap;font:500 22px/32px ui-monospace,SFMono-Regular,Menlo,monospace}
        header,footer{position:fixed;z-index:10;left:0;right:0;box-sizing:border-box;padding-left:28px;color:#fff;font:600 16px/28px -apple-system,sans-serif}
        header{top:0;height:36px;line-height:36px;background:rgb(24,67,112)}
        footer{bottom:0;height:28px;background:rgb(95,44,29)}
        </style></head><body>\(chrome)<main>\(rows)</main></body></html>
        """
    }

    private static let measurementScript = """
    await document.fonts.ready;
    window.scrollTo(0, 0);
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    const rect = element => {
      const r = element.getBoundingClientRect();
      return {x:r.left,y:r.top,width:r.width,height:r.height};
    };
    const rgb = element => (getComputedStyle(element).backgroundColor.match(/[\\d.]+/g) || []).slice(0,3).map(value => Number(value)/255);
    return {
      documentHeight:document.scrollingElement.scrollHeight,
      viewportHeight:window.innerHeight,
      rows:Array.from(document.querySelectorAll('.row'), row => ({
        id:Number(row.dataset.id),token:Number(row.dataset.token),text:row.textContent,
        fillColor:rgb(row),fillRect:rect(row),labelRect:rect(row.querySelector('span'))
      })),
      chrome:Array.from(document.querySelectorAll('header,footer'), element => ({
        role:element.tagName.toLowerCase(),text:element.textContent,fillColor:rgb(element),fillRect:rect(element)
      }))
    };
    """
}
#endif
