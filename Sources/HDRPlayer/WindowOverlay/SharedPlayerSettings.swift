import Foundation
import HDRCore

/// Key-value storage for the settings HDRPlayer and HDRWindow share.
public protocol SharedSettingsStore: AnyObject {
    func string(forKey key: String) -> String?
    func set(_ value: String, forKey key: String)
    /// Calls `onChange` on the main actor when any of `keys` may have changed,
    /// in this process or another; the returned token keeps the observation
    /// alive.
    func observe(keys: [String], onChange: @escaping @MainActor () -> Void) -> AnyObject
}

/// `SharedSettingsStore` over a `UserDefaults` domain. Changes another
/// process makes reach key-value observers (HDRWindow probe, 2026-11-14).
public final class UserDefaultsSettingsStore: SharedSettingsStore {
    private let defaults: UserDefaults

    public init(suiteName: String) {
        defaults = Self.defaults(forSuite: suiteName, mainBundleID: Bundle.main.bundleIdentifier)
    }

    /// `UserDefaults(suiteName:)` refuses the app's own bundle ID; inside
    /// HDRPlayer.app the shared domain is `UserDefaults.standard`.
    public static func defaults(forSuite suiteName: String, mainBundleID: String?) -> UserDefaults {
        if suiteName == mainBundleID { return .standard }
        return UserDefaults(suiteName: suiteName) ?? .standard
    }

    public func string(forKey key: String) -> String? { defaults.string(forKey: key) }

    public func set(_ value: String, forKey key: String) { defaults.set(value, forKey: key) }

    public func observe(keys: [String], onChange: @escaping @MainActor () -> Void) -> AnyObject {
        Observation(defaults: defaults, keys: keys, onChange: onChange)
    }

    private final class Observation: NSObject {
        private let defaults: UserDefaults
        private let keys: [String]
        private let onChange: @MainActor () -> Void

        init(defaults: UserDefaults, keys: [String], onChange: @escaping @MainActor () -> Void) {
            self.defaults = defaults
            self.keys = keys
            self.onChange = onChange
            super.init()
            for key in keys { defaults.addObserver(self, forKeyPath: key, options: [.new], context: nil) }
        }

        deinit {
            for key in keys { defaults.removeObserver(self, forKeyPath: key) }
        }

        override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                   change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
            let onChange = self.onChange
            DispatchQueue.main.async { MainActor.assumeIsolated { onChange() } }
        }
    }
}

/// The settings HDRPlayer and HDRWindow share.
public struct SharedPlayerSettingsValues: Equatable, Sendable {
    public var preset: String
    public var sdrTransfer: HDRSDRTransferInterpretation
    public var skinProtection: HDRSkinProtection
    public var areaHighlights: HDRAreaHighlights
    public var hdrImpact: HDRImpact

    public init(
        preset: String,
        sdrTransfer: HDRSDRTransferInterpretation,
        skinProtection: HDRSkinProtection,
        areaHighlights: HDRAreaHighlights,
        hdrImpact: HDRImpact = PlayerOptions().hdrImpact
    ) {
        self.preset = preset
        self.sdrTransfer = sdrTransfer
        self.skinProtection = skinProtection
        self.areaHighlights = areaHighlights
        self.hdrImpact = hdrImpact
    }
}

/// HDRPlayer's stored preset, SDR decode, skin protection, area-aware
/// highlights and HDR impact, read with the player's own parsing. A missing or
/// unknown value reads as the player's default for that key and is never
/// written back.
@MainActor
public final class SharedPlayerSettings {
    public static let suiteName = "local.sdr2hdr.HDRPlayer"
    static let keys = [HDRPlayerApplication.presetDefaultsKey, HDRPlayerApplication.sdrTransferDefaultsKey,
                       HDRPlayerApplication.skinDefaultsKey, HDRPlayerApplication.areaDefaultsKey,
                       HDRPlayerApplication.impactDefaultsKey]

    private let store: SharedSettingsStore
    private var observation: AnyObject?
    public private(set) var values: SharedPlayerSettingsValues
    /// Called when another process (or code outside this object) changed the
    /// stored values; not called for `write`.
    public var onOutsideChange: ((SharedPlayerSettingsValues) -> Void)?

