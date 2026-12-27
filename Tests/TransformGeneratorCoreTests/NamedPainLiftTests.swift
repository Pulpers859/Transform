import XCTest
@testable import Transform

/// Council review 2026-12-27: a lifter whose note read "elbow discomfort on skull crushers" was
/// prescribed skull crushers in all four simulated weeks. Owner's instruction, which limits the
/// fix: "Don't attack exercises that I don't mark or talk about hurting."
///
/// The first reader matched words across the whole sentence. An independent audit found it removed
/// flat bench for "incline bench hurts my shoulder", removed face pulls for helping, and ignored
/// "No skull crushers, they hurt my elbow". Every phrasing below was read by both versions or added
/// from that audit.
@MainActor
final class NamedPainLiftTests: XCTestCase {
    private let service = ClaudeService.shared
    private let skull = "EZ-Bar Skull Crusher"

    /// Every one of these must change nothing.
    func testNotesThatDoNotBlameALiftRemoveNothing() {
        for note in [
            "",
            "(none)",
            "No major active injury reported; monitor overuse and recovery around long shifts",
            "Lower back pain with lumbar extension.",
            "Left anterior shoulder pain during neutral-grip overhead pressing",
            "Tennis elbow on the right",
            "No pain on rows",
            "Dips don't bother it",
            "Dips don\u{2019}t bother it",
            "Skull crushers are pain-free",
            "Skull crushers never hurt",
            "Skull crushers used to hurt my elbow",
            "Elbow pain on skull crushers resolved last year",
            "I had knee pain but squats feel great now",
            "Squats feel great, knee pain gone",
            "Hamstrings sore from Romanian deadlifts",
            "Legs sore after back squats",
            "Shoulders sore from lateral raises",
            "Face pulls help my shoulder pain",
            "Back extensions helped my back pain",
            "Knee hurts so I do leg press and leg extensions",
            "Hurt my back deadlifting in 2015",
            "No squat pain",
            "No elbow or knee pain",
            "Knee pain, leg press and leg curls today",
            "Squats and lunges are fine, no knee pain",
            "Shoulder pain gone since I dropped the barbell bench years ago",
            "Hip thrusts relieve my back pain",
            "Rehabbing my elbow with hammer curls",
            "Elbow pain, using rope pushdowns for now",
            "Leg press feels strong",
            "Back pain improved with Romanian deadlifts",
            "Deadlifts do not hurt",
            "Squats don't hurt my knees",
            "Bench doesn't really bother my shoulder",
            "Shoulder tightness",
            "Hurt my back deadlifting years ago",
            "Wrist is fine on front squats",
            "Lower back tightness after deadlifts, nothing serious",
            "My back hurts from work",
            "Back pain from sitting, deadlifts help",
            "Knee surgery 2019, squats are fine now",
            "I hate lunges"
        ] {
            let read = service.namedPainLifts(in: note)
            XCTAssertEqual(read.excluded.union(read.lastResort).sorted(), [], note)
        }
    }

    /// Every one of these removes the skull crusher and touches nothing else.
    func testTheWaysPeopleBlameOneLift() {
        for note in [
            "Skull crushers hurt my elbow",
            "Elbow pain on skull crushers.",
            "On skull crushers, my elbow hurts",
            "Can't do skull crushers without elbow pain",
            "Elbow sore after skull crushers",
            "Skull crushers hurt but rope pushdowns are fine",
            "Skull crushers hurt my elbow, so I use rope pushdowns",
            "Skull crushers hurt my elbow, no pain on rope pushdowns",
            "Skull crushers hurt; use rope pushdowns instead",
            "No pain on rope pushdowns but skull crushers hurt",
            "No skull crushers, they hurt my elbow",
            "I don't do skull crushers because they hurt my elbow",
            "Skull crushers hurt my elbow and I don't like them",
            "Skullcrushers hurt my elbow",
            "Skull crushers hurt more than rope pushdowns",
            "Elbow tendinitis from skull crushers",
            "Avoid skull crushers",
            "No skull crushers",
            "Skull crushers, elbow pain",
            "Skull crushers hurt and rope pushdowns are fine",
            "Skull crushers are bad for my elbow, they hurt",
            "Elbow pain since 2024 on skull crushers",
            "SKULL CRUSHERS HURT",
            "Elbow hurts on skull crushers, shoulders are fine",
            "Skull crushers still hurt my elbow"
        ] {
            let read = service.namedPainLifts(in: note)
            XCTAssertEqual(read.excluded.sorted(), [skull], note)
            XCTAssertEqual(read.lastResort.sorted(), [], note)
        }
    }

