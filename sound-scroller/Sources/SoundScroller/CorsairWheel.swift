import Foundation
import IOKit.hid
import ApplicationServices

/// Reads Consumer Control usages directly from the attached Corsair K95.
/// This continues to work when WindowServer does not deliver media-key events
/// to a session event tap or NSEvent global monitor.
final class CorsairWheel {
    private let runLoopMode = CFStringCreateWithCString(nil, "kCFRunLoopCommonModes", CFStringBuiltInEncodings.UTF8.rawValue)!
    var onKey: ((MediaKeys.Key) -> Void)?
    var onStatus: ((String) -> Void)?
    private var manager: IOHIDManager?
    private var devices: [IOHIDDevice] = []

    func start() -> Bool {
        guard manager == nil else { return true }
        let hid = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [
            kIOHIDVendorIDKey as String: 0x1b1c,
            kIOHIDProductIDKey as String: 0x1b2d
        ]
        IOHIDManagerSetDeviceMatching(hid, match as CFDictionary)
        IOHIDManagerScheduleWithRunLoop(hid, CFRunLoopGetMain(), runLoopMode)
        let result = IOHIDManagerOpen(hid, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else {
            onStatus?("Corsair HID open failed: \(result)")
            IOHIDManagerUnscheduleFromRunLoop(hid, CFRunLoopGetMain(), runLoopMode)
            return false
        }
        manager = hid
        devices = Array((IOHIDManagerCopyDevices(hid) as? Set<IOHIDDevice>) ?? [])
        let details = devices.map { device -> String in
            let page = IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? Int ?? -1
            let usage = IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsageKey as CFString) as? Int ?? -1
            let open = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDDeviceRegisterInputValueCallback(device, corsairValueCallback, Unmanaged.passUnretained(self).toOpaque())
            IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), runLoopMode)
            return "\(page)/\(usage):\(open)"
        }.sorted().joined(separator: ", ")
        onStatus?("HID [\(details)]; input \(CGPreflightListenEventAccess())")
        return true
    }

    func stop() {
        guard let manager else { return }
        for device in devices {
            IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), runLoopMode)
            _ = IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        devices = []
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), runLoopMode)
        _ = IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = nil
    }

    fileprivate func handle(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let page = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)
        let raw = IOHIDValueGetIntegerValue(value)
        onStatus?("HID page \(page), usage \(usage), value \(raw)")
        guard raw != 0, page == 0x0c else { return }
        switch usage {
        case 0xe9: onKey?(.up)
        case 0xea: onKey?(.down)
        case 0xe2: onKey?(.mute)
        default: break
        }
    }
}

private func corsairValueCallback(context: UnsafeMutableRawPointer?, result: IOReturn, sender: UnsafeMutableRawPointer?, value: IOHIDValue) {
    guard result == kIOReturnSuccess, let context else { return }
    Unmanaged<CorsairWheel>.fromOpaque(context).takeUnretainedValue().handle(value)
}
