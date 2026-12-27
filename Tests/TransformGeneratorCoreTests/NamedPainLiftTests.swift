import XCTest
@testable import Transform

/// Council review 2026-12-27: a lifter whose note read "elbow discomfort on skull crushers" was
/// prescribed skull crushers in all four simulated weeks. Owner's instruction, which limits the
/// fix: "Don't attack exercises that I don't mark or talk about hurting."
@MainActor
final class NamedPainLiftTests: XCTestCase {
    private let service = ClaudeService.shared
    private let skull = "EZ-Bar Skull Crusher"

    private struct Case {
        let note: String
        var excluded: Set<String> = []
        var lastResort: Set<String> = []
    }

    func testWhatRealNotesRemove() {
        let cases = [
            Case(note: "Skull crushers hurt my elbow", excluded: [skull]),
            Case(note: "Elbow pain on skull crushers.", excluded: [skull]),
            Case(note: "On skull crushers, my elbow hurts", excluded: [skull]),
            Case(note: "Can't do skull crushers without elbow pain", excluded: [skull]),
            Case(note: "Can\u{2019}t do skull crushers without elbow pain", excluded: [skull]),
            Case(note: "Occasional elbow discomfort on skull crushers.", lastResort: [skull]),
            Case(note: "Skull crushers sometimes bother my elbow", lastResort: [skull]),
            // Two lifts, one sentence.
            Case(note: "Skull crushers and preacher curls aggravate my elbow", excluded: [skull, "EZ-Bar Preacher Curl"]),
            // The longest name wins: a Romanian deadlift is not also a bare deadlift.
            Case(note: "Low back pain on Romanian deadlifts", excluded: ["Barbell Romanian Deadlift"]),
            Case(note: "Free weight squats hurt my knees", excluded: ["Back Squat"],
                 lastResort: ["Front Squat", "Hack Squat", "Pendulum Squat", "Belt Squat", "Sissy Squat", "Dumbbell Bulgarian Split Squat"]),
            Case(note: "Deadlifts hurt my back", excluded: ["Trap Bar Deadlift", "Barbell Sumo Deadlift"],
                 lastResort: ["Barbell Romanian Deadlift", "Barbell Stiff-Leg Deadlift", "Dumbbell Single-Leg Romanian Deadlift"]),
            Case(note: "Good mornings hurt my back", excluded: ["Barbell Good Morning"]),
            Case(note: "Dips hurt my shoulder", excluded: ["Dip (Assisted or Weighted)"]),
            Case(note: "Knee pain with lunges", excluded: ["Dumbbell Walking Lunge", "Dumbbell Reverse Lunge"]),
            Case(note: "Elbow sore after skull crushers", excluded: [skull])
        ]
        for row in cases {
            let read = service.namedPainLifts(in: row.note)
            XCTAssertEqual(read.excluded, row.excluded, row.note)
            XCTAssertEqual(read.lastResort, row.lastResort, row.note)
        }
    }

    /// Every one of these must change nothing.
    func testNotesThatDoNotBlameALiftRemoveNothing() {
        for note in [
            "", "(none)", "No major active injury reported; monitor overuse and recovery around long shifts",
            // A joint, no lift.
            "Lower back pain with lumbar extension.", "Left anterior shoulder pain during neutral-grip overhead pressing",
            "Tennis elbow on the right",
            // Denials.
            "No pain on rows", "Dips don't bother it", "Dips don\u{2019}t bother it", "Skull crushers are pain-free",
            "Skull crushers never hurt", "Skull crushers used to hurt my elbow",
            "Elbow pain on skull crushers resolved last year",
            "I had knee pain but squats feel great now", "Squats feel great, knee pain gone",
            // Ordinary soreness is not joint pain.
            "Hamstrings sore from Romanian deadlifts", "Legs sore after back squats", "Shoulders sore from lateral raises"
        ] {
            XCTAssertTrue(service.namedPainLifts(in: note).isEmpty, "\(note) -> \(service.namedPainLifts(in: note))")
        }
    }

    /// The lift that is fine, or used instead, must survive the sentence that blames the other one.
    func testTheAlternativeInTheSameSentenceIsSpared() {
        for note in [
            "Skull crushers hurt but rope pushdowns are fine",
            "No pain on rope pushdowns but skull crushers hurt",
            "Skull crushers hurt my elbow, so I use rope pushdowns",
            "Skull crushers hurt my elbow, no pain on rope pushdowns",
            "Skull crushers hurt; use rope pushdowns instead"
        ] {
            XCTAssertEqual(service.namedPainLifts(in: note).excluded, [skull], note)
            XCTAssertEqual(service.namedPainLifts(in: note).lastResort, [], note)
        }
    }

