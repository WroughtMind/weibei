import Foundation

public enum NativeDocumentFormat: String, Sendable {
    case html, markdown, svg
    var fileExtension: String { self == .markdown ? "md" : rawValue }
}

public struct NativeCreatedDocument: Equatable, Sendable {
    public var title: String
    public var format: NativeDocumentFormat
    public var fileURL, viewerURL: URL
    public var byteCount: Int
}

public enum NativeDocumentSandbox {
    private static let allowedStemScalars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))

    public static func write(title: String, format: NativeDocumentFormat, content: String, documentsRoot: URL) throws -> NativeCreatedDocument {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw NativeLLMFailure(code: "invalid_document", message: "create_document 需要标题") }
        let workspaceRoot = documentsRoot.deletingLastPathComponent().deletingLastPathComponent()
        do { try WeiBeiAgentDataPaths.ensureOwnedDirectory(documentsRoot, inside: workspaceRoot) }
        catch WeiBeiAgentDataPathError.outsideWorkspace {
            WeiBeiLog.workspace.error("code=unsafe_agent_documents_directory")
            throw NativeLLMFailure(code: "unsafe_agent_directory", message: "Agent 本地目录不安全，未生成文稿")
        }
        let folder = documentsRoot.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        try WeiBeiAgentDataPaths.ensureOwnedDirectory(folder, inside: workspaceRoot)
        let stem = String(trimmed.unicodeScalars.map { allowedStemScalars.contains($0) ? Character($0) : "-" })
        let fileURL = folder.appendingPathComponent("\(stem.isEmpty ? "document" : String(stem.prefix(40))).\(format.fileExtension)"), viewerURL = folder.appendingPathComponent("viewer.html")
        try Data(content.utf8).write(to: fileURL, options: .atomic)
        try Data(viewerHTML(title: trimmed, format: format, content: content).utf8).write(to: viewerURL, options: .atomic)
        for url in [fileURL, viewerURL] { try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        return .init(title: trimmed, format: format, fileURL: fileURL, viewerURL: viewerURL, byteCount: content.utf8.count)
    }

    public static func viewerHTML(title: String, format: NativeDocumentFormat, content: String) -> String {
        let escapedTitle = escape(title), body = format == .markdown ? "<pre>\(escape(content))</pre>" : content
        return "<!doctype html>\n<html lang=\"zh-Hans\">\n<head>\n  <meta charset=\"utf-8\">\n  <meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; img-src data:; style-src 'unsafe-inline'; script-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'\">\n  <title>\(escapedTitle)</title>\n  <style>html, body { margin: 0; padding: 16px; background: #f6f1e8; color: #1f1a14; font: 16px/1.5 ui-serif, Palatino, serif; }</style>\n</head>\n<body><h1>\(escapedTitle)</h1>\(body)</body>\n</html>"
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
