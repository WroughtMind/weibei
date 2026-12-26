import UIKit
import ImageIO
import Litext
import MarkdownView

@MainActor
final class LabImages {
    static let shared = LabImages(), didLoad = Notification.Name("org.weibei.CatalystChatLab.imageLoaded")
    private let images = NSCache<NSString, UIImage>(), errors = NSCache<NSString, NSString>(), loader: MarkdownImageSchemeHandler
    private var loading: Set<String> = []

    init(loader: MarkdownImageSchemeHandler? = nil) {
        self.loader = loader ?? MarkdownImageSchemeHandler()
        (images.totalCostLimit, errors.countLimit) = (32 * 1024 * 1024, 128)
    }
    isolated deinit { loader.invalidate() }
    func image(for source: String) -> UIImage? { images.object(forKey: source as NSString) }
    func error(for source: String) -> String? { errors.object(forKey: source as NSString).map(String.init) }
    func remove(_ source: String) {
        images.removeObject(forKey: source as NSString)
        errors.removeObject(forKey: source as NSString)
    }

    func load(_ source: String) {
        guard image(for: source) == nil, error(for: source) == nil, loading.insert(source).inserted else { return }
        let loader = self.loader
        Task {
            do {
                guard let data = await withCheckedContinuation({ c in loader.loadImage(source: source) { c.resume(returning: $0) } }) else { throw CocoaError(.fileReadUnknown) }
                let img = try await Task.detached(priority: .utility) { () throws -> CGImage in
                    let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1600,
                                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
                    guard let src = CGImageSourceCreateWithData(data as CFData, nil), let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts) else { throw CocoaError(.fileReadCorruptFile) }
                    return cg
                }.value
                images.setObject(UIImage(cgImage: img), forKey: source as NSString, cost: img.bytesPerRow * img.height)
            } catch { errors.setObject(error.localizedDescription as NSString, forKey: source as NSString) }
            loading.remove(source)
            NotificationCenter.default.post(name: Self.didLoad, object: self, userInfo: ["source": source])
        }
    }
}

class SourceCitationMarkdownView: MarkdownTextView {
    override func setContentImmediately(_ content: MarkdownContent) {
        super.setContentImmediately(content)
        applySourceCitations()
    }
    func applySourceCitations() { SourceCitationPresentation.apply(to: self, fontSize: theme.fonts.body.pointSize) }
    override func layoutSubviews() {
        super.layoutSubviews()
        applySourceCitations()
    }
}

final class ImageMarkdownView: SourceCitationMarkdownView {
    private static let inlineRegex = try! NSRegularExpression(pattern: "\u{E000}IMAGE:([^\u{E001}]+)\u{E001}|\\[\\[([^\\]]+)\\]\\]")
    var widthSensitive = false
    var images = LabImages.shared { didSet { if oldValue !== images { refreshDecoration() } } }
    var contentWidth: CGFloat = 680 { didSet { if widthSensitive && contentWidth != oldValue { refreshDecoration() } } }
    private func refreshDecoration() {
        invalidateInlineDecoration()
        applySourceCitations()
    }

    override func decorate(inlineText text: NSAttributedString, theme: MarkdownTheme) -> NSAttributedString {
        if text.length == 1, let image = text.attribute(.init("weibeiMathImage"), at: 0, effectiveRange: nil) as? UIImage,
           image.size.width > contentWidth, contentWidth > 0,
           let holder = text.attribute(.litextAttachment, at: 0, effectiveRange: nil) as? TextLabel.Attachment {
            let scroll = UIScrollView(), formula = UIImageView(image: image)
            formula.tintColor = theme.colors.body
            formula.frame = CGRect(origin: .zero, size: image.size)
            scroll.showsHorizontalScrollIndicator = false
            scroll.showsVerticalScrollIndicator = false
            scroll.addSubview(formula)
            scroll.contentSize = image.size
            scroll.accessibilityLabel = holder.attributedStringRepresentation().string
            scroll.accessibilityHint = CatalystInterfaceCopy.text("左右滚动查看完整公式", "Scroll horizontally to read the full formula")
            holder.size = CGSize(width: contentWidth, height: ceil(image.size.height) + HorizontalScrollBar.thickness)
            scroll.frame.size = holder.size
            holder.view = scroll
            let run = NSMutableAttributedString(attributedString: holder.attributedString())
            run.addAttribute(.init("mathLatexContent"), value: holder.attributedStringRepresentation().string,
                             range: NSRange(location: 0, length: run.length))
            return run
        }
        let raw = text.string, matches = Self.inlineRegex.matches(in: raw, range: NSRange(location: 0, length: text.length))
        guard !matches.isEmpty else { return text }
        let ns = raw as NSString, result = NSMutableAttributedString()
        var cursor = 0
        for m in matches {
            result.append(text.attributedSubstring(from: NSRange(location: cursor, length: m.range.location - cursor)))
            if m.range(at: 1).location != NSNotFound {
                result.append(imageAttachment(source: ns.substring(with: m.range(at: 1))))
            } else {
                let title = ns.substring(with: m.range(at: 2)), enc = title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
                result.append(NSAttributedString(string: title, attributes: [.font: theme.fonts.body, .foregroundColor: theme.colors.highlight, .link: URL(string: "weibei-note:" + enc)!]))
            }
            cursor = NSMaxRange(m.range)
        }
        result.append(text.attributedSubstring(from: NSRange(location: cursor, length: text.length - cursor)))
        return result
    }

    private func imageAttachment(source: String) -> NSAttributedString {
        let holder = ImageAttachment(source: source), container = UIView(), child: UIView
        if let image = images.image(for: source) {
            let w = min(contentWidth, image.size.width)
            holder.size = CGSize(width: w, height: w * image.size.height / image.size.width)
            let v = UIImageView(image: image)
            (v.contentMode, v.isAccessibilityElement, v.accessibilityLabel) = (.scaleAspectFit, true, CatalystInterfaceCopy.text("图片：", "Image: ") + source)
            child = v
        } else {
            holder.size = CGSize(width: min(contentWidth, 500), height: 96)
            let s = UILabel()
            (s.numberOfLines, s.font, s.textColor) = (0, .systemFont(ofSize: 14), .secondaryLabel)
            s.text = images.error(for: source).map { CatalystInterfaceCopy.text("图片读取失败：", "Could not read the image: ") + $0 } ?? CatalystInterfaceCopy.text("图片准备中…", "Preparing the image…")
            child = s
            images.load(source)
        }
        (child.frame, container.frame.size, holder.view) = (CGRect(origin: .zero, size: holder.size), holder.size, container)
        container.addSubview(child)
        return holder.attributedString()
    }
}

private final class ImageAttachment: TextLabel.Attachment {
    let source: String
    init(source: String) {
        self.source = source
        super.init()
    }
    override func attributedStringRepresentation() -> NSAttributedString { NSAttributedString(string: "[图片：\(source)]") }
}
