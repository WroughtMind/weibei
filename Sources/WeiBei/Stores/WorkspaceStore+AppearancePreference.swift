#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif
import Foundation

enum WeiBeiAppearancePreference: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    func label(ui: (String, String) -> String) -> String {
        switch self {
        case .system: ui("跟随系统", "Match System")
        case .light: ui("浅色", "Light")
        case .dark: ui("深色", "Dark")
        }
    }
}

enum WeiBeiAppearanceStyle: String, CaseIterable, Identifiable {
    case paperInk, xuanStele, clearGlass, mistGlass
    var id: String { rawValue }
    private var spec: (light: WeiBeiAppearanceMode, dark: WeiBeiAppearanceMode, zh: String, en: String) {
        switch self {
        case .paperInk: (.paper, .inkstone, "吊桥", "The Drawbridge")
        case .xuanStele: (.xuan, .stele, "大桥骤雨", "Sudden Shower over the Bridge")
        case .clearGlass: (.glassLight, .glassDark, "圣拉扎尔车站", "Saint-Lazare Station")
        case .mistGlass: (.glassMist, .glassSlate, "蓝与银的夜曲", "Nocturne in Blue and Silver")
        }
    }
    var lightMode: WeiBeiAppearanceMode { spec.light }
    var darkMode: WeiBeiAppearanceMode { spec.dark }
    static func of(_ mode: WeiBeiAppearanceMode) -> WeiBeiAppearanceStyle { allCases.first { $0.lightMode == mode || $0.darkMode == mode } ?? .paperInk }
    func label(ui: (String, String) -> String) -> String { ui(spec.zh, spec.en) }
}

extension WorkspaceStore {
    private static let appearancePreferenceKey = "weibei.appearancePreference", appearanceStyleKey = "weibei.appearanceStyle",
        glassIntensityKey = "weibei.glassIntensity", accentPreferenceKey = "weibei.accentPreference"

    var accentPreference: WeiBeiAccentPreference {
        get { WeiBeiThemeRuntime.accentPreference }
        set {
            guard newValue != accentPreference else { return }
            UserDefaults.standard.set(newValue == .themeDefault ? nil : try? JSONEncoder().encode(newValue), forKey: Self.accentPreferenceKey)
            WeiBeiThemeRuntime.accentPreference = newValue
        }
    }
    static func loadPersistedAccentPreference() {
        WeiBeiThemeRuntime.accentPreference = UserDefaults.standard.data(forKey: accentPreferenceKey).flatMap { try? JSONDecoder().decode(WeiBeiAccentPreference.self, from: $0) } ?? .themeDefault
    }
    var appearancePreference: WeiBeiAppearancePreference {
        get { UserDefaults.standard.string(forKey: Self.appearancePreferenceKey).flatMap(WeiBeiAppearancePreference.init) ?? (appearanceMode.isDark ? .dark : .light) }
        set {
            guard newValue != appearancePreference else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.appearancePreferenceKey)
            applyResolvedAppearance()
        }
    }
    var appearanceStyle: WeiBeiAppearanceStyle {
        get { UserDefaults.standard.string(forKey: Self.appearanceStyleKey).flatMap(WeiBeiAppearanceStyle.init) ?? .of(appearanceMode) }
        set {
            guard newValue != appearanceStyle else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.appearanceStyleKey)
            applyResolvedAppearance()
        }
    }
    func applyResolvedAppearance() { applyResolvedAppearance(systemIsDark: Self.systemPrefersDarkAppearance) }
    func applyResolvedAppearance(systemIsDark: Bool) {
        let target = (appearancePreference == .dark || (appearancePreference == .system && systemIsDark)) ? appearanceStyle.darkMode : appearanceStyle.lightMode
        if appearanceMode != target { setAppearanceMode(target) }
    }
    var glassIntensity: Double {
        get { WeiBeiThemeRuntime.glassIntensity }
        set { WeiBeiThemeRuntime.glassIntensity = min(1, max(0, newValue)) }
    }
    func persistGlassIntensity() { UserDefaults.standard.set(WeiBeiThemeRuntime.glassIntensity, forKey: Self.glassIntensityKey) }
    static func loadPersistedGlassIntensity() {
        if let stored = UserDefaults.standard.object(forKey: glassIntensityKey) as? Double { WeiBeiThemeRuntime.glassIntensity = min(1, max(0, stored)) }
    }
    static var systemPrefersDarkAppearance: Bool {
#if targetEnvironment(macCatalyst)
        UITraitCollection.current.userInterfaceStyle == .dark
#else
        NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
#endif
    }
    func toggleLightDarkAppearance() { appearancePreference = appearanceMode.isDark ? .light : .dark }
    func refreshAppearanceForSystemChange() { if appearancePreference == .system { applyResolvedAppearance() } }
}
