import CoreVideo
import CryptoKit
import Foundation
import HDRCore
import Metal

// v4 evidence and freeze integrity: freeze artifact, dataset evidence checks,
// source and executable hashing, git evidence and the Frozen access guards.
// Moved unchanged from V4Calibration.swift.

public struct V4FreezeArtifact: Codable, Sendable {
    public var version: String
    public var candidateID: String
    public var parameters: CalibrationParameters
    public var parameterHash: String
    public var codeHash: String
    public var manifestHash: String
    public var objectiveHash: String
    public var sourceHash: String?
    public var executableHash: String?
    public var datasetLockHash: String?
    public var auditArtifactHash: String?
    public var evaluationConfigHash: String?
    public var gitCommit: String?
    public var gitTree: String?
    public var workingTreeDirty: Bool?
    public var finalCandidateFrozen: Bool
    public var frozenOpened: Bool

    public init(
        version: String = "calibration-v4-freeze",
        candidateID: String,
        parameters: CalibrationParameters,
        parameterHash: String,
        codeHash: String,
        manifestHash: String,
        objectiveHash: String,
        finalCandidateFrozen: Bool,
        frozenOpened: Bool,
        sourceHash: String? = nil,
        executableHash: String? = nil,
        datasetLockHash: String? = nil,
        auditArtifactHash: String? = nil,
        evaluationConfigHash: String? = nil,
        gitCommit: String? = nil,
        gitTree: String? = nil,
        workingTreeDirty: Bool? = nil
    ) {
        self.version = version
        self.candidateID = candidateID
        self.parameters = parameters
        self.parameterHash = parameterHash
        self.codeHash = codeHash
        self.manifestHash = manifestHash
        self.objectiveHash = objectiveHash
        self.sourceHash = sourceHash
        self.executableHash = executableHash
        self.datasetLockHash = datasetLockHash
        self.auditArtifactHash = auditArtifactHash
        self.evaluationConfigHash = evaluationConfigHash
        self.gitCommit = gitCommit
        self.gitTree = gitTree
        self.workingTreeDirty = workingTreeDirty
        self.finalCandidateFrozen = finalCandidateFrozen
        self.frozenOpened = frozenOpened
    }
}

public struct V4DatasetEvidence: Codable, Sendable {
    public let manifestHash: String
    public let lockHash: String
    public let auditHash: String
    public let auditConfigHash: String
    public let eligiblePairIDs: [String]

    public init(
        manifestHash: String,
        lockHash: String,
        auditHash: String,
        auditConfigHash: String,
        eligiblePairIDs: [String]
    ) {
        self.manifestHash = manifestHash
        self.lockHash = lockHash
        self.auditHash = auditHash
        self.auditConfigHash = auditConfigHash
        self.eligiblePairIDs = eligiblePairIDs.sorted()
    }
}

/// Validates the immutable dataset evidence required before a calibration
/// runner may decode any candidate frames. A READY string alone is not proof
/// of pair eligibility or media identity.
public enum V4EvidenceMediaScope: Sendable, Equatable {
    /// Verify the current media bytes for every manifest record.  This is the
    /// historical dataset-audit mode.
    case all
    /// Verify manifest/audit/lock evidence for Frozen records without opening
    /// their media.  Correctness review uses this mode so Frozen inputs remain
    /// sealed until the explicit objective guard.
    case tuneValidationOnly
}

