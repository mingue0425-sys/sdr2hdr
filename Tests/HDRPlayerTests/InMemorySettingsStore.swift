import Foundation
@testable import HDRPlayerKit

/// Test double for `SharedSettingsStore`: a dictionary that counts writes
/// and fires its observers only when the test calls `fireObservers()`.
final class InMemorySettingsStore: SharedSettingsStore {
    var values: [String: String]
    private(set) var setCount = 0
    private(set) var setKeys: [String] = []
    private var observers: [(keys: [String], onChange: @MainActor () -> Void)] = []

    init(_ values: [String: String] = [:]) {
        self.values = values
    }

    func string(forKey key: String) -> String? { values[key] }

    func set(_ value: String, forKey key: String) {
        values[key] = value
        setCount += 1
        setKeys.append(key)
    }

    func observe(keys: [String], onChange: @escaping @MainActor () -> Void) -> AnyObject {
        observers.append((keys, onChange))
        return NSObject()
    }

    /// Simulates another process changing the stored values.
    @MainActor func fireObservers() {
        for observer in observers { observer.onChange() }
    }
}
