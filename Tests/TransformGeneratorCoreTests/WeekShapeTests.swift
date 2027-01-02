import XCTest
@testable import Transform

/// Panel review 2027-01-02, for the owner's split: leg day could lose its only big leg lift or its only
/// hinge, Upper had no back work, and a row was traded away after one session.
@MainActor
final class WeekShapeTests: XCTestCase {
    private let service = ClaudeService.shared
    private typealias Slot = ClaudeService.PreSelectedExercise

    private func style(_ blueprint: ClaudeService.ProgramBlueprint, _ day: Int) -> String {
        blueprint.dayPlans[day].isRestDay ? "" : service.canonicalTrainingStyle(blueprint.dayPlans[day].style)
    }

    private func trains(_ seed: String, _ slots: [Slot]) -> Bool {
        slots.contains {
            service.exerciseDirectlyTargets(groupAliases: service.normalizedGroupAliases(forSeed: seed),
                                            exerciseName: $0.exerciseName, muscleTarget: $0.muscleTarget)
        }
    }

    // MARK: - Whole blocks

    private func assertShape(sleep: String) throws {
        let weeks = PlanningPersonaFixtures.block(
            PlanningPersonaFixtures.ownerShaped(sleep: sleep), service: service, weeks: 3)
        for (index, week) in weeks.enumerated() {
            let label = "week \(index + 1)"
            let legs = week.menus.indices.filter { style(week.blueprint, $0) == "Lower" }.flatMap { week.menus[$0] }
            XCTAssertTrue(legs.contains { service.isBigLegLift($0.exerciseName, $0.muscleTarget) }, label)
            XCTAssertTrue(trains("glutes", legs) || legs.contains { $0.movementPattern == "Hinge" }, label)
            let first = try XCTUnwrap(legs.first)
            XCTAssertNotEqual(first.role, .core, "\(label): a big lift opens leg day, not \(first.exerciseName)")
            for day in week.menus.indices where !week.menus[day].isEmpty {
                XCTAssertTrue((5...6).contains(week.menus[day].count), "\(label) day \(day + 1)")
                if style(week.blueprint, day) == "Upper" { XCTAssertTrue(trains("back", week.menus[day]), label) }
                if style(week.blueprint, day) == "Pull" {
                    XCTAssertTrue(week.menus[day].contains { $0.movementPattern == "Row" }, "\(label): Pull keeps a row")
                }
            }
            XCTAssertEqual(week.names.sorted(), weeks[0].names.sorted(), "\(label) keeps week 1's lifts")
        }
    }

    func testAnOwnerShapedBlockOnShortSleep() throws { try assertShape(sleep: "5-6 hours") }
    func testAnOwnerShapedBlockOnGoodSleep() throws { try assertShape(sleep: "8 hours") }

    // MARK: - Later blocks start from the last lineup, so the repairs are checked on chosen weeks

    private func slots(_ lifts: [(String, String)]) -> [Slot] {
        lifts.map { name, target in
            Slot(exerciseName: name, muscleTarget: target,
                 movementPattern: service.exerciseMetadata(forExerciseName: name, muscleTarget: target).movementPattern,
                 role: service.proceduralExerciseRole(for: name, muscleTarget: target), prescribedSets: 1)
        }
    }

    private let upper = [("Machine Incline Press", "Upper Chest"), ("Cable Lateral Raise", "Lateral Deltoids"),
                         ("Machine Lateral Raise", "Lateral Deltoids"), ("Reverse Pec Deck", "Rear Deltoids"),
                         ("Cable Fly", "Chest"), ("Cable Crunch", "Abs")]
    private let pull = [("Pull-Up (Weighted or Assisted)", "Lats"), ("Single-Arm Dumbbell Row", "Lats"), ("Chest-Supported Row", "Upper Back"),
                        ("Cable Face Pull", "Rear Deltoids"), ("Prone Incline Dumbbell Rear Delt Raise", "Rear Deltoids"), ("EZ-Bar Curl", "Biceps")]

