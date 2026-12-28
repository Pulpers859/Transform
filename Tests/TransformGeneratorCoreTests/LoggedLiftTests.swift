import XCTest
@testable import Transform

/// Council of 2026-12-28 (5-0): the app keeps each logged lift's rep range, and the AI sees the
/// lifter's real result for every lift in the week instead of the ten logged most recently.
@MainActor
final class LoggedLiftTests: XCTestCase {
    private let service = ClaudeService.shared
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    private func daysAgo(_ days: Int) -> Date { now.addingTimeInterval(-Double(days) * 86_400) }

    private func log(_ name: String, _ sets: [(Double, Int, Double?)], reps: String = "8-12",
                     daysAgo days: Int = 3, day: Int = 1) -> ExercisePerformanceLog {
        let log = ExercisePerformanceLog(loggedAt: daysAgo(days), exerciseName: name, weightLbs: sets.last?.0 ?? 0,
                                         repsCompleted: sets.last?.1, workoutDayNumber: day)
        log.prescribedReps = reps
        log.prescribedSets = sets.count
        log.setLogsJSON = ExercisePerformanceLog.encodeSetLogs(sets.enumerated().map {
            SetLogEntry(setNumber: $0.offset + 1, weightLbs: $0.element.0, repsCompleted: $0.element.1, rir: $0.element.2)
        })
        return log
    }

    private func lookup(_ logs: [ExercisePerformanceLog], programs: [WorkoutProgram] = [], week: Int = 2) -> WorkoutProgressionLookup {
        WorkoutProgressionLookup(performanceLogs: logs, programs: programs, targetWeek: week, sessionRatings: .neutral)
    }

    /// The summary entry the app keeps beside each log, newest first.
    private func lifts(_ logs: [ExercisePerformanceLog], week: Int = 2) -> [ClaudeService.LoggedLift] {
        let entries = logs.sorted { $0.loggedAt > $1.loggedAt }.map {
            ExerciseWeightEntry(loggedAt: $0.loggedAt, exerciseName: $0.exerciseName, weightLbs: $0.weightLbs, repsCompleted: $0.repsCompleted)
        }
        return service.loggedLifts(from: entries, lookup: lookup(logs, week: week), now: now)
    }

    private func slot(_ name: String, _ target: String = "Upper Back") -> ClaudeService.PreSelectedExercise {
        .init(exerciseName: name, muscleTarget: target,
              movementPattern: service.exerciseMetadata(forExerciseName: name, muscleTarget: target).movementPattern,
              role: service.proceduralExerciseRole(for: name, muscleTarget: target), prescribedSets: 3)
    }

    private func answer(_ menu: [ClaudeService.PreSelectedExercise], reps: String, day: Int) -> WorkoutDayResponse {
        WorkoutDayResponse(dayNumber: day, dayName: "Day", muscleGroups: "", isRestDay: false, notes: "",
                           exercises: menu.map {
                               WorkoutExerciseResponse(exerciseName: $0.exerciseName, sets: 3, reps: reps, tempo: "2-0-1-0",
                                                       restSeconds: 90, notes: "Control each rep.", muscleTarget: $0.muscleTarget)
                           })
    }

    // MARK: - A whole week

