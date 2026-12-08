import CryptoKit
import Foundation
import libxml2

/// A portable HTML copy: local dependencies travel inside the document as data URLs.
public enum HTMLResourceImport {
    public static let missingResourcesMetaName = "weibei-import-missing-resources"

    public static func dataIfHTML(at url: URL) throws -> Data? {
        guard ["html", "htm"].contains(url.pathExtension.lowercased()) else { return nil }
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        guard let path = realpath(url.path, nil) else { throw CocoaError(.fileReadUnknown) }
        defer { free(path) }
        return Collector().html(data, at: URL(fileURLWithPath: String(cString: path)), depth: 0)
    }

    private final class Collector {
        static let mediaMIMEs = [
            "png": "image/png", "apng": "image/apng", "jpg": "image/jpeg", "jpeg": "image/jpeg",
            "gif": "image/gif", "svg": "image/svg+xml", "webp": "image/webp", "avif": "image/avif",
            "ico": "image/x-icon", "bmp": "image/bmp", "tif": "image/tiff", "tiff": "image/tiff",
            "heic": "image/heic", "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf",
            "otf": "font/otf", "ttc": "font/collection", "mp3": "audio/mpeg", "wav": "audio/wav",
            "m4a": "audio/mp4", "ogg": "audio/ogg", "mp4": "video/mp4", "webm": "video/webm",
            "mov": "video/quicktime", "vtt": "text/vtt",
        ]
        static let cssRegex = try! NSRegularExpression(pattern: #"/\*[\s\S]*?\*/|@import\s+(["'])(.*?)\1|url\(\s*(?:"((?:\\.|[^"\\])*)"|'((?:\\.|[^'\\])*)'|((?:\\.|[^)\\])*))\s*\)|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#, options: [.caseInsensitive])
        static let cssUnescapeRegex = try! NSRegularExpression(pattern: #"\\([0-9a-fA-F]{1,6})[\t\n\r\f ]?|\\([^\r\n])|\\\r?\n"#)
        static let jsRegex = try! NSRegularExpression(pattern: #"/\*[\s\S]*?\*/|//[^\r\n]*|\b(?:import|export)\s*(?:[^;"']*?\bfrom\s*)?(["'])([^"']+)\1|\bimport\s*\(\s*(["'])([^"']+)\3\s*\)|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`"#)
        static let tagRewrites: [String: [(String, String)]] = [
            "script": [("src", "script")], "iframe": [("src", "html")], "img": [("src", "image")], "input": [("src", "image")],
            "image": [("href", "image"), ("xlink:href", "image")], "use": [("href", "image"), ("xlink:href", "image")],
            "audio": [("src", "media"), ("poster", "image")], "video": [("src", "media"), ("poster", "image")],
            "source": [("src", "media"), ("poster", "image")], "track": [("src", "media"), ("poster", "image")],
        ]
        var cached: [URL: (url: String, hashes: [String])] = [:], reading = Set<URL>(), missing = Set<String>()
        var totalBytes = 0, embeddedBytes = 0
        let resourceLimit = 32 * 1024 * 1024, documentLimit = 128 * 1024 * 1024

        func html(_ data: Data, at source: URL, depth: Int) -> Data {
            let opts = Int32(HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue)
            guard data.count <= Int(Int32.max), let doc = data.withUnsafeBytes({
                htmlReadMemory($0.baseAddress?.assumingMemoryBound(to: CChar.self), Int32($0.count), nil, String(data: data, encoding: .utf8) == nil ? nil : "utf-8", opts)
            }) else { return data }
            defer { xmlFreeDoc(doc) }
            let root = xmlDocGetRootElement(doc)
            var nodes: [xmlNodePtr] = [], changed = false
            func collect(_ first: xmlNodePtr?) {
                for n in sequence(first: first, next: { $0?.pointee.next }).compactMap({ $0 }) {
                    if n.pointee.type == XML_ELEMENT_NODE { nodes.append(n) }
                    collect(n.pointee.children)
                }
            }
            collect(root)
            let base = nodes.lazy.filter { self.name($0) == "base" }.compactMap { self.attr($0, "href") }.first.flatMap { URL(string: $0, relativeTo: source)?.absoluteURL } ?? source
            for node in nodes {
                let tag = name(node)
                if tag == "meta", attr(node, "name") == HTMLResourceImport.missingResourcesMetaName,
                   let content = attr(node, "content"), let prev = try? JSONDecoder().decode([String].self, from: Data(content.utf8)) {
                    missing.formUnion(prev)
                    continue
                }
                func rewriteAttr(_ key: String, transform: (String) -> String) {
                    guard let old = attr(node, key) else { return }
                    let value = transform(old)
                    if value != old {
                        xmlSetProp(node, key, value)
                        changed = true
                    }
                }
                let rel = tag == "link" ? (attr(node, "rel")?.lowercased().split(separator: " ") ?? []) : []
                let rewrites = tag == "link" ? (rel.contains("stylesheet") ? [("href", "css")] : (rel.contains("icon") ? [("href", "image")] : [])) : (Self.tagRewrites[tag] ?? [])
                for (key, kind) in rewrites {
                    let integrity = attr(node, "integrity")
                    rewriteAttr(key) { old in
                        let value = resource(old, relativeTo: base, kind: kind, depth: depth, integrity: integrity)
                        if value != old, integrity != nil, value.hasPrefix("data:"), let comma = value.firstIndex(of: ","),
                           let bytes = Data(base64Encoded: String(value[value.index(after: comma)...].prefix { $0 != "#" })) {
                            xmlSetProp(node, "integrity", "sha256-" + Data(SHA256.hash(data: bytes)).base64EncodedString())
                        }
                        return value
                    }
                }
                if tag == "img" || tag == "source" { rewriteAttr("srcset") { srcset($0, relativeTo: base, depth: depth) } }
                rewriteAttr("style") { css($0, relativeTo: base, depth: depth) }
                if tag == "style" || (tag == "script" && attr(node, "type")?.lowercased() == "module" && attr(node, "src") == nil), let ptr = xmlNodeGetContent(node) {
                    let old = String(cString: ptr)
                    xmlFree(ptr)
                    let value = tag == "style" ? css(old, relativeTo: base, depth: depth) : javaScript(old, relativeTo: base, depth: depth)
                    if value != old {
                        xmlNodeSetContent(node, value)
                        changed = true
                    }
                }
            }
            guard changed || !missing.isEmpty else { return data }
            if !missing.isEmpty, let root {
                let head = nodes.first { name($0) == "head" } ?? {
                    let h = xmlNewNode(nil, "head")!
                    _ = root.pointee.children.map { xmlAddPrevSibling($0, h) } ?? xmlAddChild(root, h)
                    return h
                }()
                let meta = nodes.first { name($0) == "meta" && attr($0, "name") == HTMLResourceImport.missingResourcesMetaName } ?? xmlNewChild(head, nil, "meta", nil)!
                xmlSetProp(meta, "name", HTMLResourceImport.missingResourcesMetaName)
                xmlSetProp(meta, "content", String(decoding: try! JSONEncoder().encode(missing.sorted()), as: UTF8.self))
            }
            var output: UnsafeMutablePointer<xmlChar>?, length: Int32 = 0
            htmlDocDumpMemoryFormat(doc, &output, &length, 0)
            guard let output, length > 0 else { return data }
            defer { xmlFree(output) }
            return Data(bytes: output, count: Int(length))
        }

        func resource(_ reference: String, relativeTo base: URL, kind: String, depth: Int, integrity: String? = nil) -> String {
            let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), let resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL else { return reference }
            guard resolved.isFileURL else { return (resolved.scheme == "http" || resolved.scheme == "https") ? resolved.absoluteString : reference }
            let url = URL(fileURLWithPath: resolved.standardized.path), fragment = resolved.fragment.map { "#" + $0 } ?? ""
            func unavailable() -> String {
                missing.insert(url.lastPathComponent)
                return reference
            }
            func include(_ value: String) -> String {
                guard embeddedBytes + value.utf8.count <= documentLimit else { return unavailable() }
                embeddedBytes += value.utf8.count
                return value + fragment
            }
            guard depth < 24, !reading.contains(url), resolved.host == nil || resolved.host == "" || resolved.host == "localhost",
                  !url.pathComponents.contains(where: { $0.hasPrefix(".") }), allowed(url, kind: kind) else { return unavailable() }
            if let value = cached[url] { return accepts(integrity, hashes: value.hashes) ? include(value.url) : unavailable() }
            reading.insert(url)
            defer { reading.remove(url) }
            do {
                var data = try readRegularFile(url)
                let hashes = [("sha512", Data(SHA512.hash(data: data))), ("sha384", Data(SHA384.hash(data: data))), ("sha256", Data(SHA256.hash(data: data)))]
                    .map { "\($0.0)-\($0.1.base64EncodedString())" }
                guard accepts(integrity, hashes: hashes) else { return unavailable() }
                totalBytes += data.count
                guard totalBytes <= documentLimit else { return unavailable() }
                let ext = url.pathExtension.lowercased(), isCSS = kind == "css" || ext == "css", isJS = kind == "script" || ext == "js" || ext == "mjs"
                let mime: String
                if isCSS || isJS {
                    guard let text = String(data: data, encoding: .utf8) else { return unavailable() }
                    data = Data((isCSS ? css(text, relativeTo: url, depth: depth + 1) : javaScript(text, relativeTo: url, depth: depth + 1)).utf8)
                    mime = isCSS ? "text/css;charset=utf-8" : "text/javascript;charset=utf-8"
                } else if kind == "html" { (data, mime) = (html(data, at: url, depth: depth + 1), "text/html") }
                else { mime = Self.mediaMIMEs[ext] ?? "application/octet-stream" }
                let value = "data:\(mime);base64,\(data.base64EncodedString())"
                cached[url] = (value, hashes)
                return include(value)
            } catch { return unavailable() }
        }

        func accepts(_ integrity: String?, hashes: [String]) -> Bool {
            guard let integrity else { return true }
            let tokens = integrity.split(whereSeparator: \.isWhitespace).map { String($0.prefix { $0 != "?" }) }
            for hash in hashes where tokens.contains(where: { $0.hasPrefix(hash.prefix { $0 != "-" } + "-") }) { return tokens.contains(hash) }
            return true
        }
        func allowed(_ url: URL, kind: String) -> Bool {
            let ext = url.pathExtension.lowercased()
            return switch kind {
            case "css": ext == "css"
            case "script": ext == "js" || ext == "mjs"
            case "html": ext == "html" || ext == "htm"
            default: (kind == "asset" && ext == "css") || Self.mediaMIMEs[ext].map { $0.hasPrefix("image/") || (kind == "asset" && $0.hasPrefix("font/")) || kind == "media" } == true
            }
        }

        func readRegularFile(_ url: URL) throws -> Data {
            var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
            defer { close(fd) }
            let parts = url.pathComponents.dropFirst()
            for (idx, part) in parts.enumerated() {
                let next = openat(fd, part, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (idx == parts.count - 1 ? 0 : O_DIRECTORY))
                guard next >= 0 else { throw CocoaError(.fileReadNoPermission) }
                close(fd)
                fd = next
            }
            var info = stat(), after = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= resourceLimit else { throw CocoaError(.fileReadUnknown) }
            let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: resourceLimit + 1) ?? Data()
            guard data.count <= resourceLimit, data.count == info.st_size, fstat(fd, &after) == 0, after.st_size == info.st_size,
                  after.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec, after.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec else { throw CocoaError(.fileReadUnknown) }
            return data
        }

        func css(_ text: String, relativeTo base: URL, depth: Int) -> String {
            replacing(text, regex: Self.cssRegex) { match, src in
                guard let cap = (2...5).first(where: { match.range(at: $0).location != NSNotFound }) else { return nil }
                let ref = replacing(src.substring(with: match.range(at: cap)).trimmingCharacters(in: .whitespacesAndNewlines), regex: Self.cssUnescapeRegex) { m, s in
                    if m.range(at: 1).location != NSNotFound, let n = UInt32(s.substring(with: m.range(at: 1)), radix: 16), let sc = UnicodeScalar(n) { return String(sc) }
                    return m.range(at: 2).location == NSNotFound ? "" : s.substring(with: m.range(at: 2))
                }
                let val = resource(ref, relativeTo: base, kind: cap == 2 ? "css" : "asset", depth: depth)
                return val == ref ? nil : (cap == 2 ? "@import url(\"\(val)\")" : "url(\"\(val)\")")
            }
        }
        func javaScript(_ text: String, relativeTo base: URL, depth: Int) -> String {
            replacing(text, regex: Self.jsRegex) { match, src in
                guard let cap = [2, 4].first(where: { match.range(at: $0).location != NSNotFound }) else { return nil }
                let raw = src.substring(with: match.range(at: cap)), r = match.range(at: cap)
                guard raw.hasPrefix(".") || raw.hasPrefix("/") || raw.hasPrefix("file:") else { return nil }
                return (src.substring(with: match.range) as NSString).replacingCharacters(in: NSRange(location: r.location - match.range.location, length: r.length), with: resource(raw, relativeTo: base, kind: "script", depth: depth))
            }
        }
        func srcset(_ text: String, relativeTo base: URL, depth: Int) -> String {
            var i = text.startIndex, result = text, edits: [(Range<String.Index>, String)] = []
            while i < text.endIndex {
                while i < text.endIndex, text[i].isWhitespace || text[i] == "," { i = text.index(after: i) }
                let start = i
                while i < text.endIndex, !text[i].isWhitespace { i = text.index(after: i) }
                var end = i
                while end > start, text[text.index(before: end)] == "," { end = text.index(before: end) }
                if end > start { edits.append((start..<end, resource(String(text[start..<end]), relativeTo: base, kind: "image", depth: depth))) }
                if end == i {
                    var parens = 0
                    while i < text.endIndex {
                        let ch = text[i]
                        i = text.index(after: i)
                        if ch == "(" { parens += 1 } else if ch == ")" { parens = max(0, parens - 1) } else if ch == ",", parens == 0 { break }
                    }
                }
            }
            for (range, replacement) in edits.reversed() { result.replaceSubrange(range, with: replacement) }
            return result
        }
        func replacing(_ value: String, regex: NSRegularExpression, transform: (NSTextCheckingResult, NSString) -> String?) -> String {
            let src = value as NSString, out = NSMutableString(string: value)
            for m in regex.matches(in: value, range: NSRange(location: 0, length: src.length)).reversed() {
                if let rep = transform(m, src) { out.replaceCharacters(in: m.range, with: rep) }
            }
            return out as String
        }
        func name(_ node: xmlNodePtr) -> String { String(cString: node.pointee.name).lowercased() }
        func attr(_ node: xmlNodePtr, _ key: String) -> String? {
            guard let v = xmlGetProp(node, key) else { return nil }
            defer { xmlFree(v) }
            return String(cString: v)
        }
    }
}