public enum V4DatasetEvidenceValidator {
    public static func validate(
        manifestURL: URL,
        auditURL: URL,
        lockURL: URL,
        requiredPairIDs: Set<String>? = nil,
        mediaScope: V4EvidenceMediaScope = .all
    ) throws -> V4DatasetEvidence {
        let manifestData = try Data(contentsOf: manifestURL)
        let manifest = try JSONDecoder().decode(V4Manifest.self, from: manifestData)
        try manifest.validate(relativeTo: manifestURL)
        let manifestHash = try V4DatasetIntegrity.manifestSHA256(url: manifestURL)

        let lockData = try Data(contentsOf: lockURL)
        let lock = try JSONDecoder().decode(V4DatasetLock.self, from: lockData)
        guard lock.manifestSHA256 == manifestHash else {
            throw CalibrationError.invalidManifest("dataset lock manifest hash does not match current manifest")
        }

        let auditData = try Data(contentsOf: auditURL)
        let audit = try JSONDecoder().decode(V4DatasetAuditReport.self, from: auditData)
        guard audit.verdict == .ready else {
            throw CalibrationError.invalidManifest("dataset audit is not READY: \(audit.verdict.rawValue)")
        }
        guard audit.version == V4DatasetAuditor.auditEvidenceVersion,
              let auditConfigHash = audit.auditConfigHash,
              auditConfigHash == V4DatasetAuditor.auditConfigurationHash else {
            throw CalibrationError.invalidManifest("dataset audit evidence version/configuration is stale or missing")
        }
        guard audit.manifestSHA256 == manifestHash else {
            throw CalibrationError.invalidManifest("dataset audit manifest hash does not match current manifest")
        }
        guard !audit.objectiveEvaluated, audit.frozenObjectiveEvaluated.isEmpty else {
            throw CalibrationError.invalidCandidate("dataset audit evidence already contains objective evaluation")
        }

        var auditByID: [String: V4PairAudit] = [:]
        for record in audit.pairs {
            guard auditByID.updateValue(record, forKey: record.id) == nil else {
                throw CalibrationError.invalidManifest("dataset audit contains duplicate pair id: \(record.id)")
            }
        }
        let manifestIDs = Set(manifest.pairs.map(\.id))
        guard Set(auditByID.keys) == manifestIDs else {
            throw CalibrationError.invalidManifest("dataset audit pair IDs do not exactly match manifest")
        }
        if let requiredPairIDs, !requiredPairIDs.isSubset(of: manifestIDs) {
            throw CalibrationError.invalidManifest("requested calibration pair is absent from manifest")
        }

        var lockByPath: [String: V4FileDigest] = [:]
        for file in lock.files {
            guard lockByPath.updateValue(file, forKey: file.path) == nil else {
                throw CalibrationError.invalidManifest("dataset lock contains duplicate path: \(file.path)")
            }
        }
        let repositoryRoot = try V4SourceHasher.repositoryRoot(for: manifestURL)
        for pair in manifest.pairs {
            guard pair.expectedRelation.supportsMainCalibration else {
                throw CalibrationError.invalidManifest("pair \(pair.id) has relation \(pair.expectedRelation.rawValue), which is not eligible for main calibration")
            }
            guard let record = auditByID[pair.id],
                  record.expectedRelation == pair.expectedRelation,
                  record.suitability == .mainCalibration,
                  record.status == .accepted,
                  record.sdrReferenceValid == true,
                  record.hdrReferenceValid == true,
                  record.sdrDecode.passed,
                  record.hdrDecode.passed,
                  V4AlignmentPolicy.supportsMainCalibration(record.alignment) else {
                throw CalibrationError.invalidManifest("pair \(pair.id) is not an eligible, fully audited main-calibration record")
            }

            if mediaScope == .tuneValidationOnly && pair.split == .frozen {
                // Keep the hash-bound audit and lock checks, but do not resolve
                // or open a Frozen asset during preflight.  A later explicit
                // Virgin Frozen evaluator owns the only media access.
                for digest in [record.sdrDigest, record.hdrDigest] {
                    guard let digest,
                          let locked = lockByPath[digest.path] ?? lockByPath[digest.portablePath(repositoryRoot: repositoryRoot)],
                          locked.sha256 == digest.sha256,
                          locked.sizeBytes == digest.sizeBytes else {
                        throw CalibrationError.invalidManifest("dataset lock does not contain matching Frozen digest for pair \(pair.id)")
                    }
                }
                continue
            }
            let resolved = pair.resolvedURLs(relativeTo: manifestURL, roots: manifest.roots)
            let mediaByPortablePath = [
                record.sdrDigest?.portablePath(repositoryRoot: repositoryRoot): resolved.sdr,
                record.hdrDigest?.portablePath(repositoryRoot: repositoryRoot): resolved.hdr
            ].compactMapValues { $0 }
            for (digest, resolvedURL) in zip([record.sdrDigest, record.hdrDigest], [resolved.sdr, resolved.hdr]) {
                guard let digest else {
                    throw CalibrationError.invalidManifest("pair \(pair.id) is missing an audit media digest")
                }
                let portablePath = digest.portablePath(repositoryRoot: repositoryRoot)
                guard mediaByPortablePath[portablePath]?.standardizedFileURL.path == resolvedURL.standardizedFileURL.path else {
                    throw CalibrationError.invalidManifest("audit digest path is not the manifest media path: \(digest.path)")
                }
                guard let locked = lockByPath[digest.path] ?? lockByPath[portablePath],
                      locked.sha256 == digest.sha256,
                      locked.sizeBytes == digest.sizeBytes else {
                    throw CalibrationError.invalidManifest("dataset lock does not contain matching digest for \(digest.path)")
                }
                let current = try V4DatasetIntegrity.digest(url: resolvedURL)
                guard current.sha256 == digest.sha256, current.sizeBytes == digest.sizeBytes else {
                    throw CalibrationError.invalidManifest("media digest changed: \(digest.path)")
                }
            }
        }
        return V4DatasetEvidence(
            manifestHash: manifestHash,
            lockHash: try V4DatasetIntegrity.sha256(url: lockURL),
            auditHash: try V4DatasetIntegrity.sha256(url: auditURL),
            auditConfigHash: auditConfigHash,
            eligiblePairIDs: manifest.pairs.map(\.id)
        )
    }
}

