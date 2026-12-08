import Foundation
import WeiBeiCore

/// Shared text-anchor JSON dictionary for both ask and remark marks.
func selectionTextAnchorJSON(_ anchor: SelectionTextAnchor) -> [String: Any] {
    (["startOffset": anchor.startOffset, "endOffset": anchor.endOffset, "location": anchor.location, "revision": anchor.revision, "sourceOrder": anchor.sourceOrder] as [String: Any?]).compactMapValues { $0 }
}

/// 记过标记 JSON：`[{id, text}]`（与 selectionAskMarksJSON 同构，排序稳定防 WebKit IPC 抖动）。
func selectionRemarkMarksJSON(_ records: [SelectionRemarkRecord], activeID: UUID? = nil, revealRequest: ExcerptRevealRequest? = nil) -> String {
    let marks: [[String: Any]] = records.map { record in
        ([
            "id": record.id.uuidString, "text": record.selectionText, "active": record.id == activeID,
            "reveal": revealRequest?.recordID == record.id ? revealRequest?.id.uuidString : nil,
            "anchor": record.documentAnchor?.text.map(selectionTextAnchorJSON),
        ] as [String: Any?]).compactMapValues { $0 }
    }
    return (try? JSONSerialization.data(withJSONObject: marks, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
}

extension WebReaderRepresentable {
    /// HTML 材料阅读器的记过标记：整句高亮并在行右缘显示圆点，点击回传 remarkMark。
    static let readerRemarkMarksScript = """
    (() => {
      if (window.WeiBeiRemarkMarks) return;
      const style = document.createElement("style");
      style.textContent = `
        .weibei-remark-mark { cursor: pointer; border-radius: 2px; transition: background-color \(WeiBeiMotionTokens.durationControl)s \(WeiBeiMotionTokens.easeOut.cssTiming); }
        .weibei-remark-mark:hover, .weibei-remark-mark.weibei-remark-hover, .weibei-remark-mark.weibei-remark-active { background-color: color-mix(in srgb, var(--weibei-note-accent) 14%, transparent); }
        .weibei-remark-dot { position: absolute; width: 24px; height: 24px; margin-left: 5px; border-radius: 50%; background: radial-gradient(circle, var(--weibei-note-accent) 4.5px, transparent 5px); cursor: pointer; z-index: 3; }
      `;
      document.documentElement.appendChild(style);

      const clearDots = () => document.querySelectorAll(".weibei-remark-dot").forEach((dot) => dot.remove());
      const postRemark = (recordId, ev) => {
        const handler = window.webkit?.messageHandlers?.remarkMark;
        if (!handler) return;
        const loadToken = document.querySelector('meta[name="weibei-reader-load-token"]')?.content || document.body?.dataset.weibeiReaderLoadToken || "";
        handler.postMessage({ recordId, loadToken, rect: { x: ev.clientX, y: ev.clientY } });
      };

      const placeDots = () => {
        clearDots();
        const placedByLine = new Map(), allMarks = Array.from(document.querySelectorAll(".weibei-remark-mark"));
        document.querySelectorAll(".weibei-remark-end").forEach((span) => {
          const recordId = span.dataset.recordId || "", rects = recordId ? span.getClientRects() : null;
          const host = rects?.length ? (span.closest("p, div, li, blockquote, td, section, article") || span.parentElement) : null;
          if (!host) return;
          const last = rects[rects.length - 1], lineKey = Math.round(last.top / 4), slot = placedByLine.get(lineKey) || 0;
          placedByLine.set(lineKey, slot + 1);
          const dot = Object.assign(document.createElement("span"), { className: "weibei-remark-dot" });
          Object.assign(dot.dataset, { weibeiAnnotationUi: "true", recordId });
          Object.assign(dot.style, { top: `${last.top - host.getBoundingClientRect().top + (last.height - 24) / 2}px`, right: `${slot * 24}px` });
          if (getComputedStyle(host).position === "static") host.style.position = "relative";
          host.appendChild(dot);
          const fragments = allMarks.filter((el) => el.dataset.recordId === recordId);
          dot.onmouseenter = () => fragments.forEach((el) => el.classList.add("weibei-remark-hover"));
          dot.onmouseleave = () => fragments.forEach((el) => el.classList.remove("weibei-remark-hover"));
          dot.onclick = (ev) => { ev.preventDefault(); ev.stopPropagation(); postRemark(recordId, ev); };
        });
      };

      let placementFrame = 0;
      const scheduleDots = () => { cancelAnimationFrame(placementFrame); placementFrame = requestAnimationFrame(placeDots); };
      window.addEventListener("resize", scheduleDots);
      document.fonts?.ready.then(scheduleDots);

      window.WeiBeiRemarkMarks = {
        apply(marks) {
          try {
            clearDots();
            WeiBeiSelection.applyDOMSelectionMarks(document.body, marks, "weibei-remark-mark", "data-record-id");
            document.querySelectorAll(".weibei-remark-mark").forEach((el) => {
              el.onclick = (ev) => {
                if (window.getSelection()?.toString().trim()) return;
                ev.preventDefault();
                ev.stopPropagation();
                postRemark(el.dataset.recordId || "", ev);
              };
            });
            requestAnimationFrame(placeDots);
            setTimeout(placeDots, 350);
          } catch {}
        }
      };
    })();
    """
}
