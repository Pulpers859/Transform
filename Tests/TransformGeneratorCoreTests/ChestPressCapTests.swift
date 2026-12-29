import XCTest
@testable import Transform

/// The owner's push day carried four chest presses in a row (2026-12-29): two incline, two flat.
@MainActor
final class ChestPressCapTests: XCTestCase {
    private let service = ClaudeService.shared

    func testAFourthChestPressIsRefusedAndOtherWorkIsNot() {
        let three = [(name: "Incline Dumbbell Press", target: "Upper Chest"), (name: "Incline Barbell Press", target: "Upper Chest"),
                     (name: "Machine Chest Press", target: "Chest")]
        XCTAssertFalse(service.dayPatternCapAllows(candidateName: "Dumbbell Bench Press", candidateTarget: "Chest", in: three))
        XCTAssertTrue(service.dayPatternCapAllows(candidateName: "Dumbbell Bench Press", candidateTarget: "Chest", in: Array(three.dropFirst())))
        for (name, target) in [("Low-Incline Cable Fly", "Upper Chest"), ("Machine Shoulder Press", "Deltoids"), ("Rope Triceps Pressdown", "Triceps")] {
            XCTAssertTrue(service.dayPatternCapAllows(candidateName: name, candidateTarget: target, in: three), name)
        }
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