    func testWhatOtherNotesRemoveAndDemote() {
        let cases: [(note: String, excluded: [String], lastResort: [String])] = [
            ("Occasional elbow discomfort on skull crushers.", [], ["EZ-Bar Skull Crusher"]),
            ("Skull crushers sometimes bother my elbow", [], ["EZ-Bar Skull Crusher"]),
            ("Skull crushers and preacher curls aggravate my elbow", ["EZ-Bar Preacher Curl", "EZ-Bar Skull Crusher"], []),
            ("Elbow pain on skull crushers, preacher curls and dips, rows are fine", ["Dip (Assisted or Weighted)", "EZ-Bar Preacher Curl", "EZ-Bar Skull Crusher"], []),
            ("Skull crushers hurt my elbow, mild knee ache on squats", ["EZ-Bar Skull Crusher"], ["Back Squat", "Belt Squat", "Dumbbell Bulgarian Split Squat", "Front Squat", "Hack Squat", "Pendulum Squat", "Sissy Squat"]),
            ("Low back pain, worse with deadlifts, better with walking", ["Barbell Sumo Deadlift", "Trap Bar Deadlift"], ["Barbell Romanian Deadlift", "Barbell Stiff-Leg Deadlift", "Dumbbell Single-Leg Romanian Deadlift"]),
            ("Low back pain on Romanian deadlifts", ["Barbell Romanian Deadlift"], []),
            ("Free weight squats hurt my knees", ["Back Squat"], ["Belt Squat", "Dumbbell Bulgarian Split Squat", "Front Squat", "Hack Squat", "Pendulum Squat", "Sissy Squat"]),
            ("Good mornings hurt my back", ["Barbell Good Morning"], []),
            ("Dips hurt my shoulder", ["Dip (Assisted or Weighted)"], []),
            ("Knee pain with lunges", ["Dumbbell Reverse Lunge", "Dumbbell Walking Lunge"], []),
            ("Incline bench hurts my shoulder", ["Incline Barbell Press"], ["Incline Dumbbell Press", "Incline Smith Machine Press"]),
            ("Incline bench press hurts my shoulder", ["Incline Barbell Press"], ["Incline Dumbbell Press", "Incline Smith Machine Press"]),
            ("Dumbbell bench hurts my shoulder", ["Dumbbell Bench Press"], []),
            ("DB bench hurts my shoulder", ["Dumbbell Bench Press"], []),
            ("Close grip bench hurts my wrist", ["Close-Grip Barbell Bench Press"], []),
            ("Decline bench hurts", ["Decline Barbell Bench Press"], []),
            ("Bench hurts my shoulder", ["Flat Barbell Bench Press"], ["Decline Barbell Bench Press", "Dumbbell Bench Press", "Smith Machine Bench Press"]),
            ("Pullups hurt my elbow", ["Pull-Up (Weighted or Assisted)"], []),
            ("Shoulder press hurts", ["Dumbbell Shoulder Press", "Machine Shoulder Press", "Seated Dumbbell Shoulder Press"], []),
            ("Upright rows pinch my shoulder", ["Cable Upright Row"], []),
            ("Pushdowns hurt my elbow", ["Cable Triceps Pressdown", "Rope Triceps Pressdown", "V-Bar Pressdown"], []),
            ("Back pain, avoid deadlifts", ["Barbell Sumo Deadlift", "Trap Bar Deadlift"], ["Barbell Romanian Deadlift", "Barbell Stiff-Leg Deadlift", "Dumbbell Single-Leg Romanian Deadlift"]),
            ("Hip pain, sumo deadlifts are the worst", ["Barbell Sumo Deadlift"], []),
            ("Wrist pain with barbell curls and front squats", ["Barbell Curl", "Front Squat"], []),
            ("No knee pain on squats but lunges hurt", ["Dumbbell Reverse Lunge", "Dumbbell Walking Lunge"], []),
            ("Lateral raises pinch my shoulder", [], []),
            ("Left shoulder pain on overhead press, dips and bench are fine", ["Barbell Overhead Press"], []),
            ("Wrist hurts on front squat not back squat", ["Front Squat"], []),
            ("Can't squat, knees hurt", ["Back Squat"], ["Belt Squat", "Dumbbell Bulgarian Split Squat", "Front Squat", "Hack Squat", "Pendulum Squat", "Sissy Squat"]),
            ("Painful: dips, skull crushers", ["Dip (Assisted or Weighted)", "EZ-Bar Skull Crusher"], []),
            ("Left knee: hurts on hack squat and leg extension", ["Hack Squat", "Machine Leg Extension"], []),
            ("Bicep pain on preacher curls, barbell curls OK", ["EZ-Bar Preacher Curl"], [])
        ]
        for row in cases {
            let read = service.namedPainLifts(in: row.note)
            XCTAssertEqual(read.excluded.sorted(), row.excluded, row.note)
            XCTAssertEqual(read.lastResort.sorted(), row.lastResort, row.note)
        }
    }

