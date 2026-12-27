import XCTest
@testable import Transform

/// Council review 2026-12-27: where one equipment step is a big share of the load, topping out the
/// rep range earned a jump the lifter could not use. Simulated over a year of 15 lb lateral raises,
/// 13 to 19 of 36 loading sessions finished under the rep floor and the load was dropped back 6 to
/// 9 times (scratch simulation, three strength models; not reproduced on device).
@MainActor
final class LightLoadProgressionTests: XCTestCase {
    private let range = RepRange(low: 10, high: 14)
    private let raise = "Dumbbell Lateral Raise"

    private func decision(_ weight: Double, _ reps: [Int], name: String, range: RepRange? = nil,
                          streak: Int = 0, signal: WorkoutExerciseEffortSignal = .neutral) throws -> WorkoutProgressionDecision {
        let logs = reps.enumerated().map { SetLogEntry(setNumber: $0.offset + 1, weightLbs: weight, repsCompleted: $0.element) }
        return try XCTUnwrap(WorkoutProgressionEngine.evaluate(
            latestSetLogs: logs, summaryWeight: weight, summaryReps: reps.min(), repRange: range ?? self.range,
            effortSignal: signal, belowFloorStreak: streak, prescribedSets: reps.count, exerciseName: name))
    }

    func testAThirtyThreePercentJumpIsEarnedWithExtraRepsFirst() throws {
        let topped = try decision(15, [14, 14, 14], name: raise)
        XCTAssertEqual(topped.kind, .addRepsInRange, "15 to 20 lb is 33% heavier; 14 reps does not earn it")
        XCTAssertEqual(topped.extendedRepGoal, 20)
        XCTAssertEqual(try decision(15, [20, 20, 20], name: raise).kind, .addLoad)
    }

    /// Goals computed from the documented formula, for the owner's 5 lb dumbbells and 2.5 lb cables.
    func testRepGoalsAcrossTheWeightLadder() {
        let expected: [(name: String, weight: Double, goal: Int)] = [
            (raise, 10, 25), (raise, 15, 20), (raise, 20, 20), (raise, 25, 18), (raise, 30, 16),
            (raise, 40, 15), (raise, 50, 14), (raise, 60, 14),
            ("Cable Lateral Raise", 15, 16), ("Cable Lateral Raise", 25, 14), ("Cable Lateral Raise", 30, 14)
        ]
        for row in expected {
            XCTAssertEqual(WorkoutProgressionEngine.repGoalBeforeAddingLoad(
                repRange: range, workingWeight: row.weight, exerciseName: row.name), row.goal, "\(row.name) \(row.weight) lb")
        }
    }

    /// The goal never drops below the prescribed top, and never passes the cap unless the
    /// prescription itself does.
    func testRepGoalStaysBetweenTheRangeTopAndTheCap() {
        for (low, high) in [(3, 5), (6, 10), (8, 12), (10, 14), (12, 15), (15, 20), (20, 30)] {
            for weight in stride(from: 2.5, through: 200, by: 2.5) {
                for name in [raise, "Cable Fly", "Barbell Curl", "Goblet Squat"] {
                    let goal = WorkoutProgressionEngine.repGoalBeforeAddingLoad(
                        repRange: RepRange(low: low, high: high), workingWeight: weight, exerciseName: name)
                    XCTAssertGreaterThanOrEqual(goal, high, "\(name) \(weight) \(low)-\(high)")
                    XCTAssertLessThanOrEqual(goal, max(high, 25), "\(name) \(weight) \(low)-\(high)")
                }
            }
        }
    }

    /// Lifts that also raise the lifter's own body: 5 lb more is a small step there.
    func testBodyweightHeavyLiftsKeepTheOrdinaryRule() throws {
        for name in ["Dumbbell Walking Lunge", "Dumbbell Bulgarian Split Squat", "Hanging Knee Raise",
                     "Dip (Assisted or Weighted)", "Single-Leg Hip Thrust", "Dumbbell Single-Leg Romanian Deadlift"] {
            let topped = try decision(15, [14, 14, 14], name: name)
            XCTAssertEqual(topped.kind, .addLoad, name)
            XCTAssertNil(topped.extendedRepGoal, name)
        }
        XCTAssertEqual(try decision(0, [14, 14, 14], name: "Push-Up").kind, .addLoad)
    }

    func testHeavierLoadsAreUnchanged() throws {
        XCTAssertEqual(try decision(60, [10, 10, 10], name: "Incline Dumbbell Press", range: RepRange(low: 6, high: 10)).kind, .addLoad)
        XCTAssertEqual(try decision(135, [10, 10, 10], name: "Barbell Row", range: RepRange(low: 6, high: 10)).kind, .addLoad)
    }

