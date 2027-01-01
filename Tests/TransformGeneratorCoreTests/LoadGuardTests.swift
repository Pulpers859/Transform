import XCTest
@testable import Transform

/// Council review 2026-12-31: five weeks off still earned "add 5 lb", a first guess of 95 lb for 4, 3
/// and 2 reps was held, and the same reps every week read "On track" for ever. Numbers from the
/// exercise-evidence consult of 2027-01-01 (PROG-005 to PROG-007).
@MainActor
final class LoadGuardTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private let bench = "Flat Barbell Bench Press"
    private let range = RepRange(low: 6, high: 10)

    private func ago(_ days: Int) -> Date { Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now }

    private func session(_ sets: [(Double, Int, Double?)], daysAgo: Int, reps: String = "6-10") -> WorkoutPerformanceLogSnapshot {
        .init(canonicalExerciseKey: ExerciseWeightEntry.canonicalLookupKey(bench), loggedAt: ago(daysAgo),
              setLogs: sets.enumerated().map {
                  SetLogEntry(setNumber: $0.offset + 1, weightLbs: $0.element.0, repsCompleted: $0.element.1, rir: $0.element.2)
              }, prescribedReps: reps, prescribedSets: sets.count)
    }

    // MARK: - Breaks

    private func advice(lastDone: Int, trained: [Int] = [], older: Bool = false) -> TrainingBreak.Advice? {
        TrainingBreak.advice(lastDone: ago(lastDone), trainingDays: TrainingBreak.days(of: ([lastDone] + trained).map(ago)),
                             now: now, isOlderAdult: older)
    }

    func testTheCutGrowsWithTheBreak() {
        let weeks = [2, 3, 4, 5, 6, 8, 9, 12, 13, 26, 27, 80]
        XCTAssertEqual(weeks.map { advice(lastDone: $0 * 7)?.cut },
                       [nil, 0, 0.05, 0.05, 0.10, 0.10, 0.15, 0.15, 0.20, 0.20, 0.30, 0.30])
        XCTAssertEqual(weeks.map { advice(lastDone: $0 * 7, older: true)?.cut },
                       [nil, 0.05, 0.10, 0.10, 0.15, 0.15, 0.20, 0.20, 0.30, 0.30, 0.30, 0.30])
    }

    /// The first exercise logged on the first day back must not hide the break from the others.
    func testEveryLiftOfTheFirstWeeksBackIsCovered() {
        XCTAssertEqual(advice(lastDone: 40, trained: [0])?.cut, 0.05)
        XCTAssertEqual(advice(lastDone: 46, trained: [6, 4, 2]), .init(weeks: 5, stoppedTraining: true, cut: 0.05))
        XCTAssertNil(advice(lastDone: 7, trained: [60, 5, 3]), "this lift was done since the break")
    }

    func testALiftThatWasOnlyRotatedOutKeepsItsWeight() {
        func steady(_ days: Int) -> [Int] { Array(stride(from: 0, to: days, by: 3)) }
        XCTAssertNil(advice(lastDone: 35, trained: steady(35)))
        XCTAssertEqual(advice(lastDone: 63, trained: steady(63)), .init(weeks: 9, stoppedTraining: false, cut: 0))
        XCTAssertEqual(advice(lastDone: 200, trained: steady(200))?.cut, 0.10)
        XCTAssertEqual(advice(lastDone: 200, trained: steady(130) + [199, 195, 190]), .init(weeks: 28, stoppedTraining: false, cut: 0.10),
                       "a break long since trained past is not today's reason")
    }

    func testTheLighterWeightIsOneTheEquipmentMakes() {
        func load(_ weight: Double, _ cut: Double, _ name: String) -> Double? {
            TrainingBreak.startingLoad(from: weight, cut: cut, exerciseName: name)
        }
        XCTAssertEqual(load(185, 0.05, bench), 175)
        XCTAssertEqual(load(200, 0.10, bench), 180)
        XCTAssertEqual(load(50, 0.05, "Cable Curl"), 47.5)
        XCTAssertNil(load(15, 0.05, "Dumbbell Lateral Raise"), "15 to 10 is a third, not a twentieth")
        XCTAssertNil(load(0, 0.10, "Pull-Up (Weighted or Assisted)"))
    }

    func testTheSentences() {
        let five = TrainingBreak.Advice(weeks: 5, stoppedTraining: true, cut: 0.05)
        XCTAssertEqual(TrainingBreak.cue(five, weight: 185, load: 175),
                       "5 weeks without logged training. Start at 175 lb instead of 185 and stop 3 to 4 reps short of your limit")
        XCTAssertTrue(TrainingBreak.cue(five, weight: 15, load: nil).contains("Keep 15 lb but"))
        XCTAssertTrue(TrainingBreak.cue(five, weight: 0, load: nil).contains("fewer reps"))
        XCTAssertEqual(TrainingBreak.cue(.init(weeks: 9, stoppedTraining: false, cut: 0), weight: 185, load: nil),
                       "Last done 9 weeks ago. Repeat 185 lb before adding weight")
        XCTAssertTrue(TrainingBreak.assistedCue(five, assistLbs: 40).contains("more help than 40 lb"))
    }

    // MARK: - A first weight that was far too heavy

    private func afterMiss(_ sets: [(Double, Int, Double?)], before: [WorkoutPerformanceLogSnapshot] = [],
                           name: String? = nil, in wanted: RepRange? = nil) -> Double? {
        let today = session(sets, daysAgo: 0)
        return WorkoutProgressionEngine.loadAfterFarMiss(
            .analyze(today.setLogs), history: [today] + before, repRange: wanted ?? range, prescribedSets: 3, targetRIR: 2,
            exerciseName: name ?? bench)
    }

    func testAFarMissAtAnUnprovenWeightIsSizedToTheMiss() {
        XCTAssertEqual(afterMiss([(95, 4, nil), (95, 3, nil), (95, 2, nil)]), 80)
        XCTAssertEqual(afterMiss([(95, 3, nil), (95, 3, nil), (95, 2, nil)]), 75)
        XCTAssertEqual(afterMiss([(200, 2, 0)], in: RepRange(low: 12, high: 15)), 140, "never more than 30% at once")
        XCTAssertNil(afterMiss([(95, 5, nil), (95, 4, nil), (95, 3, nil)]), "one rep short is noise")
        XCTAssertNil(afterMiss([(25, 3, nil)], name: "Pull-Up (Weighted or Assisted)"), "the body is most of the load")
    }

    func testAWeightThatAlreadyWorkedIsUsed() {
        XCTAssertEqual(afterMiss([(95, 3, nil), (75, 8, nil), (75, 8, nil)]), 75)
        XCTAssertEqual(afterMiss([(95, 4, nil)], before: [session([(85, 8, 2)], daysAgo: 7)]), 85, "not below a proven weight")
    }

    func testAProvenWeightStillHoldsAfterABadDay() {
        XCTAssertNil(afterMiss([(185, 3, 0)], before: [session([(185, 8, 2)], daysAgo: 30)]))
        XCTAssertNil(afterMiss([(185, 3, 0)], before: [session([(205, 6, 1)], daysAgo: 200)]))
        XCTAssertNil(afterMiss([(185, 3, 0)], before: [session([], daysAgo: 400)]), "an old log without sets cannot be checked")
    }

    func testTheVerdictNamesThatWeight() throws {
        func decision(_ farMiss: Double?) throws -> WorkoutProgressionDecision {
            try XCTUnwrap(WorkoutProgressionEngine.evaluate(
                latestSetLogs: session([(95, 4, nil), (95, 3, nil), (95, 2, nil)], daysAgo: 0).setLogs, summaryWeight: 95,
                summaryReps: 4, repRange: range, prescribedSets: 3, exerciseName: bench, targetRIR: 2, farMissLoad: farMiss))
        }
        XCTAssertEqual(try decision(nil).kind, .holdBelowRange)
        XCTAssertEqual(try decision(80).kind, .reduceLoad)
        XCTAssertEqual(WorkoutProgressionEngine.startingLoad(for: try decision(80), exerciseName: bench), 80)
    }

    // MARK: - Plateaus

    private func flat(_ weeks: [[(Double, Int, Double?)]], reps: String = "6-10") -> Int? {
        WorkoutProgressionEngine.sessionsWithoutProgress(
            weeks.enumerated().map { session($0.element, daysAgo: $0.offset * 7, reps: reps) }, workingWeight: 185, repRange: range)
    }

    /// Newest first.
    private func total(_ reps: [Int], rir: [Double?]? = nil) -> [[(Double, Int, Double?)]] {
        reps.enumerated().map { [(185, $0.element, rir?[$0.offset]), (185, 8, rir?[$0.offset])] }
    }

    func testFourSessionsWithoutANewRepAreFlagged() {
        XCTAssertNil(flat(total([8, 8, 8, 8])))
        XCTAssertEqual(flat(total([8, 8, 8, 8, 8])), 5)
        XCTAssertEqual(flat(total([7, 8, 7, 8, 8, 7])), 5, "counted from the best session")
        XCTAssertNil(flat(total([9, 8, 8, 8, 8])), "a new rep this week is progress")
        XCTAssertNil(flat(total([8, 8, 9, 8, 8, 8])))
    }

    func testMoreRepsLeftIsProgressWhenEverySetHasIt() {
        XCTAssertNil(flat(total([8, 8, 8, 8, 8], rir: [3, 2, 2, 1, 1])))
        XCTAssertEqual(flat(total([8, 8, 8, 8, 8], rir: [3, 2, nil, 1, 1])), 5, "one gap and effort is not compared")
    }

    func testAnotherWeightRangeOrALongGapEndsTheRun() {
        XCTAssertNil(flat(total([8, 8, 8, 8]) + [[(175, 8, nil)], [(185, 8, nil)]]))
        XCTAssertNil(flat(total([8, 8, 8, 8, 8]), reps: "8-12"))
        let gap = [0, 7, 14, 90, 97].map { session([(185, 8, nil)], daysAgo: $0) }
        XCTAssertNil(WorkoutProgressionEngine.sessionsWithoutProgress(gap, workingWeight: 185, repRange: range))
    }

    func testThePlateauSentenceFitsTheGoal() {
        XCTAssertTrue(WorkoutProgressionEngine.plateauCue(sessions: 5, weight: 185, isLosingFat: false).contains("only 1 rep is left"))
        XCTAssertTrue(WorkoutProgressionEngine.plateauCue(sessions: 9, weight: 185, isLosingFat: false).contains("Replace exercise"))
        XCTAssertTrue(WorkoutProgressionEngine.plateauCue(sessions: 9, weight: 185, isLosingFat: true).contains("good result"))
    }
}