    private func finished(legs: [(String, String)], upper: [(String, String)]? = nil, pull: [(String, String)]? = nil,
                          arms: [(String, String)] = [], week: Int = 1, lastWeek: [WorkoutDayResponse] = [],
                          saved: [String: String] = [:]) throws -> (menus: [[Slot]], style: (Int) -> String) {
        let intent = service.trainingIntentPlan(from: PlanningPersonaFixtures.analysis(
            PlanningPersonaFixtures.ownerShaped(sleep: "5-6 hours")))
        let blueprint = service.programBlueprint(for: intent, weekNumber: week)
        let chosen = blueprint.dayPlans.indices.map { day -> [Slot] in
            switch style(blueprint, day) {
            case "Lower": return slots(legs)
            case "Upper": return slots(upper ?? self.upper)
            case "Pull": return slots(pull ?? self.pull)
            case "Arms": return slots(arms)
            default: return []
            }
        }
        XCTAssertTrue(chosen.contains { !$0.isEmpty })
        return (service.completingWeekShape(chosen, blueprint: blueprint, weekNumber: week, previousWeekDays: lastWeek,
                                            lockedPrefixCounts: chosen.map { _ in 0 }, excluding: [], savedReplacements: saved),
                { self.style(blueprint, $0) })
    }

    private func names(_ result: (menus: [[Slot]], style: (Int) -> String), _ style: String) -> [String] {
        result.menus.indices.filter { result.style($0) == style }.flatMap { result.menus[$0].map(\.exerciseName) }
    }

    func testALegDayWithoutABigLiftGetsOne() throws {
        let result = try finished(legs: [("Hanging Knee Raise", "Lower Abs"), ("Machine Leg Curl", "Hamstrings"),
                                         ("Cable Pull-Through", "Glutes"), ("Machine Leg Extension", "Quads"), ("Standing Calf Raise", "Calves")])
        XCTAssertEqual(names(result, "Lower"), ["Hanging Knee Raise", "Machine Leg Curl", "Cable Pull-Through", "Leg Press", "Standing Calf Raise"])
    }

    func testALegDayWithoutAHingeGetsOneAndKeepsItsBigLift() throws {
        let result = try finished(legs: [("Leg Press", "Quads"), ("Seated Leg Curl", "Hamstrings"),
                                         ("Machine Leg Extension", "Quads"), ("Standing Calf Raise", "Calves"), ("Cable Crunch", "Abs")])
        XCTAssertEqual(names(result, "Lower"), ["Leg Press", "Seated Leg Curl", "Cable Pull-Through", "Standing Calf Raise", "Cable Crunch"])
    }

    private let completeLegs = [("Leg Press", "Quads"), ("Cable Pull-Through", "Glutes")]

    func testAFullUpperDayGetsARowInPlaceOfARearDeltLiftAndPullKeepsItsOwn() throws {
        let result = try finished(legs: completeLegs)
        XCTAssertEqual(names(result, "Upper"), ["Machine Incline Press", "Cable Lateral Raise", "Machine Lateral Raise",
                                                "Seated Cable Row", "Cable Fly", "Cable Crunch"])
        XCTAssertEqual(names(result, "Pull"), pull.map(\.0))
    }

    /// Four back lifts is the week's limit, so one moves. The only row stays; the main pull-up never moves.
    func testAFourthBackLiftMovesRatherThanAFifthArriving() throws {
        var lineup = pull
        lineup[2] = ("Straight-Arm Pulldown", "Lats")
        lineup[3] = ("Lat Pulldown", "Lats")
        let result = try finished(legs: completeLegs, pull: lineup)
        XCTAssertEqual(names(result, "Upper")[3], "Lat Pulldown")
        XCTAssertEqual(names(result, "Pull"), ["Pull-Up (Weighted or Assisted)", "Single-Arm Dumbbell Row", "Straight-Arm Pulldown",
                                               "Prone Incline Dumbbell Rear Delt Raise", "EZ-Bar Curl"])
    }

    // MARK: - Three rear-delt lifts on one Pull day

    private let rearDelts = [("Reverse Pec Deck", "Rear Deltoids"), ("Cable Rear Delt Fly", "Rear Deltoids"),
                             ("Prone Incline Dumbbell Rear Delt Raise", "Rear Deltoids")]
    private let arms = [("Cable Lateral Raise", "Lateral Deltoids"), ("Bayesian Cable Curl", "Biceps"), ("EZ-Bar Curl", "Biceps"),
                        ("Cable Kickback", "Triceps"), ("Rope Triceps Pressdown", "Triceps"), ("Machine Lateral Raise", "Lateral Deltoids")]

