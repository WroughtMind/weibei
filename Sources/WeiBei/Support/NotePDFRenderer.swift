import CoreGraphics
import Foundation
import WeiBeiCore
import WebKit

struct NotePDFSource {
    let title, markdown: String
    let baseURL, attachments: URL?
    var compactTypography: Bool? = nil
}

struct NotePDFOptions: Equatable {
    enum Font: String, CaseIterable {
        case note, sans, serif
        var cssOverride: String? {
            switch self {
            case .note: nil
            case .sans: "-apple-system, 'PingFang SC', sans-serif"
            case .serif: "'Songti SC', 'STSong', serif"
            }
        }
    }
    enum Paper: String, CaseIterable {
        case a4 = "A4", a5 = "A5", letter = "Letter"
        var size: CGSize {
            switch self {
            case .a4: CGSize(width: 210 * 72 / 25.4, height: 297 * 72 / 25.4)
            case .a5: CGSize(width: 148 * 72 / 25.4, height: 210 * 72 / 25.4)
            case .letter: CGSize(width: 612, height: 792)
            }
        }
    }
    enum Folio: String, CaseIterable { case right, center, hidden }

    var theme: WeiBeiAppearanceMode
    var font: Font = .note
    var size: Double
    var lineSpacing = 1.75, paragraphSpacing = 1.25
    var paper: Paper = .a4
    var landscape = false, logo = false, illustration = false
    var margin = 20
    var folio: Folio = .right

    init(theme: WeiBeiAppearanceMode, textScale: CGFloat) { (self.theme, size) = (theme, 12 * Double(textScale)) }
    var pageSize: CGSize { landscape ? CGSize(width: paper.size.height, height: paper.size.width) : paper.size }
}

