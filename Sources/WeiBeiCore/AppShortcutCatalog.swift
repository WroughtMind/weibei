#if targetEnvironment(macCatalyst)
import UIKit
public typealias AppShortcutModifiers = UIKeyModifierFlags
extension UIKeyModifierFlags { public static var option: Self { .alternate } }
#else
import AppKit
public typealias AppShortcutModifiers = NSEvent.ModifierFlags
#endif
import Foundation

public enum AppShortcutID: String, CaseIterable, Identifiable, Codable, Sendable {
    case commandPalette, newConversation, toggleAppearance, navigateBack, navigateForward
    case courseIndex, searchInMaterial, focusLibrary, focusReader, focusNotes, focusChat
    case previousMaterial, nextMaterial, selectionPrompt, hideChatOverlay
    case applyAgentAnswerToNote, replaceNoteSelection, applyAgentPatchToEditor
    case copyCurrentReference, submitAgentDraft

    public var id: String { rawValue }
    private var spec: (zh: String, en: String, group: AppShortcutGroup, key: String, modifiers: AppShortcutModifiers) {
        switch self {
        case .commandPalette: ("命令面板", "Command Palette", .global, "k", .command)
        case .newConversation: ("新建对话", "New Chat", .global, "n", [.command, .shift])
        case .toggleAppearance: ("切换深浅色", "Toggle Light and Dark", .global, "t", [.command, .control])
        case .navigateBack: ("后退", "Back", .global, "[", .command)
        case .navigateForward: ("前进", "Forward", .global, "]", .command)
        case .courseIndex: ("课程栏", "Course sidebar", .navigation, "b", [.command, .option])
        case .searchInMaterial: ("在文稿中查找", "Find in document", .navigation, "f", .command)
        case .focusLibrary: ("聚焦课程栏", "Focus course sidebar", .navigation, "1", .command)
        case .focusReader: ("聚焦阅读", "Focus Reader", .navigation, "2", .command)
        case .focusNotes: ("聚焦笔记", "Focus Notes", .navigation, "3", .command)
        case .focusChat: ("聚焦对话", "Focus Chat", .navigation, "4", .command)
        case .previousMaterial: ("上一份文稿", "Previous document", .navigation, "up", [.command, .option])
        case .nextMaterial: ("下一份文稿", "Next document", .navigation, "down", [.command, .option])
        case .selectionPrompt: ("选区轻提示", "Selection Prompt", .selection, "3", [.control, .option])
        case .hideChatOverlay: ("关闭选区浮层", "Close Selection Panel", .selection, "0", [.control, .option])
        case .applyAgentAnswerToNote: ("插入回答到笔记", "Insert Answer into Note", .global, "a", [.command, .shift])
        case .replaceNoteSelection: ("替换笔记选区", "Replace Note Selection", .global, "r", [.command, .shift])
        case .applyAgentPatchToEditor: ("追加回答到笔记末尾", "Append Answer to End of Note", .global, "e", [.command, .shift])
        case .copyCurrentReference: ("复制当前引用", "Copy Current Reference", .global, "c", [.command, .shift])
        case .submitAgentDraft: ("发送问题", "Send question", .global, "return", .command)
        }
    }
    public func title(language: WeiBeiInterfaceLanguage) -> String { language.text(spec.zh, spec.en) }
    public var group: AppShortcutGroup { spec.group }
    public var defaultChord: AppShortcutChord { AppShortcutChord(key: spec.key, modifiers: spec.modifiers) }
}

public enum AppShortcutGroup: String, CaseIterable, Identifiable, Sendable {
    case global, navigation, selection
    public var id: String { rawValue }
    public var shortcuts: [AppShortcutID] { AppShortcutID.allCases.filter { $0.group == self } }
    public func title(language: WeiBeiInterfaceLanguage) -> String {
        switch self {
        case .global: language.text("全局", "Global")
        case .navigation: language.text("导航", "Navigation")
        case .selection: language.text("选区", "Selection")
        }
    }
}

public struct AppShortcutChord: Codable, Equatable, Hashable, Sendable {
    public var key: String
    public var modifiersRaw: UInt
    public static let mask: AppShortcutModifiers = [.command, .option, .control, .shift]
    private static let displayKeys = ["return": "↩", "up": "↑", "down": "↓", "left": "←", "right": "→"]

