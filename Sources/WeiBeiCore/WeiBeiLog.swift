import Foundation
import os

/// Unified log facade. Never logs user text, paths, IDs, or raw `error.localizedDescription`.
public enum WeiBeiLog {
    public static let subsystem = "com.changfenhuang.weibei"
    public static let workspace = Logger(subsystem: subsystem, category: "workspace")
    public static let noteRepair = Logger(subsystem: subsystem, category: "noteRepair")
    public static let web = Logger(subsystem: subsystem, category: "web")

    public static func truncated(_ text: String, limit: Int = 500) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + "…"
    }

    public static func code(_ error: Error) -> String {
        let ns = error as NSError
        return "\(ns.domain).\(ns.code)"
    }
}
