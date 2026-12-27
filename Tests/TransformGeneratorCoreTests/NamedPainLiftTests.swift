import XCTest
@testable import Transform

/// Council review 2026-12-27: a lifter whose note read "elbow discomfort on skull crushers" was
/// prescribed skull crushers in all four simulated weeks. Owner's instruction, which limits the
/// fix: "Don't attack exercises that I don't mark or talk about hurting."
///
/// Two versions decided from the note's wording which lift to remove, and independent audits found
/// both removing lifts the note never blamed. The note now only offers lifts; a switch removes one.
@MainActor
final class NamedPainLiftTests: XCTestCase {
    private let service = ClaudeService.shared
    private let skull = "EZ-Bar Skull Crusher"

    /// Sentences like the ones that broke both earlier versions. With nothing switched on, the plan
    /// matches the plan for a lifter with no note at all. The note names no joint, because a joint
    /// complaint has its own, older rules that may reorder choices.
    func testANoteAloneRemovesNothing() {
        let lifter = PlanningPersonaFixtures.lifters[4]
        let plain = PlanningPersonaFixtures.block(lifter, service: service, weeks: 1)[0]
        XCTAssertTrue(plain.names.contains(skull), "Premise: this lifter is given skull crushers")
        var noted = lifter
        noted.painHistory = "Skull crushers hurt. Don't skip leg press. Can't find a hack squat at my gym."
        let week = PlanningPersonaFixtures.block(noted, service: service, weeks: 1)[0]
        XCTAssertEqual(week.menus.map { $0.map(\.exerciseName) }, plain.menus.map { $0.map(\.exerciseName) })
        XCTAssertNil(service.exerciseHistory(nil, leavingOut: []), "nothing switched on leaves nil history nil")
    }

    func testWhichLiftsANoteOffers() {
        let deadlifts = ["Trap Bar Deadlift", "Barbell Sumo Deadlift", "Barbell Romanian Deadlift",
                         "Barbell Stiff-Leg Deadlift", "Dumbbell Single-Leg Romanian Deadlift"]
        let cases: [(note: String, offered: [String])] = [
            ("", []),
            ("(none)", []),
            ("Lower back pain with lumbar extension.", []),
            ("Left anterior shoulder pain during neutral-grip overhead pressing", []),
            ("Rows and curls hurt", []),
            ("Skull crushers hurt my elbow", [skull]),
            ("SKULL-CRUSHERS", [skull]),
            ("Skullcrushers", [skull]),
            ("Don't skip leg press", ["Leg Press"]),
            ("Low back pain on Romanian deadlifts", ["Barbell Romanian Deadlift"]),
            ("Back pain, avoid deadlifts", deadlifts),
            ("Good mornings hurt my back", ["Barbell Good Morning"]),
            ("Incline bench hurts", ["Incline Barbell Press", "Incline Dumbbell Press", "Incline Smith Machine Press"]),
            ("DB bench and pullups", ["Dumbbell Bench Press", "Pull-Up (Weighted or Assisted)"]),
            ("OHP", ["Barbell Overhead Press"]),
            ("T-bar rows", ["Chest-Supported T-Bar Row"]),
            ("Hamstring curls", ["Lying Leg Curl", "Machine Leg Curl", "Seated Leg Curl"]),
            ("Tricep extensions", ["Dumbbell Overhead Triceps Extension", "Overhead Cable Triceps Extension"]),
            ("Leg curls", ["Lying Leg Curl", "Machine Leg Curl", "Seated Leg Curl"]),
            ("Dips, rope pushdowns and pushdowns",
             ["Dip (Assisted or Weighted)", "Rope Triceps Pressdown", "Cable Triceps Pressdown", "V-Bar Pressdown"])
        ]
        for row in cases { XCTAssertEqual(service.liftsNamed(in: row.note), row.offered, row.note) }
    }

    func testEveryCatalogueLiftCanBeNamed() {
        for name in service.exerciseMetadataEntries.map(\.canonicalName) {
            XCTAssertEqual(service.liftsNamed(in: "\(name) hurts"), [name])
        }
    }

