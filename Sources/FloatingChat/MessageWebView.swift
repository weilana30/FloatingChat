import SwiftUI
import WebKit
import AppKit

/// Renders assistant Markdown + LaTeX (marked + KaTeX from jsDelivr; static assets only).
/// Falls back to escaped plain text when the libraries can't load.
struct MessageWebView: NSViewRepresentable {
    let text: String
    @Binding var height: CGFloat
    var cacheKey: UUID? = nil

    func makeCoordinator() -> Coordinator { Coordinator(height: $height, key: cacheKey) }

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

        let key: UUID?
        init(height: Binding<CGFloat>, key: UUID?) { self.height = height; self.key = key }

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
                if let v = d["v"] as? Double, abs(CGFloat(v) - height.wrappedValue) >= 1 { height.wrappedValue = CGFloat(v); if let key { HeightCache.shared[key] = CGFloat(v) } }
            case "hs":
                (web as? PassthroughWebView)?.overHScroll = (d["v"] as? Bool) ?? false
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
    :root{--card:#f3f3f5;--cardb:rgba(0,0,0,.12);--sec:rgba(60,60,67,.6);--pill:rgba(128,128,128,.2)}
    @media (prefers-color-scheme:dark){:root{--card:#1b1b1e;--cardb:rgba(255,255,255,.12);--sec:rgba(235,235,245,.6)}}
    .card{margin:0 0 8px;background:var(--card);border:.5px solid var(--cardb);border-radius:8px;overflow:hidden}
    .card>.hd{display:flex;align-items:center;justify-content:space-between;padding:4px 6px 4px 10px;border-bottom:.5px solid var(--cardb);font:500 11px -apple-system,sans-serif;color:var(--sec)}
    .cbtn{border:0;border-radius:10px;padding:2px 9px;font:500 11px -apple-system,sans-serif;color:CanvasText;background:var(--pill);cursor:pointer}
    .cbtn:hover{background:rgba(128,128,128,.35)}
    .wrap{position:relative}
    .wrap::after{content:"";position:absolute;top:0;right:0;bottom:0;width:28px;pointer-events:none;opacity:0;transition:opacity .15s;background:linear-gradient(to right,transparent,var(--card))}
    .wrap.more::after{opacity:1}
    .sc{overflow-x:auto;overflow-y:hidden}
    .sc::-webkit-scrollbar{height:6px}.sc::-webkit-scrollbar-thumb{background:rgba(128,128,128,.4);border-radius:3px}
    pre{margin:0;padding:8px 10px;white-space:pre;font:500 13px/1.5 ui-monospace,Menlo,monospace;width:max-content;min-width:100%;box-sizing:border-box}
    pre code{background:none;padding:0;font-size:13px}
    .card .mb{padding:8px 12px}
    .card .katex-display{margin:0;overflow:visible;width:max-content;min-width:100%}
    .tw{overflow-x:auto;margin:0 0 8px}.tw table{margin:0}
    .iw{display:inline-block;max-width:100%;overflow-x:auto;overflow-y:hidden;vertical-align:bottom}
    table{border-collapse:collapse;margin:0 0 8px;font-size:13.5px}
    th,td{border:1px solid rgba(128,128,128,.3);padding:4px 9px;text-align:left}
    th{background:rgba(128,128,128,.14);font-weight:700}
    .katex{font-size:1.05em;max-width:100%}
    </style>
    <script src="https://cdn.jsdelivr.net/npm/marked@12.0.2/marked.min.js"></script>
    <script src="https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.js"></script>
    <script src="https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/contrib/auto-render.min.js"></script>
    </head><body><div id="c"></div>
    <script>
    var root=document.getElementById('c'), lastH=-1;
    function post(m){try{window.webkit.messageHandlers.fc.postMessage(m)}catch(e){}}
    function esc(s){return s.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;')}
    function report(){fades();var h=Math.ceil(root.getBoundingClientRect().height);if(h!==lastH){lastH=h;post({t:'h',v:h})}}
    new ResizeObserver(report).observe(root);
    var RE=/((?:```[\s\S]*?(?:```|$))|(?:`[^`\n]+`))|\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([\s\S]+?\\\)|\$(?!\s)[^$\n]+?(?<!\s)\$(?!\d)/g;
    if(window.marked){marked.use({renderer:{html:function(h){return esc(typeof h==='object'?h.text:h)}}})}
    function mk(label,btn,body,src,copyLabel){
      var c=document.createElement('div');c.className='card';
      var h=document.createElement('div');h.className='hd';
      var l=document.createElement('span');l.textContent=label;
      var bt=document.createElement('button');bt.className='cbtn';bt.textContent=btn;bt._src=src;bt._lbl=btn;
      h.appendChild(l);h.appendChild(bt);
      var w=document.createElement('div');w.className='wrap';
      var sc=document.createElement('div');sc.className='sc';sc.appendChild(body);w.appendChild(sc);
      sc.addEventListener('scroll',function(){fade(w)},{passive:true});
      c.appendChild(h);c.appendChild(w);return c;
    }
    function fade(w){var s=w.firstChild;w.classList.toggle('more',s.scrollWidth>s.clientWidth+1&&s.scrollLeft+s.clientWidth<s.scrollWidth-1)}
    function fades(){root.querySelectorAll('.wrap').forEach(fade)}
    function decorate(){
      root.querySelectorAll('pre').forEach(function(p){
        var code=p.querySelector('code'),m=code&&/language-([\w+#.-]+)/.exec(code.className);
        var card=mk(m?m[1]:'code','Copy',p.cloneNode(true),(code||p).textContent);
        p.parentNode.replaceChild(card,p);
      });
      root.querySelectorAll('.dm').forEach(function(el){
        var tex=dm[+el.getAttribute('data-i')],b=document.createElement('div');b.className='mb';
        try{katex.render(tex,b,{displayMode:true,throwOnError:false})}catch(e){b.textContent=tex}
        var card=mk('Math','Copy LaTeX',b,tex),p=el.parentNode;
        if(p&&p.tagName==='P'&&p.textContent.trim()===''&&p.children.length===1)p.parentNode.replaceChild(card,p);
        else p.replaceChild(card,el);
      });
      root.querySelectorAll('table').forEach(function(t){var w=document.createElement('div');w.className='tw';t.parentNode.replaceChild(w,t);w.appendChild(t)});
      root.querySelectorAll('.katex').forEach(function(k){
        if(k.closest('.card')||k.parentNode.className==='iw')return;
        var pw=k.parentNode.clientWidth;
        if(pw&&k.scrollWidth>pw+1){var w=document.createElement('span');w.className='iw';k.parentNode.replaceChild(w,k);w.appendChild(k)}
      });
      fades();
    }
    var dm=[];
    var hov=false;
    function hscroll(e){var s=e.target.closest&&e.target.closest('.sc,.tw,.iw');var v=!!(s&&s.scrollWidth>s.clientWidth+1);if(v!==hov){hov=v;post({t:'hs',v:v})}}
    document.addEventListener('mousemove',hscroll,{passive:true});
    document.addEventListener('mouseleave',function(){if(hov){hov=false;post({t:'hs',v:false})}});
    document.addEventListener('click',function(e){
      var b=e.target.closest&&e.target.closest('.cbtn');
      if(b){post({t:'copy',v:b._src});b.textContent='Copied';setTimeout(function(){b.textContent=b._lbl},1200);return}
      var a=e.target.closest&&e.target.closest('a');
      if(a){e.preventDefault();post({t:'open',v:a.href})}
    });
    function setContent(t){
      if(!(window.marked&&window.katex&&window.renderMathInElement)){root.className='plain';root.textContent=t;report();return}
      root.className='';
      var maths=[];dm=[];
      var src=t.replace(RE,function(m,code){if(code)return m;maths.push(m);return 'zzmath'+(maths.length-1)+'zz'});
      var html;
      try{html=marked.parse(src,{gfm:true,breaks:false})}catch(e){root.className='plain';root.textContent=t;report();return}
      html=html.replace(/zzmath(\d+)zz/g,function(_,i){var m=maths[+i],d=m.slice(0,2)==='$$'?m.slice(2,-2):(m.slice(0,2)==='\\['?m.slice(2,-2):null);
        if(d===null)return esc(m);dm.push(d.trim());return '<span class="dm" data-i="'+(dm.length-1)+'"></span>'});
      root.innerHTML=html;
      try{renderMathInElement(root,{delimiters:[
        {left:'\\(',right:'\\)',display:false},{left:'$',right:'$',display:false}],throwOnError:false})}catch(e){}
      decorate();report();
    }
    </script></body></html>
    """#
}

/// Web view that never swallows the scroll wheel: it goes to the enclosing SwiftUI ScrollView.
final class PassthroughWebView: WKWebView {
    var overHScroll = false
    override func scrollWheel(with event: NSEvent) {
        // Horizontal-dominant gestures over an overflowing card scroll it; everything else goes to the transcript.
        if overHScroll, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) { super.scrollWheel(with: event) }
        else { nextResponder?.scrollWheel(with: event) }
    }
    override var acceptsFirstResponder: Bool { true }
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menu.items.removeAll { $0.identifier?.rawValue.contains("Reload") == true || $0.identifier?.rawValue.contains("Back") == true || $0.identifier?.rawValue.contains("Forward") == true }
        super.willOpenMenu(menu, with: event)
    }
}
