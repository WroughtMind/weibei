import QuartzCore
import SwiftUI
import WeiBeiCore

#if targetEnvironment(macCatalyst)
import UIKit
typealias ProbeGlowPlatformView = UIView
#else
import AppKit
typealias ProbeGlowPlatformView = NSView
#endif

struct ConnectionProbeGlow {
    enum Phase {
        case running, success, failure

        var symbol: String {
            switch self {
            case .running: "waveform.path.ecg"
            case .success: "checkmark.circle"
            case .failure: "exclamationmark.circle"
            }
        }

        var symbolColor: Color {
            switch self {
            case .running: WeiBeiTheme.secondaryInk
            case .success: Color(red: 0.18, green: 0.61, blue: 0.43)
            case .failure: WeiBeiTheme.failure
            }
        }

        fileprivate func colors(coveringRim: Bool) -> [CGColor] {
            func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
                CGColor(srgbRed: r, green: g, blue: b, alpha: a)
            }
            if self == .running {
                let violet = rgb(0.59, 0.36, 0.89, 0), blue = rgb(0.29, 0.53, 0.99, 0)
                return [violet, violet, rgb(0.59, 0.36, 0.89, 0.55), rgb(0.93, 0.42, 0.55),
                        rgb(0.98, 0.73, 0.28), rgb(0.22, 0.77, 0.53), rgb(0.22, 0.70, 0.93),
                        rgb(0.29, 0.53, 0.99), blue, violet]
            }
            let low = coveringRim ? 0.70 : 0.0, tail = coveringRim ? 0.85 : 0.46
            let shade, shoulder, tone, light, glint: CGColor
            if self == .success {
                shade = rgb(0.13, 0.46, 0.34, low)
                shoulder = rgb(0.18, 0.55, 0.40, tail)
                tone = rgb(0.19, 0.65, 0.46)
                light = rgb(0.31, 0.78, 0.57)
                glint = rgb(0.60, 0.92, 0.75)
            } else {
                shade = rgb(0.57, 0.17, 0.29, low)
                shoulder = rgb(0.71, 0.23, 0.35, tail)
                tone = rgb(0.85, 0.31, 0.39)
                light = rgb(0.95, 0.43, 0.44)
                glint = rgb(1.00, 0.65, 0.56)
            }
            return [shade, shade, shoulder, tone, tone, light, glint, light, shade, shade]
        }
    }

    static let cornerRadius: CGFloat = 14
    static let haloInset: CGFloat = 8
    let phase: Phase
    let reduceMotion: Bool
}

#if targetEnvironment(macCatalyst)
extension ConnectionProbeGlow: UIViewRepresentable {
    func makeUIView(context: Context) -> ConnectionProbeGlowView { ConnectionProbeGlowView(frame: .zero) }
    func updateUIView(_ view: ConnectionProbeGlowView, context: Context) { view.update(phase, reduceMotion: reduceMotion) }
}
#else
extension ConnectionProbeGlow: NSViewRepresentable {
    func makeNSView(context: Context) -> ConnectionProbeGlowView { ConnectionProbeGlowView(frame: .zero) }
    func updateNSView(_ view: ConnectionProbeGlowView, context: Context) { view.update(phase, reduceMotion: reduceMotion) }
}
#endif

final class ConnectionProbeGlowView: ProbeGlowPlatformView {
    private let gradient = CAGradientLayer(), field = CALayer()
    private let rim = CALayer(), rimMask = CALayer()
    private var phase: ConnectionProbeGlow.Phase?
    private var reducesMotion = false

    override init(frame: CGRect) {
        super.init(frame: frame)
#if targetEnvironment(macCatalyst)
        isUserInteractionEnabled = false
        isOpaque = false
        let root = layer
#else
        wantsLayer = true
        guard let root = layer else { return }
#endif
        gradient.type = .conic
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.locations = [0, 0.05, 0.19, 0.29, 0.38, 0.48, 0.58, 0.68, 0.86, 1]
        field.addSublayer(gradient)
        root.addSublayer(field)
        rim.cornerCurve = .continuous
        rim.cornerRadius = ConnectionProbeGlow.cornerRadius
        rim.borderWidth = 1.8
        rim.borderColor = CGColor(gray: 1, alpha: 1)
        rim.shadowColor = rim.borderColor
        rim.shadowOpacity = 0.72
        rim.shadowRadius = 4
        rim.shadowOffset = .zero
        rimMask.addSublayer(rim)
        root.mask = rimMask
    }