    func testEveryLoggedLiftInAWholeWeekReachesTheAIAndKeepsItsRange() throws {
        let lifter = PlanningPersonaFixtures.lifters[0]
        let week = PlanningPersonaFixtures.block(lifter, service: service, weeks: 1)[0]
        let names = week.names.sorted()
        XCTAssertGreaterThan(names.count, 25, "Premise: far more lifts than the old limit of ten")
        let logged = lifts(names.enumerated().map { index, name in log(name, [(50, 10, 2)], reps: "9-13", daysAgo: index + 1) })
        XCTAssertEqual(logged.count, names.count)

        let menus = service.lockingRepRanges(in: week.menus, lifts: logged, weekNumber: 2)
        let lines = service.exerciseMenuContext(from: menus, blueprint: week.blueprint, dayStart: 8).components(separatedBy: "\n")
        for name in names where service.exerciseMetadata(forExerciseName: name, muscleTarget: "").movementPattern != "Carry" {
            let line = try XCTUnwrap(lines.first { $0.contains(". \(name) [") }, name)
            XCTAssertTrue(line.contains("9-13 reps | last: "), line)
        }

        // The AI writes something else on every lift; the saved week keeps the ranges.
        let days = menus.enumerated().filter { !$0.element.isEmpty }.map { answer($0.element, reps: "10-14", day: 8 + $0.offset) }
        let stamped = service.applyingPreselectedSetPrescription(to: days, menus: menus, dayStart: 8)
        // The backup planner reads the same menus.
        let intent = service.trainingIntentPlan(from: PlanningPersonaFixtures.analysis(lifter))
        let backup = try service.validatedProceduralWeek(
            weekNumber: 2, dayStart: 8, dayEnd: 14, splitType: "PPL", programName: "Test", trainingIntent: intent,
            blueprint: week.blueprint, previousWeekDays: week.days, exerciseMenus: menus)
        for exercise in (stamped + backup.days).flatMap(\.exercises)
        where service.exerciseMetadata(forExerciseName: exercise.exerciseName, muscleTarget: "").movementPattern != "Carry" {
            XCTAssertEqual(exercise.reps, "9-13", exercise.exerciseName)
        }
        XCTAssertEqual(backup.days.flatMap(\.exercises).count, menus.joined().count)
    }

    // MARK: - The bug the council voted to stop

    /// Beat 8-12, the AI writes 10-14: the range stays, so the card adds load instead of re-deriving it.
    func testBeatingTheTargetIsNotUndoneByADifferentRange() throws {
        let row = "Chest-Supported Row"
        let lift = try XCTUnwrap(lifts([log(row, [(100, 12, 1), (100, 12, 1), (100, 12, 1)])]).first)
        XCTAssertEqual(lift.verdict?.kind, .addLoad)
        let menus = service.lockingRepRanges(in: [[slot(row)]], lifts: [lift], weekNumber: 2)
        let week = service.applyingPreselectedSetPrescription(
            to: WorkoutWeekResponse(weekSummary: "", days: [answer(menus[0], reps: "10-14", day: 8)]), menus: menus, dayStart: 8)
        let program = service.applyingPreselectedSetPrescription(
            to: WorkoutProgramResponse(programName: "", programSummary: "", splitType: "", daysPerWeek: 1,
                                       days: [answer(menus[0], reps: "10-14", day: 1)]), menus: menus)
        for exercise in (week.days + program.days).flatMap(\.exercises) {
            XCTAssertEqual(exercise.reps, "8-12")
            let range = try XCTUnwrap(RepRange.parse(exercise.reps))
            XCTAssertFalse(WorkoutLoadTranslation.shouldTranslate(
                previousRange: try XCTUnwrap(lift.lastRange), currentRange: range, previousSets: 3, currentSets: exercise.sets))
        }
    }

    /// The card grades the newest non-deload session. The kept range must be that session's.
    func testTheKeptRangeComesFromTheSessionTheCardGrades() {
        let row = "Chest-Supported Row", key = ExerciseWeightEntry.canonicalLookupKey("Chest-Supported Row")
        let logs = [log(row, [(80, 12, 3)], reps: "10-14", daysAgo: 2, day: 22),
                    log(row, [(100, 9, 1)], reps: "8-12", daysAgo: 9, day: 15),
                    log(row, [(110, 6, 1)], reps: "5-8", daysAgo: 16, day: 8)]
        let graded = MesocyclePhase.excludingDeloadSessions(
            logs, workoutDayNumber: \.workoutDayNumber, isUsable: { !$0.setLogsJSON.isEmpty }).max { $0.loggedAt < $1.loggedAt }
        XCTAssertEqual(lookup(logs, week: 1).repRangesByKey[key], RepRange(low: 8, high: 12))
        XCTAssertEqual(lookup(logs, week: 1).repRangesByKey[key], graded?.recordedRepRange)
    }

    // MARK: - Which lifts keep a range

