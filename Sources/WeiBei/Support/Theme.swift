#if targetEnvironment(macCatalyst)
import UIKit
typealias WeiBeiPlatformColor = UIColor
typealias WeiBeiPlatformImage = UIImage
typealias WeiBeiPlatformFont = UIFont
func weiBeiColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) -> WeiBeiPlatformColor { UIColor(red: red, green: green, blue: blue, alpha: alpha) }
func weiBeiColor(white: CGFloat, alpha: CGFloat) -> WeiBeiPlatformColor { UIColor(white: white, alpha: alpha) }
extension Color { init(weiBeiNativeColor: WeiBeiPlatformColor) { self.init(uiColor: weiBeiNativeColor) } }
extension Image { init(weiBeiNativeImage: WeiBeiPlatformImage) { self.init(uiImage: weiBeiNativeImage) } }
#else
import AppKit
typealias WeiBeiPlatformColor = NSColor
typealias WeiBeiPlatformImage = NSImage
typealias WeiBeiPlatformFont = NSFont
func weiBeiColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) -> WeiBeiPlatformColor { NSColor(calibratedRed: red, green: green, blue: blue, alpha: alpha) }
func weiBeiColor(white: CGFloat, alpha: CGFloat) -> WeiBeiPlatformColor { NSColor(calibratedWhite: white, alpha: alpha) }
extension Color { init(weiBeiNativeColor: WeiBeiPlatformColor) { self.init(nsColor: weiBeiNativeColor) } }
extension Image { init(weiBeiNativeImage: WeiBeiPlatformImage) { self.init(nsImage: weiBeiNativeImage) } }
#endif
import CoreText
import Observation
import QuartzCore
import SwiftUI
import WeiBeiCore

private let weiBeiSRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

/// Device-independent opaque sRGB accent color shared by native and web surfaces.
struct WeiBeiAccentColor: RawRepresentable, Equatable, Hashable {
    let rawValue: UInt32
    var hex: String { String(format: "#%06X", rawValue) }

    init?(rawValue: UInt32) {
        guard rawValue <= 0xFFFFFF else { return nil }
        self.rawValue = rawValue
    }
    init?(platformColor: WeiBeiPlatformColor) {
        guard let rgb = platformColor.cgColor.converted(to: weiBeiSRGBColorSpace, intent: .defaultIntent, options: nil)?.components else { return nil }
        self.init(red: rgb[0], green: rgb[1], blue: rgb[2])
    }
    private init(red: CGFloat, green: CGFloat, blue: CGFloat) {
        let ch: (CGFloat) -> UInt32 = { UInt32((min(1, max(0, $0)) * 255).rounded()) }
        rawValue = (ch(red) << 16) | (ch(green) << 8) | ch(blue)
    }

    private var rgb: (CGFloat, CGFloat, CGFloat) {
        (CGFloat(rawValue >> 16) / 255, CGFloat((rawValue >> 8) & 255) / 255, CGFloat(rawValue & 255) / 255)
    }
    var platformColor: WeiBeiPlatformColor {
        let (r, g, b) = rgb
#if targetEnvironment(macCatalyst)
        return UIColor(red: r, green: g, blue: b, alpha: 1)
#else
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
#endif
    }
    var contrastingForeground: WeiBeiPlatformColor {
        let lin: (CGFloat) -> CGFloat = { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        let (r, g, b) = rgb
        let lum = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        return ((lum + 0.05) / 0.05) >= (1.05 / (lum + 0.05)) ? .black : .white
    }
    func adjustedBrightness(_ value: Double, for mode: WeiBeiAppearanceMode) -> Self {
        let f = CGFloat(min(1, max(-1, value))), darkens = f < 0
        let blend = abs(f) * ((darkens == mode.isDark) ? 0.07 : 0.32), target: CGFloat = darkens ? 0 : 1
        let (r, g, b) = rgb
        return Self(red: r + (target - r) * blend, green: g + (target - g) * blend, blue: b + (target - b) * blend)
    }
}

enum WeiBeiAccentDirection: String, CaseIterable, Codable {
    case cinnabar, amber, pine, teal, indigo, violet, rose, graphite
    private var meta: (cn: String, en: String, light: UInt32, dark: UInt32) {
        switch self {
        case .cinnabar: return ("朱砂", "Cinnabar", 0, 0)
        case .amber: return ("琥珀", "Amber", 0x8A5021, 0xD6AF80)
        case .pine: return ("松绿", "Pine", 0x376641, 0x9DBB9E)
        case .teal: return ("青绿", "Teal", 0x176962, 0x7EBFB5)
        case .indigo: return ("靛蓝", "Indigo", 0x285AB5, 0x9CB5F0)
        case .violet: return ("墨紫", "Violet", 0x734994, 0xBDACDF)
        case .rose: return ("玫红", "Rose", 0x963D65, 0xDAA3BC)
        case .graphite: return ("石墨", "Graphite", 0x4E5865, 0xADB5C0)
        }
    }
    func label(ui: (String, String) -> String) -> String { ui(meta.cn, meta.en) }
    func color(for mode: WeiBeiAppearanceMode) -> WeiBeiAccentColor {
        self == .cinnabar ? WeiBeiNativePalette.defaultAccentColor(for: mode) : WeiBeiAccentColor(rawValue: mode.isDark ? meta.dark : meta.light)!
    }
}

struct WeiBeiAccentPreference: Codable, Equatable, Hashable {
    var direction: WeiBeiAccentDirection
    var brightness: Double = 0
    static let themeDefault = Self(direction: .cinnabar)
    func customColor(for mode: WeiBeiAppearanceMode) -> WeiBeiAccentColor? {
        self == .themeDefault ? nil : direction.color(for: mode).adjustedBrightness(brightness, for: mode)
    }
}

func weiBeiCSSColor(_ color: WeiBeiPlatformColor) -> String {
    let c = color.cgColor.converted(to: weiBeiSRGBColorSpace, intent: .defaultIntent, options: nil)!.components!
    return String(format: "rgba(%.0f,%.0f,%.0f,%.4f)", c[0] * 255, c[1] * 255, c[2] * 255, c[3])
}

/// Eight surface themes: four paper/stone palettes plus two light/dark glass pairs.
enum WeiBeiAppearanceMode: String, CaseIterable, Identifiable {
    case paper, xuan, inkstone, stele, glassLight, glassDark, glassMist, glassSlate
    private var meta: (isDark: Bool, isGlass: Bool, partner: Self, cn: String, en: String) {
        switch self {
        case .paper: return (false, false, .inkstone, "暖色产品纸面", "Warm product paper")
        case .xuan: return (false, false, .stele, "素净宣纸白", "Cool fibrous xuan white")
        case .inkstone: return (true, false, .paper, "暖黑墨石", "Warm near-black ink")
        case .stele: return (true, false, .xuan, "冷灰碑面", "Cool carved stone")
        case .glassLight: return (false, true, .glassDark, "明亮液态磨砂玻璃", "Bright liquid frosted glass")
        case .glassDark: return (true, true, .glassLight, "深色液态磨砂玻璃", "Dark liquid frosted glass")
        case .glassMist: return (false, true, .glassSlate, "雾白磨砂玻璃", "Mist-white frosted glass")
        case .glassSlate: return (true, true, .glassMist, "烟灰磨砂玻璃", "Smoke-gray frosted glass")
        }
    }
    var id: String { rawValue }
    var isDark: Bool { meta.isDark }
    var isGlass: Bool { meta.isGlass }
    var colorScheme: ColorScheme { isDark ? .dark : .light }
    var webThemeName: String { rawValue }
    var windowBackground: WeiBeiPlatformColor { WeiBeiNativePalette.paper(for: self) }
    var lightDarkPartner: WeiBeiAppearanceMode { meta.partner }
    var oppositeFamily: WeiBeiAppearanceMode { isGlass ? lightDarkPartner : (isDark ? .paper : .inkstone) }
    var toggled: WeiBeiAppearanceMode { Self.allCases[(Self.allCases.firstIndex(of: self)! + 1) % Self.allCases.count] }
    func label(language: WeiBeiInterfaceLanguage) -> String { WeiBeiAppearanceStyle.of(self).label { language.text($0, $1) } }
    func detail(language: WeiBeiInterfaceLanguage) -> String { language.text(meta.cn, meta.en) }
    func actionLabel(language: WeiBeiInterfaceLanguage) -> String { language.text("切换外观主题", "Switch appearance theme") }
}

@Observable
private final class WeiBeiThemeObservationState {
    var mode: WeiBeiAppearanceMode = .paper
    var glassIntensity: Double = 1.0
    var accentPreference: WeiBeiAccentPreference = .themeDefault
}

/// Live appearance used by theme colors. Update before publishing `appearanceMode`.
enum WeiBeiThemeRuntime {
    private static let state = WeiBeiThemeObservationState()
    static var mode: WeiBeiAppearanceMode { get { state.mode } set { state.mode = newValue } }
    static var accentPreference: WeiBeiAccentPreference { get { state.accentPreference } set { state.accentPreference = newValue } }
    static var customAccent: WeiBeiAccentColor? { WeiBeiNativePalette.resolvedCustomAccent(for: mode)?.color }
    static var glassIntensity: Double {
        get { state.glassIntensity }
        set {
            guard state.glassIntensity != newValue else { return }
            state.glassIntensity = newValue
            NotificationCenter.default.post(name: glassIntensityDidChangeNotification, object: nil)
        }
    }
    static var appliedGlassIntensity: CGFloat { max(0.02, CGFloat(glassIntensity)) }
    static let didChangeNotification = Notification.Name("WeiBeiThemeRuntimeDidChange")
    static let glassIntensityDidChangeNotification = Notification.Name("WeiBeiGlassIntensityDidChange")
}

enum WeiBeiTypography {
    static let englishDisplayFontName = "WeiBeiStele-Regular"
    static let englishMonoFontName = "WeiBeiSteleMono-Regular"