public struct V4GitEvidence: Codable, Sendable {
    public let commit: String
    public let tree: String
    public let workingTreeDirty: Bool
}

public enum V4SourceHasher {
    public static func repositoryRoot(for manifestURL: URL) throws -> URL {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        let startsAtDirectory = fileManager.fileExists(atPath: manifestURL.path, isDirectory: &isDirectory) &&
            isDirectory.boolValue
        var current = (startsAtDirectory ? manifestURL : manifestURL.deletingLastPathComponent()).standardizedFileURL
        while current.path != "/" {
            if fileManager.fileExists(atPath: current.appendingPathComponent("Package.swift").path) {
                return current
            }
            current.deleteLastPathComponent()
        }
        throw CalibrationError.invalidManifest("repository root with Package.swift was not found")
    }

    public static func sourceHash(repositoryRoot: URL) throws -> String {
        let sources = repositoryRoot.appendingPathComponent("Sources")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: sources.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CalibrationError.invalidManifest("Sources directory is missing from repository root")
        }
        let requiredFiles = [
            "Package.swift",
            "Sources/HDRCore/HDRConfiguration.swift",
            "Sources/HDRCore/HDRProcessor.swift",
            "Sources/HDRCore/HDRReference.swift",
            "Sources/HDRCalibration/V4Calibration.swift",
            "Sources/HDRCalibration/V4DatasetAudit.swift",
            "Sources/HDRCalibration/V4Models.swift",
            "Sources/HDRCalibration/Decode.swift",
            "Sources/HDRCalibration/Alignment.swift",
            "Sources/HDRCalibration/FrameIO.swift",
            "Sources/HDRCalibration/Evaluation.swift",
            "Sources/HDRCalibration/CorrectnessReview.swift",
            "Sources/HDRCalibration/V2Runner.swift",
            "Sources/HDRCalibration/V5Preflight.swift",
            "Sources/HDRCalibration/PreparedEvaluationPlan.swift"
        ]
        for relative in requiredFiles {
            guard FileManager.default.fileExists(atPath: repositoryRoot.appendingPathComponent(relative).path) else {
                throw CalibrationError.invalidManifest("required source for freeze hash is missing: \(relative)")
            }
        }
        let enumerator = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: [.isRegularFileKey])
        var paths: [URL] = []
        while let url = enumerator?.nextObject() as? URL {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            // metalinc: shader text that a .metal file includes (the youtube-hlg-lut
            // tables, SDRToHDRTables.metalinc), so it is source like the shader itself.
            guard ["swift", "metal", "metalinc"].contains(url.pathExtension.lowercased()) else { continue }
            paths.append(url)
        }
        paths.append(repositoryRoot.appendingPathComponent("Package.swift"))
        paths.sort { $0.path < $1.path }
        var data = Data()
        for url in paths {
            let relative = url.path.replacingOccurrences(of: repositoryRoot.path + "/", with: "")
            data.append(Data(relative.utf8))
            data.append(0)
            data.append(try Data(contentsOf: url))
            data.append(0)
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Hashes the executable that is performing the calibration. A source
    /// tree hash alone cannot identify a stale prebuilt binary.
    public static func executableHash(url: URL? = nil) throws -> String {
        let executableURL: URL
        if let url {
            executableURL = url.standardizedFileURL
        } else {
            guard let argument = CommandLine.arguments.first, !argument.isEmpty else {
                throw CalibrationError.invalidCandidate("executing binary path is unavailable")
            }
            executableURL = argument.hasPrefix("/")
                ? URL(fileURLWithPath: argument).standardizedFileURL
                : URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                    .appendingPathComponent(argument).standardizedFileURL
        }
        guard FileManager.default.isReadableFile(atPath: executableURL.path) else {
            throw CalibrationError.invalidCandidate("executing binary is not readable: \(executableURL.path)")
        }
        let handle = try FileHandle(forReadingFrom: executableURL)
        defer { handle.closeFile() }
        var digest = SHA256()
        // Per-chunk pool: see V4DatasetIntegrity.sha256(url:).
        while try autoreleasepool(invoking: {
            guard let data = try handle.read(upToCount: 1_048_576), !data.isEmpty else { return false }
            digest.update(data: data)
            return true
        }) {}
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func gitEvidence(repositoryRoot: URL) throws -> V4GitEvidence {
        func run(_ arguments: [String]) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", repositoryRoot.path] + arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle(forWritingAtPath: "/dev/null")
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw CalibrationError.invalidCandidate("git command failed: git \(arguments.joined(separator: " "))")
            }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let commit = try run(["rev-parse", "HEAD"])
        let tree = try run(["rev-parse", "HEAD^{tree}"])
        // Include untracked source files: sourceHash includes every Swift and
        // Metal file (and included .metalinc) under Sources, so the dirty bit must describe the same
        // working tree state rather than silently ignoring new source files.
        let status = try run(["status", "--porcelain"])
        return V4GitEvidence(commit: commit, tree: tree, workingTreeDirty: !status.isEmpty)
    }
}

