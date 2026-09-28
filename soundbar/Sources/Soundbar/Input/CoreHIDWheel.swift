import Foundation
import CoreHID

@MainActor
final class CoreHIDWheel {
    private static let volumeUsages: Set<UInt16> = [0xe2, 0xe9, 0xea]
    var onKey: ((MediaKeys.Key) -> Void)?
    var onStatus: ((String) -> Void)?
    private var managerTask: Task<Void, Never>?
    private var deviceTasks: [Task<Void, Never>] = []

    func start() -> Bool {
        guard #available(macOS 15, *) else { return false }
        guard managerTask == nil else { return true }
        managerTask = Task { [weak self] in
            guard let self else { return }
            let manager = HIDDeviceManager()
            let criteria = HIDDeviceManager.DeviceMatchingCriteria(vendorID: 0x1b1c, productID: 0x1b2d)
            do {
                for try await notification in await manager.monitorNotifications(matchingCriteria: [criteria]) {
                    guard !Task.isCancelled else { break }
                    switch notification {
                    case .deviceMatched(let reference):
                        guard let client = HIDDeviceClient(deviceReference: reference) else {
                            onStatus?("CoreHID could not open Corsair device")
                            continue
                        }
                        let task = Task { [weak self] in
                            guard let self else { return }
                            await self.monitor(client)
                        }
                        deviceTasks.append(task)
                    case .deviceRemoved:
                        onStatus?("Corsair device removed")
                    @unknown default: break
                    }
                }
            } catch {
                onStatus?("CoreHID manager: \(error.localizedDescription)")
            }
        }
        return true
    }

    func stop() {
        managerTask?.cancel()
        managerTask = nil
        deviceTasks.forEach { $0.cancel() }
        deviceTasks = []
    }

    @available(macOS 15, *)
    private func monitor(_ client: HIDDeviceClient) async {
        let elements = await client.elements.filter { element in
            guard element.type == .input,
                  element.usage.page == 0x0c,
                  let usage = element.usage.usage else { return false }
            return Self.volumeUsages.contains(usage)
        }
        guard !elements.isEmpty else {
            onStatus?("Corsair volume controls were not found")
            return
        }
        onStatus?("CoreHID watching \(elements.count) volume controls")
        do {
            for try await notification in await client.monitorNotifications(
                reportIDsToMonitor: [HIDReportID.allReports], elementsToMonitor: elements
            ) {
                guard !Task.isCancelled else { break }
                switch notification {
                case .elementUpdates(let values):
                    for value in values {
                        let page = value.element.usage.page
                        let usage = value.element.usage.usage ?? 0
                        let raw = value.integerValue(asTypeTruncatingIfNeeded: Int64.self)
                        guard raw != 0, page == 0x0c else { continue }
                        switch usage {
                        case 0xe9: onKey?(.up)
                        case 0xea: onKey?(.down)
                        case 0xe2: onKey?(.mute)
                        default: break
                        }
                    }
                case .inputReport:
                    break
                case .deviceSeized: onStatus?("CoreHID device seized")
                case .deviceUnseized: onStatus?("CoreHID device unseized")
                case .deviceRemoved: onStatus?("CoreHID device removed")
                @unknown default: break
                }
            }
        } catch {
            onStatus?("CoreHID input: \(error.localizedDescription)")
        }
    }
}