    enum TextScale: String, CaseIterable, Identifiable {
        case compact, scale95, standard, scale105, scale110, large, scale120, scale125
        case scale130, extraLarge, scale140, scale145, scale150, scale155, maximum
        private static let multipliers: [CGFloat] = [0.9, 0.95, 1.0, 1.05, 1.1, 1.15, 1.2, 1.25, 1.3, 1.35, 1.4, 1.45, 1.5, 1.55, 1.6]
        var id: String { rawValue }
        var multiplier: CGFloat { Self.multipliers[Self.allCases.firstIndex(of: self)!] }
        var nextLarger: TextScale? { stepped(by: 1) }
        var nextSmaller: TextScale? { stepped(by: -1) }
        func label(language: WeiBeiInterfaceLanguage) -> String {
            switch self {
            case .compact: return language.text("紧凑", "Compact")
            case .standard: return language.text("标准", "Standard")
            case .large: return language.text("大", "Large")
            case .extraLarge: return language.text("特大", "Extra Large")
            case .maximum: return language.text("最大", "Maximum")
            default: return "\(Int((multiplier * 100).rounded()))%"
            }
        }
        private func stepped(by delta: Int) -> TextScale? {
            guard let i = Self.allCases.firstIndex(of: self), Self.allCases.indices.contains(i + delta) else { return nil }
            return Self.allCases[i + delta]
        }
    }

    private static var didRegisterBundledFonts = false
    static func registerBundledFonts() {
        guard !didRegisterBundledFonts else { return }
        didRegisterBundledFonts = true
        for name in ["WeiBeiStele", "WeiBeiSteleMono"] {
            if let url = WeiBeiResources.bundle.url(forResource: name, withExtension: "ttf")
                ?? WeiBeiResources.bundle.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }
    static func brandFont(language: WeiBeiInterfaceLanguage, size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        language == .chinese ? .system(size: size, weight: weight, design: .serif) : englishBrandFont(size: size, weight: weight)
    }
    static func englishBrandFont(size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        registerBundledFonts()
        return .custom(englishDisplayFontName, size: size).weight(weight)
    }
    static func monoFont(language: WeiBeiInterfaceLanguage, size: CGFloat) -> Font {
        guard language == .english else { return .system(size: size, design: .monospaced) }
        registerBundledFonts()
        return .custom(englishMonoFontName, size: size)
    }
}

private struct WeiBeiTextScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }
private struct WeiBeiReduceMotionKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var weiBeiTextScale: CGFloat { get { self[WeiBeiTextScaleKey.self] } set { self[WeiBeiTextScaleKey.self] = newValue } }
    var weibeiReduceMotion: Bool { get { self[WeiBeiReduceMotionKey.self] } set { self[WeiBeiReduceMotionKey.self] = newValue } }
}

private struct WeiBeiScaledFontModifier: ViewModifier {
    enum Kind { case system(Font.Weight, Font.Design), brand(WeiBeiInterfaceLanguage, Font.Weight), mono(WeiBeiInterfaceLanguage) }
    @Environment(\.weiBeiTextScale) private var scale
    let size: CGFloat
    let kind: Kind
    func body(content: Content) -> some View {
        let s = size * scale
        switch kind {
        case let .system(w, d): content.font(.system(size: s, weight: w, design: d))
        case let .brand(lang, w): content.font(WeiBeiTypography.brandFont(language: lang, size: s, weight: w))
        case let .mono(lang): content.font(WeiBeiTypography.monoFont(language: lang, size: s))
        }
    }
}

enum WeiBeiTheme {
    private static func native(_ color: WeiBeiPlatformColor) -> Color { Color(weiBeiNativeColor: color) }
    static var paper: Color { native(WeiBeiNativePalette.paper()) }
    static var paperRaised: Color { native(WeiBeiNativePalette.paperRaised()) }
    static var paperInset: Color { native(WeiBeiNativePalette.paperInset()) }
    static var searchPanelFill: Color { native(WeiBeiNativePalette.searchPanelFill()) }
    static var searchFieldFill: Color { native(WeiBeiNativePalette.searchFieldFill()) }
    static var chrome: Color { native(WeiBeiNativePalette.chrome()) }
    static var ink: Color { native(WeiBeiNativePalette.ink()) }
    static var secondaryInk: Color { native(WeiBeiNativePalette.secondaryInk()) }
    static var tertiaryInk: Color { native(WeiBeiNativePalette.tertiaryInk()) }
    static var placeholderInk: Color { native(WeiBeiNativePalette.placeholderInk()) }
    static var hairline: Color { native(WeiBeiNativePalette.hairline()) }
    static var accent: Color { native(WeiBeiNativePalette.accent()) }
    static var accentSoft: Color { native(WeiBeiNativePalette.accentSoft()) }
    static var onAccent: Color { native(WeiBeiNativePalette.onAccent()) }
    static var failure: Color { native(WeiBeiNativePalette.defaultAccent()) }
    static var failureSoft: Color { native(WeiBeiNativePalette.defaultAccentSoft()) }
    static var link: Color { native(WeiBeiNativePalette.link()) }
    static var moss: Color { native(WeiBeiNativePalette.moss()) }
    static var codePaper: Color { native(WeiBeiNativePalette.codePaper()) }
    static var glassTint: Color { native(WeiBeiNativePalette.glassTint()) }
    static var glassHighlight: Color { native(WeiBeiNativePalette.glassHighlight()) }
    static var stone: Color { secondaryInk }
}

