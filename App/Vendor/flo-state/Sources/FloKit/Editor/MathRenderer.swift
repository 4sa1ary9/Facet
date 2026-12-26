import AppKit
import WebKit
import FloCore

/// KaTeX math (math-decorations.ts + math-renderer.ts) rendered by the same
/// KaTeX build the web app ships, in one offscreen (windowless) WKWebView,
/// laid out in a replica of the editor line and snapshotted. Asynchronous and
/// cached per (formula, display, font, colour): until a formula is ready the
/// widget takes no space; `onReady` asks the editor to re-apply its lines.
@MainActor
final class MathRenderer: NSObject, WKNavigationDelegate {
    static let shared = MathRenderer()

    struct Key: Hashable {
        var formula: String
        var display: Bool
        var fontSize: CGFloat
        var lineHeight: CGFloat
        var color: String        // CSS rgba()
        var fontFamily: String   // CSS font-family list
        var errorColor: String
        var codeBackground: String
        /// CodeMirror's zero-width `cm-widgetBuffer` images around a widget at a line edge
        var bufferBefore = false
        var bufferAfter = false
    }

    /// A rendered formula. Inline: `width` of the widget, the line box it
    /// makes (`lineHeight`, `baseline` from the top). Display: the whole
    /// merged line (`lineHeight`), as wide as the formula and its `\tag`, so
    /// the column can change without rendering again. `image` covers
    /// [-pad, width + pad] × [-pad, lineHeight + pad] around the widget box.
    final class Result {
        let image: NSImage
        let width: CGFloat
        let lineHeight: CGFloat
        let baseline: CGFloat
        let pad: CGFloat
        /// 块级公式右端 `\tag` 编号连同它与公式间隔（2 × pad）的宽度，没有编号时为 0。
        let tag: CGFloat
        init(image: NSImage, width: CGFloat, lineHeight: CGFloat, baseline: CGFloat, pad: CGFloat, tag: CGFloat) {
            self.image = image; self.width = width; self.lineHeight = lineHeight; self.baseline = baseline; self.pad = pad; self.tag = tag
        }

        /// Shrunk to `available` when the formula is wider than a whole line.
        func fitting(_ available: CGFloat) -> Result {
            guard width > available, available > 0 else { return self }
            let k = available / width
            return Result(image: image, width: available, lineHeight: lineHeight * k, baseline: baseline * k, pad: pad * k, tag: tag * k)
        }

        /// 块级公式在正文列里居中，编号靠右；两者会相碰时公式左移让开。
        func drawDisplay(from left: CGFloat, to right: CGFloat, top: CGFloat) {
            let full = width + 2 * pad
            let scale = full / image.size.width
            func draw(_ from: CGFloat, _ to: CGFloat, at x: CGFloat, opacity: CGFloat = 1) {
                image.draw(in: CGRect(x: x, y: top - pad, width: to - from, height: lineHeight + 2 * pad),
                           from: CGRect(x: from / scale, y: 0, width: (to - from) / scale, height: image.size.height),
                           operation: .sourceOver, fraction: opacity, respectFlipped: true,
                           hints: [.interpolation: NSImageInterpolation.high.rawValue])
            }
            if width + tag >= right - left {
                // 公式与编号已经相邻。整张缩小时细笔画会被平均成近乎透明的像素，按缩小比例补绘。
                let x = right - width - pad
                draw(0, full, at: x)
                if scale < 1 { draw(0, full, at: x, opacity: 1 - scale) }
            } else {
                draw(0, full - tag, at: (left + right - width + tag) / 2 - pad)
                if tag > 0 { draw(full - tag, full, at: right - tag + pad) }
            }
        }
    }

    static let pad: CGFloat = 12
    private var cache: [Key: Result] = [:]
    private var queue: [Key] = []
    private var queued = Set<Key>()
    private var busy = false
    private var web: WKWebView?
    private var loaded = false
    /// Called (coalesced) after new formulas finished rendering.
    var onReady: [(Set<String>) -> Void] = []
    private var ready = Set<String>()

    var pending: Int { queue.count + (busy ? 1 : 0) + (loaded ? 0 : (queue.isEmpty ? 0 : 1)) }

    func cached(_ key: Key) -> Result? { cache[key] }

    func result(_ key: Key) -> Result? {
        if let r = cache[key] { return r }
        if !queued.contains(key) {
            queued.insert(key); queue.append(key)
            pump()
        }
        return nil
    }

    private static var katexDir: URL? {
        FloResourcesProxy.url("katex")
    }

