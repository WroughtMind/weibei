import Foundation
import ZIPFoundation

/// Reads the source text used by course search; the reader displays the original package.
public enum OfficeDocumentText {
    public static let maximumFileBytes = 256 * 1_024 * 1_024
    private static let slashSet = CharacterSet(charactersIn: "/")
    public enum ReadError: Error { case missingPart(String), invalidXML(String), oversizedPart(String), unsupportedEquation(String) }
    public struct Section: Sendable { public var location: String, heading: String?, text: String }

    public static func sections(in data: Data, kind: StudyItemKind) throws -> [Section] {
        guard data.count <= maximumFileBytes else { throw ReadError.oversizedPart("document") }
        let archive = try Archive(data: data, accessMode: .read)
        var entriesByPath: [String: Entry] = [:], remaining = UInt64(maximumFileBytes)
        for entry in archive where entry.type != .directory {
            guard entriesByPath.count < 4_000, entry.uncompressedSize <= remaining else { throw ReadError.oversizedPart("document") }
            remaining -= entry.uncompressedSize
            entriesByPath[entry.path] = entry
        }
        func xml(_ path: String) throws -> OfficeXMLNode {
            let limit = 32 * 1_024 * 1_024
            guard let entry = entriesByPath[path] else { throw ReadError.missingPart(path) }
            guard entry.uncompressedSize <= limit else { throw ReadError.oversizedPart(path) }
            var bytes = Data(capacity: Int(entry.uncompressedSize))
            let crc = try archive.extract(entry) { chunk in
                try Task.checkCancellation()
                guard bytes.count + chunk.count <= limit else { throw ReadError.oversizedPart(path) }
                bytes.append(chunk)
            }
            guard crc == entry.checksum else { throw Archive.ArchiveError.invalidCRC32 }
            return try OfficeXMLParser.read(bytes, path: path)
        }
        func relationships(_ part: String) throws -> [(id: String, type: String, path: String)] {
            let dir = (part as NSString).deletingLastPathComponent
            let path = part.isEmpty ? "_rels/.rels" : "\(dir)/_rels/\((part as NSString).lastPathComponent).rels"
            guard entriesByPath[path] != nil else { return [] }
            return try xml(path).descendants("Relationship").compactMap { n in
                guard n.attributes["TargetMode"] != "External", let target = n.attributes["Target"],
                      let id = n.attributes["Id"], let type = n.attributes["Type"] else { return nil }
                return (id, type, ((target.hasPrefix("/") ? target : "/\(dir)/\(target)") as NSString).standardizingPath.trimmingCharacters(in: slashSet))
            }
        }
        func paragraphs(_ root: OfficeXMLNode, part: String, heading: String? = nil, notesOnly: Bool = false) throws -> [Section] {
            let excluded = Set(notesOnly ? root.descendants("sp")
                .filter { ["sldImg", "sldNum", "dt", "hdr", "ftr"].contains($0.descendants("ph").first?.attributes["type"] ?? "") }
                .flatMap { $0.descendants("p").map(ObjectIdentifier.init) } : [])
            return try root.descendants("p").enumerated().compactMap { idx, p in
                guard !notesOnly || !excluded.contains(ObjectIdentifier(p)) else { return nil }
                let text = try p.readableText().trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                let style = p.child("pPr")?.child("pStyle")?.value ?? ""
                return Section(location: "\(part)#p\(idx)", heading: (style.lowercased().hasPrefix("heading") || style.hasPrefix("标题")) ? text : heading, text: text)
            }
        }
        guard let main = try relationships("").first(where: { $0.type.hasSuffix("/officeDocument") }) else { throw ReadError.missingPart("officeDocument") }
        let document = try xml(main.path)
        switch kind {
        case .docx:
            let labels = ["/footnotes": "脚注", "/endnotes": "尾注", "/comments": "原文批注"]
            return try paragraphs(document, part: main.path) + relationships(main.path).flatMap { rel in
                try labels.first(where: { rel.type.hasSuffix($0.key) }).map { try paragraphs(xml(rel.path), part: rel.path, heading: $0.value) } ?? []
            }
        case .pptx:
            let relsByID = Dictionary(try relationships(main.path).map { ($0.id, $0.path) }, uniquingKeysWith: { a, _ in a })
            return try document.descendants("sldId").enumerated().flatMap { idx, slide -> [Section] in
                guard let id = slide.attributes.first(where: { $0.key.hasSuffix(":id") })?.value, let part = relsByID[id] else { throw ReadError.missingPart("slide \(idx + 1)") }
                let title = "第 \(idx + 1) 页"
                return try paragraphs(xml(part), part: part, heading: title)
                    + relationships(part).filter { $0.type.hasSuffix("/notesSlide") }.flatMap { try paragraphs(xml($0.path), part: $0.path, heading: "\(title) · 备注", notesOnly: true) }
            }
        default: preconditionFailure("Office text extraction requires a Word or PowerPoint file")
        }
    }
}

