import AppKit
import CmuxNextDesign
import QuartzCore

/// The line around a card in the color of what its session wants. It blinks until the person has looked, and is
/// steady after that, under Reduce Motion and in a covered window.
final class SessionGridOutline {
    static let animationKey = "sessionGrid.outline"
    static let width: CGFloat = 3
    /// The blink's lowest opacity: the line never fully goes.
    private static let low: Float = 0.25

    let layer = CALayer()

    init() {
        layer.borderWidth = Self.width
        layer.cornerCurve = .continuous
        layer.zPosition = 1
        layer.isHidden = true
    }

    var isBlinking: Bool { layer.animation(forKey: Self.animationKey) != nil }

    /// - Parameter color: The line's color, resolved in the card's theme; nil shows no line.
    func show(_ color: CGColor?, blinks: Bool) {
        Motion.indicators.transaction(nil) {
            layer.isHidden = color == nil
            layer.borderColor = color
        }
        guard color != nil, blinks, let pulse = Motion.indicators.pulseAnimation(low: Self.low) else {
            layer.removeAnimation(forKey: Self.animationKey)
            return
        }
        if !isBlinking { layer.add(pulse, forKey: Self.animationKey) }
    }

    func place(in bounds: NSRect, cornerRadius: CGFloat) {
        Motion.indicators.transaction(nil) {
            layer.frame = bounds
            layer.cornerRadius = cornerRadius
        }
    }
}