struct WeiBeiGlassForegroundSheet: View {
    let mode: WeiBeiAppearanceMode
    var body: some View {
        Group {
            if mode == .glassLight || mode == .glassDark {
                let base = Color(weiBeiNativeColor: WeiBeiNativePalette.paperRaised(for: mode).withAlphaComponent(1))
                LinearGradient(
                    colors: [base.opacity(mode == .glassLight ? 0.32 : 0.22), base.opacity(mode == .glassLight ? 0.18 : 0.13)],
                    startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.12)
                ).opacity(WeiBeiThemeRuntime.appliedGlassIntensity)
            } else { Color.clear }
        }.allowsHitTesting(false)
    }
}

struct WeiBeiThemeBackdrop: View {
    let mode: WeiBeiAppearanceMode
    var isFullScreen = false
    @ViewBuilder
    var body: some View {
        if mode.isGlass {
            ZStack {
                WeiBeiBehindWindowMaterial(mode: mode, isFullScreen: isFullScreen)
                Color(weiBeiNativeColor: WeiBeiNativePalette.glassBaseTint(for: mode))
                    .opacity(mode == .glassMist || mode == .glassSlate ? 1 : max(0.35, WeiBeiThemeRuntime.appliedGlassIntensity))
            }
        } else { Color(weiBeiNativeColor: WeiBeiNativePalette.paper(for: mode)) }
    }
}

private final class GlassIntensityObserver {
    var apply: (() -> Void)?
    private var observer: NSObjectProtocol?
    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: WeiBeiThemeRuntime.glassIntensityDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.apply?() }
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
}

#if targetEnvironment(macCatalyst)
private struct WeiBeiBehindWindowMaterial: UIViewRepresentable {
    let mode: WeiBeiAppearanceMode
    let isFullScreen: Bool
    func makeCoordinator() -> GlassIntensityObserver { GlassIntensityObserver() }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        context.coordinator.start()
        updateUIView(view, context: context)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.apply = { CatalystDesktopWindow.configure(mode: mode) }
        context.coordinator.apply?()
    }
}
#else
private struct WeiBeiBehindWindowMaterial: NSViewRepresentable {
    let mode: WeiBeiAppearanceMode
    let isFullScreen: Bool
    func makeCoordinator() -> GlassIntensityObserver { GlassIntensityObserver() }
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .active
        context.coordinator.start()
        updateNSView(view, context: context)
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        let apply = { [weak view] in
            guard let view else { return }
            let intensity = WeiBeiThemeRuntime.appliedGlassIntensity
            let spec: (NSVisualEffectView.Material, CGFloat) = switch mode {
            case .glassLight: (isFullScreen ? .windowBackground : .underWindowBackground, (isFullScreen ? 0.88 : 0.38) * intensity)
            case .glassDark: (.hudWindow, 0.58 * intensity)
            case .glassMist: (.popover, 1)
            case .glassSlate: (.hudWindow, 1)
            default: (.hudWindow, 0)
            }
            view.material = spec.0
            view.alphaValue = spec.1
        }
        context.coordinator.apply = apply
        apply()
    }
}
#endif

/// Single source of truth for all eight palettes, backed by an 8-row static table and custom accent cache.
enum WeiBeiNativePalette {
    static var current: WeiBeiAppearanceMode { WeiBeiThemeRuntime.mode }

    fileprivate struct ResolvedAccent {
        let color: WeiBeiAccentColor
        let platform, soft, onAccent, selectionFill: WeiBeiPlatformColor
        let css, selectionCSS: String
    }

    private struct PaletteTokens {
        let surfaces: (paper: WeiBeiPlatformColor, raised: WeiBeiPlatformColor, inset: WeiBeiPlatformColor, searchField: WeiBeiPlatformColor?, drawer: WeiBeiPlatformColor?)
        let inks: (primary: WeiBeiPlatformColor, secondary: WeiBeiPlatformColor, tertiary: WeiBeiPlatformColor, placeholder: WeiBeiPlatformColor, selected: WeiBeiPlatformColor?)
        let accents: (accent: WeiBeiPlatformColor, soft: WeiBeiPlatformColor, onAccent: WeiBeiPlatformColor, link: WeiBeiPlatformColor, moss: WeiBeiPlatformColor)
        let chrome: (bar: WeiBeiPlatformColor, hairline: WeiBeiPlatformColor, divider: WeiBeiPlatformColor, code: WeiBeiPlatformColor, tint: WeiBeiPlatformColor, highlight: WeiBeiPlatformColor, mask: WeiBeiPlatformColor?)
        let selectionAlpha: CGFloat
        let css: (paper: String, raised: String, ink: String, muted: String, link: String)
    }

    private struct ResolvedMode {
        let t: PaletteTokens
        let searchPanelFill, searchFieldFill, searchFieldStroke, drawerSurface: WeiBeiPlatformColor
        let documentMaskFill, dividerFill, selectedText, defaultSelectionFill: WeiBeiPlatformColor
        let defaultAccentColor: WeiBeiAccentColor
        let defaultAccentCSS, defaultSelectionCSS: String

        init(_ mode: WeiBeiAppearanceMode, _ t: PaletteTokens) {
            self.t = t
            searchPanelFill = mode.isGlass ? t.chrome.tint : t.surfaces.raised
            searchFieldFill = t.surfaces.searchField ?? t.surfaces.inset
            searchFieldStroke = t.chrome.hairline.withAlphaComponent(mode.isDark ? 0.58 : 0.42)
            drawerSurface = t.surfaces.drawer ?? t.surfaces.paper
            documentMaskFill = t.chrome.mask ?? t.surfaces.paper
            dividerFill = mode.isGlass ? t.surfaces.paper : t.surfaces.paper.withAlphaComponent(0.96)
            selectedText = t.inks.selected ?? t.inks.primary
            defaultAccentColor = WeiBeiAccentColor(platformColor: t.accents.accent)!
            defaultSelectionFill = t.accents.accent.withAlphaComponent(t.selectionAlpha)
            defaultAccentCSS = weiBeiCSSColor(t.accents.accent)
            defaultSelectionCSS = weiBeiCSSColor(defaultSelectionFill)
        }
    }

    private static func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> WeiBeiPlatformColor { weiBeiColor(red: r, green: g, blue: b, alpha: a) }
    private static func w(_ white: CGFloat, _ a: CGFloat = 1) -> WeiBeiPlatformColor { weiBeiColor(white: white, alpha: a) }
    private static let glassOnAccent = c(0.975, 0.985, 1.000)
    private static let clearGlassLightBaseTint = c(0.94, 0.98, 1.00, 0.02)
    private static let clearGlassDarkBaseTint = c(0.025, 0.040, 0.065, 0.28)