    func testWeekOneResetsOnlyAnOddRange() {
        let squat = slot("Back Squat", "Quads")
        XCTAssertEqual(service.proceduralRepRange(for: 1, exerciseName: "Back Squat", muscleTarget: "Quads"), "6-10", "Premise")
        func kept(_ reps: String, week: Int) -> String? {
            service.lockingRepRanges(in: [[squat]], lifts: lifts([log("Back Squat", [(200, 8, 2)], reps: reps)], week: week),
                                     weekNumber: week)[0][0].repRange
        }
        XCTAssertEqual(kept("15-20", week: 1), "6-10", "two bands from the usual range")
        XCTAssertEqual(kept("15-20", week: 2), "15-20", "never inside a block")
        XCTAssertEqual(kept("10-14", week: 1), "10-14", "one band is a normal choice")
        XCTAssertEqual(kept("10", week: 1), "10")
        XCTAssertNil(kept("AMRAP", week: 1))
    }

    func testNewLiftsAndCarriesAreLeftToTheAI() {
        let carry = slot("Dumbbell Farmer's Walk", "Anterior Core"), new = slot("Chest-Supported Row")
        let menus = service.lockingRepRanges(
            in: [[carry, new]], lifts: lifts([log("Dumbbell Farmer's Walk", [(50, 40, nil)], reps: "40")]), weekNumber: 2)
        XCTAssertEqual(menus[0].map(\.repRange), [nil, nil])
        XCTAssertTrue(service.menuRepText(for: menus[0][0], weekNumber: 2).hasPrefix("CHOOSE REPS, time or distance | last: "))
        let usual = service.proceduralRepRange(for: 2, exerciseName: new.exerciseName, muscleTarget: new.muscleTarget)
        XCTAssertEqual(service.menuRepText(for: menus[0][1], weekNumber: 2), "CHOOSE REPS (usual \(usual)) | new lift")
        let days = service.applyingPreselectedSetPrescription(to: [answer(menus[0], reps: "30 m", day: 8)], menus: menus, dayStart: 8)
        XCTAssertEqual(days[0].exercises.map(\.reps), ["30 m", "30 m"])
    }

    // MARK: - What the AI reads

    func testFactsAreExact() {
        func facts(_ log: ExercisePerformanceLog) -> String? { lifts([log], week: 4).first?.facts }
        XCTAssertEqual(facts(log("Cable Curl", [(22.5, 11, 3), (22.5, 10, 2)])), "3 days ago, 22.5 lb x 11/10, RIR 2")
        XCTAssertEqual(facts(log("Pull-Up (Weighted or Assisted)", [(0, 8, nil)], daysAgo: 1)), "yesterday, bodyweight x 8")
        XCTAssertEqual(facts(log("Pull-Up (Weighted or Assisted)", [(25, 6, nil)], daysAgo: 21)), "3 weeks ago, bodyweight + 25 lb x 6")

        let old = ExerciseWeightEntry(loggedAt: daysAgo(4), exerciseName: "Cable Curl", weightLbs: 30, repsCompleted: 12)
        XCTAssertEqual(service.loggedLifts(from: [old], lookup: lookup([]), now: now).first?.facts, "4 days ago, 30 lb x 12")
    }

    /// The sets shown come from the last full week, so the date must too, not the deload's.
    func testTheDateBelongsToTheSetsShown() {
        let logs = [log("Cable Curl", [(20, 12, 3)], daysAgo: 2, day: 22), log("Cable Curl", [(30, 10, 1)], daysAgo: 9, day: 15)]
        XCTAssertTrue(lifts(logs, week: 1).first?.facts.hasPrefix("9 days ago, 30 lb x 10") == true)
    }

    /// The card says neither "add load" in a deload nor after eight weeks away; nor may the AI hear it.
    func testNoVerdictInADeloadOrAfterALongBreak() {
        let sets: [(Double, Int, Double?)] = [(100, 12, 1), (100, 12, 1)]
        XCTAssertEqual(lifts([log("Cable Curl", sets)], week: 2).first?.verdict?.kind, .addLoad, "Premise")
        XCTAssertNil(lifts([log("Cable Curl", sets)], week: 4).first?.verdict)
        let away = lifts([log("Cable Curl", sets, daysAgo: 63)], week: 2).first
        XCTAssertNil(away?.verdict)
        XCTAssertEqual(away?.facts, "9 weeks ago, 100 lb x 12/12, RIR 1; back after a long break")
        XCTAssertEqual(away?.lastRange, RepRange(low: 8, high: 12), "the range is still kept")
    }