@MainActor
final class NotePDFRenderer: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private let imageHandler = MarkdownImageSchemeHandler()
    private var ready: CheckedContinuation<Void, Error>?
    enum Failure: Error { case resources, load, layout, page }

    func render(_ source: NotePDFSource, options: NotePDFOptions, language: WeiBeiInterfaceLanguage) async throws -> Data {
        guard let editorURL = WeiBeiResources.editorURL else { throw Failure.resources }
        let pageSize = options.pageSize, width = Int(ceil(pageSize.width / 0.75)), height = Int(ceil(pageSize.height / 0.75))
        let config = WeiBeiWebViewConfiguration.make(surface: .editor, allowingInlineMedia: false, nonPersistent: true)
        let controller = config.userContentController, messages = ["editorReady", "editorFailure"]
        imageHandler.update(
            markdownBaseURLString: source.baseURL?.absoluteString ?? "",
            attachmentDirectory: source.attachments, appearanceMode: options.theme, interfaceLanguage: language
        )
        config.setURLSchemeHandler(imageHandler, forURLScheme: "weibeiimage")
        messages.forEach { controller.add(self, name: $0) }
        let json = String(decoding: try JSONEncoder().encode([
            "initialMarkdown": source.markdown, "weiBeiTheme": options.theme.webThemeName,
            "weiBeiInterfaceLanguage": language.rawValue, "weiBeiMarkdownBaseURL": source.baseURL?.absoluteString ?? "",
        ]), as: UTF8.self)
        controller.addUserScript(WKUserScript(source: """
            Object.assign(window, \(json)); window.weiBeiMarkdownEditable = false; window.weiBeiNotePDF = true;
            document.documentElement.dataset.weibeiTheme = window.weiBeiTheme;
            document.documentElement.dataset.weibeiLanguage = window.weiBeiInterfaceLanguage;
            \(RichMarkdownEditorView.accentStyleScript(for: options.theme))
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let frame = CGRect(x: 0, y: 0, width: width, height: height), web = WKWebView(frame: frame, configuration: config)
        web.navigationDelegate = self
        defer {
            web.stopLoading()
            web.navigationDelegate = nil
            messages.forEach { controller.removeScriptMessageHandler(forName: $0) }
            imageHandler.invalidate()
        }
        try await withCheckedThrowingContinuation { c in MarkdownWebNetworkGuard.install(in: controller) { c.resume(with: $0) } }
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                ready = c
                web.loadFileURL(editorURL, allowingReadAccessTo: editorURL.deletingLastPathComponent().deletingLastPathComponent())
            }
            try Task.checkCancellation()
            let arguments: [String: Any] = [
                "width": width, "height": height, "margin": Int((Double(options.margin) * 96 / 25.4).rounded()),
                "font": options.font.cssOverride ?? "", "compactTypography": source.compactTypography.map { $0 as Any } ?? NSNull(),
                "size": options.size, "leading": options.lineSpacing, "space": options.paragraphSpacing, "folio": options.folio.rawValue,
                "logo": try options.logo ? Self.imageURL("note-pdf-mark") : "",
                "illustration": try options.illustration ? Self.imageURL("lanting-clear-breeze") : "",
                "caption": language.text("《蘭亭集序》唐摹本（傳馮承素） · 故宫博物院藏",
                                         "Preface to the Orchid Pavilion · Tang copy traditionally attributed to Feng Chengsu"),
            ]
            guard let pageCount = try await web.callAsyncJavaScript(Self.layout, arguments: arguments, in: nil, contentWorld: .page) as? Int,
                  pageCount > 0 else { throw Failure.layout }
            let data = NSMutableData(), pdfConfig = WKPDFConfiguration()
            pdfConfig.rect = frame
            var box = CGRect(origin: .zero, size: pageSize)
            guard let consumer = CGDataConsumer(data: data as CFMutableData),
                  let context = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextTitle: source.title] as CFDictionary)
            else { throw Failure.page }
            for index in 0..<pageCount {
                try Task.checkCancellation()
                let linkResult = try await web.callAsyncJavaScript("return window.weiBeiSelectPDFPage(index);", arguments: ["index": index], in: nil, contentWorld: .page)
                let pageData = try await web.pdf(configuration: pdfConfig)
                guard let provider = CGDataProvider(data: pageData as CFData), let page = CGPDFDocument(provider)?.page(at: 1) else { throw Failure.page }
                let orig = page.getBoxRect(.mediaBox), sx = box.width / orig.width, sy = box.height / orig.height
                context.beginPDFPage(nil)
                context.saveGState()
                context.scaleBy(x: sx, y: sy)
                context.drawPDFPage(page)
                context.restoreGState()
                for link in (linkResult as? [[String: Any]]) ?? [] {
                    guard let href = link["href"] as? String, let url = URL(string: href), let r = link["rect"] as? [Double], r.count == 4 else { continue }
                    context.setURL(url as CFURL, for: CGRect(x: r[0] * sx, y: box.height - (r[1] + r[3]) * sy, width: r[2] * sx, height: r[3] * sy))
                }
                context.endPDFPage()
            }
            context.closePDF()
            return data as Data
        } onCancel: {
            Task { @MainActor in
                self.finishLoading(.failure(CancellationError()))
                web.stopLoading()
                web.loadHTMLString("", baseURL: nil)
            }
        }
    }

    private static func imageURL(_ name: String) throws -> String {
        guard let url = WeiBeiResources.bundle.url(forResource: name, withExtension: "png") else { throw Failure.resources }
        return "data:image/png;base64," + (try Data(contentsOf: url)).base64EncodedString()
    }
    private func finishLoading(_ result: Result<Void, Error>) {
        let pending = ready
        ready = nil
        pending?.resume(with: result)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.frameInfo.isMainFrame { finishLoading(message.name == "editorReady" ? .success(()) : .failure(Failure.load)) }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finishLoading(.failure(error)) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finishLoading(.failure(error)) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finishLoading(.failure(Failure.load)) }

    // Fragments the rendered editor DOM into CSS columns so long content flows cleanly across PDF pages.
    static let layout = """
    const editor = document.querySelector('#editor .ProseMirror');
    if (!editor) throw new Error('Markdown renderer unavailable');
    await window.WeiBeiEditor.prepareNotePDF();
    const decodeImages = r => Promise.all(Array.from(r.querySelectorAll('img'), i => (i.loading = 'eager', i.decode().catch(() => {}))));
    await decodeImages(editor); await document.fonts.ready;
    if (!editor.isConnected) throw new Error('Markdown renderer unavailable');
    const cw = width - 2 * margin, ch = height - 2 * margin, setVar = (el, k, v) => el.style.setProperty('--weibei-' + k, v);
    document.body.dataset.weibeiNotePdf = 'true';
    if (typeof compactTypography === 'boolean') document.getElementById('compact-note-typography').media = compactTypography ? 'all' : 'not all';
    setVar(document.documentElement, 'text-scale', String(size / 12));
    setVar(document.body, 'writing-leading', String(leading)); setVar(document.body, 'writing-paragraph-spacing', space + 'rem');
    if (font) { setVar(document.body, 'writing-font', font); setVar(document.body, 'writing-heading-font', font); }
    const mk = (tag, props) => Object.assign(document.createElement(tag), props);
    const mkImg = (w, h, props) => { const i = Object.assign(new Image(w, h), props); i.style.height = 'auto'; return i; };
    document.head.append(mk('style', { textContent: `
      html, body { margin: 0; overflow: hidden; background: var(--paper); } #editor { display: none; }
      #note-page { position: absolute; inset: 0 auto auto 0; width: ${width}px; height: ${height}px; background: var(--paper); color: var(--ink); }
      #note-page .viewport { position: absolute; inset: ${margin}px; overflow: hidden; }
      #note-page .ProseMirror { box-sizing: border-box; width: ${2 * cw}px; height: ${ch}px; padding: 0; margin: 0; min-height: 0; column-count: 2; column-gap: 0; column-fill: auto; overflow-wrap: anywhere; widows: 2; orphans: 2; }
      #note-page .ProseMirror > :first-child { margin-top: 0; } #note-page .ProseMirror .weibei-callout-collapse { display: block; opacity: 1; overflow: visible; }
      #note-page .ProseMirror .weibei-math-block { overflow: visible; } #note-page .ProseMirror .weibei-math-block :is(.katex, .katex-display) { font-size: 1em; }
      #note-page .ProseMirror :is(h1,h2,h3,h4,h5,h6) { break-after: avoid; } #note-page .ProseMirror :is(figure, img, tr, .weibei-math-block, .weibei-mermaid-render) { break-inside: avoid; }
      #note-page .ProseMirror :is(img, svg) { max-width: 100%; max-height: ${ch}px; object-fit: contain; } #note-page .ProseMirror :is(pre, pre code) { white-space: pre-wrap; overflow: visible; overflow-wrap: anywhere; }
      #note-page .ProseMirror table { display: table; overflow: visible; table-layout: fixed; width: 100%; } #note-page .ProseMirror :is(td,th) { white-space: normal; overflow-wrap: anywhere; }
      #note-page .folio { position: absolute; left: ${margin}px; right: ${margin}px; bottom: ${margin / 2}px; color: var(--muted); font: 10pt -apple-system, sans-serif; text-align: ${folio}; }
      #note-page .imprint { display: block; width: 34px; margin-left: auto; box-shadow: none; } #note-page figure { margin: 0 0 1em; }
      #note-page figure img { width: min(65%, 400px); display: block; box-shadow: none; } #note-page figcaption { color: var(--muted); font: 9pt -apple-system, sans-serif; }
      :root:is([data-weibei-theme="inkstone"], [data-weibei-theme="stele"]) #note-page :is(.imprint, .title-art img) { filter: brightness(0) invert(1); }` }));
    const page = mk('main', { id: 'note-page' }), viewport = mk('div', { className: 'viewport' }), story = editor.cloneNode(true);
    story.classList.remove('weibei-empty-document');
    if (illustration) {
      const fig = mk('figure', { className: 'title-art' });
      fig.append(mkImg(856, 132, { src: illustration }), mk('figcaption', { textContent: caption }));
      story.firstElementChild?.tagName === 'H1' ? story.firstElementChild.after(fig) : story.prepend(fig);
    }
    if (logo) story.prepend(mkImg(128, 128, { className: 'imprint', src: logo }));
    const number = mk('div', { className: 'folio', hidden: folio === 'hidden' });
    viewport.append(story); page.append(viewport, number); document.body.append(page);
    await decodeImages(story); story.getBoundingClientRect(); await document.fonts.ready;
    for (const m of story.querySelectorAll('.weibei-math-block')) if (m.scrollWidth > cw) m.style.fontSize = cw / m.scrollWidth + 'em';
    const origin = story.getBoundingClientRect().left, pageBottom = viewport.getBoundingClientRect().bottom;
    const column = r => Math.max(0, Math.floor((r.left - origin + 0.01) / cw)), atomic = 'img, svg, .weibei-math-node';
    let lastColumn = 0, overflowed = false;
    for (const el of story.querySelectorAll(atomic)) {
      if (el.parentElement.closest(atomic)) continue;
      const r = el.getBoundingClientRect(), idx = column(r);
      el.dataset.pdfColumn = String(idx); lastColumn = Math.max(lastColumn, idx); overflowed ||= r.bottom > pageBottom + 1;
    }
    const walker = document.createTreeWalker(story, NodeFilter.SHOW_TEXT), range = document.createRange(), reps = [];
    for (let t; (t = walker.nextNode()); ) {
      if (!t.data.trim() || t.parentElement.closest(atomic)) continue;
      const rects = (a, b) => (range.setStart(t, a), range.setEnd(t, b), Array.from(range.getClientRects()).filter(r => r.width > 0));
      const lines = rects(0, t.length);
      if (!lines.length) continue;
      const frag = document.createDocumentFragment(), endCol = column(lines[lines.length - 1]);
      lastColumn = Math.max(lastColumn, endCol); overflowed ||= lines.some(r => r.bottom > pageBottom + 1);
      for (let idx = column(lines[0]), off = 0; idx <= endCol && off < t.length; idx++) {
        let lim = t.length;
        if (idx < endCol) {
          let lo = off + 1, hi = t.length;
          while (lo < hi) { const mid = (lo + hi) >> 1; rects(off, mid).some(r => column(r) > idx) ? (hi = mid) : (lo = mid + 1); }
          lim = lo - 1;
        }
        if (lim <= off) continue;
        const span = mk('span', { textContent: t.data.slice(off, lim) });
        span.dataset.pdfColumn = String(idx); frag.append(span); off = lim;
      }
      reps.push([t, frag]);
    }
    if (lastColumn === 0 && overflowed) throw new Error('WebKit did not paginate overflowing note content');
    for (const [t, f] of reps) t.replaceWith(f);
    const mask = mk('style', {}); document.head.append(mask);
    window.weiBeiSelectPDFPage = idx => {
      story.style.transform = 'translateX(' + (-idx * cw) + 'px)';
      mask.textContent = '#note-page [data-pdf-column]:not([data-pdf-column="' + idx + '"]) { visibility: hidden; }';
      if (!number.hidden) number.textContent = String(idx + 1);
      const vis = viewport.getBoundingClientRect();
      return Array.from(story.querySelectorAll('a[href]')).flatMap(a =>
        ['https:', 'http:', 'mailto:'].includes(a.protocol)
          ? Array.from(a.getClientRects()).flatMap(r => {
              const l = Math.max(r.left, vis.left), tp = Math.max(r.top, vis.top), rt = Math.min(r.right, vis.right), bt = Math.min(r.bottom, vis.bottom);
              return rt > l && bt > tp ? [{ href: a.href, rect: [l, tp, rt - l, bt - tp] }] : [];
            })
          : []);
    };
    window.weiBeiSelectPDFPage(0);
    return lastColumn + 1;
    """
}
