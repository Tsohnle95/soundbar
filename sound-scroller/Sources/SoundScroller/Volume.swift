import Foundation

enum Volume {
    static func clamp(_ value: Float) -> Float { min(1, max(0, value)) }
    static func step(_ value: Float, direction: Int) -> Float {
        clamp((value * 16).rounded() / 16 + Float(direction) / 16)
    }
}
