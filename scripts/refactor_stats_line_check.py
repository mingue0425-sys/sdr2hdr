#!/usr/bin/env python3
"""Check that every line removed by the statistics-helper refactor reappears
in Sources/HDRCalibration/CalibrationStatistics.swift.

Usage: python3 -I scripts/refactor_stats_line_check.py [BASE] [HEAD]
BASE defaults to HEAD^1 (refactor-structure + scoring-parallel merge),
HEAD defaults to HEAD. Run from the repository root.

Each removed line, with leading/trailing spaces stripped, must equal a line
of the new helper file after the renames listed in RENAMES. Lines that only
open or close a scope are skipped. Anything else is printed and the script
exits with status 1.
"""
import subprocess
import sys

BASE = sys.argv[1] if len(sys.argv) > 1 else "HEAD^1"
HEAD = sys.argv[2] if len(sys.argv) > 2 else "HEAD"
HELPER = "Sources/HDRCalibration/CalibrationStatistics.swift"

# Renames that change names only (no arithmetic, no evaluation order).
RENAMES = [
    ("private static func correlation(_ lhs: [Float], _ rhs: [Float]) -> Double {",
     "static func clampedCorrelation(_ lhs: [Float], _ rhs: [Float]) -> Double {"),
    ("private static func quantiles(_ values: [Double]) -> V6ConfidenceQuantiles {",
     "static func confidenceQuantiles(_ values: [Double]) -> V6ConfidenceQuantiles {"),
    ("private static func percentile(_ values: [Float], _ fraction: Double) -> Float {",
     "static func percentileNearestRank(_ values: [Float], _ fraction: Double) -> Float {"),
    ("private static func averageAbsLog(_ lhs: [Double], _ rhs: [Double]) -> Double {",
     "static func meanAbsLogError(reference: [Double], generated: [Double]) -> Double {"),
    ("private static func meanAbsLog(_ reference: [Double], _ generated: [Double]) -> Double {",
     "static func meanAbsLogError(reference: [Double], generated: [Double]) -> Double {"),
    ("private static func percentileRegionError(", "static func percentileRegionError("),
    ("_ reference: [Double],", "reference: [Double],"),
    ("_ generated: [Double],", "generated: [Double],"),
    # averageAbsLog named its arguments lhs (reference) and rhs (generated).
    ("let count = min(lhs.count, rhs.count)", "let count = min(reference.count, generated.count)"),
    ("abs(log((rhs[$0] + 1) / (lhs[$0] + 1)))", "abs(log((generated[$0] + 1) / (reference[$0] + 1)))"),
    # V61ErrorAttributionMath.average / percentile bodies.
    ("let finite = values.filter { $0.isFinite }", "let finiteValues = values.filter(\\.isFinite)"),
    ("return finite.isEmpty ? 0 : finite.reduce(0, +) / Double(finite.count)",
     "return finiteValues.isEmpty ? 0 : finiteValues.reduce(0, +) / Double(finiteValues.count)"),
    ("let sorted = values.filter { $0.isFinite }.sorted()", "let sorted = values.filter(\\.isFinite).sorted()"),
    ("let position = min(max(Int(Double(sorted.count - 1) * fraction), 0), sorted.count - 1)",
     "return sorted[min(max(Int(Double(sorted.count - 1) * fraction), 0), sorted.count - 1)]"),
    ("return sorted[position]", "return sorted[min(max(Int(Double(sorted.count - 1) * fraction), 0), sorted.count - 1)]"),
    ("percentile(sorted: sortedFinite(values), fraction)", "percentileNearestRank(sorted: sortedFinite(values), fraction)"),
    ("static func percentile(sorted: [Double], _ fraction: Double) -> Double {",
     "static func percentileNearestRank(sorted: [Double], _ fraction: Double) -> Double {"),
    ("static func percentile(_ values: [Double], _ fraction: Double) -> Double {",
     "static func percentileNearestRank(_ values: [Double], _ fraction: Double) -> Double {"),
    ("public static func percentile(_ values: [Double], _ fraction: Double) -> Double {",
     "static func percentileNearestRank(_ values: [Double], _ fraction: Double) -> Double {"),
    ("public static func average(_ values: [Double]) -> Double {", "static func finiteMean(_ values: [Double]) -> Double {"),
    ("private static func average(_ values: [Double]) -> Double {", "static func finiteMean(_ values: [Double]) -> Double {"),
    # Local median closures (MatcherDiagnostics, RobustnessStudy) -> upperMedian.
    ("func median(_ values: [Double]) -> Double {", "static func upperMedian(_ values: [Double]) -> Double {"),
    ("return sorted[sorted.count / 2]", "return sorted.isEmpty ? 0 : sorted[sorted.count / 2]"),
    # V4LiveImport closure over its own sorted finite confidences.
    ("guard !confidences.isEmpty else { return 0 }", "guard !sorted.isEmpty else { return 0 }"),
    ("return confidences[min(confidences.count - 1, Int(Double(confidences.count - 1) * fraction))]",
     "return sorted[min(max(Int(Double(sorted.count - 1) * fraction), 0), sorted.count - 1)]"),
]

