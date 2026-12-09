import Foundation
import WebKit

@MainActor
final class ReaderWebTranslation: NSObject, WKScriptMessageHandler {
    private struct Paragraph: Hashable { let id: Int, text: String }
    private static let world = WKContentWorld.world(name: "WeiBei.ReaderTranslation"), handler = "readerTranslationViewport"
    private var context: ReaderTranslationContext?, token: String?, viewport: [Paragraph]?, status: ReaderTranslationStatus?
    private var requested: [Paragraph] = [], rendered: [Int: String] = [:], task: Task<Void, Never>?
    private var onStatus: (ReaderTranslationStatus) -> Void = { _ in }

    func update(in view: WKWebView, context: ReaderTranslationContext?, rootSelector: String, snapshotImportedHTML: Bool, onStatus: @escaping (ReaderTranslationStatus) -> Void) {
        self.onStatus = onStatus
        guard self.context != context else { return }
        stop(in: view)
        guard let context else { return }
        let token = UUID().uuidString
        (self.context, self.token) = (context, token)
        view.configuration.userContentController.add(self, contentWorld: Self.world, name: Self.handler)
        publish(.idle)
        view.callAsyncJavaScript(Self.startScript, arguments: ["token": token, "rootSelector": rootSelector, "snapshotImportedHTML": snapshotImportedHTML], in: nil, in: Self.world) { [weak self] result in
            if let self, self.token == token, case .failure = result { self.publish(.failed(.failed)) }
        }
    }

    func stop(in view: WKWebView) {
        guard let token else { return }
        (self.token, context, viewport, status) = (nil, nil, nil, nil)
        rendered.removeAll()
        clearTask(cancel: true)
        view.configuration.userContentController.removeScriptMessageHandler(forName: Self.handler, contentWorld: Self.world)
        view.callAsyncJavaScript("globalThis.weiBeiReaderTranslation?.stop(token);", arguments: ["token": token], in: nil, in: Self.world, completionHandler: nil)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.handler, message.frameInfo.isMainFrame, let view = message.webView, let token,
              let body = message.body as? [String: Any], body["token"] as? String == token,
              let values = body["paragraphs"] as? [[String: Any]] else { return }
        let next = values.compactMap { v -> Paragraph? in
            (v["id"] as? Int).flatMap { id in (v["text"] as? String).flatMap { $0.isEmpty ? nil : Paragraph(id: id, text: $0) } }
        }
        guard next != viewport else { return }
        viewport = next
        translateVisibleParagraphs(in: view)
    }

    private func clearTask(cancel: Bool = false) {
        if cancel { task?.cancel() }
        (task, requested) = (nil, [])
    }

    private func translateVisibleParagraphs(in view: WKWebView) {
        guard let context, let token, let viewport else { return }
        let missing = viewport.filter { rendered[$0.id] != $0.text }
        if task != nil {
            guard Set(missing.isEmpty ? viewport : missing).isDisjoint(with: requested) else { return }
            clearTask(cancel: true)
        }
        guard !missing.isEmpty else { return publish(viewport.isEmpty ? .noText : .ready) }
        publish(.translating)
        requested = missing
        task = Task { [weak self, weak view] in
            do {
                _ = try await context.service.translate(missing.map(\.text)) { [weak self, weak view] idx, translation in
                    if let self, let view { await self.render(translation, for: missing[idx], token: token, in: view) }
                }
                guard let self, let view, self.token == token, !Task.isCancelled else { return }
                self.clearTask()
                if self.viewport == viewport, missing.contains(where: { self.rendered[$0.id] != $0.text }) { self.publish(.failed(.failed)) }
                else { self.translateVisibleParagraphs(in: view) }
            } catch {
                guard let self, self.token == token, !Task.isCancelled else { return }
                self.clearTask()
                if let view, self.viewport != viewport { self.translateVisibleParagraphs(in: view) }
                else { self.publish(.failed(ReaderTranslationProblem(error))) }
            }
        }
    }