    /// Nothing the AI is shown may itself read as advice it is banned from writing.
    func testMenuFactsNeverReadAsLoadAdvice() {
        let results: [[(Double, Int, Double?)]] = [[(100, 12, 1), (100, 12, 1)], [(100, 10, 1), (100, 9, 1)], [(100, 6, 0), (100, 5, 0)]]
        for sets in results {
            let facts = lifts([log("Cable Curl", sets)]).first?.facts ?? ""
            XCTAssertTrue(facts.contains("target"), facts)
            XCTAssertFalse(service.notesContainProgressionInstruction(facts), facts)
        }
    }

    func testPromptsTellTheAIToCopyPrintedRanges() {
        let blueprint = PlanningPersonaFixtures.block(PlanningPersonaFixtures.lifters[1], service: service, weeks: 1)[0]
        let menu = service.exerciseMenuContext(from: blueprint.menus, blueprint: blueprint.blueprint)
        XCTAssertTrue(menu.contains("range exactly into `reps`"))
        for prompt in [service.weekOneSystemPrompt(), service.nextWeekSystemPrompt(weekNumber: 2, splitType: "", programName: ""),
                       service.phaseGuidance(for: 2), menu] {
            for old in ["free to program the range", "Your job is to program reps", "judgment on reps", "app verdict"] {
                XCTAssertFalse(prompt.contains(old), old)
            }
        }
    }

    // MARK: - The note check that can buy a second AI call

    func testFormCuesAreNotLoadAdvice() {
        for cue in ["Keep the weight close to your shins as you hinge.", "Keep your weight over midfoot as you sit down.",
                    "Hold the weight tight to your chest.", "Hold your weight through your heels.",
                    "Hold the weight at the bottom for a second.", "Stay at 90 degrees of elbow bend.",
                    "Keep the load light and stop well short of failure.", "Use the same weight in each hand."] {
            XCTAssertNil(service.coachingCueConflict(notes: cue, verdict: .addLoad), cue)
        }
        for advice in ["Hold 70 lb this week.", "Hold the current load.", "Keep the same weight.", "Hold the load.",
                       "Keep the weight the same.", "Stay at 45 lbs.", "Stay with this weight."] {
            XCTAssertNotNil(service.coachingCueConflict(notes: advice, verdict: .addLoad), advice)
        }
    }

    /// Widening the AI's view must not widen the check that costs money.
    func testTheNoteCheckStaysAtTenLiftsAndOnlyThisWeeks() {
        let names = Array(service.exerciseMetadataEntries.map(\.canonicalName).prefix(20))
        let logged = lifts(names.enumerated().map { index, name in
            log(name, [(100, 12, 1), (100, 12, 1)], daysAgo: index + 1) })
        let menus = service.lockingRepRanges(in: [names.dropFirst(3).map { slot($0) }], lifts: logged, weekNumber: 2)
        let verdicts = service.progressionVerdicts(for: menus, lifts: logged)
        XCTAssertEqual(verdicts.count, 10)
        XCTAssertEqual(verdicts.first?.exerciseName, names[3], "the three newest are not in this week")
    }

    /// The analysis is already inside the original assignment; sending it twice was paid for twice.
    func testACorrectionSendsTheAnalysisOnce() throws {
        let analysis = "UNIQUE ANALYSIS TEXT"
        func text(original: String) throws -> String {
            let body = service.correctionRequestBody(
                config: ClaudeService.GenerationConfig(model: "test-model", maxTokens: 8192, timeout: 180),
                systemPrompt: "system", toolName: service.programToolName, toolSchema: [String: Any](),
                issues: ["Day 3: notes contain load/rep progression instructions."], menuLocked: true,
                context: analysis, originalUserPrompt: original)
            let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
            let content = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
            return try XCTUnwrap(content.first?["text"] as? String)
        }
        let full = service.weekOneUserPrompt(context: analysis, exerciseMenuContext: "menu")
        XCTAssertEqual(try text(original: full).components(separatedBy: analysis).count, 2)
        XCTAssertEqual(try text(original: "other").components(separatedBy: analysis).count, 2)
    }
}