    /// The longer goal changes only when load is EARNED: misses, stalls and recovery holds are not.
    func testMissesStallsAndRecoveryHoldsStillWin() throws {
        XCTAssertEqual(try decision(20, [8, 7, 7], name: raise).kind, .holdBelowRange)
        XCTAssertEqual(try decision(20, [8, 7, 7], name: raise, streak: 2).kind, .reduceLoad)
        XCTAssertEqual(try decision(15, [20, 20, 20], name: raise, signal: .protectRecovery).kind, .holdForRecovery)
    }

    /// 5 lb dumbbells to 10: twice the load is never suggested as a number.
    func testDoublingTheLoadIsNeverPrescribed() throws {
        XCTAssertTrue(WorkoutProgressionEngine.nextStepIsUnusable(from: 5, exerciseName: raise))
        XCTAssertFalse(WorkoutProgressionEngine.nextStepIsUnusable(from: 10, exerciseName: raise))
        let maxed = try decision(5, [25, 25, 25], name: raise)
        XCTAssertEqual(maxed.kind, .addRepsInRange, "no part of the app may say add load here")
        XCTAssertTrue(maxed.isMaxedOut)
        XCTAssertFalse(try decision(5, [20, 20, 20], name: raise).isMaxedOut)
        XCTAssertFalse(try decision(15, [20, 20, 20], name: raise).isMaxedOut)
        XCTAssertEqual(try decision(5, [25, 25, 25], name: raise, signal: .protectRecovery).kind, .holdForRecovery)
        XCTAssertNil(WorkoutProgressionEngine.startingLoad(for: maxed, exerciseName: raise))
    }

    func testTheCueSaysWhyTheWeightIsNotGoingUp() {
        XCTAssertEqual(
            WorkoutProgressionEngine.extendedRepCue(weight: 15, repRange: range, goal: 20, exerciseName: raise),
            "Stay at 15 lb and build past 14 to 20 reps. 20 lb is a 33% jump, so earn it with reps first")
    }

    /// In-between dumbbells go to the neighbouring rung, not a rung and a half away.
    func testInBetweenWeightsMoveToTheNextRung() {
        XCTAssertEqual(WorkoutProgressionEngine.nextLoad(from: 12.5, exerciseName: raise), 15)
        XCTAssertEqual(WorkoutProgressionEngine.nextLoad(from: 27.5, exerciseName: raise), 30)
        XCTAssertEqual(WorkoutProgressionEngine.nextLoad(from: 102.5, exerciseName: "Barbell Row"), 105)
        XCTAssertEqual(WorkoutProgressionEngine.nextLoad(from: 12, exerciseName: "Cable Fly"), 15, "half a pound is not a step")
        XCTAssertEqual(WorkoutProgressionEngine.reducedLoad(from: 12.5, exerciseName: raise), 10)
        XCTAssertEqual(WorkoutProgressionEngine.reducedLoad(from: 27.5, exerciseName: raise), 25)
    }

    /// Up is always up and down is never up, on every rung and between them.
    func testStepsAlwaysMoveInTheirDirection() {
        for name in [raise, "Barbell Row", "Cable Fly"] {
            for weight in stride(from: 1.5, through: 400, by: 0.5) {
                XCTAssertGreaterThan(WorkoutProgressionEngine.nextLoad(from: weight, exerciseName: name), weight, "\(name) \(weight)")
                XCTAssertLessThanOrEqual(WorkoutProgressionEngine.reducedLoad(from: weight, exerciseName: name), weight, "\(name) \(weight)")
            }
        }
    }

    // MARK: - The weight box (it said "Try 105 lb" above a box holding 100)

    func testTheWeightBoxStartsAtTheLoadTheCueNames() throws {
        let six = RepRange(low: 6, high: 10)
        XCTAssertEqual(WorkoutProgressionEngine.startingLoad(
            for: try decision(100, [10, 10, 10], name: "Barbell Row", range: six), exerciseName: "Barbell Row"), 105)
        XCTAssertEqual(WorkoutProgressionEngine.startingLoad(
            for: try decision(100, [4, 4, 4], name: "Barbell Row", range: six, streak: 2), exerciseName: "Barbell Row"), 95)
    }

    /// nil means "last time's weight": every verdict that names no new load, and bodyweight work.
    func testVerdictsWithoutANewLoadLeaveTheBoxAlone() throws {
        let six = RepRange(low: 6, high: 10)
        let row = "Barbell Row"
        XCTAssertNil(WorkoutProgressionEngine.startingLoad(for: try decision(100, [8, 8, 7], name: row, range: six), exerciseName: row))
        XCTAssertNil(WorkoutProgressionEngine.startingLoad(for: try decision(100, [5, 5, 5], name: row, range: six), exerciseName: row))
        XCTAssertNil(WorkoutProgressionEngine.startingLoad(
            for: try decision(100, [10, 10, 10], name: row, range: six, signal: .protectRecovery), exerciseName: row))
        XCTAssertNil(WorkoutProgressionEngine.startingLoad(for: try decision(0, [14, 14, 14], name: "Push-Up"), exerciseName: "Push-Up"))
    }
}
