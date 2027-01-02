import XCTest
@testable import Transform

/// Council review 2026-12-27: over five simulated lifters the deload cut total sets by 9 to 24% and
/// left every High priority at its full 12 weekly sets. DEL-001 now runs two sets of each lift.
///
/// One test per lifter, each planning its block once: `swift test --parallel` gives every test its
/// own process, so nothing planned here can be shared between tests.
@MainActor
final class DeloadDoseTests: XCTestCase {
    private let service = ClaudeService.shared

    func testBackLifter() throws { try assertDeload(lifterNamed: "six-day back") }
    func testChestLifter() throws { try assertDeload(lifterNamed: "four-day chest") }
    func testHamstringLifter() throws { try assertDeload(lifterNamed: "five-day hamstrings") }
    func testSideDeltLifter() throws { try assertDeload(lifterNamed: "five-day side delts") }
    func testArmsLifter() throws { try assertDeload(lifterNamed: "four-day arms") }
    func testOwnerShapedLifter() throws { try assertDeload(lifterNamed: "owner-shaped") }

    func testOwnerShapedLifterOnShortSleep() throws { try assertDeload(lifterNamed: "owner-shaped, 5-6 hours sleep") }

    /// The lift that takes a focus muscle's place must not keep another muscle at full volume: triceps
    /// stayed at 8 sets while biceps fell from 6 to 2.
    func testTheDeloadRestsTricepsToo() {
        for food in ["", "No nutrition logs were recorded."] {
            let weeks = PlanningPersonaFixtures.block(PlanningPersonaFixtures.ownerShaped(sleep: "5-6 hours", food: food), service: service)
            func triceps(_ week: Int) -> Double {
                weeks[week].days.flatMap(\.exercises).reduce(0) { $0 + service.directSetCredit(for: $1, area: "Triceps") }
            }
            XCTAssertLessThan(triceps(3), triceps(2), "food: \(food)")
        }
    }

    func testEveryLifterHasACase() {
        XCTAssertEqual(PlanningPersonaFixtures.lifters.count, 7, "Add a case above for each new lifter")
    }

    private func assertDeload(lifterNamed name: String) throws {
        let lifter = try XCTUnwrap(PlanningPersonaFixtures.lifters.first { $0.name == name })
        let weeks = PlanningPersonaFixtures.block(lifter, service: service)
        let hard = weeks[2], deload = weeks[3]
        func sets(_ week: PlanningPersonaFixtures.PlannedWeek) -> Int {
            week.menus.joined().reduce(0) { $0 + $1.prescribedSets }
        }
        func direct(_ days: [WorkoutDayResponse], _ area: String) -> Double {
            days.flatMap(\.exercises).reduce(0) { $0 + service.directSetCredit(for: $1, area: area) }
        }

        // The whole week rests, and so do the muscles trained hardest, without being dropped.
        let ratio = Double(sets(deload)) / Double(sets(hard))
        XCTAssertLessThanOrEqual(ratio, 0.70, "\(sets(hard)) -> \(sets(deload)) sets")
        XCTAssertGreaterThanOrEqual(ratio, 0.45, "\(sets(hard)) -> \(sets(deload)) sets")
        for priority in lifter.priorities where priority.level == "High" {
            let before = direct(hard.days, priority.area), after = direct(deload.days, priority.area)
            XCTAssertLessThanOrEqual(after, before * 0.85, "\(priority.area): \(before) -> \(after)")
            XCTAssertGreaterThanOrEqual(after, before * 0.45, "\(priority.area) was dropped, not rested: \(before) -> \(after)")
        }
        for exercise in deload.menus.joined() {
            XCTAssertEqual(exercise.prescribedSets, 2, exercise.exerciseName)
        }

        // The week meant to shed soreness is not the week for a first Nordic curl.
        XCTAssertEqual(deload.names.subtracting(hard.names).sorted(), [])

        // It is graded as a light week, and only the deload is.
        XCTAssertEqual(weeks.map(\.blueprint.isDeloadDose), [false, false, false, true])
        func doseIssues(_ days: [WorkoutDayResponse]) -> [String] {
            service.validateBlueprint(days: days, blueprint: deload.blueprint, dayStart: 22).filter { issue in
                ["missed its direct-set target", "undershot its weighted stimulus", "meaningful exposures",
                 "overshot its direct-set"].contains { issue.contains($0) }
            }
        }
        XCTAssertEqual(doseIssues(deload.days), [])

        // The lower target must not hide a priority that was dropped rather than rested.
        let top = try XCTUnwrap(lifter.priorities.first).area
        let stripped = deload.days.map { day in
            WorkoutDayResponse(dayNumber: day.dayNumber, dayName: day.dayName, muscleGroups: day.muscleGroups,
                isRestDay: day.isRestDay, notes: day.notes,
                exercises: day.exercises.filter { service.directSetCredit(for: $0, area: top) == 0 })
        }
        XCTAssertTrue(doseIssues(stripped).contains { $0.contains(top) && $0.contains("missed its direct-set target") },
                      "\(doseIssues(stripped))")
    }

    func testOnlyTheDeloadLowersTheMainLiftFloor() {
        let squat = WorkoutExerciseResponse(exerciseName: "Back Squat", sets: 2, reps: "6-10", tempo: "",
                                            restSeconds: 150, notes: "", muscleTarget: "Quads")
        XCTAssertEqual((1...4).map { service.minimumSetFloor(for: squat, weekNumber: $0) }, [3, 3, 3, 2])
    }
}