    func testTheThirdRearDeltLiftBecomesACurlFromAFullArmsDay() throws {
        let result = try finished(legs: completeLegs, pull: Array(pull.prefix(3)) + rearDelts, arms: arms)
        XCTAssertEqual(names(result, "Pull"), pull.prefix(3).map(\.0) + ["Reverse Pec Deck", "Cable Rear Delt Fly", "EZ-Bar Curl"])
        XCTAssertEqual(names(result, "Arms").count, 5)
        XCTAssertFalse(names(result, "Arms").contains("EZ-Bar Curl"))
        let roomy = try finished(legs: completeLegs, pull: Array(pull.prefix(5)), arms: arms)
        XCTAssertEqual(names(roomy, "Pull"), pull.prefix(5).map(\.0) + ["EZ-Bar Curl"], "Biceps train twice a week")
    }

    func testTheThirdRearDeltLiftBecomesBackWorkOrGoes() throws {
        let curl = [("Barbell Curl", "Biceps")]
        let upperWithRow = [("Machine Incline Press", "Upper Chest"), ("Chest-Supported Row", "Upper Back")]
        let short = try finished(legs: completeLegs, upper: upperWithRow, pull: Array(pull.prefix(2)) + rearDelts + curl)
        XCTAssertEqual(names(short, "Pull"), pull.prefix(2).map(\.0) + ["Reverse Pec Deck", "Cable Rear Delt Fly", "Lat Pulldown", "Barbell Curl"])
        let full = try finished(legs: completeLegs, upper: upperWithRow + [("Seated Cable Row", "Mid Back")],
                                pull: Array(pull.prefix(2)) + rearDelts + curl)
        XCTAssertEqual(names(full, "Pull"), pull.prefix(2).map(\.0) + ["Reverse Pec Deck", "Cable Rear Delt Fly", "Barbell Curl"])
    }

    /// Two priorities of one level: the lifter's order decides the day, not a two-set difference.
    func testSideDeltTargetDoesNotTakeUpperDayFromUpperChest() {
        let intent = service.trainingIntentPlan(from: PlanningPersonaFixtures.analysis(
            PlanningPersonaFixtures.ownerShaped(sleep: "5-6 hours")))
        let blueprint = service.programBlueprint(for: intent, weekNumber: 1)
        XCTAssertEqual(blueprint.priorityAllocations.prefix(2).map(\.directSetTarget), [10, 12], "Premise")
        XCTAssertEqual(blueprint.dayPlans.first { style(blueprint, $0.dayIndex - 1) == "Upper" }?.focusArea, "Upper Chest")
    }

    // MARK: - Lifts swapped with "Prefer this in future workouts"

    private func saved(_ original: String, _ choice: String) -> [String: String] {
        [ExerciseWeightEntry.canonicalLookupKey(original): choice]
    }

    func testRepairsNeitherBringBackAReplacedLiftNorDropItsReplacement() throws {
        let legs = try finished(legs: [("Seated Leg Curl", "Hamstrings"), ("Cable Pull-Through", "Glutes"), ("Machine Leg Extension", "Quads")],
                                saved: saved("Leg Press", "Belt Squat"))
        XCTAssertEqual(names(legs, "Lower"), ["Seated Leg Curl", "Cable Pull-Through", "Belt Squat"])
        let twins = [("Machine Incline Press", "Upper Chest"), ("Chest-Supported Row", "Upper Back"), ("Cable Lateral Raise", "Lateral Deltoids"),
                     ("Behind-the-Back Cable Lateral Raise", "Lateral Deltoids")]
        let raises = try finished(legs: completeLegs, upper: twins, saved: saved("Machine Lateral Raise", "Behind-the-Back Cable Lateral Raise"))
        XCTAssertEqual(names(raises, "Upper"), ["Machine Incline Press", "Chest-Supported Row", "Leaning Dumbbell Lateral Raise",
                                                "Behind-the-Back Cable Lateral Raise"])
    }