    private static let table: [WeiBeiAppearanceMode: ResolvedMode] = {
        let xuan = PaletteTokens(
            surfaces: (c(0.972, 0.962, 0.942), c(0.992, 0.988, 0.978), c(0.930, 0.918, 0.892), nil, nil),
            inks: (c(0.145, 0.140, 0.128), c(0.360, 0.345, 0.320), c(0.500, 0.480, 0.450), c(0.430, 0.410, 0.380), nil),
            accents: (c(0.540, 0.145, 0.110), c(0.540, 0.145, 0.110, 0.09), c(0.969, 0.949, 0.918), c(0.200, 0.320, 0.390), c(0.250, 0.380, 0.310)),
            chrome: (c(0.140, 0.138, 0.132), c(0.420, 0.400, 0.360, 0.22), c(0.420, 0.400, 0.360, 0.14), c(0.160, 0.150, 0.130, 0.050), c(0.988, 0.984, 0.974), c(0.995, 0.992, 0.986), nil),
            selectionAlpha: 0.18, css: ("#f8f5f0", "#fdfcf9", "#25231f", "rgba(90,86,78,.74)", "#335266")
        )
        let stele = PaletteTokens(
            surfaces: (c(0.086, 0.094, 0.110), c(0.118, 0.133, 0.157), c(0.145, 0.165, 0.196), nil, nil),
            inks: (c(0.824, 0.839, 0.863), c(0.604, 0.631, 0.671), c(0.430, 0.460, 0.510), c(0.659, 0.686, 0.722), c(0.930, 0.940, 0.955)),
            accents: (c(0.690, 0.250, 0.200), c(0.353, 0.165, 0.157, 0.58), c(0.910, 0.925, 0.941), c(0.722, 0.769, 0.816), c(0.561, 0.627, 0.416)),
            chrome: (c(0.063, 0.071, 0.090), c(0.227, 0.255, 0.298, 0.78), c(0.220, 0.250, 0.300, 0.28), c(0.102, 0.118, 0.141, 0.94), c(0.110, 0.125, 0.149), c(0.243, 0.275, 0.322), c(0.58, 0.60, 0.64)),
            selectionAlpha: 0.32, css: ("#16181c", "#1e2228", "#d2d6dc", "rgba(154,161,171,.88)", "#b8c4d0")
        )
        let rows: [WeiBeiAppearanceMode: PaletteTokens] = [
            .paper: PaletteTokens(
                surfaces: (c(0.955, 0.918, 0.835), c(0.976, 0.944, 0.872), c(0.908, 0.858, 0.748), nil, nil),
                inks: (c(0.115, 0.095, 0.080), c(0.335, 0.285, 0.245), c(0.490, 0.430, 0.365), c(0.405, 0.345, 0.290), nil),
                accents: (c(0.570, 0.150, 0.105), c(0.570, 0.150, 0.105, 0.10), c(0.973, 0.918, 0.831), c(0.190, 0.330, 0.410), c(0.230, 0.385, 0.300)),
                chrome: (c(0.155, 0.145, 0.130), c(0.500, 0.380, 0.260, 0.24), c(0.500, 0.380, 0.260, 0.13), c(0.180, 0.145, 0.115, 0.055), c(0.982, 0.948, 0.875), c(0.992, 0.970, 0.918), nil),
                selectionAlpha: 0.20, css: ("#f4ead5", "#f9f1de", "#1d1814", "rgba(58,46,38,.72)", "#31566b")
            ),
            .xuan: xuan,
            .inkstone: PaletteTokens(
                surfaces: (c(0.059, 0.059, 0.059), c(0.082, 0.082, 0.082), c(0.110, 0.110, 0.110), nil, nil),
                inks: (c(0.843, 0.796, 0.690), c(0.608, 0.569, 0.471), c(0.435, 0.400, 0.333), c(0.686, 0.643, 0.549), c(0.961, 0.906, 0.784)),
                accents: (c(0.651, 0.212, 0.169), c(0.361, 0.149, 0.129, 0.62), c(0.953, 0.871, 0.761), c(0.784, 0.725, 0.541), c(0.722, 0.541, 0.259)),
                chrome: (c(0.043, 0.043, 0.043), c(0.227, 0.200, 0.157, 0.72), c(0.230, 0.200, 0.155, 0.24), c(0.090, 0.090, 0.090, 0.92), c(0.102, 0.094, 0.078), c(0.227, 0.200, 0.157), c(0.66, 0.61, 0.50)),
                selectionAlpha: 0.35, css: ("#0f0f0f", "#151515", "#d7cbb0", "rgba(155,145,120,.88)", "#c8b98a")
            ),
            .stele: stele,
            .glassLight: PaletteTokens(
                surfaces: (.clear, c(0.965, 0.980, 1.000, 0.30), c(0.700, 0.760, 0.830, 0.24), c(0.93, 0.96, 1.00, 0.72), c(0.94, 0.97, 1.00, 0.30)),
                inks: (c(0.090, 0.115, 0.150, 0.96), c(0.275, 0.315, 0.370, 0.92), c(0.430, 0.480, 0.550, 0.82), c(0.390, 0.440, 0.510, 0.88), nil),
                accents: (c(0.610, 0.155, 0.115), c(0.610, 0.155, 0.115, 0.11), glassOnAccent, c(0.120, 0.355, 0.540), c(0.190, 0.420, 0.335)),
                chrome: (c(0.090, 0.115, 0.150), c(0.280, 0.350, 0.440, 0.24), c(0.250, 0.340, 0.440, 0.18), w(0.150, 0.055), c(0.820, 0.910, 1.000), w(1.000), c(0.82, 0.86, 0.91)),
                selectionAlpha: 0.20, css: ("rgba(230,240,250,.52)", "rgba(248,251,255,.60)", "#171d26", "rgba(62,74,90,.78)", "#1f5a89")
            ),
            .glassDark: PaletteTokens(
                surfaces: (.clear, c(0.105, 0.135, 0.185, 0.16), c(0.180, 0.230, 0.310, 0.16), c(0.07, 0.10, 0.15, 0.78), c(0.055, 0.075, 0.105, 0.22)),
                inks: (c(0.910, 0.935, 0.975, 0.98), c(0.680, 0.730, 0.800, 0.94), c(0.480, 0.550, 0.640, 0.86), c(0.600, 0.665, 0.750, 0.90), c(0.955, 0.975, 1.000)),
                accents: (c(0.920, 0.335, 0.275), c(0.620, 0.190, 0.165, 0.42), glassOnAccent, c(0.490, 0.745, 0.960), c(0.520, 0.750, 0.565)),
                chrome: (c(0.025, 0.035, 0.055, 0.92), c(0.790, 0.860, 0.950, 0.26), c(0.700, 0.820, 0.950, 0.19), w(0.020, 0.42), c(0.150, 0.210, 0.300), c(0.720, 0.840, 0.970), c(0.56, 0.60, 0.67)),
                selectionAlpha: 0.34, css: ("rgba(12,16,24,.36)", "rgba(27,35,48,.40)", "#e8eef9", "rgba(174,186,204,.88)", "#7dbeF5")
            ),
            .glassMist: PaletteTokens(
                surfaces: (.clear, c(0.965, 0.961, 0.949, 0.55), c(0.700, 0.690, 0.660, 0.16), c(0.99, 0.98, 0.96, 0.78), c(0.965, 0.961, 0.949, 0.42)),
                inks: xuan.inks, accents: (xuan.accents.accent, xuan.accents.soft, glassOnAccent, xuan.accents.link, xuan.accents.moss),
                chrome: (xuan.chrome.bar, c(0.360, 0.350, 0.320, 0.18), c(0.360, 0.350, 0.320, 0.14), w(0.150, 0.050), c(0.965, 0.961, 0.949), w(1.000), c(0.89, 0.88, 0.85)),
                selectionAlpha: 0.18, css: ("rgba(246,245,242,.38)", "rgba(246,245,242,.55)", xuan.css.ink, xuan.css.muted, xuan.css.link)
            ),
            .glassSlate: PaletteTokens(
                surfaces: (.clear, c(0.157, 0.157, 0.149, 0.55), c(0.240, 0.240, 0.225, 0.20), c(0.09, 0.09, 0.085, 0.78), c(0.157, 0.157, 0.149, 0.44)),
                inks: (c(0.914, 0.902, 0.867), c(0.722, 0.710, 0.675), c(0.580, 0.573, 0.549), c(0.722, 0.710, 0.675), c(0.955, 0.975, 1.000)),
                accents: (stele.accents.accent, stele.accents.soft, glassOnAccent, c(0.800, 0.784, 0.714), stele.accents.moss),
                chrome: (c(0.110, 0.110, 0.102), c(0.780, 0.769, 0.729, 0.14), c(0.780, 0.769, 0.729, 0.14), c(0.125, 0.125, 0.118, 0.72), c(0.157, 0.157, 0.149), c(0.780, 0.769, 0.729), c(0.62, 0.61, 0.58)),
                selectionAlpha: 0.32, css: ("rgba(40,40,38,.40)", "rgba(40,40,38,.55)", "#e9e6dd", "rgba(184,181,172,.88)", "#ccc8b6")
            ),
        ]
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.key, ResolvedMode($0.key, $0.value)) })
    }()

    private static let accentCacheLock = NSLock()
    private static var cachedPreference: WeiBeiAccentPreference?
    private static var cachedAccents: [WeiBeiAppearanceMode: ResolvedAccent] = [:]

    private static func mode(_ m: WeiBeiAppearanceMode) -> ResolvedMode { table[m]! }
    fileprivate static func defaultAccentColor(for m: WeiBeiAppearanceMode) -> WeiBeiAccentColor { mode(m).defaultAccentColor }

    fileprivate static func resolvedCustomAccent(for m: WeiBeiAppearanceMode) -> ResolvedAccent? {
        let preference = WeiBeiThemeRuntime.accentPreference
        guard preference != .themeDefault else { return nil }
        accentCacheLock.lock()
        defer { accentCacheLock.unlock() }
        if cachedPreference != preference {
            cachedPreference = preference
            cachedAccents.removeAll(keepingCapacity: true)
        }
        if let hit = cachedAccents[m] { return hit }
        guard let color = preference.customColor(for: m) else { return nil }
        let platform = color.platformColor, selectionFill = platform.withAlphaComponent(mode(m).t.selectionAlpha)
        let resolved = ResolvedAccent(
            color: color, platform: platform, soft: platform.withAlphaComponent(m.isDark ? 0.25 : 0.10),
            onAccent: color.contrastingForeground, selectionFill: selectionFill,
            css: weiBeiCSSColor(platform), selectionCSS: weiBeiCSSColor(selectionFill)
        )
        cachedAccents[m] = resolved
        return resolved
    }

    static func paper(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.surfaces.paper }
    static func paperRaised(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.surfaces.raised }
    static func paperInset(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.surfaces.inset }
    static func searchPanelFill(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).searchPanelFill }
    static func searchFieldFill(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).searchFieldFill }
    static func searchFieldStroke(for m: WeiBeiAppearanceMode = current, active: Bool = false) -> WeiBeiPlatformColor { mode(m).searchFieldStroke }
    static func drawerSurface(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).drawerSurface }
    static func foregroundWorkspaceSurface(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.surfaces.paper }
    static func ink(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.inks.primary }
    static func secondaryInk(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.inks.secondary }
    static func tertiaryInk(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.inks.tertiary }
    static func placeholderInk(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.inks.placeholder }
    static func hairline(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.chrome.hairline }
    static func defaultAccent(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.accents.accent }
    static func defaultAccentSoft(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.accents.soft }
    static func link(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.accents.link }
    static func chrome(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.chrome.bar }
    static func moss(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.accents.moss }
    static func codePaper(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.chrome.code }
    static func glassTint(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.chrome.tint }
    static func glassHighlight(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.chrome.highlight }
    static func documentMaskFill(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).documentMaskFill }
    static func dividerFill(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).dividerFill }
    static func dividerLine(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).t.chrome.divider }
    static func selectedText(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { mode(m).selectedText }
    static func accent(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { resolvedCustomAccent(for: m)?.platform ?? mode(m).t.accents.accent }
    static func accentSoft(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { resolvedCustomAccent(for: m)?.soft ?? mode(m).t.accents.soft }
    static func onAccent(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { resolvedCustomAccent(for: m)?.onAccent ?? mode(m).t.accents.onAccent }
    static func selectionFill(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor { resolvedCustomAccent(for: m)?.selectionFill ?? mode(m).defaultSelectionFill }
    static func glassBaseTint(for m: WeiBeiAppearanceMode = current) -> WeiBeiPlatformColor {
        switch m {
        case .glassLight: return clearGlassLightBaseTint
        case .glassDark: return clearGlassDarkBaseTint
        case .glassMist:
            let i = WeiBeiThemeRuntime.glassIntensity
            return c(0.965, 0.961, 0.949, 0.20 * i * i)
        case .glassSlate:
            let i = WeiBeiThemeRuntime.glassIntensity
            return c(0.157, 0.157, 0.149, 0.25 * i * i)
        default: return .clear
        }
    }
    static func cssHex(for m: WeiBeiAppearanceMode = current) -> (
        paper: String, paperRaised: String, ink: String, muted: String, accent: String, link: String, selection: String
    ) {
        let r = mode(m), custom = resolvedCustomAccent(for: m)
        return (r.t.css.paper, r.t.css.raised, r.t.css.ink, r.t.css.muted,
                custom?.css ?? r.defaultAccentCSS, r.t.css.link, custom?.selectionCSS ?? r.defaultSelectionCSS)
    }
}

enum WeiBeiMetric {
    static let iconButton: CGFloat = 26, inputHeight: CGFloat = 30, controlRadius: CGFloat = 8
    static let topBarHeight: CGFloat = 36, courseDrawerWidth: CGFloat = 252, minimumWorkspaceWidth: CGFloat = 520
}

extension WeiBeiMotionTokens.Cubic {
    func animation(_ duration: TimeInterval) -> Animation { .timingCurve(x1, y1, x2, y2, duration: duration) }
    var mediaTiming: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: Float(x1), Float(y1), Float(x2), Float(y2)) }
    var cssTiming: String { "cubic-bezier(\(x1), \(y1), \(x2), \(y2))" }
    func progress(_ fraction: Double) -> Double {
        guard fraction > 0 else { return 0 }
        guard fraction < 1 else { return 1 }
        func sample(_ a: Double, _ b: Double, at t: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
        }
        var low = 0.0, high = 1.0
        for _ in 0..<12 {
            let mid = (low + high) / 2
            if sample(x1, x2, at: mid) < fraction { low = mid } else { high = mid }
        }
        return sample(y1, y2, at: (low + high) / 2)
    }
}

enum WeiBeiMotion {
    enum Size { case small, medium, large }
    static let press = WeiBeiMotionTokens.easeOut.animation(WeiBeiMotionTokens.durationControl)
    static let hover = press, tabUnderline = layout
    static let feedback = WeiBeiMotionTokens.easeOutStrong.animation(WeiBeiMotionTokens.durationSmExit)
    static let layoutDuration = WeiBeiMotionTokens.durationMdExit, settleDuration = layoutDuration * 1.5
    static let layout = WeiBeiMotionTokens.easeInOut.animation(layoutDuration)
    static let appearance = WeiBeiMotionTokens.easeInOut.animation(WeiBeiMotionTokens.durationControl)
    static let fade = WeiBeiMotionTokens.easeOut.animation(WeiBeiMotionTokens.durationSmExit)
    static let reorderSettle = Animation.interpolatingSpring(duration: settleDuration, bounce: 0.12)
    static func visibilityDuration(_ visible: Bool, size: Size = .small) -> TimeInterval {
        switch size {
        case .small: return visible ? WeiBeiMotionTokens.durationSm : WeiBeiMotionTokens.durationSmExit
        case .medium: return visible ? WeiBeiMotionTokens.durationMd : WeiBeiMotionTokens.durationMdExit
        case .large: return visible ? WeiBeiMotionTokens.durationLg : WeiBeiMotionTokens.durationLgExit
        }
    }
    static func visibility(_ visible: Bool, size: Size = .small) -> Animation {
        (visible ? WeiBeiMotionTokens.easeOut : WeiBeiMotionTokens.easeIn).animation(visibilityDuration(visible, size: size))
    }
}

private struct WeiBeiParameterizedMotionScope: ViewModifier {
    let preference: WeiBeiMotionPreference
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    func body(content: Content) -> some View {
        let reduce = preference.resolvesReduceMotion(systemReduceMotion: systemReduceMotion)
        content.environment(\.weibeiReduceMotion, reduce).transaction { t in
            guard reduce else { return }
            t.animation = nil
            t.disablesAnimations = true
        }
    }
}

private struct WeiBeiStoreMotionScope: ViewModifier {
    @EnvironmentObject private var store: WorkspaceStore
    func body(content: Content) -> some View { content.modifier(WeiBeiParameterizedMotionScope(preference: store.motionPreference)) }
}

private struct WeiBeiReducedFade<Value: Equatable>: ViewModifier {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    let value: Value
    func body(content: Content) -> some View { content.transaction(value: value) { if reduceMotion { $0.animation = WeiBeiMotion.fade } } }
}

struct WeiBeiThemeLayoutPreview: View {
    let mode: WeiBeiAppearanceMode
    var body: some View {
        let col: (WeiBeiPlatformColor) -> Color = { Color(weiBeiNativeColor: $0) }
        let paper = col(mode.isGlass ? WeiBeiNativePalette.drawerSurface(for: mode) : WeiBeiNativePalette.paper(for: mode))
        let raised = col(WeiBeiNativePalette.paperRaised(for: mode)), inset = col(WeiBeiNativePalette.paperInset(for: mode))
        let ink = col(WeiBeiNativePalette.ink(for: mode)), hairline = col(WeiBeiNativePalette.hairline(for: mode))
        let accent = col(WeiBeiNativePalette.accent(for: mode))
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                dots(3, ink.opacity(0.22)).frame(width: 28, alignment: .leading)
                Spacer(minLength: 2)
                dots(3, accent.opacity(0.85)).padding(.horizontal, 5).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(inset.opacity(0.85)))
                Spacer(minLength: 2)
                dots(2, ink.opacity(0.22)).frame(width: 22, alignment: .trailing)
            }.padding(.horizontal, 6).frame(height: 11).background(paper)
            Rectangle().fill(hairline.opacity(0.55)).frame(height: 1)
            HStack(spacing: 0) {
                pane(5, paper) {
                    Capsule().fill(ink.opacity(0.42)).frame(width: 28, height: 3)
                    Capsule().fill(accent.opacity(0.75)).frame(width: 12, height: 1.5).padding(.bottom, 1)
                    lines([0.95, 0.88, 0.92], ink)
                    RoundedRectangle(cornerRadius: 2, style: .continuous).fill(ink.opacity(mode.isDark ? 0.22 : 0.10)).frame(height: 16).padding(.vertical, 1)
                    lines([0.78, 0.65], ink)
                }
                Rectangle().fill(hairline.opacity(0.50)).frame(width: 1)
                pane(4, raised.opacity(0.55)) {
                    Capsule().fill(ink.opacity(0.22)).frame(width: 14, height: 2)
                    bubble(.trailing, accent.opacity(mode.isDark ? 0.35 : 0.22), 0.72)
                    bubble(.leading, inset.opacity(0.95), 0.88)
                    bubble(.leading, inset.opacity(0.80), 0.64)
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(hairline.opacity(0.55), lineWidth: 1)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(raised.opacity(0.55))).frame(height: 8)
                }
                Rectangle().fill(hairline.opacity(0.50)).frame(width: 1)
                pane(4, raised.opacity(0.40)) {
                    Capsule().fill(ink.opacity(0.28)).frame(width: 16, height: 2)
                    lines([0.90, 0.75, 0.82, 0.55], ink)
                }
            }.frame(maxHeight: .infinity)
        }.background(paper).allowsHitTesting(false)
    }

    private func pane<C: View>(_ h: CGFloat, _ fill: Color, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            content()
            Spacer(minLength: 0)
        }.padding(.horizontal, h).padding(.vertical, 5).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(fill)
    }
    private func dots(_ n: Int, _ fill: Color) -> some View {
        HStack(spacing: 3) { ForEach(0..<n, id: \.self) { _ in RoundedRectangle(cornerRadius: 1.5, style: .continuous).fill(fill).frame(width: 5, height: 5) } }
    }
    private func lines(_ fractions: [CGFloat], _ ink: Color) -> some View {
        ForEach(Array(fractions.enumerated()), id: \.offset) { _, f in
            Capsule().fill(ink.opacity(0.16)).frame(maxWidth: .infinity, alignment: .leading).frame(height: 2).padding(.trailing, max(0, (1 - f) * 48))
        }
    }
    private func bubble(_ align: HorizontalAlignment, _ fill: Color, _ width: CGFloat) -> some View {
        HStack {
            if align == .trailing { Spacer(minLength: 0) }
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(fill).frame(height: 7).frame(maxWidth: .infinity)
                .padding(align == .trailing ? .leading : .trailing, max(0, (1 - width) * 28))
            if align == .leading { Spacer(minLength: 0) }
        }
    }
}