    required init?(coder: NSCoder) { nil }

#if targetEnvironment(macCatalyst)
    override func layoutSubviews() { super.layoutSubviews(); layoutGlow() }
#else
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); layoutGlow() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
#endif

    private func layoutGlow() {
        let inset = ConnectionProbeGlow.haloInset
        let card = bounds.insetBy(dx: inset, dy: inset)
        guard !card.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rimMask.frame = bounds
        rim.frame = card
        let radius = rim.cornerRadius
        let path = CGPath(roundedRect: rim.bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        rim.shadowPath = path.copy(strokingWithWidth: 6, lineCap: .round, lineJoin: .round, miterLimit: 1)
        // Rotate in a square, then stretch the light across the long edge of the card.
        let side = min(bounds.width, bounds.height)
        field.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        field.position = CGPoint(x: bounds.midX, y: bounds.midY)
        field.setAffineTransform(CGAffineTransform(scaleX: bounds.width / side, y: bounds.height / side))
        gradient.bounds = CGRect(x: 0, y: 0, width: side * 2, height: side * 2)
        gradient.position = CGPoint(x: side / 2, y: side / 2)
        CATransaction.commit()
    }

    func update(_ next: ConnectionProbeGlow.Phase, reduceMotion: Bool) {
        guard next != phase || reduceMotion != reducesMotion else { return }
        let presented = gradient.presentation() ?? gradient
        let heading = atan2(presented.transform.m12, presented.transform.m11)
        let visibleColors = presented.colors ?? gradient.colors
        let wasTurning = phase == .running && !reducesMotion
        let startsCoasting = next != .running && wasTurning && !reduceMotion
        let turnDuration = 3.4, settleDuration = 0.96
        let turn = CGFloat.pi * 2
        // Constant deceleration carries the live angular velocity down to zero.
        let rest = startsCoasting ? heading + turn * settleDuration / (2 * turnDuration) : heading
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.removeAnimation(forKey: "heading")
        gradient.setAffineTransform(CGAffineTransform(rotationAngle: rest))
        if (next == .running && !reduceMotion) || startsCoasting {
            let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
            rotation.fromValue = heading
            rotation.toValue = startsCoasting ? rest : heading + turn
            rotation.duration = startsCoasting ? settleDuration : turnDuration
            rotation.repeatCount = startsCoasting ? 0 : .infinity
            rotation.timingFunction = startsCoasting
                ? CAMediaTimingFunction(controlPoints: 1/3, 2/3, 2/3, 1)
                : CAMediaTimingFunction(name: .linear)
            gradient.add(rotation, forKey: "heading")
        }
        let result = next.colors(coveringRim: true)
        gradient.colors = result
        if let visibleColors, next != phase || reduceMotion {
            let color = CAKeyframeAnimation(keyPath: "colors")
            if startsCoasting {
                // Keep the moving highlight as it takes on the result hue, then fill its trailing gap.
                color.values = [visibleColors, next.colors(coveringRim: false), result]
                color.keyTimes = [0, 0.52, 1]
                color.timingFunctions = [WeiBeiMotionTokens.easeInOut.mediaTiming, WeiBeiMotionTokens.easeOut.mediaTiming]
            } else {
                color.values = [visibleColors, result]
                color.timingFunctions = [WeiBeiMotionTokens.easeInOut.mediaTiming]
            }
            color.duration = startsCoasting ? settleDuration : (reduceMotion ? WeiBeiMotionTokens.durationSmExit : WeiBeiMotionTokens.durationMd)
            gradient.add(color, forKey: "palette")
        }
        phase = next
        reducesMotion = reduceMotion
        CATransaction.commit()
    }
}