    /// The saved week keeps the original lift, so the replacement arrived as an extra one and could push
    /// an unrelated lift out. One lift on each day is replaced in turn; nothing else may change.
    func testAReplacementTakesItsLiftsPlaceNextWeekAndNothingElseChanges() throws {
        let lifter = PlanningPersonaFixtures.ownerShaped(sleep: "5-6 hours")
        let intent = service.trainingIntentPlan(from: PlanningPersonaFixtures.analysis(lifter))
        let week1 = PlanningPersonaFixtures.block(lifter, service: service, weeks: 1)[0]
        let known = Set(week1.names.map(ExerciseWeightEntry.canonicalLookupKey))
        var checked = 0
        for day in week1.menus.indices {
            var pair: (String, String)?
            for lift in week1.menus[day].reversed() where pair == nil && week1.names.filter({ $0 == lift.exerciseName }).count == 1 {
                let choice = service.exerciseMetadataCatalog.values.map(\.canonicalName).sorted().first {
                    !known.contains(ExerciseWeightEntry.canonicalLookupKey($0))
                        && ExerciseReplacement.compatible(originalName: lift.exerciseName, candidateName: $0)
                }
                if let choice { pair = (lift.exerciseName, choice) }
            }
            guard let (original, choice) = pair else { continue }
            checked += 1
            let week2 = service.preSelectedExercisePlan(
                for: service.programBlueprint(for: intent, weekNumber: 2), trainingIntent: intent, weekNumber: 2,
                previousWeekDays: week1.days,
                exerciseHistory: .init(painExercises: [], equipmentSkipExercises: [], priorMesocycleExercises: [],
                                       mesocycleIndex: 0, preferredReplacements: saved(original, choice)))
            XCTAssertEqual(week2.menus.map { $0.map(\.exerciseName).sorted() },
                           week1.menus.map { $0.map { $0.exerciseName == original ? choice : $0.exerciseName }.sorted() },
                           "\(original) -> \(choice)")
        }
        XCTAssertGreaterThanOrEqual(checked, 4, "Premise")
    }

    /// The coverage passes look for a lift not used yet this week, and a replaced one is exactly that.
    func testAReplacedLiftStaysOutOfTheNextBlock() {
        let lifter = PlanningPersonaFixtures.ownerShaped(sleep: "8 hours")
        let intent = service.trainingIntentPlan(from: PlanningPersonaFixtures.analysis(lifter))
        let week3 = PlanningPersonaFixtures.block(lifter, service: service, weeks: 3)[2]
        XCTAssertTrue(week3.names.contains("Machine Lateral Raise"), "Premise")
        var last: [String: [[ClaudeService.BlockExercise]]] = [:]
        for day in week3.menus.indices where !week3.menus[day].isEmpty {
            last[style(week3.blueprint, day), default: []].append(
                week3.menus[day].map { .init(name: $0.exerciseName, target: $0.muscleTarget) })
        }
        let plan = service.preSelectedExercisePlan(
            for: service.programBlueprint(for: intent, weekNumber: 1), trainingIntent: intent, weekNumber: 1,
            previousWeekDays: nil,
            exerciseHistory: .init(painExercises: [], equipmentSkipExercises: [], priorMesocycleExercises: [], mesocycleIndex: 1,
                                   preferredReplacements: saved("Machine Lateral Raise", "Dumbbell Lateral Raise"),
                                   recentBlockDaysByStyle: [last]))
        let names = plan.menus.joined().map(\.exerciseName)
        XCTAssertFalse(names.contains("Machine Lateral Raise"))
        XCTAssertTrue(names.contains("Dumbbell Lateral Raise"))
    }

    func testSavedChoicesFollowAChainAndDropWhatTheLifterLeavesOut() {
        func usable(_ saved: [String: String], pain: Set<String> = []) -> [String: String] {
            service.usableReplacements(.init(painExercises: pain, equipmentSkipExercises: [], priorMesocycleExercises: [],
                                             mesocycleIndex: 0, preferredReplacements: saved))
        }
        let key = ExerciseWeightEntry.canonicalLookupKey
        let chain = [key("Cable Curl"): "EZ-Bar Curl", key("EZ-Bar Curl"): "Barbell Curl"]
        XCTAssertEqual(usable(chain), [key("Cable Curl"): "Barbell Curl", key("EZ-Bar Curl"): "Barbell Curl"])
        XCTAssertEqual(usable(chain, pain: [key("Barbell Curl")]), [:])
    }

    // MARK: - Blocks already under way