enum WeiBeiTransition {
    static let sidePanel = AnyTransition.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity), removal: .move(edge: .leading).combined(with: .opacity))
    static let commandPalette = AnyTransition.asymmetric(
        insertion: reveal(0, -10, 0.982, 2, .top).animation(WeiBeiMotionTokens.easeOut.animation(WeiBeiMotionTokens.durationMdExit)),
        removal: reveal(0, -5, 0.992, 1, .top).animation(WeiBeiMotion.visibility(false))
    )
    static let floating = pair((0, 6, 0.965, 1.4, .center), (0, 3, 0.985, 0.8, .center))
    static let drawer = pair((0, 18, 0.988, 1.4, .bottom), (0, 10, 0.994, 0.8, .bottom))
    static let rightPanel = pair((16, 0, 0.994, 1.2, .trailing), (10, 0, 0.996, 0.8, .trailing))
    static let layout = pair((0, 6, 1, 0, .center), (0, -2, 1, 0, .center))
    static let rail = pair((0, 6, 1, 0, .top), (0, -2, 1, 0, .top))
    static let message = pair((0, 6, 1, 0, .bottom), (0, -3, 1, 0, .top))
    private typealias Spec = (CGFloat, CGFloat, CGFloat, CGFloat, UnitPoint)
    private static func pair(_ ins: Spec, _ rem: Spec) -> AnyTransition {
        .asymmetric(insertion: reveal(ins.0, ins.1, ins.2, ins.3, ins.4), removal: reveal(rem.0, rem.1, rem.2, rem.3, rem.4))
    }
    private static func reveal(_ x: CGFloat, _ y: CGFloat, _ scale: CGFloat, _ blur: CGFloat, _ anchor: UnitPoint) -> AnyTransition {
        .modifier(active: WeiBeiRevealModifier(opacity: 0, x: x, y: y, scale: scale, blur: blur, anchor: anchor),
                  identity: WeiBeiRevealModifier(opacity: 1, x: 0, y: 0, scale: 1, blur: 0, anchor: anchor))
    }
}

