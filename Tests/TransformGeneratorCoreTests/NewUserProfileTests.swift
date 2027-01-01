import XCTest
@testable import Transform

/// A new phone starts blank (council review, 2026-12-31: every install began with one person's
/// profile), and a phone set up before that change keeps every number it was already using.
@MainActor
final class NewUserProfileTests: XCTestCase {
    private func freshDefaults() throws -> UserDefaults {
        let name = "NewUserProfileTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private let targets = [AppSettingsKeys.calorieTarget, AppSettingsKeys.proteinTarget, AppSettingsKeys.carbTarget,
                           AppSettingsKeys.fatTarget, AppSettingsKeys.bodyWeightGoal]

    func testANewPhoneIsGivenNoTargets() throws {
        let defaults = try freshDefaults()
        AppSettingsStore.keepLegacyTargets(in: defaults)
        XCTAssertTrue(targets.allSatisfy { defaults.object(forKey: $0) == nil })
    }

    func testAnOlderPhoneKeepsTheTargetsItWasShowing() throws {
        let defaults = try freshDefaults()
        defaults.set("41", forKey: AppSettingsKeys.analysisAge)
        defaults.set("172", forKey: AppSettingsKeys.bodyWeightGoal)
        AppSettingsStore.keepLegacyTargets(in: defaults)
        XCTAssertEqual(targets.map { defaults.string(forKey: $0) }, ["2200", "190", "220", "65", "172"],
                       "a goal the person set is never overwritten")
    }

    /// Without this an imported backup showed the new built-in targets until the next launch.
    func testImportingAnOlderPhonesBackupBringsItsTargets() throws {
        let old = try freshDefaults(), new = try freshDefaults()
        old.set("41", forKey: AppSettingsKeys.analysisAge)
        ProfileSettingsSnapshot.fromUserDefaults(old).applyToUserDefaults(new)
        XCTAssertEqual(targets.map { new.string(forKey: $0) }, ["2200", "190", "220", "65", "185"])
    }

    func testClearingLeavesNothingThatTheNextLaunchCouldBringBack() throws {
        let defaults = try freshDefaults()
        for key in targets + [AppSettingsKeys.analysisAge, AppSettingsKeys.analysisAgeValue, AppSettingsKeys.analysisOccupation,
                              AppSettingsKeys.analysisCheckInSorenessPain] {
            defaults.set("41", forKey: key)
        }
        AppSettingsStore.clearProfileAndTargets(in: defaults)
        AppSettingsStore.keepLegacyTargets(in: defaults)
        XCTAssertTrue((targets + [AppSettingsKeys.analysisAge, AppSettingsKeys.analysisAgeValue, AppSettingsKeys.analysisOccupation,
                              AppSettingsKeys.analysisCheckInSorenessPain])
            .allSatisfy { defaults.object(forKey: $0) == nil })
    }

    func testWithoutAGoalWeightNothingIsMeasuredAgainstOne() {
        XCTAssertEqual(TrainingPhase.resolve(currentTrendWeightLbs: 150, goalWeightLbs: nil), .noGoal)
        XCTAssertNil(TrainingPhase.noGoal.isWeeklyChangeGood(-1), "losing a pound is not shown in red")
        let state = WeightGoalProgressResolver.resolve(
            trendPoints: [(date: Date(timeIntervalSince1970: 0), trendWeightLbs: 150)], goalLbs: nil, anchorDate: nil)
        guard case .noData = state else { return XCTFail("expected no goal progress, got \(state)") }
    }
}
