import Foundation

// Audit of newly added HLG candidates before they may join the holdout.
// Moved unchanged from V5Preflight.swift.

public struct V4NewHLGCandidateAudit: Codable, Sendable, Equatable {
    public let id: String
    public let source: String
    public let sdrPath: String?
    public let hdrPath: String?
    public let objectiveHistory: String
    public let metadataStatus: String
    public let alignmentStatus: String
    public let decodeStatus: String
    public let provenanceStatus: String
    public let accepted: Bool
    public let rejectionReasons: [String]

    public init(
        id: String,
        source: String,
        sdrPath: String? = nil,
        hdrPath: String? = nil,
        objectiveHistory: String,
        metadataStatus: String,
        alignmentStatus: String,
        decodeStatus: String,
        provenanceStatus: String,
        accepted: Bool,
        rejectionReasons: [String] = []
    ) {
        self.id = id
        self.source = source
        self.sdrPath = sdrPath
        self.hdrPath = hdrPath
        self.objectiveHistory = objectiveHistory
        self.metadataStatus = metadataStatus
        self.alignmentStatus = alignmentStatus
        self.decodeStatus = decodeStatus
        self.provenanceStatus = provenanceStatus
        self.accepted = accepted
        self.rejectionReasons = rejectionReasons
    }
}

public struct V4NewHLGHoldoutAudit: Codable, Sendable, Equatable {
    public let version: String
    public let required: Bool
    public let status: String
    public let found: Bool
    public let objectiveEvaluationCount: Int
    public let searchedRoots: [String]
    public let consumedHLGPairIDs: [String]
    public let candidates: [V4NewHLGCandidateAudit]
    public let reason: String

    public init(
        version: String = "pre-v6-new-hlg-holdout-audit-v1",
        required: Bool = true,
        status: String,
        found: Bool,
        objectiveEvaluationCount: Int = 0,
        searchedRoots: [String],
        consumedHLGPairIDs: [String],
        candidates: [V4NewHLGCandidateAudit],
        reason: String
    ) {
        self.version = version
        self.required = required
        self.status = status
        self.found = found
        self.objectiveEvaluationCount = objectiveEvaluationCount
        self.searchedRoots = searchedRoots
        self.consumedHLGPairIDs = consumedHLGPairIDs
        self.candidates = candidates
        self.reason = reason
    }

    /// The same search result with its requirement set by the manifest's
    /// coverage protocol. Search evidence (found, candidates, consumed IDs)
    /// is never rewritten; only whether a miss blocks readiness changes.
    public func applying(_ coverageProtocol: V4CoverageProtocol) -> V4NewHLGHoldoutAudit {
        let isRequired = coverageProtocol.requiresHLGVirginHoldout
        return V4NewHLGHoldoutAudit(
            version: version,
            required: isRequired,
            status: found ? status : (isRequired ? "NEW_HLG_VIRGIN_REQUIRED" : "NOT_FOUND_NOT_REQUIRED_BY_PROTOCOL"),
            found: found,
            objectiveEvaluationCount: objectiveEvaluationCount,
            searchedRoots: searchedRoots,
            consumedHLGPairIDs: consumedHLGPairIDs,
            candidates: candidates,
            reason: isRequired ? reason
                : reason + "; \(coverageProtocol.rawValue) preregisters Virgin Frozen as PQ-only, so HLG holdout generalisation is not measured"
        )
    }
}

/// A metadata/provenance-only local search.  It intentionally does not invoke
/// PairEvaluator, any objective, or any candidate/reference comparison.
public enum V4NewHLGHoldoutAuditor {
    private struct ProbedMedia {
        let url: URL
        let metadata: V4StreamMetadata
        let sourceKey: String
    }

