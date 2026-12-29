import XCTest
@testable import Transform

/// The owner logged barbell lifts as plates only until 2026-12-29 and asked for his past logs to be
/// adjusted. This rewrites training history, so every path that could lose or double a number is pinned.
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

    func testTheBarIsAddedOnceEverywhereAndOnlyToThatLift() throws {
        let logs = [log(press, [90, 90, 85], daysAgo: 2, warmup: 0), log(press, [80], daysAgo: 9), log("Cable Fly", [30], daysAgo: 2)]
        let entries = [entry(press, last: 90, best: 95), entry("Cable Fly", last: 30, best: 30)]
        let key = logs[0].canonicalExerciseKey
        let before = logs[0].decodedSetLogs
        XCTAssertNil(BarWeightCorrection.lifts(logs: logs, entries: entries).first?.barLbs)
        _ = try BarWeightCorrection.add([key: 45], logs: logs, entries: entries)
        XCTAssertEqual(numbers(logs[0]), [135, 135, 135, 130, 45])
        XCTAssertEqual(numbers(logs[1]), [125, 125])
        XCTAssertEqual([entries[0].weightLbs, entries[0].bestWeightLbs], [135, 140])
        XCTAssertEqual(numbers(logs[2]), [30, 30], "another lift is untouched")
        XCTAssertEqual(entries[1].bestWeightLbs, 30)
        XCTAssertEqual(logs[0].decodedSetLogs.map(\.id), before.map(\.id))
        XCTAssertEqual(logs[0].decodedSetLogs.map(\.repsCompleted), before.map(\.repsCompleted))
        XCTAssertEqual(logs[0].decodedSetLogs.map(\.rir), before.map(\.rir))
        XCTAssertEqual(BarWeightCorrection.lifts(logs: logs, entries: entries).first?.barLbs, 45)

        // A second tap, and a total logged later, change nothing.
        let later = log(press, [140], daysAgo: 0)
        _ = try BarWeightCorrection.add([key: 45], logs: logs + [later], entries: entries)
        XCTAssertEqual(numbers(logs[0]), [135, 135, 135, 130, 45])
        XCTAssertEqual(numbers(later), [140, 140])
    }

    /// A newer session at the same weight changes only the summary's date.
    func testUndoRefusesWhenTheSummaryMovedOn() throws {
        let logs = [log(press, [90], daysAgo: 9)], entries = [entry(press, last: 90, best: 95)]
        let change = try BarWeightCorrection.add([logs[0].canonicalExerciseKey: 45], logs: logs, entries: entries)
        entries[0].loggedAt = entries[0].loggedAt.addingTimeInterval(86_400)
        XCTAssertThrowsError(try BarWeightCorrection.undo(change))
        XCTAssertEqual(entries[0].weightLbs, 135)
    }

    func testTheSummaryIsRebuiltFromItsOwnLogs() {
        let logs = [log(press, [105, 105], daysAgo: 9), log(press, [140], daysAgo: 1), log("Cable Fly", [300], daysAgo: 0)]
        logs[0].addedBarLbs = 35
        let summary = entry(press, last: 130, best: 130)
        BarWeightCorrection.rebuildSummary(summary, from: logs)
        XCTAssertEqual([summary.weightLbs, summary.bestWeightLbs, summary.addedBarLbs], [140, 140, 35])
        XCTAssertEqual(summary.loggedAt, logs[1].loggedAt)
    }

    func testUndoPutsBackExactlyWhatWasThere() throws {
        let logs = [log(press, [90, 85], daysAgo: 2, warmup: 45), log(press, [80], daysAgo: 9)]
        let entries = [entry(press, last: 90, best: 95)]
        let text = logs.map(\.setLogsJSON), original = logs.map { numbers($0) }
        let change = try BarWeightCorrection.add([logs[0].canonicalExerciseKey: 45], logs: logs, entries: entries)
        try BarWeightCorrection.undo(change)
        XCTAssertEqual(logs.map(\.setLogsJSON), text)
        XCTAssertEqual(logs.map { numbers($0) }, original)
        XCTAssertEqual(logs.map(\.addedBarLbs), [0, 0])
        XCTAssertEqual([entries[0].weightLbs, entries[0].bestWeightLbs, entries[0].addedBarLbs], [90, 95, 0])
    }

    /// Audit 2026-12-29: undo after another set in the same session turned a true 135 into 90.
    func testUndoRefusesOnceTheSessionHasChanged() throws {
        let logs = [log(press, [90], daysAgo: 0), log(press, [80], daysAgo: 9)]
        let change = try BarWeightCorrection.add([logs[0].canonicalExerciseKey: 45], logs: logs, entries: [])
        logs[0].setLogsJSON = ExercisePerformanceLog.encodeSetLogs(
            logs[0].decodedSetLogs + [SetLogEntry(setNumber: 2, weightLbs: 135, repsCompleted: 10)])
        XCTAssertThrowsError(try BarWeightCorrection.undo(change))
        XCTAssertEqual(numbers(logs[0]), [135, 135, 135])
        XCTAssertEqual(numbers(logs[1]), [125, 125], "all or nothing")
    }

    /// Audit 2026-12-29: warm-ups alone became a fake 45 lb workout.
    func testAWarmUpOnlyRowDoesNotBecomeAWorkout() throws {
        let warmupOnly = log(press, [], daysAgo: 1, warmup: 45)
        warmupOnly.repsCompleted = nil
        XCTAssertFalse(warmupOnly.holdsLoggedWork, "Premise")
        _ = try BarWeightCorrection.add([warmupOnly.canonicalExerciseKey: 45], logs: [warmupOnly], entries: [])
        XCTAssertFalse(warmupOnly.holdsLoggedWork)
        XCTAssertEqual(numbers(warmupOnly), [0, 90])
        XCTAssertEqual(BarWeightCorrection.firstLoggedWeight(0, marker: warmupOnly.addedBarLbs, hasSets: false), 0,
                       "an older backup must still recognise this row")
        XCTAssertEqual(BarWeightCorrection.firstLoggedWeight(135, marker: 45, hasSets: true), 90)
        XCTAssertEqual(BarWeightCorrection.firstLoggedWeight(95, marker: -45, hasSets: true), 140)
    }

    /// Text that cannot be read decodes to nothing; writing that back would erase the workout. One bad
    /// log stops every lift chosen with it.
    func testAnUnreadableLogStopsEverything() {
        let logs = [log("Back Squat", [185], daysAgo: 1), log(press, [90], daysAgo: 2), log(press, [80], daysAgo: 9)]
        logs[2].setLogsJSON = "not json"
        let entries = [entry(press, last: 90, best: 95)]
        XCTAssertThrowsError(try BarWeightCorrection.add(
            [logs[0].canonicalExerciseKey: 45, logs[1].canonicalExerciseKey: 45], logs: logs, entries: entries))
        XCTAssertEqual(numbers(logs[0]), [185, 185])
        XCTAssertEqual(numbers(logs[1]), [90, 90])
        XCTAssertEqual(logs[2].setLogsJSON, "not json")
        XCTAssertEqual(entries[0].weightLbs, 90)
    }

    func testOnlyBarbellLiftsAreListed() {
        let names = ["Back Squat", "EZ-Bar Curl", "Incline Smith Machine Press", "Trap Bar Deadlift", press,
                     "Dumbbell Bench Press", "Cable Fly", "Leg Press", "Hack Squat", "V-Bar Pressdown", "Chest-Supported T-Bar Row"]
        let listed = BarWeightCorrection.lifts(logs: names.map { log($0, [50], daysAgo: 1) }, entries: [])
        XCTAssertEqual(listed.map(\.name), ["Back Squat", "EZ-Bar Curl", press, "Incline Smith Machine Press", "Trap Bar Deadlift"])
        XCTAssertEqual(listed.map { BarWeightCorrection.usualBar(for: $0.name) }, [45, 20, 45, 20, 55])
    }

    // MARK: - Backups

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

    /// The plates-only phone above can still be corrected afterwards, totals included.
    func testAPhoneThatTookInTotalsCanStillBeCorrected() throws {
        let own = log(press, [90], daysAgo: 9), restored = log(press, [140], daysAgo: 1)
        BarWeightCorrection.matchPhone(restored, phoneHasLift: true, phoneBar: 0, backupBar: 45)
        _ = try BarWeightCorrection.add([own.canonicalExerciseKey: 45], logs: [own, restored], entries: [])
        XCTAssertEqual([own.weightLbs, restored.weightLbs], [135, 140])
    }
}