    public init(store: SharedSettingsStore) {
        self.store = store
        values = Self.read(store)
        observation = store.observe(keys: Self.keys) { [weak self] in self?.reload() }
    }

    public func write(_ newValues: SharedPlayerSettingsValues) {
        let old = values
        values = newValues
        if newValues.preset != old.preset { store.set(newValues.preset, forKey: HDRPlayerApplication.presetDefaultsKey) }
        if newValues.sdrTransfer != old.sdrTransfer {
            store.set(newValues.sdrTransfer.cliName, forKey: HDRPlayerApplication.sdrTransferDefaultsKey)
        }
        if newValues.skinProtection != old.skinProtection {
            store.set(newValues.skinProtection.rawValue, forKey: HDRPlayerApplication.skinDefaultsKey)
        }
        if newValues.areaHighlights != old.areaHighlights {
            store.set(newValues.areaHighlights.rawValue, forKey: HDRPlayerApplication.areaDefaultsKey)
        }
        if newValues.hdrImpact != old.hdrImpact {
            store.set(newValues.hdrImpact.rawValue, forKey: HDRPlayerApplication.impactDefaultsKey)
        }
    }

    private func reload() {
        let current = Self.read(store)
        guard current != values else { return }
        values = current
        onOutsideChange?(current)
    }

    static func read(_ store: SharedSettingsStore) -> SharedPlayerSettingsValues {
        let defaults = PlayerOptions()
        var values = SharedPlayerSettingsValues(
            preset: defaults.preset,
            sdrTransfer: defaults.sdrTransferInterpretation,
            skinProtection: defaults.skinProtection,
            areaHighlights: defaults.areaHighlights,
            hdrImpact: defaults.hdrImpact
        )
        if let preset = store.string(forKey: HDRPlayerApplication.presetDefaultsKey),
           HDRPresetResolver.configuration(for: preset) != nil {
            values.preset = preset
        }
        if let stored = store.string(forKey: HDRPlayerApplication.sdrTransferDefaultsKey),
           let policy = HDRSDRTransferInterpretation(cliName: stored) {
            values.sdrTransfer = policy
        }
        if let stored = store.string(forKey: HDRPlayerApplication.skinDefaultsKey), let level = HDRSkinProtection(rawValue: stored) {
            values.skinProtection = level
        }
        if let stored = store.string(forKey: HDRPlayerApplication.areaDefaultsKey), let level = HDRAreaHighlights(rawValue: stored) {
            values.areaHighlights = level
        }
        if let stored = store.string(forKey: HDRPlayerApplication.impactDefaultsKey), let level = HDRImpact(rawValue: stored) {
            values.hdrImpact = level
        }
        return values
    }
}

/// The engine configuration HDRWindow uses for a target window.
public enum OverlaySettingsResolver {
    public static let browserBundleIDs: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "company.thebrowser.Browser",
        "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.Browser", "com.naver.Whale"
    ]

    /// Outside browsers YouTube HLG renditions fall back to plain BT.709,
    /// while native SDR decodes (plain BT.709 and film shadow-toe) remain active.
    public static func effectiveDecode(_ shared: HDRSDRTransferInterpretation, bundleID: String?) -> HDRSDRTransferInterpretation {
        if let bundleID, browserBundleIDs.contains(bundleID) { return shared }
        switch shared {
        case .youtubeHLGDerivedInverse, .youtubeHLGDerivedInverseLuminanceGain:
            return .bt709InverseOETFSceneLinear
        default:
            return shared
        }
    }

    /// The shared settings resolved as the player resolves them, with the
    /// target's decode, the midtone scale on and the overlay's own
    /// broad-surface setting.
    public static func configuration(_ values: SharedPlayerSettingsValues, bundleID: String?, broadSurfaceSDR: Float) throws -> HDRConfiguration {
        var options = PlayerOptions()
        options.preset = values.preset
        options.sdrTransferInterpretation = effectiveDecode(values.sdrTransfer, bundleID: bundleID)
        options.skinProtection = values.skinProtection
        options.areaHighlights = values.areaHighlights
        options.hdrImpact = values.hdrImpact
        var configuration = try options.baseConfiguration()
        configuration.sdrMidtoneAnchor = true
        configuration.broadSurfaceSDR = broadSurfaceSDR
        return try configuration.validated()
    }
}