private struct WeiBeiRevealModifier: ViewModifier {
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    var opacity: Double
    var x, y, scale, blur: CGFloat
    var anchor: UnitPoint
    func body(content: Content) -> some View {
        content.opacity(opacity).offset(x: reduceMotion ? 0 : x, y: reduceMotion ? 0 : y)
            .scaleEffect(reduceMotion ? 1 : scale, anchor: anchor).blur(radius: reduceMotion ? 0 : blur)
    }
}

struct WeiBeiGlassHeaderBackground: View {
    var paperOpacity: Double = 0.72, materialOpacity: Double = 0.14
    var appearanceMode: WeiBeiAppearanceMode = WeiBeiThemeRuntime.mode
    var body: some View {
        ZStack {
            if appearanceMode.isGlass { Color.clear }
            else if appearanceMode.isDark { Rectangle().fill(WeiBeiTheme.paper) }
            else {
                Rectangle().fill(.regularMaterial).opacity(materialOpacity)
                Rectangle().fill(WeiBeiTheme.paperRaised.opacity(min(0.48, max(0.20, paperOpacity * 0.42))))
                LinearGradient(colors: [WeiBeiTheme.glassHighlight.opacity(0.20), WeiBeiTheme.glassTint.opacity(0.24),
                                        WeiBeiTheme.paperRaised.opacity(0.13), WeiBeiTheme.paper.opacity(0.04)], startPoint: .top, endPoint: .bottom)
                Rectangle().fill(WeiBeiTheme.paperInset.opacity(0.018))
            }
        }
    }
}

