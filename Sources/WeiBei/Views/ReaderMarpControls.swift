import Foundation

/// Owns the reader chrome while Marp keeps navigation, fragments and keyboard handling.
enum ReaderMarpControls {
    static let styleScript = #"""
    (() => {
      document.documentElement.appendChild(Object.assign(document.createElement('style'), {
        id: 'weibei-marp-controls-style',
        textContent: `
          body:has(svg[data-marpit-svg]) .bespoke-marp-osc { visibility: hidden !important; }
          body .weibei-slide-controls { position: fixed; inset: auto 12px 12px auto; z-index: 2147483000; display: flex; align-items: center; gap: 6px; box-sizing: border-box; margin: 0; padding: 3px; border-radius: 8px; border: 1px solid color-mix(in srgb, var(--weibei-note-ink) 16%, transparent); background: color-mix(in srgb, var(--weibei-note-fill) 86%, transparent) !important; color: var(--weibei-note-ink) !important; box-shadow: 0 3px 7px color-mix(in srgb, var(--weibei-note-ink) 5%, transparent); backdrop-filter: blur(14px); -webkit-backdrop-filter: blur(14px); font: 500 12px/1 -apple-system, BlinkMacSystemFont, sans-serif; user-select: none; -webkit-user-select: none; cursor: default; }
          body .weibei-slide-controls > button { appearance: none; -webkit-appearance: none; display: grid; place-items: center; flex: 0 0 26px; width: 26px; height: 26px; box-sizing: border-box; padding: 0; margin: 0; border: 1px solid transparent; border-radius: 6px; background: transparent !important; color: var(--weibei-note-ink) !important; cursor: pointer; opacity: .8; }
          body .weibei-slide-controls > button:hover:enabled { opacity: 1; background: color-mix(in srgb, var(--weibei-note-ink) 7%, transparent) !important; border-color: color-mix(in srgb, var(--weibei-note-ink) 14%, transparent); box-shadow: inset 0 1px 0 #ffffff12, 0 1px 2px #00000012; }
          body .weibei-slide-controls > button:active:enabled { background: color-mix(in srgb, var(--weibei-note-ink) 12%, transparent) !important; box-shadow: inset 0 1px 2px #00000018; }
          body .weibei-slide-controls > button:focus-visible { outline: 2px solid var(--weibei-note-accent); outline-offset: 2px; opacity: 1; }
          body .weibei-slide-controls > button:disabled { opacity: .28; cursor: not-allowed; }
          body .weibei-slide-controls > button > svg { width: 13px; height: 13px; fill: none; stroke: currentColor; stroke-width: 1.6; stroke-linecap: round; stroke-linejoin: round; pointer-events: none; }
          body .weibei-slide-controls > span { min-width: 50px; text-align: center; white-space: nowrap; font: 500 12px/26px ui-monospace, monospace; font-variant-numeric: tabular-nums; color: var(--weibei-note-muted) !important; }
        `
      }));
    })();
    """#

    static func script(isEnglish: Bool) -> String {
        #"""
        (() => {
          if (window.WeiBeiMarpControls) { window.WeiBeiMarpControls.setLanguage('\#(isEnglish ? "english" : "chinese")'); return; }
          let english = \#(isEnglish);
          const controls = new Set(), osc = (el, k) => el.querySelector(`[data-bespoke-marp-osc="${k}"]`);
          const refresh = c => {
            c.removeAttribute('aria-hidden'); c.removeAttribute('inert');
            c.setAttribute('aria-label', english ? 'Slide navigation' : '课件翻页');
            for (const [dir, zh, en] of [['prev', '上一页', 'Previous page'], ['next', '下一页', 'Next page']]) {
              const b = osc(c, dir), l = english ? en : zh; b.setAttribute('aria-label', l); b.title = l;
            }
            const page = osc(c, 'page'), m = page.textContent.trim().match(/^(?:Page (\d+) of (\d+)|(\d+)\s*\/\s*(\d+))$/);
            if (!m) return;
            const cur = m[1] || m[3], total = m[2] || m[4], text = `${cur} / ${total}`;
            if (page.textContent !== text) page.textContent = text;
            page.setAttribute('aria-label', english ? `Page ${cur} of ${total}` : `第 ${cur} 页，共 ${total} 页`);
          };
          const install = c => {
            const prev = c.querySelector('button[data-bespoke-marp-osc="prev"]'), next = c.querySelector('button[data-bespoke-marp-osc="next"]'), page = osc(c, 'page');
            if (!prev || !next || !page) return;
            c.replaceChildren(prev, page, next); c.classList.replace('bespoke-marp-osc', 'weibei-slide-controls');
            c.setAttribute('data-weibei-annotation-ui', ''); c.setAttribute('role', 'group');
            for (const [b, d] of [[prev, 'm10 3-5 5 5 5'], [next, 'm6 3 5 5-5 5']]) {
              b.type = 'button'; b.removeAttribute('tabindex');
              b.innerHTML = `<svg viewBox="0 0 16 16" aria-hidden="true"><path d="${d}"/></svg>`;
            }
            page.setAttribute('aria-live', 'polite'); page.setAttribute('aria-atomic', 'true');
            controls.add(c);
            new MutationObserver(() => refresh(c)).observe(c, { childList: true, subtree: true, characterData: true, attributes: true, attributeFilter: ['aria-hidden', 'inert'] });
            refresh(c);
          };
          const scan = () => { if (document.querySelector('svg[data-marpit-svg]')) document.querySelectorAll('.bespoke-marp-osc').forEach(install); };
          window.WeiBeiMarpControls = { setLanguage(lang) { english = lang === 'english'; controls.forEach(refresh); } };
          scan();
          new MutationObserver(rs => {
            if (rs.some(r => Array.from(r.addedNodes).some(n => n.nodeType === 1 && (n.matches('.bespoke-marp-osc') || n.querySelector('.bespoke-marp-osc'))))) scan();
          }).observe(document.documentElement, { childList: true, subtree: true });
        })();
        """#
    }
}