private final class OfficeXMLNode {
    let name: String, attributes: [String: String]
    var text = "", children: [OfficeXMLNode] = []
    init(_ name: String, _ attributes: [String: String]) { (self.name, self.attributes) = (name.split(separator: ":").last.map(String.init) ?? name, attributes) }
    var value: String? { attributes["m:val"] ?? attributes["w:val"] ?? attributes["val"] }
    var enabled: Bool { !["0", "false", "off"].contains(value ?? "1") }
    func child(_ name: String) -> OfficeXMLNode? { children.first { $0.name == name } }
    func pr(_ key: String) -> OfficeXMLNode? { child("\(name)Pr")?.child(key) }
    var contentChildren: [OfficeXMLNode] {
        guard name == "AlternateContent" else { return children }
        return (children.first { $0.name == "Choice" && !$0.descendants("oMath").isEmpty } ?? child("Fallback"))?.children ?? []
    }

    func descendants(_ target: String) -> [OfficeXMLNode] {
        var result: [OfficeXMLNode] = [], stack: [OfficeXMLNode] = [self]
        while let node = stack.popLast() {
            if node.name == target { result.append(node) }
            stack.append(contentsOf: node.contentChildren.reversed())
        }
        return result
    }

    func readableText() throws -> String {
        switch name {
        case "t": text
        case "tab": "\t"
        case "br", "cr": "\n"
        case "del", "delText", "instrText", "txBodyPr": ""
        case "oMath": "$\(try mathSource())$"
        default: try contentChildren.filter { $0.name != "p" }.map { try $0.readableText() }.joined()
        }
    }

    func mathSource() throws -> String {
        func part(_ n: String) throws -> String { try child(n)?.mathSource() ?? "" }
        func joined(_ n: String, sep: String = "") throws -> String { try children.filter { $0.name == n }.map { try $0.mathSource() }.joined(separator: sep) }
        func all() throws -> String { try children.filter { !$0.name.hasSuffix("Pr") }.map { try $0.mathSource() }.joined() }
        switch name {
        case "t": return text
        case "oMath", "e", "num", "den", "deg", "sub", "sup", "lim", "fName", "box", "borderBox": return try all()
        case "r":
            let src = try all()
            return ["b": "\\mathbf{\(src)}", "bi": "\\boldsymbol{\(src)}"][pr("sty")?.value ?? ""] ?? src
        case "f": return "\\frac{\(try part("num"))}{\(try part("den"))}"
        case "rad":
            let deg = pr("degHide")?.enabled == true ? "" : try part("deg")
            return "\\sqrt\(deg.isEmpty ? "" : "[\(deg)]"){\(try part("e"))}"
        case "sSub", "limLow": return "{\(try part("e"))}_{\(try part(name == "sSub" ? "sub" : "lim"))}"
        case "sSup", "limUpp": return "{\(try part("e"))}^{\(try part(name == "sSup" ? "sup" : "lim"))}"
        case "sSubSup": return "{\(try part("e"))}_{\(try part("sub"))}^{\(try part("sup"))}"
        case "sPre": return "{}_{\(try part("sub"))}^{\(try part("sup"))}{\(try part("e"))}"
        case "nary":
            let sub = pr("subHide")?.enabled == true ? "" : try part("sub"), sup = pr("supHide")?.enabled == true ? "" : try part("sup")
            return "\(pr("chr")?.value ?? "∫")\(sub.isEmpty ? "" : "_{\(sub)}")\(sup.isEmpty ? "" : "^{\(sup)}") \(try part("e"))"
        case "d": return (pr("begChr")?.value ?? "(") + (try joined("e", sep: pr("sepChr")?.value ?? "|")) + (pr("endChr")?.value ?? ")")
        case "m": return "\\begin{matrix}\(try joined("mr", sep: " \\\\ "))\\end{matrix}"
        case "mr": return try joined("e", sep: " & ")
        case "eqArr": return "\\begin{aligned}\(try joined("e", sep: " \\\\ "))\\end{aligned}"
        case "func": return "\(try part("fName")) \(try part("e"))"
        case "acc": return "\\overset{\(pr("chr")?.value ?? "ˆ")}{\(try part("e"))}"
        case "bar": return "\\\(pr("pos")?.value == "bot" ? "underline" : "overline"){\(try part("e"))}"
        case "phant": return pr("show")?.enabled == true ? try part("e") : "\\phantom{\(try part("e"))}"
        case "groupChr": return "\\\(pr("pos")?.value == "top" ? "overset" : "underset"){\(pr("chr")?.value ?? "⏟")}{\(try part("e"))}"
        default: throw OfficeDocumentText.ReadError.unsupportedEquation(name)
        }
    }
}

private final class OfficeXMLParser: NSObject, XMLParserDelegate {
    var root: OfficeXMLNode?, stack: [OfficeXMLNode] = []
    static func read(_ data: Data, path: String) throws -> OfficeXMLNode {
        let delegate = OfficeXMLParser(), parser = XMLParser(data: data)
        (parser.shouldResolveExternalEntities, parser.delegate) = (false, delegate)
        guard parser.parse(), let root = delegate.root else { throw OfficeDocumentText.ReadError.invalidXML(path) }
        return root
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        let node = OfficeXMLNode(name, attributes)
        if let parent = stack.last { parent.children.append(node) } else { root = node }
        stack.append(node)
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) { stack.removeLast() }
}