struct WeiBeiHeaderHandoffFade: View {
    var height: CGFloat = 18, opacity: Double = 1
    var appearanceMode: WeiBeiAppearanceMode = WeiBeiThemeRuntime.mode
    var body: some View {
        let colors: [Color] = appearanceMode.isGlass ? [.clear, .clear]
            : appearanceMode.isDark ? [WeiBeiTheme.paper.opacity(0.55 * opacity), WeiBeiTheme.paper.opacity(0.22 * opacity), .clear]
            : [WeiBeiTheme.glassTint.opacity(0.16 * opacity), WeiBeiTheme.paperRaised.opacity(0.13 * opacity),
               WeiBeiTheme.paper.opacity(0.08 * opacity), .clear]
        LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom).frame(height: height).allowsHitTesting(false)
    }
}

struct WeiBeiEtchedBackdrop<Shape: InsettableShape>: View {
    @Environment(\.colorScheme) private var colorScheme
    let shape: Shape
    var fill: Color
    var stroke: Color = .clear
    var showsContactShadow = false
    init(shape: Shape, fill: Color, stroke: Color = .clear, showsContactShadow: Bool = false) {
        self.shape = shape
        self.fill = fill
        self.stroke = stroke
        self.showsContactShadow = showsContactShadow
    }
    var body: some View {
        let dark = colorScheme == .dark
        ZStack {
            shape.fill(fill)
            LinearGradient(colors: [WeiBeiTheme.glassHighlight.opacity(dark ? 0.20 : 0.34), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.6)).clipShape(shape)
        }
        .clipShape(shape)
        .overlay(alignment: .bottom) { shape.stroke(WeiBeiTheme.paperInset.opacity(dark ? 0.50 : 0.52), lineWidth: 1).padding(0.5) }
        .overlay { shape.stroke(stroke, lineWidth: 1) }
        .shadow(color: WeiBeiTheme.ink.opacity(showsContactShadow ? (dark ? 0.24 : 0.10) : 0), radius: 1.5, y: 1)
    }
}

private struct WeiBeiButtonChrome: ViewModifier {
    let isEnabled, isPressed: Bool
    let pressedScale: CGFloat
    var hoverScale: CGFloat = 1, animatesHover = true
    @Binding var hovering: Bool
    func body(content: Content) -> some View {
        content.scaleEffect(isPressed ? pressedScale : hovering ? hoverScale : 1)
            .animation(WeiBeiMotion.press, value: isPressed)
            .animation(animatesHover ? WeiBeiMotion.hover : nil, value: hovering)
            .onHover { hovering = isEnabled && $0 }
            .onChange(of: isEnabled) { _, enabled in if !enabled { hovering = false } }
    }
}

private func weiBeiPrimaryFill(isEnabled: Bool, pressed: Bool, hovering: Bool, dark: Bool, disabledAlpha: Double) -> Color {
    guard isEnabled else { return disabledAlpha > 0 ? WeiBeiTheme.accent.opacity(disabledAlpha) : .clear }
    return pressed ? WeiBeiTheme.accent.opacity(dark ? 0.78 : 0.86)
        : hovering ? WeiBeiTheme.accent.opacity(dark ? 0.86 : 0.92) : WeiBeiTheme.accent
}

enum WeiBeiIconButtonProminence { case neutral, primary }

struct WeiBeiIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var active = false
    var size = WeiBeiMetric.iconButton
    var prominence: WeiBeiIconButtonProminence = .neutral
    var cornerRadius: CGFloat = 6
    func makeBody(configuration: Configuration) -> some View {
        WeiBeiIconButtonBody(label: configuration.label, isPressed: configuration.isPressed, isEnabled: isEnabled,
                             active: active, size: size, prominence: prominence, cornerRadius: cornerRadius) { EmptyView() }
    }
}

struct WeiBeiIconButtonBody<Label: View, HitArea: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.weiBeiTextScale) private var textScale
    let label: Label
    let isPressed, isEnabled, active: Bool
    let size: CGFloat
    let prominence: WeiBeiIconButtonProminence
    let cornerRadius: CGFloat
    @ViewBuilder var hitArea: () -> HitArea
    @State private var hovering = false

    var body: some View {
        let dark = colorScheme == .dark, pressed = isPressed
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let fg: Color = !isEnabled ? WeiBeiTheme.tertiaryInk.opacity(0.58)
            : prominence == .primary ? WeiBeiTheme.onAccent
            : active ? WeiBeiTheme.accent : (pressed || hovering) ? WeiBeiTheme.ink : WeiBeiTheme.secondaryInk
        let activeAlpha = dark ? (pressed ? 0.72 : hovering ? 0.58 : 0.42) : (pressed ? 0.86 : hovering ? 0.68 : 0.52)
        let fill: Color = !isEnabled ? .clear
            : active ? WeiBeiTheme.accentSoft.opacity(activeAlpha)
            : pressed ? WeiBeiTheme.paperInset.opacity(0.46) : hovering ? WeiBeiTheme.paperInset.opacity(dark ? 0.34 : 0.28) : .clear
        let border: Color = !isEnabled ? .clear
            : active ? WeiBeiTheme.accent.opacity(hovering ? (dark ? 0.50 : 0.42) : (dark ? 0.34 : 0.25))
            : hovering ? WeiBeiTheme.hairline.opacity(dark ? 0.92 : 0.72) : .clear
        label.weiBeiText(13, weight: .semibold)
            .frame(width: size * textScale, height: size * textScale).contentShape(Rectangle()).foregroundStyle(fg)
            .background {
                if prominence == .primary {
                    shape.fill(weiBeiPrimaryFill(isEnabled: isEnabled, pressed: pressed, hovering: hovering, dark: dark, disabledAlpha: 0))
                } else if active || hovering || pressed {
                    WeiBeiEtchedBackdrop(shape: shape, fill: fill, stroke: border, showsContactShadow: !pressed)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .overlay { hitArea() }
            .modifier(WeiBeiButtonChrome(isEnabled: isEnabled, isPressed: pressed, pressedScale: 0.94, hoverScale: 1.015, hovering: $hovering))
    }
}

struct WeiBeiTextActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var active = false
    var fontSize: CGFloat = 11, height: CGFloat = 24, horizontalPadding: CGFloat = 8
    var neutralHoverWhenInactive = false
    var idleOpacity: Double = 0.20
    var cornerRadius: CGFloat = WeiBeiMetric.controlRadius
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let fill: Color = (active || pressed) ? WeiBeiTheme.accentSoft
            : hovering ? (neutralHoverWhenInactive ? WeiBeiTheme.paperInset.opacity(0.40) : WeiBeiTheme.accentSoft)
            : WeiBeiTheme.paperInset.opacity(idleOpacity)
        configuration.label.weiBeiText(fontSize, weight: .medium)
            .foregroundStyle(isEnabled ? (active ? WeiBeiTheme.accent : WeiBeiTheme.secondaryInk) : WeiBeiTheme.tertiaryInk.opacity(0.60))
            .padding(.horizontal, horizontalPadding).frame(minWidth: height).frame(height: height).contentShape(Rectangle())
            .background(fill).clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .shadow(color: WeiBeiTheme.ink.opacity(hovering ? 0.08 : 0), radius: 2, y: 1)
            .modifier(WeiBeiButtonChrome(isEnabled: isEnabled, isPressed: pressed, pressedScale: 0.98, animatesHover: false, hovering: $hovering))
    }
}

