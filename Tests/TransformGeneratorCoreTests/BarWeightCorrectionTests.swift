import XCTest
@testable import Transform

/// The owner's barbell logs were corrected from plates only to totals on 2026-12-31. These pin what
/// keeps the corrected history intact when a backup is imported.
@MainActor
final class BarWeightCorrectionTests: XCTestCase {
    private let press = "Incline Barbell Press"

    private func log(_ name: String, _ weights: [Double], daysAgo: Int, warmup: Double? = nil) -> ExercisePerformanceLog {
        let log = ExercisePerformanceLog(
            loggedAt: Date(timeIntervalSince1970: 2_000_000_000 - Double(daysAgo) * 86_400), exerciseName: name,
            weightLbs: weights.max() ?? 0, repsCompleted: 10,
            setLogs: weights.enumerated().map { SetLogEntry(setNumber: $0.offset + 1, weightLbs: $0.element, repsCompleted: 10, rir: 2) })
        if let warmup {
            log.warmupSetsJSON = ExercisePerformanceLog.encodeSetLogs([SetLogEntry(setNumber: 1, weightLbs: warmup, repsCompleted: 8)])
        }
        return log
    }

    private func entry(_ name: String, last: Double, best: Double) -> ExerciseWeightEntry {
        let entry = ExerciseWeightEntry(exerciseName: name, weightLbs: last, repsCompleted: 10)
        entry.bestWeightLbs = best
        return entry
    }

    private func numbers(_ log: ExercisePerformanceLog) -> [Double] {
        [log.weightLbs] + log.decodedSetLogs.map(\.weightLbs) + log.decodedWarmupSets.map(\.weightLbs)
    }

    func testTheSummaryIsRebuiltFromItsOwnLogs() {
        let logs = [log(press, [105, 105], daysAgo: 9), log(press, [140], daysAgo: 1), log("Cable Fly", [300], daysAgo: 0)]
        logs[0].addedBarLbs = 35
        let summary = entry(press, last: 130, best: 130)
        BarWeightCorrection.rebuildSummary(summary, from: logs)
        XCTAssertEqual([summary.weightLbs, summary.bestWeightLbs, summary.addedBarLbs], [140, 140, 35])
        XCTAssertEqual(summary.loggedAt, logs[1].loggedAt)
    }

    func testAnOlderBackupStillRecognisesACorrectedSession() {
        XCTAssertEqual(BarWeightCorrection.firstLoggedWeight(135, marker: 45, hasSets: true), 90)
        XCTAssertEqual(BarWeightCorrection.firstLoggedWeight(95, marker: -45, hasSets: true), 140)
        XCTAssertEqual(BarWeightCorrection.firstLoggedWeight(0, marker: 45, hasSets: false), 0, "warm-ups only: its weight never moved")
    }

    /// (phone corrected?, backup corrected?, session logged as) -> what the phone should store. The
    /// weight first logged is always stored weight minus marker, which is how backups match sessions.
    func testARestoredSessionJoinsTheWayThisPhoneCounts() {
        struct Row { let hasLift: Bool, phone: Double, backup: Double, weight: Double, marker: Double, expected: [Double] }
        let rows = [
            Row(hasLift: true, phone: 45, backup: 0, weight: 70, marker: 0, expected: [115, 45]),
            Row(hasLift: true, phone: 45, backup: 45, weight: 115, marker: 45, expected: [115, 45]),
            Row(hasLift: true, phone: 45, backup: 45, weight: 140, marker: 0, expected: [140, 0]),
            Row(hasLift: true, phone: 35, backup: 45, weight: 115, marker: 45, expected: [105, 35]),
            Row(hasLift: true, phone: 0, backup: 45, weight: 115, marker: 45, expected: [70, 0]),
            Row(hasLift: true, phone: 0, backup: 45, weight: 140, marker: 0, expected: [95, -45]),
            Row(hasLift: true, phone: 0, backup: 0, weight: 70, marker: 0, expected: [70, 0]),
            Row(hasLift: false, phone: 0, backup: 45, weight: 115, marker: 45, expected: [115, 45])
        ]
        for row in rows {
            let restored = log(press, [row.weight], daysAgo: 30)
            restored.addedBarLbs = row.marker
            BarWeightCorrection.matchPhone(restored, phoneHasLift: row.hasLift, phoneBar: row.phone, backupBar: row.backup)
            XCTAssertEqual([restored.weightLbs, restored.addedBarLbs], row.expected, "\(row)")
            XCTAssertEqual(restored.weightLbs - restored.addedBarLbs, row.weight - row.marker, "\(row)")
        }
    }

}