    public static func audit(
        manifestURL: URL,
        datasetAudit: V4DatasetAuditReport,
        outputDirectory: URL
    ) async throws -> V4NewHLGHoldoutAudit {
        let root = try V4SourceHasher.repositoryRoot(for: manifestURL)
        let objectiveProvenance = V4HistoricalObjectiveProvenance.audit(
            repositoryRoot: root, outputDirectory: outputDirectory
        )
        let objectivelyConsumed = objectiveProvenance.consumedSet
            .union(V6VirginHoldoutPolicy.consumedPairIDs)
        let historicalManifests = [
            root.appendingPathComponent("data_video/manifest.json"),
            root.appendingPathComponent("data_video/manifest-v2.json"),
            root.appendingPathComponent("data_video/manifest-v4.json")
        ]
        var consumedPaths = Set<String>()
        var consumedHLGIDs = Set<String>()
        for path in historicalManifests where FileManager.default.fileExists(atPath: path.path) {
            guard let data = try? Data(contentsOf: path) else { continue }
            if let historical = try? JSONDecoder().decode(V4Manifest.self, from: data) {
                for pair in historical.pairs {
                    let urls = pair.resolvedURLs(relativeTo: path, roots: historical.roots)
                    consumedPaths.insert(urls.sdr.standardizedFileURL.path)
                    consumedPaths.insert(urls.hdr.standardizedFileURL.path)
                    if ReferenceTransfer.parse(pair.referenceTransfer) == .hlg || pair.id.lowercased().contains("choreo") {
                        consumedHLGIDs.insert(pair.id)
                    }
                }
            } else if let legacy = try? JSONDecoder().decode(PairManifest.self, from: data) {
                let base = path.deletingLastPathComponent()
                for pair in legacy.pairs {
                    consumedPaths.insert(base.appendingPathComponent(pair.sdr).standardizedFileURL.path)
                    consumedPaths.insert(base.appendingPathComponent(pair.hdr).standardizedFileURL.path)
                    if pair.id.lowercased().contains("choreo") { consumedHLGIDs.insert(pair.id) }
                }
            }
        }
        let currentManifest = try V4Manifest.load(from: manifestURL)
        // Never rediscover currently registered Virgin Frozen media while
        // searching for a replacement V6 HLG holdout.  Path resolution reads
        // only manifest strings; no Frozen media is opened here.
        for pair in currentManifest.pairs where pair.split == .frozen && pair.virginFrozen {
            let urls = pair.resolvedURLs(relativeTo: manifestURL, roots: currentManifest.roots)
            consumedPaths.insert(urls.sdr.standardizedFileURL.path)
            consumedPaths.insert(urls.hdr.standardizedFileURL.path)
            if ReferenceTransfer.parse(pair.referenceTransfer) == .hlg {
                consumedHLGIDs.insert(pair.id)
            }
        }
        let datasetAuditByID = Dictionary(uniqueKeysWithValues: datasetAudit.pairs.map { ($0.id, $0) })
        var existingVirginCandidates: [V4NewHLGCandidateAudit] = []
        for manifestPair in currentManifest.pairs where manifestPair.virginFrozen && manifestPair.virginEvidence != nil {
            guard ReferenceTransfer.parse(manifestPair.referenceTransfer) == .hlg else { continue }
            consumedHLGIDs.insert(manifestPair.id)
            let auditedPair = datasetAuditByID[manifestPair.id]
            let consumedByIdentity = V6VirginHoldoutPolicy.isExcluded(
                pairID: manifestPair.id,
                sdrSHA256: auditedPair?.sdrDigest?.sha256,
                hdrSHA256: auditedPair?.hdrDigest?.sha256
            )
            existingVirginCandidates.append(auditRegisteredManifestPair(
                manifestPair: manifestPair,
                datasetPair: auditedPair,
                manifestURL: manifestURL,
                objectivelyConsumed: objectivelyConsumed.contains(manifestPair.id) || consumedByIdentity
            ))
        }

        for pair in datasetAudit.pairs where objectivelyConsumed.contains(pair.id) && ReferenceTransfer.parse(pair.hdrTransferFamily) == .hlg {
            consumedHLGIDs.insert(pair.id)
        }

        let searchRoots = discoverSearchRoots(repositoryRoot: root)
        let mediaURLs = discoverMedia(searchRoots: searchRoots, excluding: consumedPaths)
        var probed: [ProbedMedia] = []
        probed.reserveCapacity(mediaURLs.count)
        for url in mediaURLs {
            guard let metadata = try? await V4MetadataProbe.probe(url: url) else { continue }
            probed.append(ProbedMedia(url: url, metadata: metadata, sourceKey: normalizedSourceKey(url)))
        }

        let hlgMedia = probed.filter { isHLGReference($0.metadata) }
        let sdrMedia = probed.filter { $0.metadata.isExplicitBT709SDR }
        var candidates: [V4NewHLGCandidateAudit] = existingVirginCandidates
        candidates.reserveCapacity(existingVirginCandidates.count + hlgMedia.count)

        for hdr in hlgMedia {
            let compatible = sdrMedia
                .filter { metadataCompatible(sdr: $0.metadata, hdr: hdr.metadata) }
                .map { ($0, sourceIdentityScore($0, hdr)) }
                .filter { $0.1 >= 0.60 }
                .sorted { lhs, rhs in
                    if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                    return abs(lhs.0.metadata.durationSeconds - hdr.metadata.durationSeconds) <
                        abs(rhs.0.metadata.durationSeconds - hdr.metadata.durationSeconds)
                }

            guard !compatible.isEmpty else {
                candidates.append(V4NewHLGCandidateAudit(
                    id: "hlg-\(hdr.sourceKey)", source: "local-unmanifested",
                    hdrPath: portableCandidatePath(hdr.url, repositoryRoot: root),
                    objectiveHistory: "NONE_FOUND_IN_HISTORICAL_MANIFESTS",
                    metadataStatus: "PASS_HLG_BT2020_10BIT;NO_COMPATIBLE_BT709_SDR",
                    alignmentStatus: "NOT_RUN", decodeStatus: "NOT_RUN",
                    provenanceStatus: "UNPAIRED",
                    accepted: false,
                    rejectionReasons: ["no metadata-compatible BT.709 SDR candidate with matching source identity"]
                ))
                continue
            }

            var acceptedAudit: V4NewHLGCandidateAudit?
            var rejectedAudits: [V4NewHLGCandidateAudit] = []
            // Only inspect the strongest few structural candidates. This keeps
            // the preflight bounded even when a directory contains many transcodes.
            for (sdr, identityScore) in compatible.prefix(3) {
                let audited = await auditPair(
                    sdr: sdr, hdr: hdr, sourceIdentityScore: identityScore,
                    repositoryRoot: root
                )
                if audited.accepted {
                    acceptedAudit = audited
                    break
                }
                rejectedAudits.append(audited)
            }
            if let acceptedAudit {
                candidates.append(acceptedAudit)
            } else if let bestRejected = rejectedAudits.first {
                candidates.append(bestRejected)
            }
        }

        let found = candidates.contains(where: \.accepted)
        let status = found ? "FOUND" : "NEW_HLG_VIRGIN_REQUIRED"
        let reason = found
            ? "a metadata-verified, decoded, strongly aligned, objective-unexposed local HLG/BT.709 pair is available"
            : "no unconsumed local HLG/BT.2020 candidate passed metadata, same-source identity, decode, and alignment gates"
        return V4NewHLGHoldoutAudit(
            version: "pre-v6-new-hlg-holdout-audit-v1",
            status: status, found: found,
            searchedRoots: searchRoots.map { portableSearchRoot($0, repositoryRoot: root) },
            consumedHLGPairIDs: consumedHLGIDs.sorted(), candidates: candidates, reason: reason
        )
    }