    public init(key: String, modifiers: AppShortcutModifiers) {
        (self.key, self.modifiersRaw) = (key, UInt(modifiers.intersection(Self.mask).rawValue))
    }
    public init(key: String, modifiersRaw: UInt) { (self.key, self.modifiersRaw) = (key, modifiersRaw) }
    public var modifiers: AppShortcutModifiers { AppShortcutModifiers(rawValue: numericCast(modifiersRaw & UInt(Self.mask.rawValue))) }
    public var display: String {
        let f = modifiers
        return (f.contains(.control) ? "⌃" : "") + (f.contains(.option) ? "⌥" : "")
            + (f.contains(.shift) ? "⇧" : "") + (f.contains(.command) ? "⌘" : "")
            + (Self.displayKeys[key] ?? key.uppercased())
    }

#if targetEnvironment(macCatalyst)
    private static let hidMap: [UIKeyboardHIDUsage: String] = [
        .keyboardReturnOrEnter: "return", .keypadEnter: "return",
        .keyboardLeftArrow: "left", .keyboardRightArrow: "right",
        .keyboardUpArrow: "up", .keyboardDownArrow: "down",
        .keyboardOpenBracket: "[", .keyboardCloseBracket: "]", .keyboard0: "0",
    ]
    public static func from(key: UIKey) -> AppShortcutChord? {
        let code = key.keyCode.rawValue
        let value: String? = hidMap[key.keyCode]
            ?? ((UIKeyboardHIDUsage.keyboardA.rawValue...UIKeyboardHIDUsage.keyboardZ.rawValue).contains(code)
                ? String(UnicodeScalar(97 + code - UIKeyboardHIDUsage.keyboardA.rawValue)!)
                : (UIKeyboardHIDUsage.keyboard1.rawValue...UIKeyboardHIDUsage.keyboard9.rawValue).contains(code)
                ? String(code - UIKeyboardHIDUsage.keyboard1.rawValue + 1) : nil)
        guard let value else { return nil }
        let chord = AppShortcutChord(key: value, modifiers: key.modifierFlags.intersection(mask))
        return AppShortcutCatalog.acceptsRecording(chord) ? chord : nil
    }
#else
    private static let keyCodeMap: [UInt16: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v",
        11: "b", 12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 25: "9", 26: "7", 28: "8", 29: "0",
        30: "]", 33: "[", 36: "return", 123: "left", 124: "right", 125: "down", 126: "up",
    ]
    public static func from(event: NSEvent) -> AppShortcutChord? {
        guard let key = key(from: event) else { return nil }
        let chord = AppShortcutChord(key: key, modifiers: event.modifierFlags.intersection(mask))
        return AppShortcutCatalog.acceptsRecording(chord) ? chord : nil
    }
    public static func key(from event: NSEvent) -> String? {
        if let mapped = keyCodeMap[event.keyCode] { return mapped }
        if let first = event.charactersIgnoringModifiers?.lowercased().first, first.isLetter || first.isNumber { return String(first) }
        return nil
    }
#endif
}

public enum AppShortcutCatalog {
    public static let defaultsKey = "weibei.customAppShortcuts.v1"
    private static let reservedCommandKeys: Set<String> = ["a", "b", "c", "n", "o", "q", "v", "w", "x", "z"]

    public static func loadOverrides() -> [AppShortcutID: AppShortcutChord] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([String: AppShortcutChord].self, from: data) else { return [:] }
        return decoded.reduce(into: [:]) { if let id = AppShortcutID(rawValue: $1.key) { $0[id] = $1.value } }
    }
    public static func saveOverrides(_ map: [AppShortcutID: AppShortcutChord]) {
        if let data = try? JSONEncoder().encode(Dictionary(uniqueKeysWithValues: map.map { ($0.key.rawValue, $0.value) })) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
    public static func chord(for id: AppShortcutID, overrides: [AppShortcutID: AppShortcutChord]) -> AppShortcutChord {
        overrides[id].flatMap { isReservedTextEditingChord($0) ? nil : $0 } ?? id.defaultChord
    }
    public static func executableChord(for id: AppShortcutID, overrides: [AppShortcutID: AppShortcutChord]) -> AppShortcutChord? {
        let c = chord(for: id, overrides: overrides)
        return action(matching: c, overrides: overrides) == id ? c : nil
    }
    public static func action(matching chord: AppShortcutChord, overrides: [AppShortcutID: AppShortcutChord]) -> AppShortcutID? {
        guard !isReservedTextEditingChord(chord) else { return nil }
        let matches = AppShortcutID.allCases.filter { self.chord(for: $0, overrides: overrides) == chord }
        return matches.count == 1 ? matches[0] : nil
    }
    public static func isReservedTextEditingChord(_ chord: AppShortcutChord) -> Bool {
        // These commands are registered by the system, app menu, search or PDF viewer.
        switch chord.modifiers {
        case .command: return reservedCommandKeys.contains(chord.key) || [",", "0", "=", "-", "+", "g"].contains(chord.key)
        case [.command, .option]: return ["0", "[", "]"].contains(chord.key)
        case [.command, .shift]: return ["g", "z", "+", "="].contains(chord.key)
        default: return false
        }
    }
    public static func acceptsRecording(_ chord: AppShortcutChord) -> Bool {
        !chord.modifiers.isDisjoint(with: [.command, .control, .option]) && !isReservedTextEditingChord(chord)
    }
    public static func conflict(for chord: AppShortcutChord, excluding: AppShortcutID, overrides: [AppShortcutID: AppShortcutChord]) -> AppShortcutID? {
        AppShortcutID.allCases.first { $0 != excluding && self.chord(for: $0, overrides: overrides) == chord }
    }
}
