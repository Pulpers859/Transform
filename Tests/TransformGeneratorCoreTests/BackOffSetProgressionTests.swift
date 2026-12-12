import XCTest
@testable import Transform

/// Sets logged AFTER the top load at a lighter weight are back-off sets, not warm-ups, and the
/// progression verdict must count them as sets that did not reach the top of the range at the
/// working load.
///
/// Real session, 2026-12-09, Machine Leg Extension, prescribed 4 x 12-15 at RIR 2:
/// 180 x 15, 175 x 15, 175 x 12, 115 x 15 (warm-up 100 x 15 logged separately). The working
/// band is 2.5% of the top load (180 -> 175.5), so all three later sets were classified
/// `.warmup`, the verdict saw ONE working set at 15 reps, and both the card ("180 lb felt
/// complete. Try 185 lb next session") and the next-week AI prompt ("increase load") said to go
/// heavier after a session where the lifter could not hold 180 for a second set.
///
/// The table covers the shapes around that one: a real ramp before the top load (still
/// warm-ups), a single back-off after full sets (still earns load), back-offs that all hit the
/// ceiling at a lighter load (do not prove the top load), and a top set under the floor.
@MainActor
final class BackOffSetProgressionTests: XCTestCase {

    private struct Shape {
        let name: String
        let sets: [(weight: Double, reps: Int)]
        let range: RepRange
        let expectedKind: ClaudeService.ProgressionVerdictKind
        /// Set numbers the analysis may call warm-ups. Anything logged after the top load is
        /// never one.
        let expectedWarmups: [Int]
    }

    private let shapes: [Shape] = [
        Shape(name: "2026-12-09 leg extension: one set at 180, then dropped",
              sets: [(180, 15), (175, 15), (175, 12), (115, 15)],
              range: RepRange(low: 12, high: 15),
              expectedKind: .addRepsInRange,
              expectedWarmups: []),
        Shape(name: "ramp before the top load, then three full sets",
              sets: [(100, 10), (150, 8), (180, 15), (180, 15), (180, 15)],
              range: RepRange(low: 12, high: 15),
              expectedKind: .addLoad,
              expectedWarmups: [1, 2]),
        Shape(name: "three full sets at the top load, one back-off after",
              sets: [(180, 15), (180, 15), (180, 15), (140, 15)],
              range: RepRange(low: 12, high: 15),
              expectedKind: .addLoad,
              expectedWarmups: []),
        Shape(name: "one top set, three lighter sets that all hit the ceiling",
              sets: [(180, 15), (160, 15), (160, 15), (160, 15)],
              range: RepRange(low: 12, high: 15),
              expectedKind: .addRepsInRange,
              expectedWarmups: []),
        Shape(name: "top set under the floor, back-off inside the range",
              sets: [(180, 10), (150, 12)],
              range: RepRange(low: 12, high: 15),
              expectedKind: .holdBelowRange,
              expectedWarmups: []),
    ]

    private func logs(_ shape: Shape) -> [SetLogEntry] {
        shape.sets.enumerated().map { index, set in
            SetLogEntry(setNumber: index + 1, weightLbs: set.weight, repsCompleted: set.reps, rir: 1)
        }
    }

    /// The same entry point the next-week AI prompt uses (`WorkoutView.progressionDecision`).
    func testVerdictCountsBackOffSetsAsSetsThatDidNotHoldTheTopLoad() throws {
        for shape in shapes {
            let sets = logs(shape)
            let decision = try XCTUnwrap(WorkoutProgressionEngine.evaluate(
                latestSetLogs: sets,
                summaryWeight: sets.map(\.weightLbs).max(),
                summaryReps: sets.first?.repsCompleted,
                repRange: shape.range
            ), shape.name)
            XCTAssertEqual(decision.kind, shape.expectedKind, shape.name)
            XCTAssertTrue(decision.usedPerSetEvidence, shape.name)
        }
    }

    /// The "Last" panel badges `.warmup` sets as "warm-up"; a set after the top load is not one.
    func testSetsAfterTheTopLoadAreNeverWarmups() {
        for shape in shapes {
            let analysis = WorkingSetAnalysis.analyze(logs(shape))
            let warmups = analysis.sets.filter { $0.role == .warmup }.map(\.setNumber)
            XCTAssertEqual(warmups, shape.expectedWarmups, shape.name)
        }
    }

    /// Back-off sets stay out of `workingSets`: the effort signal, the stall streak, the top
    /// set and load translation all read top-load sets only, and must keep doing so.
    func testBackOffSetsStayOutOfWorkingSets() {
        let analysis = WorkingSetAnalysis.analyze(logs(shapes[0]))
        XCTAssertEqual(analysis.workingWeight, 180)
        XCTAssertEqual(analysis.workingSets.map(\.setNumber), [1])
        XCTAssertEqual(analysis.topWorkingSet?.setNumber, 1)
    }
}
