import Foundation

/// State of the dedicated Corsair-wheel input path.
///
/// This deliberately has no user-facing "removed" or "seized" state: the wheel
/// can disappear for a moment when the keyboard sleeps, a hub re-enumerates, or
/// the KVM switches, and those transient events must not turn into a footer
/// message that never clears. Only `.ready` contributes to the mixer's status
/// text; the rest falls back to the media-key/permission status and is written
/// to the diagnostic log.
enum WheelStatus: Equatable {
    /// No matching device has been seen yet.
    case idle
    /// A matching device is attached and its volume controls are monitored.
    case ready
    /// A matching device is attached but exposes no volume controls.
    case noControls
    /// The HID path could not be opened or monitored.
    case unavailable(String)
    /// The matching device went away.
    case disconnected
}
