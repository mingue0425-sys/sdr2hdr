@testable import HDRCalibration
import XCTest

final class FlatAreaMetricsTests: XCTestCase {
    private func image(_ width: Int, _ height: Int, _ value: (Int, Int) -> Float) -> [Float] {
        (0..<height).flatMap { y in (0..<width).map { x in value(x, y) } }
    }

    func testFlatMaskMarksBlocksThatSpanAtMostOneCode() {
        // 64x64: block (1,0) spans 3 codes, block (0,1) exactly 1 code, the others are constant.
        let source = image(64, 64) { x, y in
            if x >= 32 && y < 32 { return x == 40 ? 103 : 100 }
            if x < 32 && y >= 32 { return x == 5 ? 101 : 100 }
            return 100
        }
        let mask = FlatAreaMetrics.flatMask(source: source, width: 64, height: 64)
        XCTAssertTrue(mask[0])                 // block (0,0)
        XCTAssertFalse(mask[33])               // block (1,0): range 3
        XCTAssertTrue(mask[40 * 64 + 2])       // block (0,1): range 1
        XCTAssertTrue(mask[40 * 64 + 40])      // block (1,1)
        XCTAssertEqual(mask.filter { !$0 }.count, 32 * 32)
    }

    func testGridStepsCountStaircaseOnTheGrid() {
        // One code more every 32 columns: every step sits on x = 0 mod 32.
        let values = image(128, 32) { x, _ in Float(x / 32) }
        let flat = [Bool](repeating: true, count: values.count)
        let grid32 = FlatAreaMetrics.gridSteps(values: values, width: 128, height: 32, mask: flat,
                                               originX: 0, originY: 0, threshold: 0.5, period: 32)
        XCTAssertEqual(grid32.onSteps, 96)
        XCTAssertEqual(grid32.onPairs, 96)
        XCTAssertEqual(grid32.offSteps, 0)
        XCTAssertEqual(grid32.onShare, 1)
        XCTAssertNil(grid32.ratio)
        // Shifted by 16 px the steps are on the 16-grid but off the 32-grid.
        let shifted32 = FlatAreaMetrics.gridSteps(values: values, width: 128, height: 32, mask: flat,
                                                  originX: 16, originY: 0, threshold: 0.5, period: 32)
        let shifted16 = FlatAreaMetrics.gridSteps(values: values, width: 128, height: 32, mask: flat,
                                                  originX: 16, originY: 0, threshold: 0.5, period: 16)
        XCTAssertEqual(shifted32.onSteps, 0)
        XCTAssertEqual(shifted32.offSteps, 96)
        XCTAssertEqual(shifted16.onSteps, 96)
    }

    func testSmoothRampHasNoSteps() {
        let values = image(64, 64) { x, y in Float(x + y) * 0.01 }
        let flat = [Bool](repeating: true, count: values.count)
        let grid = FlatAreaMetrics.gridSteps(values: values, width: 64, height: 64, mask: flat,
                                             originX: 0, originY: 0, threshold: 0.5, period: 16)
        XCTAssertEqual(grid.onSteps + grid.offSteps, 0)
        // Only the cut window at the crop edges leaves a residual on a pure ramp (as in the reference).
        XCTAssertLessThan(FlatAreaMetrics.boxResidualStd(values: values, width: 64, height: 64, mask: flat, size: 49)!, 0.1)
    }

    func testStaircaseHasLargerResidualThanItsRamp() {
        let ramp = image(256, 64) { x, _ in Float(x) / 64 }
        let stairs = ramp.map { $0.rounded(.down) }
        let flat = [Bool](repeating: true, count: ramp.count)
        let rampResidual = FlatAreaMetrics.boxResidualStd(values: ramp, width: 256, height: 64, mask: flat, size: 49)!
        let stairsResidual = FlatAreaMetrics.boxResidualStd(values: stairs, width: 256, height: 64, mask: flat, size: 49)!
        XCTAssertGreaterThan(stairsResidual, rampResidual * 3)
    }

    func testStepThresholdIsHalfTheMedianNonZeroStep() {
        let values: [Float] = [0, 2, 2, 4, 4, 4]          // one row: steps 2, 0, 2, 0, 0
        let flat = [Bool](repeating: true, count: 6)
        XCTAssertEqual(FlatAreaMetrics.stepThreshold(values: values, width: 6, height: 1, mask: flat), 1)
        XCTAssertNil(FlatAreaMetrics.stepThreshold(values: [Float](repeating: 3, count: 6), width: 6, height: 1, mask: flat))
    }

    func testResidualAndLaplacianOnEmptyAndCheckerboard() {
        let constant = [Float](repeating: 5, count: 16 * 16)
        let all = [Bool](repeating: true, count: constant.count)
        let none = [Bool](repeating: false, count: constant.count)
        XCTAssertEqual(FlatAreaMetrics.boxResidualStd(values: constant, width: 16, height: 16, mask: all, size: 3)!, 0, accuracy: 1e-12)
        XCTAssertNil(FlatAreaMetrics.boxResidualStd(values: constant, width: 16, height: 16, mask: none, size: 3))
        let checker = image(16, 16) { x, y in (x + y) % 2 == 0 ? 1 : -1 }
        XCTAssertEqual(FlatAreaMetrics.meanAbsLaplacian(values: checker, width: 16, height: 16, mask: all)!, 8, accuracy: 1e-9)
    }

    func testMaxAddedStepLooksOnlyAtEqualSourcePairs() {
        let source: [Float] = [10, 10, 11, 11]
        let values: [Float] = [0, 0.3, 2, 2.1]
        let flat = [Bool](repeating: true, count: 4)
        XCTAssertEqual(FlatAreaMetrics.maxAddedStep(values: values, source: source, width: 4, height: 1, mask: flat)!,
                       0.3, accuracy: 1e-6)
    }

    func testAccumulatorSumsGridAndMeasuresTemporalChange() {
        let width = 64, height = 32
        let a = image(width, height) { x, _ in Float(x / 32) }
        let b = a.map { $0 + 1 }
        let flat = [Bool](repeating: true, count: a.count)
        var accumulator = FlatAreaAccumulator()
        for values in [a, b] {
            let frame = FlatAreaMetrics.measure(values: values, source: nil, width: width, height: height,
                                                originX: 0, originY: 0, flat: flat, threshold: 0.5)
            accumulator.add(frame, values: values, flat: flat)
        }
        let summary = accumulator.summary
        XCTAssertEqual(summary.frames, 2)
        XCTAssertEqual(summary.temporal!, 1, accuracy: 1e-12)
        XCTAssertEqual(summary.grid["32"]?.onSteps, 2 * 32)
        XCTAssertEqual(summary.flatShare!, 1, accuracy: 1e-12)
        XCTAssertNil(summary.maxAddedStep)
        XCTAssertNil(summary.textureResidual)
    }
}
