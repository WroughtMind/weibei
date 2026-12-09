import Foundation

public enum EmptyWorkspaceDayPeriod: String, CaseIterable, Sendable {
    case morning, midday, evening, lateNight
    public init(hour: Int) {
        self = (5..<11).contains(hour) ? .morning : (11..<17).contains(hour) ? .midday : (17..<23).contains(hour) ? .evening : .lateNight
    }
    public func greeting(language: WeiBeiInterfaceLanguage) -> String {
        switch self {
        case .morning: language.text("早安，宜开卷。", "Good morning. Open a page.")
        case .midday: language.text("午安，慢慢读。", "Good afternoon. Read unhurriedly.")
        case .evening: language.text("晚上好，灯下可写。", "Good evening. Leave a line in the lamplight.")
        case .lateNight: language.text("夜深了，留一页清醒。", "It is late. Keep one clear page.")
        }
    }
    public static func current(at date: Date, calendar: Calendar = .current) -> EmptyWorkspaceDayPeriod {
        EmptyWorkspaceDayPeriod(hour: calendar.component(.hour, from: date))
    }
}

public enum EmptyWorkspaceInspirationPresentation: Equatable, Decodable, Sendable {
    case calligraphy(assetName: String), quotation, formula
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = raw == "formula" ? .formula : raw.hasPrefix("calligraphy:") ? .calligraphy(assetName: String(raw.dropFirst(12))) : .quotation
    }
}

public enum EmptyWorkspaceInspirationCategory: String, CaseIterable, Hashable, Decodable, Sendable {
    case chineseClassics, worldLiterature, mathematics, physics, economics, philosophy
}
public enum EmptyWorkspaceInspirationRightsBasis: String, Hashable, Decodable, Sendable {
    case publicDomain, ccBySA4, uncopyrightableFact
}

public struct EmptyWorkspaceInspiration: Identifiable, Equatable, Decodable, Sendable {
    public let id, text, credit, languageTag, sourceLabel, sourceURLString, rightsLabel, rightsURLString: String
    public let category: EmptyWorkspaceInspirationCategory
    public let rightsBasis: EmptyWorkspaceInspirationRightsBasis
    public let presentation: EmptyWorkspaceInspirationPresentation
    public var sourceURL: URL? { URL(string: sourceURLString) }
    public var rightsURL: URL? { URL(string: rightsURLString) }
}

public enum EmptyWorkspaceInspirationCatalog {
    public static let items: [EmptyWorkspaceInspiration] = {
        guard let url = AgentResources.resourceRootURL?.appendingPathComponent("inspiration-quotes.json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([EmptyWorkspaceInspiration].self, from: data) else { return [] }
        return decoded
    }()

    public static let rotationItems: [EmptyWorkspaceInspiration] = {
        var buckets = EmptyWorkspaceInspirationCategory.allCases.map { c in items.filter { $0.category == c }[...] }
        var result: [EmptyWorkspaceInspiration] = []
        result.reserveCapacity(items.count)
        while result.count < items.count {
            for i in buckets.indices where !buckets[i].isEmpty { result.append(buckets[i].removeFirst()) }
        }
        if result.first?.category == result.last?.category, let last = result.popLast(),
           let at = result.indices.dropFirst().first(where: { result[$0 - 1].category != last.category && result[$0].category != last.category }) {
            result.insert(last, at: at)
        }
        return result
    }()

    public static func randomItem<R: RandomNumberGenerator>(excludingID: String?, using generator: inout R) -> EmptyWorkspaceInspiration {
        precondition(!rotationItems.isEmpty)
        return rotationItems.filter { $0.id != excludingID }.randomElement(using: &generator) ?? rotationItems[0]
    }
    public static func item(for date: Date, calendar: Calendar = .current) -> EmptyWorkspaceInspiration {
        precondition(!rotationItems.isEmpty)
        return rotationItems[((calendar.ordinality(of: .day, in: .era, for: date) ?? 1) - 1) % rotationItems.count]
    }

    public static var validationErrors: [String] {
        var errors = Set(items.map(\.id)).count == items.count ? [] : ["inspiration IDs must be unique"]
        let present = Set(items.map(\.category))
        errors += EmptyWorkspaceInspirationCategory.allCases.filter { !present.contains($0) }.map { "inspiration category is missing: \($0.rawValue)" }
        for item in items {
            if [item.id, item.text, item.credit, item.languageTag, item.sourceLabel, item.rightsLabel].contains(where: \.isEmpty) { errors.append("\(item.id): required metadata is missing") }
            if item.sourceURL?.scheme != "https" { errors.append("\(item.id): source URL must use HTTPS") }
            if item.rightsURL?.scheme != "https" { errors.append("\(item.id): rights URL must use HTTPS") }
            if case let .calligraphy(assetName) = item.presentation {
                if assetName.isEmpty { errors.append("\(item.id): calligraphy asset is missing") }
                if item.category != .chineseClassics || item.languageTag != "zh-Hant" || item.rightsBasis != .publicDomain { errors.append("\(item.id): calligraphy must be a rights-cleared Chinese classic") }
            }
            if item.presentation == .formula, item.languageTag != "zxx" { errors.append("\(item.id): formula-only entries must use the zxx language tag") }
            if item.presentation != .formula, item.languageTag == "zxx" { errors.append("\(item.id): original-language entries must preserve their language tag") }
        }
        return errors
    }
}
