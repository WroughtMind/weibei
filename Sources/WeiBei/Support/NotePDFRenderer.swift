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
    struct Issue: Decodable, Hashable {
        enum Kind: String, Decodable { case image, diagram, math, table, tallRow }
        let page: Int
        let kind: Kind
    }
    struct ResultFile {
        let data: Data
        let issues: [Issue]
    }
    private struct Layout: Decodable {
        let pageCount: Int
        let issues: [Issue]
    }

    func render(_ source: NotePDFSource, options: NotePDFOptions, language: WeiBeiInterfaceLanguage) async throws -> ResultFile {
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
            guard let result = try await web.callAsyncJavaScript(Self.layout, arguments: arguments, in: nil, contentWorld: .page),
                  let layout = try? JSONDecoder().decode(Layout.self, from: JSONSerialization.data(withJSONObject: result)),
                  layout.pageCount > 0 else { throw Failure.layout }
            let data = NSMutableData(), pdfConfig = WKPDFConfiguration()
            pdfConfig.rect = frame
            var box = CGRect(origin: .zero, size: pageSize)
            guard let consumer = CGDataConsumer(data: data as CFMutableData),
                  let context = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextTitle: source.title] as CFDictionary)
            else { throw Failure.page }
            for index in 0..<layout.pageCount {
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
            return ResultFile(data: data as Data, issues: layout.issues)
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
      #note-page .ProseMirror :is(h1,h2) { margin-bottom: 1rem; line-height: 1.35; text-wrap: balance; }
      #note-page .ProseMirror table { display: table; overflow: visible; table-layout: auto; width: 100%; max-width: none; }
      #note-page .ProseMirror :is(td,th) { padding: .34em .38em; line-height: 1.35; text-align: start; }
      #note-page .ProseMirror :is(td,th), #note-page .ProseMirror :is(td,th) > p {
        white-space: normal; overflow-wrap: anywhere; word-break: normal; font-size: inherit;
      }
      #note-page .ProseMirror th > p { text-wrap: balance; }
      #note-page .ProseMirror [data-quantity] > p { white-space: nowrap; overflow-wrap: normal; }
      #note-page .ProseMirror [data-wrap-units] [data-quantity] > p { white-space: normal; }
      #note-page .ProseMirror .pdf-table-part { break-inside: avoid; }
      #note-page .ProseMirror .pdf-table-part > table { margin: 0; }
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
    const origin = story.getBoundingClientRect().left, pageBottom = viewport.getBoundingClientRect().bottom;
    const column = r => Math.max(0, Math.floor((r.left - origin + 0.01) / cw)), atomic = 'img, svg, .weibei-math-node';
    for (const math of story.querySelectorAll('.weibei-math-block')) {
      const display = math.querySelector('.katex-display');
      if (!display) continue;
      display.style.minWidth = 'max-content';
      const available = math.clientWidth - 1;
      if (available > 0 && math.scrollWidth > math.clientWidth) {
        math.style.fontSize = (available / math.scrollWidth) + 'em';
        if (math.scrollWidth > math.clientWidth) math.style.fontSize = (parseFloat(math.style.fontSize) * available / math.scrollWidth) + 'em';
      }
    }

    // WebKit fragments tbody rows between columns even with break-inside:avoid.
    // Measure once without fragmentation, then move whole rows into page-sized
    // tables with the same column widths. A row taller than a page must flow.
    const measuring = story.cloneNode(false);
    Object.assign(measuring.style, { position: 'absolute', visibility: 'hidden', columns: 'auto', width: cw + 'px', height: 'auto' });
    viewport.append(measuring);
    for (const table of story.querySelectorAll('table')) {
      const head = table.rows[0], firstRect = table.getClientRects()[0];
      if (!head?.querySelector('th') || !firstRect || table.rows.length < 2) continue;
      const marker = document.createComment('table');
      table.before(marker);
      measuring.append(table);
      for (const cell of table.querySelectorAll('td')) {
        if (/^[+−-]?[0-9][0-9.,:%/]*[ ]*[a-zA-ZμΩ°%]*$/.test(cell.textContent.trim())) cell.dataset.quantity = '';
      }
      // Protect numbers and units first. Reduce only the table, never below the
      // default note size unless the user already requested smaller type.
      const originalSize = parseFloat(getComputedStyle(table).fontSize);
      if (table.offsetWidth > cw) table.style.fontSize = Math.max(Math.min(16, originalSize), originalSize * cw / table.offsetWidth) + 'px';
      if (table.offsetWidth > cw) {
        table.dataset.wrapUnits = '';
        table.dataset.pdfWarning = 'table';
      }
      if (table.offsetWidth > cw) {
        table.removeAttribute('data-wrap-units');
        for (const cell of table.querySelectorAll('[data-quantity]')) cell.removeAttribute('data-quantity');
        table.style.tableLayout = 'fixed';
      }
      const cols = document.createElement('colgroup');
      for (const cell of head.cells) {
        const col = document.createElement('col');
        col.style.width = 100 * cell.getBoundingClientRect().width / table.getBoundingClientRect().width + '%';
        cols.append(col);
      }
      table.prepend(cols);
      table.style.tableLayout = 'fixed';
      const heading = head.getBoundingClientRect().height + 1;
      // A single cell may exceed the page. Cut at a measured line boundary
      // and keep inline formatting and link targets in both fragments.
      for (let index = 1; index < table.rows.length; index++) {
        const row = table.rows[index], bounds = row.getBoundingClientRect();
        if (heading + bounds.height <= ch || row.querySelector(atomic + ', br, .weibei-mermaid-render')) continue;
        const paragraphs = Array.from(row.cells, cell => cell.firstElementChild);
        if (paragraphs.some(p => !p || p.tagName !== 'P' || p.parentElement.childElementCount !== 1)) continue;
        const cuts = paragraphs.map(p => {
          const range = document.createRange(), bottom = bounds.top + ch - heading - parseFloat(getComputedStyle(p.parentElement).paddingBottom);
          const text = document.createTreeWalker(p, NodeFilter.SHOW_TEXT);
          range.setStart(p, 0);
          range.collapse(true);
          for (let node; (node = text.nextNode()); ) {
            range.setEnd(node, node.length);
            if (range.getBoundingClientRect().bottom <= bottom) continue;
            let lo = 0, hi = node.length;
            while (lo < hi) {
              const mid = Math.ceil((lo + hi) / 2);
              range.setEnd(node, mid);
              if (range.getBoundingClientRect().bottom <= bottom) lo = mid;
              else hi = mid - 1;
            }
            range.setEnd(node, lo);
            break;
          }
          return range;
        });
        if (!cuts.some((cut, i) => cut.toString().length > 0 && cut.toString().length < paragraphs[i].textContent.length)) continue;
        const rest = row.cloneNode(true);
        paragraphs.forEach((p, i) => {
          const prefix = cuts[i].extractContents();
          rest.cells[i].firstElementChild.replaceChildren(...Array.from(p.childNodes));
          p.append(prefix);
        });
        row.after(rest);
      }
      const rows = Array.from(table.rows).slice(1);
      const heights = rows.map(row => row.getBoundingClientRect().height);
      const chunks = [];
      let room = pageBottom - firstRect.top;
      for (let i = 0; i < rows.length;) {
        const chunk = table.cloneNode(false), body = chunk.createTBody();
        chunk.prepend(cols.cloneNode(true));
        body.append(head.cloneNode(true));
        const tall = heading + heights[i] > ch;
        if (tall) chunk.dataset.pdfWarning = 'tallRow';
        const nextPage = chunks.length > 0 || (heading + heights[i] > room && room < ch - 1);
        if (nextPage) room = ch;
        let used = heading;
        do {
          used += heights[i];
          body.append(rows[i++]);
        } while (i < rows.length && used + heights[i] <= room);
        const wrap = mk('div', { className: tall ? 'pdf-table-flow' : 'pdf-table-part' });
        if (nextPage) wrap.style.breakBefore = 'column';
        wrap.append(chunk);
        chunks.push(wrap);
      }
      chunks.at(-1).style.marginBottom = '1rem';
      marker.replaceWith(...chunks);
      table.remove();
    }
    measuring.remove();

    const issues = [];
    for (const element of story.querySelectorAll('img, .weibei-mermaid-error, .weibei-math-invalid, [data-pdf-warning]')) {
      const rect = element.getClientRects()[0];
      if (!rect) continue;
      const kind = element.dataset.pdfWarning || (element.matches('img')
        ? (!element.naturalWidth || element.matches('.weibei-image-missing') ? 'image' : null)
        : element.matches('.weibei-mermaid-error') ? 'diagram' : 'math');
      if (kind) issues.push({ kind, page: column(rect) });
    }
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
    return { pageCount: lastColumn + 1, issues };
    """
}
