import XCTest
@testable import Transform

/// Council review 2026-12-27: over five simulated lifters the deload cut total sets by 9 to 24% and
/// left every High priority at its full 12 weekly sets. DEL-001 now runs two sets of each lift.
@MainActor
final class DeloadDoseTests: XCTestCase {
    private let service = ClaudeService.shared

    private func sets(_ week: PlanningPersonaFixtures.PlannedWeek) -> Int {
        week.menus.joined().reduce(0) { $0 + $1.prescribedSets }
    }

    private func direct(_ week: PlanningPersonaFixtures.PlannedWeek, _ area: String) -> Double {
        week.days.flatMap(\.exercises).reduce(0) { $0 + service.directSetCredit(for: $1, area: area) }
    }

    func testTheDeloadRestsTheWholeWeekAndTheHardestTrainedMuscles() {
        for lifter in PlanningPersonaFixtures.lifters {
            let weeks = PlanningPersonaFixtures.block(lifter, service: service)
            let ratio = Double(sets(weeks[3])) / Double(sets(weeks[2]))
            XCTAssertLessThanOrEqual(ratio, 0.70, "\(lifter.name): \(sets(weeks[2])) -> \(sets(weeks[3])) sets")
            XCTAssertGreaterThanOrEqual(ratio, 0.45, "\(lifter.name): \(sets(weeks[2])) -> \(sets(weeks[3])) sets")
            for priority in lifter.priorities where priority.level == "High" {
                let hard = direct(weeks[2], priority.area), easy = direct(weeks[3], priority.area)
                XCTAssertLessThanOrEqual(easy, hard * 0.85, "\(lifter.name) \(priority.area): \(hard) -> \(easy)")
                XCTAssertGreaterThanOrEqual(easy, hard * 0.45, "\(lifter.name) \(priority.area) was dropped, not rested: \(hard) -> \(easy)")
            }
        }
    }

    func testEveryDeloadLiftIsTwoSets() {
        for lifter in PlanningPersonaFixtures.lifters {
            let deload = PlanningPersonaFixtures.block(lifter, service: service)[3]
            for exercise in deload.menus.joined() {
                XCTAssertEqual(exercise.prescribedSets, 2, "\(lifter.name): \(exercise.exerciseName)")
            }
        }
    }

    /// The week meant to shed soreness is not the week for a first Nordic curl.
    func testTheDeloadAddsNoLiftThatWasNotTrainedTheWeekBefore() {
        for lifter in PlanningPersonaFixtures.lifters {
            let weeks = PlanningPersonaFixtures.block(lifter, service: service)
            XCTAssertEqual(weeks[3].names.subtracting(weeks[2].names).sorted(), [], lifter.name)
        }
    }

    /// The light week is graded as a light week: nothing about dose, floors or exposures.
    func testACorrectDeloadIsNotReportedAsAShortfall() {
        for lifter in PlanningPersonaFixtures.lifters {
            let deload = PlanningPersonaFixtures.block(lifter, service: service)[3]
            XCTAssertTrue(deload.blueprint.isDeloadDose)
            let issues = service.validateBlueprint(days: deload.days, blueprint: deload.blueprint, dayStart: 22)
            let dose = issues.filter { issue in
                ["missed its direct-set target", "undershot its weighted stimulus", "meaningful exposures",
                 "overshot its direct-set"].contains { issue.contains($0) }
            }
            XCTAssertEqual(dose, [], lifter.name)
            XCTAssertEqual(service.minimumSetFloor(for: WorkoutExerciseResponse(
                exerciseName: "Back Squat", sets: 2, reps: "6-10", tempo: "", restSeconds: 150, notes: "", muscleTarget: "Quads"),
                weekNumber: 4), 2)
        }
    }

    /// The reduced target must not hide a priority that was dropped rather than rested.
    func testAnEmptiedPriorityIsStillReportedInTheDeload() throws {
        let deload = PlanningPersonaFixtures.block(PlanningPersonaFixtures.lifters[4], service: service)[3]
        let stripped = deload.days.map { day in
            WorkoutDayResponse(dayNumber: day.dayNumber, dayName: day.dayName, muscleGroups: day.muscleGroups,
                isRestDay: day.isRestDay, notes: day.notes,
                exercises: day.exercises.filter { service.directSetCredit(for: $0, area: "Biceps") == 0 })
        }
        let issues = service.validateBlueprint(days: stripped, blueprint: deload.blueprint, dayStart: 22)
        XCTAssertTrue(issues.contains { $0.contains("Biceps") && $0.contains("missed its direct-set target") }, "\(issues)")
    }

    /// Weeks 1 to 3 keep the main lift's three-set floor and are not marked as a deload.
    func testLoadingWeeksAreUntouched() {
        let weeks = PlanningPersonaFixtures.block(PlanningPersonaFixtures.lifters[0], service: service)
        for week in weeks.prefix(3) { XCTAssertFalse(week.blueprint.isDeloadDose) }
        let squat = WorkoutExerciseResponse(exerciseName: "Back Squat", sets: 2, reps: "6-10", tempo: "",
                                            restSeconds: 150, notes: "", muscleTarget: "Quads")
        for week in 1...3 { XCTAssertEqual(service.minimumSetFloor(for: squat, weekNumber: week), 3) }
    }
}
