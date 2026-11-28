import SwiftUI
import WebKit
import AppKit

/// Renders assistant Markdown + LaTeX (marked + KaTeX from jsDelivr; static assets only).
/// Falls back to escaped plain text when the libraries can't load.
struct MessageWebView: NSViewRepresentable {
    let text: String
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }

    func makeNSView(context: Context) -> PassthroughWebView {
        let cfg = WKWebViewConfiguration()
        cfg.processPool = Coordinator.pool
        let proxy = WeakHandler(context.coordinator)
        cfg.userContentController.add(proxy, name: "fc")
        let v = PassthroughWebView(frame: .zero, configuration: cfg)
        v.setValue(false, forKey: "drawsBackground")
        v.navigationDelegate = context.coordinator
        context.coordinator.web = v
        v.loadHTMLString(Self.page, baseURL: URL(string: "https://cdn.jsdelivr.net/"))
        context.coordinator.set(text)
        return v
    }

    func updateNSView(_ v: PassthroughWebView, context: Context) {
        context.coordinator.height = $height
        context.coordinator.set(text)
    }

    static func dismantleNSView(_ v: PassthroughWebView, coordinator: Coordinator) {
        v.configuration.userContentController.removeScriptMessageHandler(forName: "fc")
    }

    final class WeakHandler: NSObject, WKScriptMessageHandler {
        weak var target: Coordinator?
        init(_ t: Coordinator) { target = t }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            MainActor.assumeIsolated { target?.receive(m.body) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        static let pool = WKProcessPool()
        weak var web: WKWebView?
        var height: Binding<CGFloat>
        private var loaded = false
        private var latest = ""
        private var sent: String?
        private var lastSend = Date.distantPast
        private var scheduled = false

        init(height: Binding<CGFloat>) { self.height = height }

        func set(_ t: String) {
            latest = t
            flushSoon()
        }

        private func flushSoon() {
            guard loaded, latest != sent, !scheduled else { return }
            let wait = 0.1 - Date().timeIntervalSince(lastSend)   // throttle to ~10 updates/s
            if wait <= 0 { flush(); return }
            scheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self else { return }
                self.scheduled = false
                self.flush()
            }
        }

        private func flush() {
            guard loaded, latest != sent, let web else { return }
            sent = latest
            lastSend = Date()
            guard let data = try? JSONEncoder().encode(latest), let lit = String(data: data, encoding: .utf8) else { return }
            web.evaluateJavaScript("setContent(\(lit))", completionHandler: nil)
        }

        func receive(_ body: Any) {
            guard let d = body as? [String: Any], let t = d["t"] as? String else { return }
            switch t {
            case "h":
                if let v = d["v"] as? Double, abs(CGFloat(v) - height.wrappedValue) >= 1 { height.wrappedValue = CGFloat(v) }
            case "copy":
                if let s = d["v"] as? String { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }
            case "open":
                if let s = d["v"] as? String, let u = URL(string: s), ["http", "https", "mailto"].contains(u.scheme ?? "") { NSWorkspace.shared.open(u) }
            default: break
            }
        }

        nonisolated func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) {
            MainActor.assumeIsolated { loaded = true; flush() }
        }

        nonisolated func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if a.navigationType == .linkActivated {
                if let u = a.request.url, ["http", "https", "mailto"].contains(u.scheme ?? "") { NSWorkspace.shared.open(u) }
                decisionHandler(.cancel)
            } else {
                decisionHandler(a.navigationType == .other ? .allow : .cancel)
            }
        }
    }

    // MARK: Page

    static let page = #"""
    <!doctype html><html><head><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' https://cdn.jsdelivr.net; style-src 'unsafe-inline' https://cdn.jsdelivr.net; font-src https://cdn.jsdelivr.net; img-src data:">
    <link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.css">
    <style>
    :root{color-scheme:light dark}
    html,body{margin:0;padding:0;background:transparent;overflow:hidden}
    body{font:500 14.5px/1.5 -apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif;color:CanvasText;-webkit-font-smoothing:antialiased;word-wrap:break-word}
    #c{display:flow-root}
    #c.plain{white-space:pre-wrap}
    #c>:first-child{margin-top:0!important}#c>:last-child{margin-bottom:0!important}
    p{margin:0 0 8px}
    h1,h2,h3,h4{margin:12px 0 6px;line-height:1.25;font-weight:700}
    h1{font-size:19px}h2{font-size:17px}h3{font-size:15.5px}h4{font-size:14.5px}
    ul,ol{margin:0 0 8px;padding-left:22px}li{margin:2px 0}li>p{margin:0 0 4px}
    a{color:LinkText;text-decoration:none}a:hover{text-decoration:underline}
    blockquote{margin:0 0 8px;padding:0 0 0 10px;border-left:3px solid rgba(128,128,128,.4);opacity:.85}
    hr{border:0;border-top:1px solid rgba(128,128,128,.3);margin:10px 0}
    code{font:500 13px ui-monospace,Menlo,monospace;background:rgba(128,128,128,.16);border-radius:4px;padding:1px 4px}
    pre{position:relative;margin:0 0 8px;padding:8px 10px;background:rgba(128,128,128,.16);border-radius:8px;white-space:pre-wrap;word-break:break-word}
    pre code{background:none;padding:0;font-size:13px}
    .copy{position:absolute;top:4px;right:4px;opacity:0;transition:opacity .15s;border:0;border-radius:5px;padding:2px 7px;font:11px -apple-system,sans-serif;color:CanvasText;background:rgba(128,128,128,.3);cursor:pointer}
    pre:hover .copy{opacity:1}
    table{border-collapse:collapse;margin:0 0 8px;font-size:13.5px}
    th,td{border:1px solid rgba(128,128,128,.3);padding:4px 9px;text-align:left}
    th{background:rgba(128,128,128,.14);font-weight:700}
    .katex{font-size:1.05em}
    .katex-display{margin:8px 0;overflow-x:auto;overflow-y:hidden}
    </style>
    <script src="https://cdn.jsdelivr.net/npm/marked@12.0.2/marked.min.js"></script>
    <script src="https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.js"></script>
    <script src="https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/contrib/auto-render.min.js"></script>
    </head><body><div id="c"></div>
    <script>
    var root=document.getElementById('c'), lastH=-1;
    function post(m){try{window.webkit.messageHandlers.fc.postMessage(m)}catch(e){}}
    function esc(s){return s.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;')}
    function report(){var h=Math.ceil(root.getBoundingClientRect().height);if(h!==lastH){lastH=h;post({t:'h',v:h})}}
    new ResizeObserver(report).observe(root);
    var RE=/((?:```[\s\S]*?(?:```|$))|(?:`[^`\n]+`))|\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([\s\S]+?\\\)|\$(?!\s)[^$\n]+?(?<!\s)\$(?!\d)/g;
    if(window.marked){marked.use({renderer:{html:function(h){return esc(typeof h==='object'?h.text:h)}}})}
    function decorate(){
      root.querySelectorAll('pre').forEach(function(p){
        var b=document.createElement('button');b.className='copy';b.textContent='Copy';p.appendChild(b);
      });
    }
    document.addEventListener('click',function(e){
      var b=e.target.closest&&e.target.closest('.copy');
      if(b){var c=b.parentNode.querySelector('code')||b.parentNode;post({t:'copy',v:c.textContent});b.textContent='Copied';setTimeout(function(){b.textContent='Copy'},1200);return}
      var a=e.target.closest&&e.target.closest('a');
      if(a){e.preventDefault();post({t:'open',v:a.href})}
    });
    function setContent(t){
      if(!(window.marked&&window.katex&&window.renderMathInElement)){root.className='plain';root.textContent=t;report();return}
      root.className='';
      var maths=[];
      var src=t.replace(RE,function(m,code){if(code)return m;maths.push(m);return 'zzmath'+(maths.length-1)+'zz'});
      var html;
      try{html=marked.parse(src,{gfm:true,breaks:false})}catch(e){root.className='plain';root.textContent=t;report();return}
      html=html.replace(/zzmath(\d+)zz/g,function(_,i){return esc(maths[+i])});
      root.innerHTML=html;
      try{renderMathInElement(root,{delimiters:[
        {left:'$$',right:'$$',display:true},{left:'\\[',right:'\\]',display:true},
        {left:'\\(',right:'\\)',display:false},{left:'$',right:'$',display:false}],throwOnError:false})}catch(e){}
      decorate();report();
    }
    </script></body></html>
    """#
}

/// Web view that never swallows the scroll wheel: it goes to the enclosing SwiftUI ScrollView.
final class PassthroughWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
    override var acceptsFirstResponder: Bool { true }
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menu.items.removeAll { $0.identifier?.rawValue.contains("Reload") == true || $0.identifier?.rawValue.contains("Back") == true || $0.identifier?.rawValue.contains("Forward") == true }
        super.willOpenMenu(menu, with: event)
    }
}
