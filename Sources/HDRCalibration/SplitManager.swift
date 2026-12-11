import Foundation

public enum SplitManager {
    /// `manifestURL` resolves relative media paths the way the runners do;
    /// without it they are resolved against the working directory, which
    /// still finds the same relative path in two pairs.
    public static func validate(_ manifest: PairManifest, manifestURL: URL? = nil) throws {
        var ids = Set<String>()
        var paths = Set<String>()
        for pair in manifest.pairs {
            guard !pair.id.isEmpty else {
                throw CalibrationError.invalidManifest("pair id must not be empty")
            }
            guard ids.insert(pair.id).inserted else {
                throw CalibrationError.invalidManifest("duplicate pair id: \(pair.id)")
            }
            let urls: [URL]
            if let manifestURL {
                let resolved = pair.resolvedURLs(relativeTo: manifestURL)
                urls = [resolved.sdr, resolved.hdr]
            } else {
                urls = [pair.sdr, pair.hdr].map { URL(fileURLWithPath: $0) }
            }
            // Relative paths count too: the same file in a Tune and a Frozen
            // pair would leak the holdout.
            for url in urls {
                let normalized = url.standardizedFileURL.resolvingSymlinksInPath().path
                guard paths.insert(normalized).inserted else {
                    throw CalibrationError.invalidManifest("same media path appears in more than one pair: \(normalized)")
                }
            }
        }
    }

    public static func counts(_ manifest: PairManifest) -> [DatasetSplit: Int] {
        Dictionary(grouping: manifest.pairs, by: \.split).mapValues(\.count)
    }
}
