import XCTest
@testable import Transform

/// The add-load verdict counts the sets that reached the rep ceiling at the working load
/// against the PRESCRIBED set count, and lighter sets logged after the top load are back-offs,
/// not warm-ups.
///
/// Real session, 2026-12-09, Machine Leg Extension, prescribed 4 x 12-15 at RIR 2:
/// 180 x 15, 175 x 15, 175 x 12, 115 x 15 (warm-up 100 x 15 logged separately). The working
/// band is 2.5% of the top load (180 -> 175.5), so all three later sets were classified
/// `.warmup`, the verdict saw ONE working set at 15 reps, and both the card ("180 lb felt
/// complete. Try 185 lb next session") and the next-week AI prompt ("increase load") said to go
/// heavier after a session where the lifter could not hold 180 for a second set.
///
/// The table covers the shapes around that one. An independent audit of the first fix (back-off
/// sets only) showed it still added load when the same sets were entered lighter-first, and
/// that it would block load after an extra burnout set; those shapes are rows here.
@MainActor
final class BackOffSetProgressionTests: XCTestCase {

    private struct Shape {
        let name: String
        let sets: [(weight: Double, reps: Int)]
        let range: RepRange
        /// nil: a session that predates the recorded prescription.
        let prescribedSets: Int?
        let expectedKind: ClaudeService.ProgressionVerdictKind
        /// Set numbers the analysis may call warm-ups; nil leaves the badge unpinned. A set
        /// logged after the top load is never one.
        let expectedWarmups: [Int]?
    }