    /// Installing this in the middle of a block must not change that block's lifts.
    func testABlockAlreadyUnderWayIsLeftAlone() throws {
        let legs = [("Leg Press", "Quads"), ("Seated Leg Curl", "Hamstrings"), ("Machine Leg Extension", "Quads")]
        func day(_ number: Int, _ name: String, _ lifts: [(String, String)]) -> WorkoutDayResponse {
            WorkoutDayResponse(dayNumber: number, dayName: name, muscleGroups: "", isRestDay: false, notes: "", exercises: lifts.map {
                WorkoutExerciseResponse(exerciseName: $0.0, sets: 3, reps: "8-12", tempo: "", restSeconds: 90, notes: "", muscleTarget: $0.1)
            })
        }
        let lastWeek = [day(1, "Upper Session", upper), day(2, "Lower Session", legs), day(5, "Pull Session", pull)]
        // A lift planning added in week 2 goes; last week's stay.
        let grown = try finished(legs: legs, pull: pull + [("Lat Pulldown", "Lats")], week: 2, lastWeek: lastWeek)
        XCTAssertEqual(names(grown, "Pull"), pull.map(\.0))
        let result = try finished(legs: legs, week: 2, lastWeek: lastWeek)
        XCTAssertEqual(names(result, "Lower"), legs.map(\.0))
        XCTAssertEqual(names(result, "Upper"), upper.map(\.0))
        XCTAssertEqual(names(result, "Pull"), pull.map(\.0))
    }

    func testTwoFacePullsBecomeTwoLifts() throws {
        var lineup = pull
        lineup[4] = ("Cable Face Pull with External Rotation", "Rear Deltoids")
        let result = try finished(legs: completeLegs, upper: [("Chest-Supported Row", "Upper Back")], pull: lineup)
        XCTAssertEqual(names(result, "Pull")[4], "Reverse Pec Deck")
    }

    func testTwoVersionsOfOneLiftBecomeTwoLifts() throws {
        let result = try finished(
            legs: [("Leg Press", "Quads"), ("Cable Pull-Through", "Glutes")],
            upper: [("Machine Incline Press", "Upper Chest"), ("Chest-Supported Row", "Upper Back"), ("Cable Lateral Raise", "Lateral Deltoids"),
                    ("Behind-the-Back Cable Lateral Raise", "Lateral Deltoids"), ("Rope Triceps Pressdown", "Triceps"), ("V-Bar Pressdown", "Triceps")])
        XCTAssertEqual(names(result, "Upper"), ["Machine Incline Press", "Chest-Supported Row", "Cable Lateral Raise",
                                                "Leaning Dumbbell Lateral Raise", "Rope Triceps Pressdown", "Overhead Cable Triceps Extension"])
    }

    /// On short sleep the focus muscles are capped all block, so nothing else may outgrow them.
    func testShortSleepHoldsWeekOnesSets() {
        func sets(_ week: Int, held: Bool) -> Int {
            service.proceduralSets(for: week, exerciseName: "EZ-Bar Curl", muscleTarget: "Biceps", holdsStartingSets: held)
        }
        XCTAssertEqual(sets(2, held: true), sets(1, held: false))
        XCTAssertEqual(sets(3, held: true), sets(1, held: false))
        XCTAssertEqual(sets(4, held: true), sets(4, held: false))
        XCTAssertGreaterThan(sets(2, held: false), sets(1, held: false), "Premise")
    }

    // MARK: - Effort targets

    func testTheAppSetsRepsInReserveAndTheAIMayOnlyEaseThem() {
        func target(_ suggested: Int?, _ day: Int, reps: String = "8-12") -> Int? {
            service.weeklyTargetRIR(suggested, reps: reps, dayNumber: day)
        }
        XCTAssertEqual([1, 8, 15, 22].map { target(0, $0) }, [2, 2, 1, 3])
        XCTAssertEqual(target(nil, 1), 2)
        XCTAssertEqual(target(4, 15), 4)
        XCTAssertEqual(target(0, 1, reps: "40 m"), 0)
        XCTAssertNil(target(nil, 1, reps: "30 seconds"))
    }

    func testNobodyIsToldToAddWeightToAnAbWheel() {
        XCTAssertTrue(WorkoutProgressionEngine.takesNoAddedWeight("Ab Wheel Rollout"))
        XCTAssertFalse(WorkoutProgressionEngine.takesNoAddedWeight("Hanging Knee Raise"))
        XCTAssertFalse(WorkoutProgressionEngine.takesNoAddedWeight("Cable Crunch"))
    }
}