    /// Lists on either side of the complaint, and lists that have nothing to do with it.
    func testListsAroundTheComplaint() {
        let knees = service.namedPainLifts(in: "Squats, lunges and leg press hurt my knees")
        XCTAssertEqual(knees.excluded, ["Back Squat", "Dumbbell Walking Lunge", "Dumbbell Reverse Lunge", "Leg Press"])
        XCTAssertEqual(service.namedPainLifts(in: "Elbow pain on skull crushers, dips and preacher curls").excluded,
                       [skull, "Dip (Assisted or Weighted)", "EZ-Bar Preacher Curl"])
        for note in ["I do squats, bench and dips, my elbow hurts on skull crushers",
                     "Squats, bench and deadlifts are my main lifts, elbow hurts on skull crushers",
                     "Squats, bench, deadlifts. Elbow hurts on skull crushers",
                     "Rows, pulldowns, but skull crushers hurt"] {
            XCTAssertEqual(service.namedPainLifts(in: note).excluded, [skull], note)
        }
    }

    /// A family word is not guessed at; Settings asks which one.
    func testAFamilyWordIsReportedAsUnclear() {
        XCTAssertEqual(service.namedPainLifts(in: "Lateral raises pinch my shoulder"),
                       ClaudeService.NamedPainLifts(unclear: ["lateral raise"]))
        XCTAssertEqual(service.namedPainLifts(in: "No pain on rows").unclear, [])
    }

    /// Every lift the reader can remove is a real catalogue exercise.
    func testEveryCatalogueLiftCanBeNamed() {
        let names = Set(service.exerciseMetadataEntries.map(\.canonicalName))
        for name in names {
            let read = service.namedPainLifts(in: "\(name) hurts")
            XCTAssertEqual(read.excluded, [name], name)
            XCTAssertTrue(read.excluded.union(read.lastResort).isSubset(of: names), name)
            XCTAssertEqual(service.namedPainLifts(in: "\(name) is fine").excluded, [], name)
        }
    }

    func testMarkedAndNamedPainAddUp() throws {
        XCTAssertNil(service.exerciseHistory(nil, addingPainNamedIn: "Lower back pain"), "no named lift leaves nil history nil")

        let marked = ExerciseWeightEntry.canonicalLookupKey("Cable Fly")
        let history = ClaudeService.ExerciseHistoryContext(
            painExercises: [marked], equipmentSkipExercises: [ExerciseWeightEntry.canonicalLookupKey(skull)],
            priorMesocycleExercises: ["x"], mesocycleIndex: 3)
        let merged = try XCTUnwrap(service.exerciseHistory(
            history, addingPainNamedIn: "Skull crushers hurt my elbow. Preacher curls sometimes hurt it."))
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

    /// The analysis text is the AI's, and the lifter cannot see why it would remove something.
    func testTheAnalysisTextAloneDoesNotMakeALiftVanish() {
        var lifter = PlanningPersonaFixtures.lifters[4]
        lifter.writtenInjuryNotes = "Elbow pain on skull crushers."
        XCTAssertTrue(PlanningPersonaFixtures.block(lifter, service: service, weeks: 1)[0].names.contains(skull))
    }

    /// A long note must still leave a week that can be built: 5 or 6 lifts every training day.
    func testANoteNamingManyLiftsStillBuildsFullWeeks() {
        var lifter = PlanningPersonaFixtures.lifters[5]
        lifter.painHistory = """
            Skull crushers, pushdowns and dips hurt my elbow. Squats, lunges, leg press and leg extensions hurt my knees.
            Deadlifts, Romanian deadlifts and good mornings hurt my back. Bench press, incline bench, shoulder press and
            upright rows hurt my shoulder. Pull-ups and preacher curls hurt my elbow.
            """
        let named = service.namedPainLifts(in: lifter.painHistory)
        XCTAssertGreaterThanOrEqual(named.excluded.count, 20, "\(named.excluded.sorted())")
        for (index, week) in PlanningPersonaFixtures.block(lifter, service: service, weeks: 2).enumerated() {
            XCTAssertTrue(week.names.isDisjoint(with: named.excluded), "week \(index + 1): \(week.names.intersection(named.excluded))")
            XCTAssertTrue(week.menus.filter { !$0.isEmpty }.allSatisfy { (5...6).contains($0.count) },
                          "week \(index + 1): \(week.menus.map(\.count))")
        }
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
            previousWeekDays: weekOne.days, exerciseHistory: service.exerciseHistory(nil, addingPainNamedIn: "Skull crushers hurt my elbow"))
        XCTAssertFalse(weekTwo.menus.joined().contains { $0.exerciseName == skull })
    }

    // MARK: - Everyday wording reaches the joint rules too

    func testPlainWordsRegisterAsAShoulderProblem() {
        for note in ["Shoulder hurts on overhead press", "Right shoulder cranky on incline press", "Tweaked my shoulder benching",
                     "Knees are fine, shoulders hurt", "Shoulders and elbows hurt"] {
            XCTAssertTrue(service.hasShoulderRisk(injuryRiskFocus: note), note)
        }
        for note in ["Dips don't hurt my shoulder", "Shoulders are my strong point", "Knee hurts on squats",
                     "Elbow hurts on skull crushers, shoulders are fine", "Knees hurt but shoulders feel strong",
                     "Elbow hurts and shoulders are fine"] {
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
