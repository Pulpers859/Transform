import XCTest
@testable import Transform

/// Council review 2026-12-27: all 27 sets that five simulated lifters gained between weeks 1 and 3
/// went to muscles they had not picked.
@MainActor
final class FocusBuildTests: XCTestCase {
    private let service = ClaudeService.shared

    private func targets(_ intent: ClaudeService.TrainingIntentPlan, week: Int) -> [String: Double] {
        Dictionary(service.programBlueprint(for: intent, weekNumber: week).priorityAllocations.map { ($0.area, $0.directSetTarget) },
                   uniquingKeysWith: { first, _ in first })
    }

    func testFocusTargetsRiseInsideTheirBandAndDaysDoNotMove() {
        var rose = 0
        for lifter in PlanningPersonaFixtures.lifters {
            let intent = service.trainingIntentPlan(from: PlanningPersonaFixtures.analysis(lifter))
            let base = targets(intent, week: 1)
            for priority in lifter.priorities {
                guard let one = base[priority.area], let two = targets(intent, week: 2)[priority.area],
                      let three = targets(intent, week: 3)[priority.area] else { continue }
                let ceiling: Double = priority.level == "High" ? 12 : 8
                XCTAssertLessThanOrEqual(one, two, "\(lifter.name) \(priority.area)")
                XCTAssertLessThanOrEqual(two, three, "\(lifter.name) \(priority.area)")
                XCTAssertLessThanOrEqual(three, min(ceiling, one + 2) + 0.001, "\(lifter.name) \(priority.area)")
                if three > one { rose += 1 }
            }
            let days = (1...3).map { service.programBlueprint(for: intent, weekNumber: $0).dayPlans.map { "\($0.style)|\($0.focusArea ?? "")" } }
            XCTAssertEqual(days[0], days[1], lifter.name)
            XCTAssertEqual(days[0], days[2], lifter.name)
        }
        XCTAssertGreaterThan(rose, 0)
    }

    func testTheStepsAndWhoIsHeldBack() throws {
        let intent = service.trainingIntentPlan(from: PlanningPersonaFixtures.analysis(PlanningPersonaFixtures.lifters[0]))
        var priority = try XCTUnwrap(intent.priorities.first)
        priority.weeklyDirectSetTarget = 10
        priority.weeklyStimulusTarget = 11
        func built(_ week: Int, _ calibration: ClaudeService.ProgramCalibrationProfile) -> [Double] {
            let result = service.buildingFocus(priority, weekNumber: week, calibration: calibration)
            return [result.weeklyDirectSetTarget, result.weeklyStimulusTarget]
        }
        XCTAssertEqual((1...4).map { built($0, intent.calibration) }, [[10, 11], [11, 12], [12, 13], [10, 11]])
        var cutting = intent.calibration
        cutting.goalPolicy = WorkoutGoalPolicy(mode: .fatLoss)
        XCTAssertEqual(built(3, cutting), [10, 11])
        priority.weeklyDirectSetTarget = 12
        XCTAssertEqual(built(3, intent.calibration)[0], 12, "already at the top of its band")
    }

    /// The raised target has to reach the menu, not only the plan's text.
    func testFocusMusclesReceiveTheAddedSets() {
        var gained = 0.0
        for lifter in PlanningPersonaFixtures.lifters {
            let weeks = PlanningPersonaFixtures.block(lifter, service: service, weeks: 3)
            for priority in lifter.priorities {
                let sets = weeks.map { week in
                    week.days.flatMap(\.exercises).reduce(0.0) { $0 + service.directSetCredit(for: $1, area: priority.area) }
                }
                XCTAssertGreaterThanOrEqual(sets[2] + 0.001, sets[0], "\(lifter.name) \(priority.area): \(sets)")
                gained += sets[2] - sets[0]
            }
            for (index, week) in weeks.enumerated() {
                XCTAssertTrue(week.menus.joined().allSatisfy { $0.prescribedSets >= 2 }, "\(lifter.name) week \(index + 1)")
            }
        }
        XCTAssertGreaterThanOrEqual(gained, 4)
    }
}
