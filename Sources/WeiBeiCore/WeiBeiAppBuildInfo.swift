import Foundation

public enum WeiBeiFeedbackLink {
    public static let newIssue = URL(string: "https://github.com/WroughtMind/weibei/issues/new")!
    public static func prefilled(title: String, body: String) -> URL? {
        var c = URLComponents(url: newIssue, resolvingAgainstBaseURL: false)
        c?.queryItems = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "body", value: body)]
        // Query strings parsed as form data turn a literal plus into a space.
        if let query = c?.percentEncodedQuery { c?.percentEncodedQuery = query.replacingOccurrences(of: "+", with: "%2B") }
        return c?.url
    }
}

public struct WeiBeiAppBuildInfo: Equatable, Sendable {
    private static let buildDateFormatter: DateFormatter = {
        let f = DateFormatter()
        (f.locale, f.timeZone, f.dateFormat, f.isLenient) = (Locale(identifier: "en_US_POSIX"), TimeZone(secondsFromGMT: 0), "yyyyMMdd.HHmm.ss", false)
        return f
    }()

    public var version, build, commit: String
    public var isDirty: Bool
    public init(version: String, build: String, commit: String, isDirty: Bool) {
        (self.version, self.build, self.commit, self.isDirty) = (version, build, commit, isDirty)
    }
    public var shortCommit: String {
        let trimmed = commit.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "—" : String(trimmed.prefix(8))
    }
    public var buildDate: Date? {
        guard let date = Self.buildDateFormatter.date(from: build), Self.buildDateFormatter.string(from: date) == build else { return nil }
        return date
    }
    public var displayLine: String {
        let label = build.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? version : "\(version) (\(label))"
    }
    public var diagnosticLine: String {
        ([displayLine] + (shortCommit.isEmpty || shortCommit == "—" ? [] : [shortCommit]) + (isDirty ? ["dirty"] : [])).joined(separator: " · ")
    }
    public static func current(bundle: Bundle = .main) -> WeiBeiAppBuildInfo {
        let info = bundle.infoDictionary ?? [:]
        let version = (info["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let build = (info["CFBundleVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? (info["CFBundleVersion"] as? NSNumber)?.stringValue ?? ""
        let commit = (info["WeiBeiGitCommit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let dirty = (info["WeiBeiSourceDirty"] as? Bool) ?? (info["WeiBeiSourceDirty"] as? NSNumber)?.boolValue ?? false
        return WeiBeiAppBuildInfo(version: (version?.isEmpty == false) ? version! : "0.0.0", build: build, commit: commit, isDirty: dirty)
    }
}
