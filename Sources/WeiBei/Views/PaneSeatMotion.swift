import CoreGraphics
import Foundation
import WeiBeiCore

enum PaneSeatMotion {
    static func openingFrame(for role: WorkspacePaneRole, target: CGRect) -> CGRect {
        collapsed(for: role, in: target)
    }

    static func closingFrame(for role: WorkspacePaneRole, current: CGRect?, container: CGRect) -> CGRect {
        let source = (current.map { $0.width > 0.5 && $0.height > 0.5 } == true) ? current! : container
        return collapsed(for: role, in: source)
    }

    static func collapsed(for role: WorkspacePaneRole, in rect: CGRect) -> CGRect {
        let x: CGFloat = switch role {
        case .reader: rect.minX
        case .agent: rect.midX
        case .notes: rect.maxX
        }
        return CGRect(x: x, y: rect.minY, width: 0, height: rect.height)
    }
}