    /// The analysis text is the AI's. It may rank a lift lower and may never remove one.
    func testTheAnalysisTextNeverRemovesALift() {
        var lifter = PlanningPersonaFixtures.lifters[4]
        lifter.writtenInjuryNotes = "Elbow pain on skull crushers."
        let named = service.namedPainLifts(from: PlanningPersonaFixtures.analysis(lifter))
        XCTAssertEqual(named.excluded, [])
        XCTAssertEqual(named.lastResort, [skull])
    }

    func testMarkedAndNamedPainAddUp() throws {
        var lifter = PlanningPersonaFixtures.lifters[4]
        let result = PlanningPersonaFixtures.analysis(lifter)
        XCTAssertNil(service.exerciseHistory(nil, addingPainNamedIn: result), "no named lift leaves nil history nil")

        lifter.painHistory = "Skull crushers hurt my elbow. Preacher curls sometimes hurt it."
        let marked = ExerciseWeightEntry.canonicalLookupKey("Cable Fly")
        let history = ClaudeService.ExerciseHistoryContext(
            painExercises: [marked], equipmentSkipExercises: [ExerciseWeightEntry.canonicalLookupKey(skull)],
            priorMesocycleExercises: ["x"], mesocycleIndex: 3)
        let merged = try XCTUnwrap(service.exerciseHistory(history, addingPainNamedIn: PlanningPersonaFixtures.analysis(lifter)))
        XCTAssertEqual(merged.painExercises, [marked, ExerciseWeightEntry.canonicalLookupKey(skull)])
        XCTAssertEqual(merged.equipmentSkipExercises, [ExerciseWeightEntry.canonicalLookupKey("EZ-Bar Preacher Curl")],
                       "a lift that is out is not also a last resort")
        XCTAssertEqual(merged.priorMesocycleExercises, ["x"])
        XCTAssertEqual(merged.mesocycleIndex, 3)
    }

    /// End to end: the lift is gone from all four weeks and the arms are still trained.
    func testAPainfulLiftStaysOutOfTheWholeBlock() { assertAbsent(note: "Skull crushers hurt my elbow") }

    func testAnOccasionallySoreLiftGivesWayToAnAlternative() {
        assertAbsent(note: "Occasional elbow discomfort on skull crushers.")
    }

    private func assertAbsent(note: String) {
        var lifter = PlanningPersonaFixtures.lifters[4]
        lifter.painHistory = note
        for (index, week) in PlanningPersonaFixtures.block(lifter, service: service).enumerated() {
            XCTAssertFalse(week.names.contains(skull), "week \(index + 1)")
            let triceps = week.days.flatMap(\.exercises).reduce(0) { $0 + service.directSetCredit(for: $1, area: "Triceps") }
            XCTAssertGreaterThanOrEqual(triceps, index == 3 ? 6 : 10, "week \(index + 1): triceps still trained")
            XCTAssertTrue(week.menus.filter { !$0.isEmpty }.allSatisfy { (5...6).contains($0.count) }, "week \(index + 1)")
        }
    }

    /// A lift named after week 1 leaves week 2, even though weeks otherwise carry over.
    func testANoteAddedMidBlockRemovesACarriedOverLift() throws {
        let lifter = PlanningPersonaFixtures.lifters[4]
        let weekOne = PlanningPersonaFixtures.block(lifter, service: service, weeks: 1)[0]
        XCTAssertTrue(weekOne.names.contains(skull), "Premise: this lifter is given skull crushers without a note")
        let current = PlanningPersonaFixtures.analysis(lifter).withPainHistory("Skull crushers hurt my elbow")
        XCTAssertEqual(current.inputContext?.profile.painHistory, "Skull crushers hurt my elbow")
        let intent = service.trainingIntentPlan(from: current)
        let weekTwo = service.preSelectedExercisePlan(
            for: service.programBlueprint(for: intent, weekNumber: 2), trainingIntent: intent, weekNumber: 2,
            previousWeekDays: weekOne.days, exerciseHistory: service.exerciseHistory(nil, addingPainNamedIn: current))
        XCTAssertFalse(weekTwo.menus.joined().contains { $0.exerciseName == skull })
    }

    // MARK: - Everyday wording reaches the joint rules too

    func testPlainWordsRegisterAsAShoulderProblem() {
        for note in ["Shoulder hurts on overhead press", "Right shoulder cranky on incline press", "Tweaked my shoulder benching"] {
            XCTAssertTrue(service.hasShoulderRisk(injuryRiskFocus: note), note)
        }
        for note in ["Dips don't hurt my shoulder", "Shoulders are my strong point", "Knee hurts on squats"] {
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