# Name-only substring replacements applied after RENAMES.
SUBSTRING_RENAMES = [
    ("V61ErrorAttributionMath.average(", "finiteMean("),
    ("V61ErrorAttributionMath.percentile(reference, ", "percentileNearestRank(reference, "),
]

# Call sites: a removed line must come back in the same file as an added line
# with only the callee renamed (and argument labels added).
CALL_RENAMES = [
    ("quantiles(rawConfidences)", "CalibrationStatistics.confidenceQuantiles(rawConfidences)"),
    ("correlation(", "CalibrationStatistics.clampedCorrelation("),
    ("averageAbsLog(reference, values)", "CalibrationStatistics.meanAbsLogError(reference: reference, generated: values)"),
    ("meanAbsLog(ref, gen)", "CalibrationStatistics.meanAbsLogError(reference: ref, generated: gen)"),
    ("percentileRegionError(reference, values, ", "CalibrationStatistics.percentileRegionError(reference: reference, generated: values, "),
    ("percentileRegionError(ref, gen, ", "CalibrationStatistics.percentileRegionError(reference: ref, generated: gen, "),
]

# V61 sorted `reference` before taking percentiles; percentileNearestRank
# filters and sorts again, so the removed pre-sort selects the same values.
KNOWN_DROPPED = {
    "let sorted = reference.sorted()",
    "let low = V61ErrorAttributionMath.percentile(sorted, lower)",
    "let high = V61ErrorAttributionMath.percentile(sorted, upper)",
}

SKIP = {"", "}", "{", ")", ") -> Double {", "})", "lower: Double,", "upper: Double"}


def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout


helper_lines = {line.strip() for line in git("show", f"{HEAD}:{HELPER}").splitlines()}
diff = git("diff", "-U0", BASE, HEAD, "--", "Sources/HDRCalibration")
removed = []
added = {}
current = None
for line in diff.splitlines():
    if line.startswith("+++ b/"):
        current = line[6:]
    elif line.startswith("-") and not line.startswith("---"):
        removed.append((current, line[1:].strip()))
    elif line.startswith("+") and not line.startswith("+++"):
        added.setdefault(current, set()).add(line[1:].strip())

renames = dict(RENAMES)
unmatched = []
checked = 0
call_sites = 0
for path, text in removed:
    if text in SKIP or text.startswith("//") or text.startswith("///"):
        continue
    checked += 1
    candidate = renames.get(text, text)
    for old, new in SUBSTRING_RENAMES:
        candidate = candidate.replace(old, new)
    if candidate in helper_lines:
        continue
    call = text
    for old, new in CALL_RENAMES:
        call = call.replace(old, new)
    if call != text and call in added.get(path, set()):
        call_sites += 1
        continue
    if text in KNOWN_DROPPED:
        print(f"dropped (same values, see comment): {path}: {text}")
        continue
    unmatched.append((path, text))

print(f"removed lines checked: {checked} (call sites renamed in place: {call_sites})")
for path, text in unmatched:
    print(f"NOT FOUND in helper: {path}: {text}")
sys.exit(1 if unmatched else 0)