    private let shapes: [Shape] = [
        Shape(name: "2026-12-09 leg extension: one set at 180, then dropped",
              sets: [(180, 15), (175, 15), (175, 12), (115, 15)], range: RepRange(low: 12, high: 15),
              prescribedSets: 4, expectedKind: .addRepsInRange, expectedWarmups: []),
        Shape(name: "2026-12-09 shape with no recorded prescription",
              sets: [(180, 15), (175, 15), (175, 12), (115, 15)], range: RepRange(low: 12, high: 15),
              prescribedSets: nil, expectedKind: .addRepsInRange, expectedWarmups: []),
        Shape(name: "2026-12-09 sets entered lighter-first",
              sets: [(115, 15), (175, 12), (175, 15), (180, 15)], range: RepRange(low: 12, high: 15),
              prescribedSets: 4, expectedKind: .addRepsInRange, expectedWarmups: nil),
        Shape(name: "rising pyramid, only the last set at the top load",
              sets: [(160, 15), (170, 15), (180, 15)], range: RepRange(low: 12, high: 15),
              prescribedSets: 3, expectedKind: .addRepsInRange, expectedWarmups: nil),
        Shape(name: "legacy ramp logged in the work rows, then three full sets",
              sets: [(100, 10), (150, 8), (180, 15), (180, 15), (180, 15)], range: RepRange(low: 12, high: 15),
              prescribedSets: nil, expectedKind: .addLoad, expectedWarmups: [1, 2]),
        // Stress review 2026-12-13: load is earned only once every prescribed set was done AT
        // the working load. Dropping the weight for a set means it was not, however many reps
        // the lighter set got; before this, 175 x 4 as the fourth set still said "Try 185".
        Shape(name: "three full sets at the top load, one back-off after",
              sets: [(180, 15), (180, 15), (180, 15), (140, 15)], range: RepRange(low: 12, high: 15),
              prescribedSets: 4, expectedKind: .addRepsInRange, expectedWarmups: []),
        Shape(name: "three full sets, then the last set dropped and collapsed",
              sets: [(180, 15), (180, 15), (180, 15), (175, 4)], range: RepRange(low: 12, high: 15),
              // Hold, the same answer 180 x 4 as the fourth set gets: the back-off filled the
              // prescription and fell under the floor (`judgedSets`).
              prescribedSets: 4, expectedKind: .holdBelowRange, expectedWarmups: []),
        Shape(name: "one set at the working load short of the top, the rest full",
              sets: [(180, 15), (180, 15), (180, 15), (180, 13)], range: RepRange(low: 12, high: 15),
              prescribedSets: 4, expectedKind: .addLoad, expectedWarmups: []),
        Shape(name: "session stopped after 3 of 6 prescribed sets",
              sets: [(180, 15), (180, 15), (180, 15)], range: RepRange(low: 12, high: 15),
              prescribedSets: 6, expectedKind: .addRepsInRange, expectedWarmups: []),
        Shape(name: "one top set, three lighter sets that all hit the ceiling",
              sets: [(180, 15), (160, 15), (160, 15), (160, 15)], range: RepRange(low: 12, high: 15),
              prescribedSets: 4, expectedKind: .addRepsInRange, expectedWarmups: []),
        Shape(name: "top set under the floor, back-off inside the range",
              sets: [(180, 10), (150, 12)], range: RepRange(low: 12, high: 15),
              prescribedSets: 2, expectedKind: .holdBelowRange, expectedWarmups: []),
        Shape(name: "prescription finished at the top load, then a burnout set",
              sets: [(180, 15), (180, 15), (100, 25)], range: RepRange(low: 12, high: 15),
              prescribedSets: 2, expectedKind: .addLoad, expectedWarmups: []),
        // Stress re-review 2026-12-13: a set the lifter dropped the weight for still has to
        // reach the rep floor. Before, 180 x 15 then 175 x 8, 175 x 6, 170 x 5 read as "inside
        // the target" to the card and to next week's AI prompt.
        Shape(name: "one top set, then lighter sets that fell under the floor",
              sets: [(180, 15), (175, 8), (175, 6), (170, 5)], range: RepRange(low: 12, high: 15),
              prescribedSets: 4, expectedKind: .holdBelowRange, expectedWarmups: []),
        Shape(name: "no recorded prescription: top set then a back-off under the floor",
              sets: [(180, 15), (150, 8)], range: RepRange(low: 12, high: 15),
              prescribedSets: nil, expectedKind: .holdBelowRange, expectedWarmups: []),
        Shape(name: "prescription done at the top load, then a burnout under the floor",
              sets: [(180, 15), (180, 15), (100, 6)], range: RepRange(low: 12, high: 15),
              prescribedSets: 2, expectedKind: .addLoad, expectedWarmups: []),
        Shape(name: "ramp typed into the work rows, then three full sets, 5 prescribed",
              sets: [(100, 10), (150, 8), (180, 15), (180, 15), (180, 15)], range: RepRange(low: 12, high: 15),
              prescribedSets: 5, expectedKind: .addRepsInRange, expectedWarmups: [1, 2]),
        Shape(name: "the back-off that filled the prescription missed; a later burnout did not",
              sets: [(180, 15), (180, 15), (180, 15), (175, 8), (120, 20)], range: RepRange(low: 12, high: 15),
              prescribedSets: 4, expectedKind: .holdBelowRange, expectedWarmups: []),
        Shape(name: "straight sets, every one at the ceiling",
              sets: [(180, 15), (180, 15), (180, 15), (180, 15)], range: RepRange(low: 12, high: 15),
              prescribedSets: 4, expectedKind: .addLoad, expectedWarmups: []),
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
                repRange: shape.range,
                prescribedSets: shape.prescribedSets
            ), shape.name)
            XCTAssertEqual(decision.kind, shape.expectedKind, shape.name)
            XCTAssertTrue(decision.usedPerSetEvidence, shape.name)
        }
    }

    /// The "Last" panel badges `.warmup` sets as "warm-up"; a set after the top load is not one.
    func testSetsAfterTheTopLoadAreNeverWarmups() {
        for shape in shapes {
            let analysis = WorkingSetAnalysis.analyze(logs(shape))
            guard let expected = shape.expectedWarmups else { continue }
            let warmups = analysis.sets.filter { $0.role == .warmup }.map(\.setNumber)
            XCTAssertEqual(warmups, expected, shape.name)
        }
    }

    /// Back-off sets stay out of `workingSets`: the effort signal, the stall streak, the top
    /// set and load translation all read top-load sets only, and must keep doing so.
    func testBackOffSetsStayOutOfWorkingSets() {
        let analysis = WorkingSetAnalysis.analyze(logs(shapes[0]))
        XCTAssertEqual(analysis.workingWeight, 180)
        XCTAssertEqual(analysis.workingSets.map(\.setNumber), [1])
        XCTAssertEqual(analysis.topWorkingSet?.setNumber, 1)
        XCTAssertEqual(analysis.backOffSets.map(\.setNumber), [2, 3, 4])
    }

    /// The card's "3 of 4 sets finished under 12" reads this count.
    func testLighterSetsUnderTheFloorCountAsMisses() throws {
        let decision = try XCTUnwrap(WorkoutProgressionEngine.evaluate(
            latestSetLogs: logs(shapes.first { $0.name.hasPrefix("one top set, then lighter sets") }!),
            summaryWeight: 180, summaryReps: 15, repRange: RepRange(low: 12, high: 15), prescribedSets: 4))
        XCTAssertEqual(decision.belowFloorSetCount, 3)
    }

    /// Two such sessions in a row are a stall at the working load, so the drop-load verdict can
    /// fire. Before, the streak read working-load sets only and never saw the collapse.
    func testRepeatedCollapseOnLighterSetsIsAStall() {
        let rows: [(Double, Int)] = [(180, 15), (175, 8), (175, 6), (170, 5)]
        let collapse: [SetLogEntry] = rows.enumerated().map {
            SetLogEntry(setNumber: $0.offset + 1, weightLbs: $0.element.0, repsCompleted: $0.element.1)
        }
        let history = [0, 7].map { daysAgo in
            WorkoutPerformanceLogSnapshot(
                canonicalExerciseKey: "machine leg extension",
                loggedAt: Date(timeIntervalSince1970: 1_000_000 - Double(daysAgo) * 86_400),
                setLogs: collapse,
                prescribedSets: 4
            )
        }
        XCTAssertEqual(WorkoutProgressionEngine.belowFloorStreak(
            for: "machine leg extension", from: history, workingWeight: 180, repFloor: 12), 2)
    }

    /// An old log with no recorded set count: a light burnout under the floor holds that one
    /// session, but two of them never add up to "drop the load".
    func testBurnoutsInUnrecordedSessionsAreNotAStall() {
        let rows: [(Double, Int)] = [(180, 15), (180, 15), (100, 8)]
        let burnout: [SetLogEntry] = rows.enumerated().map {
            SetLogEntry(setNumber: $0.offset + 1, weightLbs: $0.element.0, repsCompleted: $0.element.1)
        }
        let history = [0, 7].map { daysAgo in
            WorkoutPerformanceLogSnapshot(
                canonicalExerciseKey: "machine leg extension",
                loggedAt: Date(timeIntervalSince1970: 1_000_000 - Double(daysAgo) * 86_400),
                setLogs: burnout
            )
        }
        XCTAssertEqual(WorkoutProgressionEngine.belowFloorStreak(
            for: "machine leg extension", from: history, workingWeight: 180, repFloor: 12), 0)
    }

    /// The card's "hit 15 on N more sets" and "N of M sets" read these two counts.
    func testDecemberSessionIsOneOfFourAtTheCeiling() throws {
        let decision = try XCTUnwrap(WorkoutProgressionEngine.evaluate(
            latestSetLogs: logs(shapes[0]), summaryWeight: 180, summaryReps: 15,
            repRange: RepRange(low: 12, high: 15), prescribedSets: 4))
        XCTAssertEqual(decision.ceilingSetCount, 1)
        XCTAssertEqual(decision.setSlotCount, 4)
        XCTAssertEqual(decision.workingWeight, 180)
    }
}