    private func boot() {
        guard web == nil, let dir = Self.katexDir else { return }
        let cfg = WKWebViewConfiguration()
        cfg.suppressesIncrementalRendering = true
        let w = WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 800), configuration: cfg)
        w.navigationDelegate = self
        w.setValue(false, forKey: "drawsBackground")
        web = w
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><style>\(Self.inlinedCSS(dir))</style><script>\((try? String(contentsOf: dir.appendingPathComponent("katex.min.js"), encoding: .utf8)) ?? "")</script>
        <style>
        html, body { margin: 0; padding: 0; background: transparent; }
        .cm-content { white-space: break-spaces; word-wrap: break-word; }
        .cm-line { display: block; padding: 0; }
        .cm-math-widget .katex-display { margin: 0.5em 0; }
        .cm-math-error { border-radius: 0.4rem; padding: 0.1rem 0.3rem;
          font-family: "SF Mono", ui-monospace, SFMono-Regular, Menlo, monospace; }
        #z { display: inline-block; width: 0; height: 0; }
        .cm-widgetBuffer { vertical-align: text-top; height: 1em; width: 0; display: inline; }
        </style></head><body><div class="cm-content" id="c"><div class="cm-line" id="l"></div></div>
        <script>
        window.floRender = async function (o) {
          const c = document.getElementById('c'), l = document.getElementById('l');
          c.style.fontFamily = o.fontFamily; c.style.fontSize = o.fontSize + 'px'; c.style.lineHeight = o.lineHeight + 'px';
          c.style.color = o.color; c.style.width = o.width + 'px';
          const span = document.createElement('span');
          span.className = o.display ? 'cm-math-widget cm-math-display' : 'cm-math-widget';
          try {
            span.innerHTML = katex.renderToString(o.formula, { displayMode: o.display, throwOnError: false, output: 'html' });
          } catch (e) {
            window.floLastError = String(e) + ' scripts=' + document.scripts.length + ' len=' + (document.scripts[0] ? document.scripts[0].text.length : -1) + ' css=' + document.styleSheets.length;
            span.classList.add('cm-math-error');
            span.style.color = o.errorColor; span.style.backgroundColor = o.codeBackground;
            span.textContent = o.display ? '$$' + o.formula + '$$' : '$' + o.formula + '$';
          }
          l.replaceChildren(span);
          const buf = () => { const i = document.createElement('img'); i.className = 'cm-widgetBuffer'; return i; };
          if (o.before) l.insertBefore(buf(), span);
          if (o.after) l.appendChild(buf());
          const z = document.createElement('span'); z.id = 'z'; l.appendChild(z);
          void l.offsetHeight;  // lay out so the KaTeX fonts start loading
          await document.fonts.ready;
          void l.offsetHeight;
          // 块级公式按自身宽度截图：容器两侧各留出编号的位置，公式居中后左边距正好等于编号宽度
          const h = o.display && span.querySelector('.katex-html');
          let wide = 0, tag = 0;
          if (h) {
            const b = [...h.querySelectorAll(':scope > .base')].map(e => e.getBoundingClientRect()), t = h.querySelector(':scope > .tag');
            if (b.length) wide = Math.ceil(Math.max(...b.map(r => r.right)) - Math.min(...b.map(r => r.left)));
            if (t) tag = Math.ceil(t.getBoundingClientRect().width) + 2 * o.pad;
            c.style.width = (wide + 2 * tag) + 'px';
          }
          const lr = l.getBoundingClientRect(), sr = span.getBoundingClientRect(), zr = z.getBoundingClientRect();
          if (window.floLastError && window.floDebug) console.log(window.floLastError);
          const dbg = [...l.querySelectorAll('img,.katex-display,.katex')].map(e => { const r = e.getBoundingClientRect(); return e.className + ':' + (r.top - lr.top) + '/' + r.height }).join(' ');
          return JSON.stringify([h ? wide + tag : sr.width, lr.height, zr.bottom - lr.top, h ? tag : sr.left - lr.left, tag, (window.floLastError || '') + dbg]);
        };
        </script></body></html>
        """
        w.loadHTMLString(html, baseURL: nil)
    }

    /// katex.min.css with its woff2 fonts inlined as data URIs (woff/ttf fallbacks dropped).
    static func inlinedCSS(_ dir: URL) -> String {
        guard var css = try? String(contentsOf: dir.appendingPathComponent("katex.min.css"), encoding: .utf8) else { return "" }
        let re = try! NSRegularExpression(pattern: #"src:url\(fonts/([^)]+)\.woff2\) format\("woff2"\)[^}]*"#)
        let ns = css as NSString
        var out = "", last = 0
        for m in re.matches(in: css, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let name = ns.substring(with: m.range(at: 1))
            let data = (try? Data(contentsOf: dir.appendingPathComponent("fonts/\(name).woff2"))) ?? Data()
            out += "src:url(data:font/woff2;base64,\(data.base64EncodedString())) format(\"woff2\")"
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        css = out
        return css
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated {
            // warm the fonts up so the first measurement is final
            webView.evaluateJavaScript("katex.render('\\\\mathrm{A}\\\\mathit{a}\\\\mathbf{b}\\\\sum\\\\int x^2', document.createElement('div')); 0") { _, _ in
                MainActor.assumeIsolated {
                    self.loaded = true
                    self.pump()
                }
            }
        }
    }

    private func pump() {
        if web == nil { boot() }
        guard loaded, !busy, let web = web, !queue.isEmpty else { return }
        let key = queue.removeFirst()
        busy = true
        let args: [String: Any] = ["formula": key.formula, "display": key.display, "fontSize": key.fontSize, "lineHeight": key.lineHeight,
                                   "color": key.color, "fontFamily": key.fontFamily, "width": 734, "pad": Self.pad,
                                   "errorColor": key.errorColor, "codeBackground": key.codeBackground,
                                   "before": key.bufferBefore, "after": key.bufferAfter]
        web.callAsyncJavaScript("return await floRender(o)", arguments: ["o": args], in: nil, in: .page) { r in
            MainActor.assumeIsolated {
                guard case .success(let v) = r, let s = v as? String,
                      let raw = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [Any], raw.count == 6 else {
                    self.finish(key, nil); return
                }
                if ProcessInfo.processInfo.environment["FLO_DEBUG_MATH"] != nil { NSLog("math %@ -> %@", key.formula, s) }
                let a = raw.prefix(5).map { ($0 as? NSNumber)?.doubleValue ?? 0 }
                let w = CGFloat(a[0]), lh = CGFloat(a[1]), base = CGFloat(a[2]), left = CGFloat(a[3])
                let pad = Self.pad
                let rect = CGRect(x: left - pad, y: -pad, width: w + 2 * pad, height: lh + 2 * pad)
                // 截图只含视图内的部分，超宽公式先把视图撑开，排版宽度由页面里的容器决定，不受影响。
                if rect.maxX + pad > web.frame.width { web.setFrameSize(NSSize(width: rect.maxX + pad, height: web.frame.height)) }
                // shift the page so the padded rect is inside the view
                web.evaluateJavaScript("document.body.style.transform = 'translate(\(pad)px, \(pad)px)'; 0") { _, _ in
                    MainActor.assumeIsolated {
                        let cfg = WKSnapshotConfiguration()
                        cfg.rect = rect.offsetBy(dx: pad, dy: pad)
                        cfg.afterScreenUpdates = true
                        web.takeSnapshot(with: cfg) { img, _ in
                            MainActor.assumeIsolated {
                                if let img = img {
                                    self.finish(key, Result(image: img, width: w, lineHeight: lh, baseline: base, pad: pad, tag: CGFloat(a[4])))
                                } else { self.finish(key, nil) }
                            }
                        }
                    }
                }
            }
        }
    }

    private func finish(_ key: Key, _ r: Result?) {
        busy = false
        queued.remove(key)
        if let r {
            if cache.count >= 500 { cache.removeAll() }
            cache[key] = r
            if ready.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                    let formulas = self.ready
                    self.ready.removeAll()
                    for f in self.onReady { f(formulas) }
                }
            }
            ready.insert(key.formula)
        }
        pump()
    }

    /// Spin the run loop until every queued formula is rendered (snapshots/tests).
    func waitIdle(timeout: TimeInterval = 10) {
        let end = Date().addingTimeInterval(timeout)
        while (!queue.isEmpty || busy) && Date() < end {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }
}

extension NSColor {
    /// CSS rgba() of the sRGB colour.
    var cssRGBA: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "rgba(%d, %d, %d, %.4f)", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()),
                      Int((c.blueComponent * 255).rounded()), c.alphaComponent)
    }
}

extension EditorTheme {
    private func cssFamily(_ family: String) -> String {
        let escaped = family.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "<", with: "\\3c ")
        return "\"\(escaped)\""
    }

    var cssFontFamily: String {
        (fontFamilies.map(cssFamily) + ["-apple-system", "BlinkMacSystemFont", "sans-serif"]).joined(separator: ", ")
    }

    var cssCodeFamily: String {
        let fallback = #""SF Mono", Menlo, Monaco, Consolas, monospace"#
        return codeFamily.isEmpty ? fallback : cssFamily(codeFamily) + ", " + fallback
    }
}