    /// No word offers a lift the planner does not know, and none buries the lifter in switches.
    func testOffersAreRealAndShort() {
        let names = Set(service.exerciseMetadataEntries.map(\.canonicalName))
        for word in ["deadlifts", "squats", "split squats", "lunges", "bench", "incline bench", "shoulder press", "rdls",
                     "pushdowns", "lateral raises", "lat raises", "flies", "calf raises", "leg raises", "leg curls", "preacher curls", "hammer curls",
                     "upright rows", "cable rows", "pulldowns", "flyes", "shrugs", "kickbacks", "pullovers"] {
            let offered = service.liftsNamed(in: word)
            XCTAssertTrue((1...7).contains(offered.count), "\(word): \(offered)")
            XCTAssertTrue(names.isSuperset(of: offered), "\(word): \(offered)")
        }
    }

    func testMarkedAndSwitchedOffPainAddUp() throws {
        let marked = ExerciseWeightEntry.canonicalLookupKey("Cable Fly")
        let key = ExerciseWeightEntry.canonicalLookupKey(skull)
        let history = ClaudeService.ExerciseHistoryContext(
            painExercises: [marked], equipmentSkipExercises: [key], priorMesocycleExercises: ["x"], mesocycleIndex: 3)
        let merged = try XCTUnwrap(service.exerciseHistory(history, leavingOut: [skull]))
        XCTAssertEqual(merged.painExercises, [marked, key])
        XCTAssertEqual(merged.equipmentSkipExercises, [], "a lift that is out is not also a last resort")
        XCTAssertEqual(merged.priorMesocycleExercises, ["x"])
        XCTAssertEqual(merged.mesocycleIndex, 3)
    }

    func testTheSwitchesAreStoredAndReadBack() {
        let stored = AppSettingsStore.encodeLeftOutLifts([skull, "Leg Press", skull])
        XCTAssertEqual(AppSettingsStore.decodeLeftOutLifts(stored), [skull, "Leg Press"])
        XCTAssertEqual(AppSettingsStore.decodeLeftOutLifts(""), [])
    }

    /// End to end: the lift is gone from all four weeks and the arms are still trained.
    func testASwitchedOffLiftStaysOutOfTheWholeBlock() {
        var lifter = PlanningPersonaFixtures.lifters[4]
        lifter.leftOut = [skull]
        for (index, week) in PlanningPersonaFixtures.block(lifter, service: service).enumerated() {
            XCTAssertFalse(week.names.contains(skull), "week \(index + 1)")
            let triceps = week.days.flatMap(\.exercises).reduce(0) { $0 + service.directSetCredit(for: $1, area: "Triceps") }
            XCTAssertGreaterThanOrEqual(triceps, index == 3 ? 6 : 10, "week \(index + 1): triceps still trained")
            XCTAssertTrue(week.menus.filter { !$0.isEmpty }.allSatisfy { (5...6).contains($0.count) }, "week \(index + 1)")
        }
    }

    /// Many switches must still leave a week that can be built: 5 or 6 lifts every training day.
    func testManySwitchedOffLiftsStillBuildFullWeeks() {
        var lifter = PlanningPersonaFixtures.lifters[5]
        lifter.leftOut = service.liftsNamed(in: """
            Skull crushers, pushdowns, dips, squats, lunges, leg press, leg extensions, deadlifts, good mornings,
            bench press, incline bench, shoulder press, upright rows, pull-ups, preacher curls
            """)
        XCTAssertGreaterThanOrEqual(lifter.leftOut.count, 25)
        for (index, week) in PlanningPersonaFixtures.block(lifter, service: service, weeks: 2).enumerated() {
            XCTAssertEqual(week.names.intersection(lifter.leftOut), [], "week \(index + 1)")
            XCTAssertTrue(week.menus.filter { !$0.isEmpty }.allSatisfy { (5...6).contains($0.count) },
                          "week \(index + 1): \(week.menus.map(\.count))")
        }
    }

