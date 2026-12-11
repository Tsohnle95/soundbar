import XCTest
@testable import SoundbarCore
import Foundation

final class PersistenceTests: XCTestCase {
    func testVolumeRoundTrip() {
        let suite = UserDefaults(suiteName: "soundbar.tests.\(UUID().uuidString)")!
        let store = PersistenceStore(defaults: suite)
        XCTAssertNil(store.savedVolume(for: "com.example.app"))
        store.saveVolume(0.42, for: "com.example.app")
        XCTAssertEqual(store.savedVolume(for: "com.example.app")!, 0.42, accuracy: 0.0001)
        store.saveMute(true, for: "com.example.app")
        XCTAssertEqual(store.savedMute(for: "com.example.app"), true)
    }

    func testSavedVolumeClampsLegacyBoost() {
        let suite = UserDefaults(suiteName: "soundbar.tests.\(UUID().uuidString)")!
        // Older builds stored boosts up to 200%; the read path must clamp them
        // to the current 100% ceiling instead of showing or mixing them again.
        suite.set(["com.example.app": 1.75], forKey: "soundbar.volumes.v1")
        let store = PersistenceStore(defaults: suite)
        XCTAssertEqual(store.savedVolume(for: "com.example.app")!, 1.0)
        store.saveVolume(1.4, for: "com.example.app")
        XCTAssertEqual(store.savedVolume(for: "com.example.app")!, 1.0)
    }
}
