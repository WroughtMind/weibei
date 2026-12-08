import CoreGraphics
import Foundation
import WeiBeiCore

enum AgentChatOffscreenUnloadFlag {
    static let defaultsKey = "weibei.chat.unloadOffscreenWebViews"
    private static var testingOverride: Bool?

    static var isEnabled: Bool { testingOverride ?? (UserDefaults.standard.object(forKey: defaultsKey) == nil ? true : UserDefaults.standard.bool(forKey: defaultsKey)) }

    static func resetForTesting() {
        testingOverride = nil
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }

    static func setEnabledForTesting(_ enabled: Bool?) { testingOverride = enabled }
}

enum AgentMessageViewportWindow {
    static let extraScreens = 3

    static func placeholderIndices(heights: [CGFloat?], viewportMinY: CGFloat, viewportHeight: CGFloat, extraScreens: Int = extraScreens, spacing: CGFloat = 0) -> Set<Int> {
        guard viewportHeight > 1, extraScreens >= 0, !heights.isEmpty else { return [] }
        let slack = CGFloat(extraScreens) * viewportHeight, keepMin = viewportMinY - slack, keepMax = viewportMinY + viewportHeight + slack
        var y: CGFloat = 0, placeholders = Set<Int>()
        for (index, height) in heights.enumerated() {
            guard let height, height > 0 else { break }
            let rowMax = y + height
            if rowMax <= keepMin || y >= keepMax { placeholders.insert(index) }
            y = rowMax + spacing
        }
        return placeholders
    }

    static func placeholderIDs(
        enabled: Bool, messages: [AgentMessage], layoutWidth: CGFloat, wideTypography: Bool, textScale: CGFloat = 1,
        viewportMinY: CGFloat, viewportHeight: CGFloat, extraScreens: Int = extraScreens, spacing: CGFloat = 0
    ) -> Set<UUID> {
        guard enabled else { return [] }
        let indices = placeholderIndices(
            heights: cachedHeights(messages: messages, layoutWidth: layoutWidth, wideTypography: wideTypography, textScale: textScale),
            viewportMinY: viewportMinY, viewportHeight: viewportHeight, extraScreens: extraScreens, spacing: spacing
        )
        return Set(indices.compactMap { canUnload(messages[$0]) ? messages[$0].id : nil })
    }

    static func cachedHeights(messages: [AgentMessage], layoutWidth: CGFloat, wideTypography: Bool, textScale: CGFloat = 1) -> [CGFloat?] { messages.map { measuredHeight(message: $0, layoutWidth: layoutWidth, wideTypography: wideTypography, textScale: textScale) } }

    static func cachedHeight(message: AgentMessage, layoutWidth: CGFloat, wideTypography: Bool, textScale: CGFloat = 1) -> CGFloat? { canUnload(message) ? measuredHeight(message: message, layoutWidth: layoutWidth, wideTypography: wideTypography, textScale: textScale) : nil }

    private static func measuredHeight(message: AgentMessage, layoutWidth: CGFloat, wideTypography: Bool, textScale: CGFloat) -> CGFloat? {
        AgentFinalizedMarkdownHeightCache.height(for: AgentFinalizedMarkdownHeightCache.cacheKey(
            messageID: message.id, text: message.text, widthBucket: AgentFinalizedMarkdownHeightCache.widthBucket(layoutWidth), wideTypography: wideTypography, textScale: textScale))
    }

    static func canUnload(_ message: AgentMessage) -> Bool {
        message.role == .assistant && message.completionState == .completed && message.failureKind == nil && message.sources.isEmpty && message.contentBlocks.allSatisfy { if case .text = $0 { true } else { false } }
    }
}
