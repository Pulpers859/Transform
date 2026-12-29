import XCTest
@testable import Transform

/// Council review 2026-12-27: beating the range with six reps left earned the same single step as
/// beating it with one. Expected loads were computed outside the app from the Epley formula.
@MainActor
final class EasySetsTests: XCTestCase {
    private let range = RepRange(low: 8, high: 12)
    private let machine = "Machine Chest Press"

    private func decision(_ weight: Double, _ sets: [(reps: Int, rir: Double?)], name: String? = nil, target: Int? = 2,
                          prescribed: Int = 3, signal: WorkoutExerciseEffortSignal = .neutral) throws -> WorkoutProgressionDecision {
        let logs = sets.enumerated().map {
            SetLogEntry(setNumber: $0.offset + 1, weightLbs: weight, repsCompleted: $0.element.reps, rir: $0.element.rir)
        }
        return try XCTUnwrap(WorkoutProgressionEngine.evaluate(
            latestSetLogs: logs, summaryWeight: weight, summaryReps: sets.map(\.reps).min(), repRange: range,
            effortSignal: signal, prescribedSets: prescribed, exerciseName: name ?? machine, targetRIR: target))
    }

    private func next(_ decision: WorkoutProgressionDecision, _ name: String? = nil) -> Double? {
        WorkoutProgressionEngine.startingLoad(for: decision, exerciseName: name ?? machine)
    }

    func testPlentyLeftEarnsMoreThanOneStep() throws {
        XCTAssertEqual(next(try decision(80, [(12, 6), (12, 6), (12, 6)])), 87.5)
        XCTAssertEqual(next(try decision(200, [(12, 5), (12, 5), (12, 5)], name: "Barbell Bent-Over Row"), "Barbell Bent-Over Row"), 220)
        XCTAssertEqual(next(try decision(80, [(12, 1), (12, 1), (12, 1)])), 82.5, "an honest top set still earns one step")
        XCTAssertEqual(next(try decision(80, [(12, nil), (12, nil), (12, nil)])), 82.5, "no effort logged, no guess")
    }

    /// The worst set decides, and it needs two reps to spare past the top of the range.
    func testTheThreshold() throws {
        XCTAssertNil(try decision(80, [(12, 3), (12, 3), (12, 3)]).easySetsLoad)
        XCTAssertNotNil(try decision(80, [(12, 4), (12, 4), (12, 4)]).easySetsLoad)
        XCTAssertNil(try decision(80, [(12, 6), (12, 6), (12, 3)]).easySetsLoad)
        XCTAssertNil(try decision(80, [(12, 6), (12, 6), (12, nil)]).easySetsLoad)
        XCTAssertNil(try decision(80, [(12, 6), (12, 6)]).easySetsLoad, "a prescribed set is missing")
        XCTAssertNil(try decision(80, [(12, 6), (12, 6), (12, 6)], target: nil).easySetsLoad)
    }

    /// 11 reps with five left is past the top already; 10 with five left still builds reps.
    func testItMayFireBelowTheTopOfTheRange() throws {
        let eleven = try decision(80, [(11, 5), (11, 5), (11, 5)])
        XCTAssertEqual(eleven.kind, .addLoad)
        XCTAssertNotNil(eleven.easySetsLoad)
        XCTAssertEqual(try decision(80, [(10, 6), (10, 6), (10, 6)]).kind, .addRepsInRange)
        XCTAssertEqual(try decision(80, [(7, 6), (7, 6), (7, 6)]).kind, .holdBelowRange)
    }

    func testRecoveryHoldsAndOtherRulesStillWin() throws {
        let easy: [(reps: Int, rir: Double?)] = [(12, 6), (12, 6), (12, 6)]
        let held = try decision(80, easy, signal: .protectRecovery)
        XCTAssertEqual(held.kind, .holdForRecovery)
        XCTAssertNil(held.easySetsLoad)
        XCTAssertNil(next(held))
        XCTAssertNil(try decision(20, easy, name: "Dumbbell Lateral Raise").easySetsLoad, "25% steps are earned with reps")
        XCTAssertNil(try decision(25, easy, name: "Pull-Up (Weighted or Assisted)").easySetsLoad)
        XCTAssertNil(try decision(0, easy).easySetsLoad)
    }

    /// Never more than 10%, never less than one step, and Epley always predicts at least the floor.
    func testEveryJumpIsBounded() throws {
        for name in [machine, "Barbell Bent-Over Row", "Dumbbell Bench Press"] {
            for weight in stride(from: 25.0, through: 400, by: 5) {
                for rir in [4.0, 5, 6] {
                    guard let load = try decision(weight, [(12, rir), (12, rir), (12, rir)], name: name).easySetsLoad else { continue }
                    XCTAssertLessThanOrEqual(load, weight * 1.1 + 0.001, "\(name) \(weight)")
                    XCTAssertGreaterThanOrEqual(load, WorkoutProgressionEngine.nextLoad(from: weight, exerciseName: name))
                    let capacity = 30 * (weight * (1 + (12 + min(rir, 5)) / 30) / load - 1)
                    XCTAssertGreaterThanOrEqual(capacity - 2, 8, "\(name) \(weight) -> \(load)")
                }
            }
        }
    }

    /// The AI's menu line and the exercise card must agree that the target was beaten.
    func testTheAISeesTheSameVerdict() {
        let name = "Cable Curl", now = Date(timeIntervalSince1970: 2_000_000_000)
        func verdict(day: Int) -> ClaudeService.ProgressionVerdictKind? {
            let log = ExercisePerformanceLog(loggedAt: now.addingTimeInterval(-3 * 86_400), exerciseName: name, weightLbs: 50,
                                             repsCompleted: 11, workoutDayNumber: day)
            log.prescribedReps = "8-12"
            log.prescribedSets = 2
            log.prescribedTargetRIR = 2
            log.setLogsJSON = ExercisePerformanceLog.encodeSetLogs((1...2).map {
                SetLogEntry(setNumber: $0, weightLbs: 50, repsCompleted: 11, rir: 5)
            })
            let lookup = WorkoutProgressionLookup(performanceLogs: [log], programs: [], targetWeek: 2, sessionRatings: .neutral)
            let entry = ExerciseWeightEntry(loggedAt: log.loggedAt, exerciseName: name, weightLbs: 50, repsCompleted: 11)
            return ClaudeService.shared.loggedLifts(from: [entry], lookup: lookup, now: now).first?.verdict?.kind
        }
        XCTAssertEqual(verdict(day: 2), .addLoad)
        XCTAssertEqual(verdict(day: 23), .addRepsInRange, "deload sets were meant to be easy")
    }
}