struct WeiBeiDialogButtonStyle: ButtonStyle {
    enum Prominence { case primary, secondary }
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    var prominence: Prominence = .secondary
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: WeiBeiMetric.controlRadius, style: .continuous)
        let pressed = configuration.isPressed, primary = prominence == .primary
        let fg: Color = !isEnabled
            ? (primary ? WeiBeiTheme.onAccent.opacity(0.66) : WeiBeiTheme.tertiaryInk.opacity(0.60))
            : primary ? WeiBeiTheme.onAccent : (hovering ? WeiBeiTheme.ink : WeiBeiTheme.secondaryInk)
        configuration.label.weiBeiText(12, weight: primary ? .semibold : .medium)
            .foregroundStyle(fg).padding(.horizontal, 14).frame(height: 28)
            .background {
                if primary {
                    shape.fill(weiBeiPrimaryFill(isEnabled: isEnabled, pressed: pressed, hovering: hovering, dark: colorScheme == .dark, disabledAlpha: 0.38))
                } else {
                    WeiBeiEtchedBackdrop(
                        shape: shape,
                        fill: WeiBeiTheme.paperInset.opacity(!isEnabled ? 0.16 : pressed ? 0.40 : hovering ? 0.34 : 0.22),
                        stroke: WeiBeiTheme.hairline.opacity(!isEnabled ? 0.28 : (hovering || pressed) ? 0.55 : 0.40),
                        showsContactShadow: isEnabled && hovering && !pressed
                    )
                }
            }
            .clipShape(shape)
            .modifier(WeiBeiButtonChrome(isEnabled: isEnabled, isPressed: pressed, pressedScale: 0.97, hovering: $hovering))
    }
}

struct WeiBeiFittedSheetPresentation: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) { content.presentationSizing(.fitted) } else { content }
    }
}

extension View {
    func weiBeiText(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(WeiBeiScaledFontModifier(size: size, kind: .system(weight, design)))
    }
    func weiBeiBrandFont(language: WeiBeiInterfaceLanguage, size: CGFloat, weight: Font.Weight = .semibold) -> some View {
        modifier(WeiBeiScaledFontModifier(size: size, kind: .brand(language, weight)))
    }
    func weiBeiEnglishBrandFont(size: CGFloat, weight: Font.Weight = .semibold) -> some View {
        modifier(WeiBeiScaledFontModifier(size: size, kind: .brand(.english, weight)))
    }
    func weiBeiMonoFont(language: WeiBeiInterfaceLanguage, size: CGFloat) -> some View {
        modifier(WeiBeiScaledFontModifier(size: size, kind: .mono(language)))
    }
    func weiBeiMotionScoped() -> some View { modifier(WeiBeiStoreMotionScope()) }
    func weiBeiMotionScoped(preference: WeiBeiMotionPreference) -> some View { modifier(WeiBeiParameterizedMotionScope(preference: preference)) }
    func weiBeiFadeWhenReducingMotion<Value: Equatable>(_ value: Value) -> some View { modifier(WeiBeiReducedFade(value: value)) }
    func weiBeiFittedSheet() -> some View { presentationBackground(WeiBeiTheme.paper).modifier(WeiBeiFittedSheetPresentation()) }
    func weibeiEtchedBackground(fill: Color, stroke: Color, cornerRadius: CGFloat, contactShadow: Bool = false) -> some View {
        background { WeiBeiEtchedBackdrop(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), fill: fill, stroke: stroke, showsContactShadow: contactShadow) }
    }
    func weibeiEtchedCapsuleBackground(fill: Color, stroke: Color, contactShadow: Bool = false) -> some View {
        background { WeiBeiEtchedBackdrop(shape: Capsule(), fill: fill, stroke: stroke, showsContactShadow: contactShadow) }
    }
    func weibeiPanel() -> some View {
        foregroundColor(WeiBeiTheme.ink).background(WeiBeiTheme.paperRaised.opacity(0.90))
            .overlay(alignment: .top) { LinearGradient(colors: [WeiBeiTheme.glassHighlight.opacity(0.24), .clear], startPoint: .top, endPoint: .bottom).frame(height: 12) }
    }
    func weibeiInputSurface(active: Bool = false, height: CGFloat = WeiBeiMetric.inputHeight, horizontalPadding: CGFloat = 10) -> some View {
        let shape = RoundedRectangle(cornerRadius: WeiBeiMetric.controlRadius, style: .continuous)
        return foregroundColor(WeiBeiTheme.ink).foregroundStyle(WeiBeiTheme.ink).tint(WeiBeiTheme.accent)
            .padding(.horizontal, horizontalPadding).frame(minHeight: height)
            .background { shape.fill(WeiBeiTheme.searchFieldFill) }
            .overlay { shape.stroke(Color(weiBeiNativeColor: WeiBeiNativePalette.searchFieldStroke(active: active)), lineWidth: 1) }
            .animation(WeiBeiMotion.hover, value: active)
    }
    func weibeiComposerCard(cornerRadius: CGFloat, focused: Bool, showsChrome: Bool = true, fill: Color = WeiBeiTheme.paperRaised) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background { if showsChrome { shape.fill(fill) } }.clipShape(shape)
            .overlay { if showsChrome { shape.stroke(focused ? WeiBeiTheme.secondaryInk.opacity(0.4) : WeiBeiTheme.hairline.opacity(0.5), lineWidth: 1) } }
    }
    func weibeiFloatingPanel(cornerRadius: CGFloat = 8, shadowOpacity: Double = 0.10) -> some View {
        let mode = WeiBeiThemeRuntime.mode, isGlass = mode.isGlass, shape = RoundedRectangle(cornerRadius: cornerRadius)
        return foregroundColor(WeiBeiTheme.ink)
            .background {
                ZStack {
                    if isGlass {
                        shape.fill(mode == .glassMist || mode == .glassSlate ? Material.regular : Material.ultraThin)
                        shape.fill(Color(weiBeiNativeColor: WeiBeiNativePalette.glassBaseTint(for: mode)))
                    } else { shape.fill(WeiBeiTheme.paperRaised.opacity(0.985)) }
                }
            }
            .clipShape(shape)
            .overlay(alignment: .top) { Rectangle().fill(isGlass ? Color.clear : WeiBeiTheme.glassHighlight.opacity(0.24)).frame(height: 1).clipShape(shape) }
            .overlay { shape.stroke(WeiBeiTheme.hairline.opacity(isGlass ? 0.22 : 1), lineWidth: 1) }
            .shadow(color: WeiBeiTheme.ink.opacity(shadowOpacity * 0.50), radius: 7, y: 3)
    }
    func weibeiHoverLift(active: Bool, amount: CGFloat = 1.5) -> some View {
        offset(y: active ? -amount : 0).shadow(color: WeiBeiTheme.ink.opacity(active ? 0.055 : 0), radius: 8, y: 4).animation(WeiBeiMotion.hover, value: active)
    }
}
