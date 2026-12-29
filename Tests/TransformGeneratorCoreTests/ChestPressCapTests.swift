import XCTest
@testable import Transform

/// The owner's push day carried four chest presses in a row (2026-12-29): two incline, two flat.
@MainActor
final class ChestPressCapTests: XCTestCase {
    private let service = ClaudeService.shared

    private func plan(_ presses: [(String, String, Int)], history: Set<String> = []) -> ClaudeService.SubstitutionPlanningBaseline {
        let intent = service.trainingIntentPlan(from: PlanningPersonaFixtures.analysis(PlanningPersonaFixtures.lifters[5]))
        let blueprint = service.programBlueprint(for: intent, weekNumber: 1)
        let day = blueprint.dayPlans.firstIndex { $0.style == "Push" } ?? 0
        var menus = [[ClaudeService.PreSelectedExercise]](repeating: [], count: 7)
        menus[day] = presses.map { name, target, sets in
            .init(exerciseName: name, muscleTarget: target,
                  movementPattern: service.exerciseMetadata(forExerciseName: name, muscleTarget: target).movementPattern,
                  role: service.proceduralExerciseRole(for: name, muscleTarget: target), prescribedSets: sets)
        }
        return .init(menus: menus, blueprint: blueprint, weekNumber: 1, lockedPrefixCounts: Array(repeating: 0, count: 7),
                     retainedKeysByDay: Array(repeating: [], count: 7), exerciseHistory: nil,
                     selectionFocusIntents: Array(repeating: nil, count: 7))
    }

    private let ownersDay = [("Incline Dumbbell Press", "Upper Chest", 4), ("Incline Barbell Press", "Upper Chest", 3),
                             ("Machine Chest Press", "Chest", 3), ("Dumbbell Bench Press", "Chest", 2), ("Rope Triceps Pressdown", "Triceps", 3)]

    /// His own day: the two-set bench becomes a chest fly at two sets and nothing else moves.
    func testTheSmallestOfFourPressesBecomesAFlyAtTheSameSets() throws {
        let before = plan(ownersDay)
        let after = service.limitingChestPresses(before, previousWeekDays: [], excluding: [])
        let old = before.menus.joined().map { $0 }, new = after.menus.joined().map { $0 }
        XCTAssertEqual(old.count, new.count)
        XCTAssertEqual(old.map(\.prescribedSets), new.map(\.prescribedSets))
        let changed = zip(old, new).filter { $0.exerciseName != $1.exerciseName }
        XCTAssertEqual(changed.map { $0.0.exerciseName }, ["Dumbbell Bench Press"])
        let fly = try XCTUnwrap(changed.first?.1)
        XCTAssertEqual(fly.movementPattern, "Fly")
        XCTAssertEqual(service.exerciseMetadata(forExerciseName: fly.exerciseName, muscleTarget: "Chest").primaryAreas, ["Chest"])
        // The same fly next week, a press he did not do last week goes first, and never a lift left out.
        func lastWeek(_ names: [String]) -> [WorkoutDayResponse] {
            [WorkoutDayResponse(dayNumber: 4, dayName: "Push", muscleGroups: "", isRestDay: false, notes: "", exercises: names.map {
                WorkoutExerciseResponse(exerciseName: $0, sets: 2, reps: "8-12", tempo: "", restSeconds: 90, notes: "", muscleTarget: "Chest")
            })]
        }
        let again = service.limitingChestPresses(before, previousWeekDays: lastWeek(["Pec Deck"]), excluding: [])
        XCTAssertTrue(again.menus.joined().contains { $0.exerciseName == "Pec Deck" })
        let kept = service.limitingChestPresses(before, previousWeekDays: lastWeek(
            ["Incline Dumbbell Press", "Machine Chest Press", "Dumbbell Bench Press"]), excluding: [])
        XCTAssertFalse(kept.menus.joined().contains { $0.exerciseName == "Incline Barbell Press" })
        XCTAssertTrue(kept.menus.joined().contains { $0.exerciseName == "Dumbbell Bench Press" })
        let excluded = service.limitingChestPresses(before, previousWeekDays: [],
                                                    excluding: [ExerciseWeightEntry.canonicalLookupKey(fly.exerciseName)])
        XCTAssertFalse(excluded.menus.joined().contains { $0.exerciseName == fly.exerciseName })
    }

    func testThreePressesAreLeftAlone() {
        let before = plan(Array(ownersDay.dropFirst()))
        XCTAssertEqual(service.limitingChestPresses(before, previousWeekDays: [], excluding: []).menus.joined().map(\.exerciseName),
                       before.menus.joined().map(\.exerciseName))
    }

    func testNoPlannedDayCarriesFourChestPresses() {
        for lifter in PlanningPersonaFixtures.lifters {
            for (index, week) in PlanningPersonaFixtures.block(lifter, service: service, weeks: 2).enumerated() {
                for menu in week.menus where !menu.isEmpty {
                    let presses = menu.filter { ClaudeService.chestPressPatterns.contains($0.movementPattern) }
                    XCTAssertLessThanOrEqual(presses.count, 3, "\(lifter.name) week \(index + 1): \(menu.map(\.exerciseName))")
                    XCTAssertTrue((5...6).contains(menu.count), "\(lifter.name) week \(index + 1): \(menu.map(\.exerciseName))")
                }
            }
        }
    }
}