    static func auditRegisteredManifestPair(
        manifestPair: V4PairRecord,
        datasetPair: V4PairAudit?,
        manifestURL: URL,
        objectivelyConsumed: Bool
    ) -> V4NewHLGCandidateAudit {
        let sdrPath = datasetPair?.sdrPath ?? manifestPair.sdr
        let hdrPath = datasetPair?.hdrPath ?? manifestPair.hdr
        var reasons: [String] = []

        if objectivelyConsumed { reasons.append("historical frozen objective evidence already consumed this pair") }
        guard let datasetPair else {
            reasons.append("registered pair is missing from the current dataset audit")
            return V4NewHLGCandidateAudit(
                id: manifestPair.id, source: "manifest-v4-virgin-evidence",
                sdrPath: sdrPath, hdrPath: hdrPath,
                objectiveHistory: objectivelyConsumed ? "PRIOR_OBJECTIVE_EVIDENCE_FOUND" : "NO_PRIOR_FROZEN_OBJECTIVE_EVIDENCE",
                metadataStatus: "NOT_AUDITED", alignmentStatus: "NOT_AUDITED", decodeStatus: "NOT_AUDITED",
                provenanceStatus: "EVIDENCE_REJECTED", accepted: false, rejectionReasons: reasons
            )
        }
        guard let sdrDigest = datasetPair.sdrDigest, let hdrDigest = datasetPair.hdrDigest else {
            reasons.append("dataset audit did not produce both media SHA-256 digests")
            return V4NewHLGCandidateAudit(
                id: manifestPair.id, source: "manifest-v4-virgin-evidence",
                sdrPath: sdrPath, hdrPath: hdrPath,
                objectiveHistory: objectivelyConsumed ? "PRIOR_OBJECTIVE_EVIDENCE_FOUND" : "NO_PRIOR_FROZEN_OBJECTIVE_EVIDENCE",
                metadataStatus: "DIGEST_MISSING", alignmentStatus: datasetPair.alignment.status,
                decodeStatus: "SDR=\(datasetPair.sdrDecode.passed);HDR=\(datasetPair.hdrDecode.passed)",
                provenanceStatus: "EVIDENCE_REJECTED", accepted: false, rejectionReasons: reasons
            )
        }

        let validation: V4VirginPairEvidenceValidation
        do {
            validation = try V4VirginPairEvidenceValidator.validate(
                pair: manifestPair,
                manifestURL: manifestURL,
                auditedSDRSHA256: sdrDigest.sha256,
                auditedHDRSHA256: hdrDigest.sha256
            )
        } catch {
            reasons.append(error.localizedDescription)
            return V4NewHLGCandidateAudit(
                id: manifestPair.id, source: "manifest-v4-virgin-evidence",
                sdrPath: sdrPath, hdrPath: hdrPath,
                objectiveHistory: objectivelyConsumed ? "PRIOR_OBJECTIVE_EVIDENCE_FOUND" : "NO_PRIOR_FROZEN_OBJECTIVE_EVIDENCE",
                metadataStatus: "EVIDENCE_REJECTED", alignmentStatus: datasetPair.alignment.status,
                decodeStatus: "SDR=\(datasetPair.sdrDecode.passed);HDR=\(datasetPair.hdrDecode.passed)",
                provenanceStatus: "EVIDENCE_REJECTED", accepted: false, rejectionReasons: reasons
            )
        }

        if !V4CoverageAuditEligibility.isEligible(datasetPair) {
            reasons.append(
                "dataset audit eligibility failed: status=\(datasetPair.status.rawValue);" +
                "suitability=\(datasetPair.suitability.rawValue);alignment=\(datasetPair.alignment.status);" +
                "sdrDecode=\(datasetPair.sdrDecode.passed);hdrDecode=\(datasetPair.hdrDecode.passed)"
            )
        }
        if ReferenceTransfer.parse(datasetPair.hdrTransferFamily) != .hlg { reasons.append("dataset audit HDR transfer is not HLG") }
        if datasetPair.sdrReferenceValid != true { reasons.append("dataset audit SDR reference is not explicit BT.709") }
        if datasetPair.hdrReferenceValid != true { reasons.append("dataset audit HDR reference is not BT.2020 HLG") }
        if objectivelyConsumed { reasons.append("objectiveUse is not virgin") }

        let accepted = reasons.isEmpty
        let decodeStatus: String
        let provenanceStatus: String
        if accepted {
            if validation.isLegacyDASHEvidence {
                decodeStatus = "PASS_SDR=\(datasetPair.sdrDecode.decodedSampleCount);HDR=\(datasetPair.hdrDecode.decodedSampleCount);FULL=\(validation.decodedFrameCount)"
                provenanceStatus = "PASS_MANIFEST_SHA=\(validation.validationManifestSHA256);ASSET_SHA_MATCH;CONTIGUOUS=\(validation.segmentCount);DURATION=\(String(format: "%.2f", validation.durationSeconds))"
            } else {
                decodeStatus = "PASS_SDR=\(datasetPair.sdrDecode.decodedSampleCount);HDR=\(datasetPair.hdrDecode.decodedSampleCount);FULL_FILE_SDR=\(validation.decodedFrameCount);FULL_FILE_HDR=\(validation.decodedHDRFrameCount)"
                provenanceStatus = "PASS_MANIFEST_SHA=\(validation.validationManifestSHA256);ASSET_SHA_MATCH;FULL_FILE_FRAMES=\(validation.decodedFrameCount);DURATION=\(String(format: "%.2f", validation.durationSeconds))"
            }
        } else {
            decodeStatus = "SDR=\(datasetPair.sdrDecode.passed);HDR=\(datasetPair.hdrDecode.passed)"
            provenanceStatus = "EVIDENCE_REJECTED"
        }
        return V4NewHLGCandidateAudit(
            id: manifestPair.id, source: "manifest-v4-virgin-evidence",
            sdrPath: sdrPath, hdrPath: hdrPath,
            objectiveHistory: objectivelyConsumed ? "PRIOR_OBJECTIVE_EVIDENCE_FOUND" : "NO_PRIOR_FROZEN_OBJECTIVE_EVIDENCE",
            metadataStatus: accepted ? "PASS_SDR_BT709_AND_HDR_BT2020_ARIB_STD_B67" : "REJECTED",
            alignmentStatus: String(
                format: "%@;median=%.4f;p10=%.4f;matchRatio=%.4f",
                datasetPair.alignment.status,
                datasetPair.alignment.medianConfidence,
                datasetPair.alignment.p10Confidence,
                datasetPair.alignment.matchRatio
            ),
            decodeStatus: decodeStatus,
            provenanceStatus: provenanceStatus,
            accepted: accepted,
            rejectionReasons: reasons
        )
    }

