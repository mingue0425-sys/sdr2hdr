import Foundation

// Small helpers shared by several calibration files. Each one replaced
// identical private copies; keep them pure so callers stay deterministic.

/// Radical inverse of `index` in `base` (one coordinate of a Halton point).
/// Used by the v2, v3 and v4 candidate searches. `PresetStudy.halton` is the
/// same function and can forward here.
func halton(_ index: Int, base: Int) -> Double {
    var result = 0.0
    var fraction = 1.0
    var value = index
    while value > 0 {
        fraction /= Double(base)
        result += fraction * Double(value % base)
        value /= base
    }
    return result
}