    /// A lift switched off after week 1 leaves week 2, even though weeks otherwise carry over.
    func testALiftSwitchedOffMidBlockIsNotCarriedOver() {
        let lifter = PlanningPersonaFixtures.lifters[4]
        let weekOne = PlanningPersonaFixtures.block(lifter, service: service, weeks: 1)[0]
        XCTAssertTrue(weekOne.names.contains(skull), "Premise: this lifter is given skull crushers")
        let intent = service.trainingIntentPlan(from: PlanningPersonaFixtures.analysis(lifter))
        let weekTwo = service.preSelectedExercisePlan(
            for: service.programBlueprint(for: intent, weekNumber: 2), trainingIntent: intent, weekNumber: 2,
            previousWeekDays: weekOne.days, exerciseHistory: service.exerciseHistory(nil, leavingOut: [skull]))
        XCTAssertFalse(weekTwo.menus.joined().contains { $0.exerciseName == skull })
    }

    /// The AI reads the note as it stands now, not as saved with the block.
    func testTheCurrentNoteReplacesTheSavedOne() {
        let current = PlanningPersonaFixtures.analysis(PlanningPersonaFixtures.lifters[4]).withPainHistory("New note")
        XCTAssertEqual(current.inputContext?.profile.painHistory, "New note")
    }

    // MARK: - Everyday wording reaches the joint rules too

    func testPlainWordsRegisterAsAShoulderProblem() {
        for note in ["Shoulder hurts on overhead press", "Right shoulder cranky on incline press", "Tweaked my shoulder benching",
                     "Knees are fine, shoulders hurt", "Shoulders and elbows hurt", "Can't press without my shoulder hurting",
                     "Shoulder won't stop hurting", "Right shoulder, hurts on bench", "Tweaked my shoulder two weeks ago",
                     "Strong pinch in my shoulder on dips", "Not benching because shoulder hurts"] {
            XCTAssertTrue(service.hasShoulderRisk(injuryRiskFocus: note), note)
        }
        for note in ["Dips don't hurt my shoulder", "Shoulders are my strong point", "Knee hurts on squats",
                     "Elbow hurts on skull crushers, shoulders are fine", "Knees hurt but shoulders feel strong",
                     "Elbow hurts and shoulders are fine",
                     "Dips won\u{2019}t hurt my shoulder", "My shoulders haven't bothered me", "Knee strain from shoulder width squats",
                     "Shoulders are fine, hurts my knee"] {
            XCTAssertFalse(service.hasShoulderRisk(injuryRiskFocus: note), note)
        }
    }

    func testPluralJointsRegister() {
        XCTAssertTrue(service.hasReportedRisk(for: .knee, injuryRiskFocus: "Knees hurt on squats"))
        XCTAssertTrue(service.hasReportedRisk(for: .elbow, injuryRiskFocus: "Both elbows ache"))
        XCTAssertFalse(service.hasReportedRisk(for: .knee, injuryRiskFocus: "Elbows hurt"))
    }

    /// The pain check lived inside the focus ranking, so a day without a focus muscle skipped it.
    func testADayWithoutAFocusStillPutsTheReportedPressLast() throws {
        let intent = service.trainingIntentPlan(from: PlanningPersonaFixtures.analysis(PlanningPersonaFixtures.lifters[0]))
        let hurting = ClaudeService.ExerciseSelectionContext(
            calibration: intent.calibration, injuryRiskFocus: "Shoulder pain with overhead pressing.", style: "Push")
        let fine = ClaudeService.ExerciseSelectionContext(
            calibration: intent.calibration, injuryRiskFocus: "(none)", style: "Push")
        let plain = service.orderedExerciseCatalog(for: "Push", focusIntent: nil, selectionContext: fine).map(\.name)
        XCTAssertEqual(plain, service.exerciseCatalog(for: "Push").map(\.name), "no report, no change")
        let adapted = service.orderedExerciseCatalog(for: "Push", focusIntent: nil, selectionContext: hurting).map(\.name)
        XCTAssertEqual(adapted.last, "Seated Dumbbell Shoulder Press")
        XCTAssertEqual(adapted.filter { $0 != "Seated Dumbbell Shoulder Press" },
                       plain.filter { $0 != "Seated Dumbbell Shoulder Press" }, "everything else keeps its order")
    }
}