    static func normalizedSourceKey(_ url: URL) -> String {
        let raw = url.deletingPathExtension().lastPathComponent.lowercased()
        let separators = CharacterSet.alphanumerics.inverted
        let ignored: Set<String> = [
            "hdr", "hdr10", "hlg", "sdr", "pq", "bt2100", "rec2100", "bt2020", "bt709",
            "arib", "std", "b67", "hevc", "h265", "h264", "av1", "vp9",
            "8bit", "10bit", "12bit", "2160p", "1080p", "720p", "uhd", "fhd"
        ]
        let tokens = raw.components(separatedBy: separators).filter { token in
            guard !token.isEmpty, !ignored.contains(token) else { return false }
            if token.hasSuffix("kbps") || token.hasSuffix("mbps") || token.hasSuffix("fps") { return false }
            return true
        }
        return tokens.joined(separator: "-")
    }

    static func isHLGReference(_ metadata: V4StreamMetadata) -> Bool {
        let primaries = (metadata.colorPrimaries ?? "").lowercased()
        return ReferenceTransfer.parse(metadata.transfer) == .hlg &&
            primaries.contains("2020") && (metadata.bitDepth ?? 0) >= 10
    }

    private static func discoverSearchRoots(repositoryRoot: URL) -> [URL] {
        var roots = [repositoryRoot.appendingPathComponent("data_video")]
        let parent = repositoryRoot.deletingLastPathComponent()
        if parent.standardizedFileURL.path != repositoryRoot.standardizedFileURL.path {
            roots.append(parent)
        }
        var seen = Set<String>()
        return roots.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    private static func discoverMedia(searchRoots: [URL], excluding consumedPaths: Set<String>) -> [URL] {
        let extensions: Set<String> = ["mp4", "mov", "mkv", "m4v", "webm"]
        var result: [URL] = []
        var seen = Set<String>()
        // A bounded scan prevents a workspace-parent search from walking an
        // entire attached volume forever. data_video is visited first.
        let maximumFiles = 4_000
        outer: for searchRoot in searchRoots {
            guard let enumerator = FileManager.default.enumerator(
                at: searchRoot,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let url as URL in enumerator {
                let path = url.standardizedFileURL.path
                guard !path.contains("/.build/"), extensions.contains(url.pathExtension.lowercased()),
                      !consumedPaths.contains(path), seen.insert(path).inserted else { continue }
                result.append(url)
                if result.count >= maximumFiles { break outer }
            }
        }
        return result
    }

    private static func metadataCompatible(sdr: V4StreamMetadata, hdr: V4StreamMetadata) -> Bool {
        guard sdr.isExplicitBT709SDR, isHLGReference(hdr),
              sdr.durationSeconds > 0, hdr.durationSeconds > 0 else { return false }
        let durationTolerance = max(0.75, min(sdr.durationSeconds, hdr.durationSeconds) * 0.01)
        guard abs(sdr.durationSeconds - hdr.durationSeconds) <= durationTolerance else { return false }
        let sdrAspect = Double(sdr.width) / Double(max(sdr.height, 1))
        let hdrAspect = Double(hdr.width) / Double(max(hdr.height, 1))
        guard abs(sdrAspect - hdrAspect) / max(sdrAspect, hdrAspect) <= 0.02 else { return false }
        if sdr.frameRate > 0, hdr.frameRate > 0 {
            guard abs(sdr.frameRate - hdr.frameRate) / max(sdr.frameRate, hdr.frameRate) <= 0.02 else { return false }
        }
        return true
    }

    private static func sourceIdentityScore(_ sdr: ProbedMedia, _ hdr: ProbedMedia) -> Double {
        if !sdr.sourceKey.isEmpty, sdr.sourceKey == hdr.sourceKey { return 1 }
        let lhs = Set(sdr.sourceKey.split(separator: "-").map(String.init))
        let rhs = Set(hdr.sourceKey.split(separator: "-").map(String.init))
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        let intersection = lhs.intersection(rhs).count
        let union = lhs.union(rhs).count
        return union > 0 ? Double(intersection) / Double(union) : 0
    }

    private static func auditPair(
        sdr: ProbedMedia,
        hdr: ProbedMedia,
        sourceIdentityScore: Double,
        repositoryRoot: URL
    ) async -> V4NewHLGCandidateAudit {
        let id = "hlg-\(hdr.sourceKey.isEmpty ? hdr.url.deletingPathExtension().lastPathComponent.lowercased() : hdr.sourceKey)"
        let sdrPath = portableCandidatePath(sdr.url, repositoryRoot: repositoryRoot)
        let hdrPath = portableCandidatePath(hdr.url, repositoryRoot: repositoryRoot)
        var reasons: [String] = []
        guard sdr.metadata.isExplicitBT709SDR else { reasons.append("SDR metadata is not explicit supported BT.709"); return rejected(id, sdrPath, hdrPath, reasons) }
        guard isHLGReference(hdr.metadata) else { reasons.append("HDR metadata is not BT.2020 HLG 10-bit+"); return rejected(id, sdrPath, hdrPath, reasons) }
        guard sourceIdentityScore >= 0.60 else { reasons.append("source identity score below 0.60"); return rejected(id, sdrPath, hdrPath, reasons) }

        do {
            let sdrSHA256 = try V4DatasetIntegrity.sha256(url: sdr.url)
            let hdrSHA256 = try V4DatasetIntegrity.sha256(url: hdr.url)
            if V6VirginHoldoutPolicy.isExcluded(
                pairID: id, sdrSHA256: sdrSHA256, hdrSHA256: hdrSHA256
            ) {
                reasons.append("asset SHA-256 was procedurally consumed by V5 Frozen attempt 1")
                return rejected(id, sdrPath, hdrPath, reasons)
            }
        } catch {
            reasons.append("asset SHA-256 verification failed: \(error.localizedDescription)")
            return rejected(id, sdrPath, hdrPath, reasons)
        }

        do {
            let sdrSequence = try await FrameReader.read(
                url: sdr.url, pixelFormat: CalibrationPixelFormat.sdrNV12, maxFrames: 40, proxyWidth: 320
            )
            let hdrSequence = try await FrameReader.read(
                url: hdr.url, pixelFormat: CalibrationPixelFormat.hdrP010, maxFrames: 40, proxyWidth: 320
            )
            guard !sdrSequence.samples.isEmpty, !hdrSequence.samples.isEmpty else {
                reasons.append("decode produced no structural samples")
                return rejected(id, sdrPath, hdrPath, reasons, decodeStatus: "FAIL")
            }
            let alignment = V4AuditTemporalAligner.align(sdr: sdrSequence, hdr: hdrSequence)
            let matchRatio = Double(alignment.matches.count) / Double(max(sdrSequence.samples.count, 1))
            let accepted = alignment.medianConfidence >= 0.70 && matchRatio >= 0.95 &&
                alignment.status != "REJECT"
            if !accepted {
                reasons.append(String(format: "alignment failed preferred holdout gate: median=%.3f matchRatio=%.3f", alignment.medianConfidence, matchRatio))
            }
            return V4NewHLGCandidateAudit(
                id: id, source: "local-unmanifested",
                sdrPath: sdrPath, hdrPath: hdrPath,
                objectiveHistory: "NONE_FOUND_IN_HISTORICAL_MANIFESTS",
                metadataStatus: "PASS_SDR_BT709_AND_HDR_BT2020_HLG_10BIT",
                alignmentStatus: String(format: "%@;median=%.4f;matchRatio=%.4f", alignment.status, alignment.medianConfidence, matchRatio),
                decodeStatus: "PASS_SDR=\(sdrSequence.samples.count);HDR=\(hdrSequence.samples.count)",
                provenanceStatus: sourceIdentityScore >= 0.999
                    ? "FILENAME_SOURCE_IDENTITY_PLUS_STRUCTURAL_ALIGNMENT"
                    : "TOKEN_SOURCE_IDENTITY_PLUS_STRUCTURAL_ALIGNMENT",
                accepted: accepted,
                rejectionReasons: reasons
            )
        } catch {
            reasons.append("decode/alignment error: \(error.localizedDescription)")
            return rejected(id, sdrPath, hdrPath, reasons, decodeStatus: "FAIL")
        }
    }

    private static func rejected(
        _ id: String,
        _ sdrPath: String?,
        _ hdrPath: String?,
        _ reasons: [String],
        decodeStatus: String = "NOT_RUN"
    ) -> V4NewHLGCandidateAudit {
        V4NewHLGCandidateAudit(
            id: id, source: "local-unmanifested", sdrPath: sdrPath, hdrPath: hdrPath,
            objectiveHistory: "NONE_FOUND_IN_HISTORICAL_MANIFESTS",
            metadataStatus: "REJECTED", alignmentStatus: "NOT_RUN", decodeStatus: decodeStatus,
            provenanceStatus: "UNVERIFIED", accepted: false, rejectionReasons: reasons
        )
    }

    private static func portableCandidatePath(_ url: URL, repositoryRoot: URL) -> String {
        let portable = V4EvidencePath.portable(url, repositoryRoot: repositoryRoot)
        return portable.hasPrefix("/") ? "external-media:\(url.lastPathComponent)" : portable
    }

    private static func portableSearchRoot(_ url: URL, repositoryRoot: URL) -> String {
        let portable = V4EvidencePath.portable(url, repositoryRoot: repositoryRoot)
        if !portable.hasPrefix("/") { return portable }
        return url.standardizedFileURL.path == repositoryRoot.deletingLastPathComponent().standardizedFileURL.path
            ? "workspace-parent" : "external-search-root"
    }
}