    private func render(_ translation: String, for paragraph: Paragraph, token: String, in view: WKWebView) async {
        guard self.token == token, !Task.isCancelled else { return }
        let applied = try? await view.callAsyncJavaScript("return globalThis.weiBeiReaderTranslation?.render(token, updates) ?? [];",
            arguments: ["token": token, "updates": [["id": paragraph.id, "source": paragraph.text, "translation": translation]]], in: nil, contentWorld: Self.world)
        guard self.token == token, !Task.isCancelled, (applied as? [Int]) == [paragraph.id] else { return }
        rendered[paragraph.id] = paragraph.text
        translateVisibleParagraphs(in: view)
    }

    private func publish(_ status: ReaderTranslationStatus) {
        guard self.status != status else { return }
        self.status = status
        let token = self.token
        DispatchQueue.main.async { [weak self] in if let self, self.token == token, self.status == status { self.onStatus(status) } }
    }

    // Shadow DOM keeps translated text out of source search and selection ranges.
    static let startScript = #"""
    globalThis.weiBeiReaderTranslation?.stop();
    const trSel = '[data-weibei-reader-translation]', slideSel = '[data-slide-index]', office = rootSelector === '#office-document';
    const blocks = 'p,h1,h2,h3,h4,h5,h6,li,dt,dd,figcaption,blockquote,td,th,caption' + (office ? ',' + slideSel : rootSelector === 'body' ? ',div,main,article,section' : '');
    const excluded = 'nav,footer,aside:not(.office-note),pre,code,form,[hidden],[aria-hidden="true"],[role="status"],[role="alert"],[data-weibei-annotation-ui]';
    const ids = new WeakMap(), slideText = new WeakMap(), translations = new Map(), hosts = new WeakSet(), elements = new Map(), observed = new Set(), intersecting = new Set();
    let nextID = 0, lastReport, timer, needsRefresh = true;
    const nestedList = el => el.matches('li') ? el.querySelector(':scope > ul, :scope > ol') : null, isSlide = el => office && el.matches(slideSel);
    const textOf = el => {
      if (isSlide(el)) { const s = el.firstElementChild?.querySelector('[data-weibei-location$=".xml"]'); if (s) slideText.set(el, s.innerText.trim()); return slideText.get(el) || ''; }
      return nestedList(el) ? Array.from(el.childNodes).map(n => n.nodeType === Node.TEXT_NODE ? n.textContent : (n instanceof HTMLElement && !n.matches('ul,ol,' + trSel) ? n.innerText : '')).join('').trim() : (el.innerText?.trim() || '');
    };
    const isParagraph = el => !el.closest(excluded) && (isSlide(el) || (!(office && el.closest(slideSel) && !el.closest('.office-note-body')) && (!nestedList(el) ? !el.querySelector(blocks) : !Array.from(el.children).some(c => !c.matches('ul,ol') && (c.matches(blocks) || c.querySelector(blocks))))));
    const sourceBlocks = () => {
      const root = document.querySelector(rootSelector); if (!root) return [];
      const ps = Array.from(root.querySelectorAll(blocks)).filter(isParagraph);
      return (!ps.length && root.matches('body') && !root.querySelector(excluded)) ? [root] : ps;
    };
    const approvedSource = snapshotImportedHTML ? new WeakMap(sourceBlocks().map(el => [el, textOf(el)])) : null;
    const assignID = el => { const id = ++nextID; ids.set(el, id); elements.set(id, el); }, removeTr = el => { translations.get(el)?.host.remove(); translations.delete(el); };
    const invalidate = el => { const e = translations.get(el); if (!e || (e.host.isConnected && textOf(el) === e.source)) return; removeTr(el); elements.delete(ids.get(el)); assignID(el); };
    const schedule = () => { if (!timer) timer = setTimeout(report, 140); };
    const intersection = new IntersectionObserver(entries => { for (const e of entries) e.isIntersecting ? intersecting.add(e.target) : intersecting.delete(e.target); schedule(); });
    const refresh = () => {
      const leaves = new Set(sourceBlocks().filter(el => !approvedSource || approvedSource.has(el)));
      for (const el of observed) if (!leaves.has(el)) { intersection.unobserve(el); intersecting.delete(el); observed.delete(el); elements.delete(ids.get(el)); removeTr(el); }
      for (const el of leaves) if (!observed.has(el)) { assignID(el); observed.add(el); intersection.observe(el); }
      needsRefresh = false;
    };
    function report() {
      timer = undefined; if (needsRefresh) refresh();
      const paragraphs = Array.from(intersecting).filter(el => {
        if (!el.isConnected || el.closest(excluded)) return false;
        const r = el.getBoundingClientRect(), bottom = nestedList(el)?.getBoundingClientRect().top ?? r.bottom, cs = getComputedStyle(el);
        return bottom > 0 && r.top < innerHeight && r.right > 0 && r.left < innerWidth && r.height > 0 && r.width > 0 && cs.visibility === 'visible' && cs.opacity !== '0';
      }).sort((a, b) => a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1)
        .map(el => ({ id: ids.get(el), text: textOf(el) }))
        .filter(p => (!approvedSource || approvedSource.get(elements.get(p.id)) === p.text) && /\p{L}/u.test(p.text));
      const sig = JSON.stringify(paragraphs); if (sig === lastReport) return;
      lastReport = sig; window.webkit.messageHandlers.readerTranslationViewport.postMessage({ token, paragraphs });
    }
    const changes = new MutationObserver(records => {
      let changed = false;
      for (const r of records) {
        if (r.type === 'childList' && !r.removedNodes.length && r.addedNodes.length && Array.from(r.addedNodes).every(n => hosts.has(n))) continue;
        changed = true;
        invalidate((r.target.nodeType === Node.ELEMENT_NODE ? r.target : r.target.parentElement)?.closest(blocks));
        for (const rem of r.removedNodes) if (hosts.has(rem)) for (const [orig, e] of translations) if (e.host === rem) invalidate(orig);
      }
      if (changed) { needsRefresh = true; schedule(); }
    });
    changes.observe(document.body, { childList: true, characterData: true, subtree: true, attributes: true, attributeFilter: ['class', 'hidden', 'aria-hidden', 'style'] });
    document.addEventListener('scroll', schedule, { capture: true, passive: true });
    globalThis.weiBeiReaderTranslation = {
      stop(expected) {
        if (expected && expected !== token) return;
        clearTimeout(timer); changes.disconnect(); intersection.disconnect(); document.removeEventListener('scroll', schedule, true);
        for (const e of translations.values()) e.host.remove();
        translations.clear(); delete globalThis.weiBeiReaderTranslation;
      },
      render(expected, updates) {
        const applied = []; if (expected !== token) return applied;
        for (const { id, source, translation } of updates) {
          const el = elements.get(id); if (!el?.isConnected || textOf(el) !== source) continue;
          removeTr(el);
          const host = document.createElement('span'); host.setAttribute('data-weibei-reader-translation', ''); hosts.add(host); host.contentEditable = 'false';
          Object.assign(host.style, { color: 'inherit', opacity: '.8', fontSize: '.93em', fontWeight: 'normal', lineHeight: '1.6', marginBlock: '.35em .55em', whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' });
          host.style.setProperty('display', 'block', 'important'); host.attachShadow({ mode: 'closed' }).append(document.createTextNode(translation));
          translations.set(el, { source, host });
          if (isSlide(el)) { host.style.contain = 'inline-size'; host.style.paddingInline = 'min(4vw, 24px)'; el.append(host); }
          else if (el.matches('li,td,th,caption,body')) el.insertBefore(host, nestedList(el));
          else el.after(host);
          applied.push(id);
        }
        return applied;
      }
    };
    refresh(); schedule();
    """#
}
