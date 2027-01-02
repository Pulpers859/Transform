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
                          week: Int = 1, lastWeek: [WorkoutDayResponse] = []) throws -> (menus: [[Slot]], style: (Int) -> String) {
        let intent = service.trainingIntentPlan(from: PlanningPersonaFixtures.analysis(
            PlanningPersonaFixtures.ownerShaped(sleep: "5-6 hours")))
        let blueprint = service.programBlueprint(for: intent, weekNumber: week)
        let chosen = blueprint.dayPlans.indices.map { day -> [Slot] in
            switch style(blueprint, day) {
            case "Lower": return slots(legs)
            case "Upper": return slots(upper ?? self.upper)
            case "Pull": return slots(pull ?? self.pull)
            default: return []
            }
        }
        XCTAssertTrue(chosen.contains { !$0.isEmpty })
        return (service.completingWeekShape(chosen, blueprint: blueprint, weekNumber: week, previousWeekDays: lastWeek,
                                            lockedPrefixCounts: chosen.map { _ in 0 }, excluding: []),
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

    func testBackWorkMovesToAFullUpperDayInPlaceOfARearDeltLift() throws {
        let result = try finished(legs: [("Leg Press", "Quads"), ("Cable Pull-Through", "Glutes")])
        XCTAssertEqual(names(result, "Upper"), ["Machine Incline Press", "Cable Lateral Raise", "Machine Lateral Raise",
                                                "Chest-Supported Row", "Cable Fly", "Cable Crunch"])
        XCTAssertEqual(names(result, "Pull"), ["Pull-Up (Weighted or Assisted)", "Single-Arm Dumbbell Row", "Cable Face Pull",
                                               "Prone Incline Dumbbell Rear Delt Raise", "EZ-Bar Curl"])
    }

    /// The only row stays on Pull; the pulldown moves. The main pull-up never does.
    func testTheLastRowStaysWithThePullUp() throws {
        var lineup = pull
        lineup[2] = ("Lat Pulldown", "Lats")
        let result = try finished(legs: [("Leg Press", "Quads"), ("Cable Pull-Through", "Glutes")], pull: lineup)
        XCTAssertTrue(names(result, "Upper").contains("Lat Pulldown"))
        XCTAssertEqual(Array(names(result, "Pull").prefix(2)), ["Pull-Up (Weighted or Assisted)", "Single-Arm Dumbbell Row"])
    }

    /// Installing this in the middle of a block must not change that block's lifts.
    func testABlockAlreadyUnderWayIsLeftAlone() throws {
        let legs = [("Leg Press", "Quads"), ("Seated Leg Curl", "Hamstrings"), ("Machine Leg Extension", "Quads")]
        func day(_ number: Int, _ name: String, _ lifts: [(String, String)]) -> WorkoutDayResponse {
            WorkoutDayResponse(dayNumber: number, dayName: name, muscleGroups: "", isRestDay: false, notes: "", exercises: lifts.map {
                WorkoutExerciseResponse(exerciseName: $0.0, sets: 3, reps: "8-12", tempo: "", restSeconds: 90, notes: "", muscleTarget: $0.1)
            })
        }
        let lastWeek = [day(1, "Upper Session", upper), day(2, "Lower Session", legs), day(5, "Pull Session", pull)]
        let result = try finished(legs: legs, week: 2, lastWeek: lastWeek)
        XCTAssertEqual(names(result, "Lower"), legs.map(\.0))
        XCTAssertEqual(names(result, "Upper"), upper.map(\.0))
        XCTAssertEqual(names(result, "Pull"), pull.map(\.0))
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