public enum V4CodeIdentityPolicy {
    public static func status(executableHash: String?, workingTreeDirty: Bool) -> V4GateStatus {
        guard let executableHash, executableHash.count == 64 else { return .notMeasured }
        return workingTreeDirty ? .fail : .pass
    }
}

/// Candidate freeze is an executable boundary, not merely a hash diagnostic.
/// There is intentionally no unchecked/no-argument production entry point.
public enum V4CandidateFreezeGuard {
    public static func requireClean(workingTreeDirty: Bool) throws {
        guard !workingTreeDirty else {
            throw CalibrationError.invalidCandidate("candidate freeze rejected: working tree is dirty")
        }
    }

    public static func status(workingTreeDirty: Bool) -> V4GateStatus {
        workingTreeDirty ? .fail : .pass
    }
}

public final class V4FrozenObjectiveAccessRegistry: @unchecked Sendable {
    public static let shared = V4FrozenObjectiveAccessRegistry()
    private let lock = NSLock()
    private var eventCountStorage = 0
    private var pairIDsStorage = Set<String>()

    private init() {}

    public func record(pairIDs: [String]) {
        lock.withLock {
            eventCountStorage += 1
            pairIDsStorage.formUnion(pairIDs)
        }
    }

    public func snapshot() -> (eventCount: Int, pairIDs: [String]) {
        lock.withLock { (eventCountStorage, pairIDsStorage.sorted()) }
    }
}

public final class V4FrozenExperimentGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var finalCandidateFrozen = false
    private var opened = false

    public init() {}

    public func finalizeCandidate(workingTreeDirty: Bool) throws {
        try V4CandidateFreezeGuard.requireClean(workingTreeDirty: workingTreeDirty)
        lock.lock()
        finalCandidateFrozen = true
        lock.unlock()
    }

    public func openVirginFrozenOnce() throws {
        lock.lock()
        defer { lock.unlock() }
        guard finalCandidateFrozen else {
            throw CalibrationError.invalidCandidate("Virgin Frozen requested before V4 candidate freeze")
        }
        guard !opened else {
            throw CalibrationError.invalidCandidate("V4 Virgin Frozen was already opened")
        }
        opened = true
    }
}
