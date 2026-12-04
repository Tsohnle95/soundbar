import AppKit

// SwiftUI's `MenuBarExtra` is replaced by an AppKit status item + NSPopover
// (see `MixerPopoverController`) so the popover is always exactly as tall as the
// mixer's rows. This bootstrap owns the application lifecycle for that.
let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
