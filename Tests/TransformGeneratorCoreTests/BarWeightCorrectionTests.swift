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
        try BarWeightCorrection.add(45, toLift: key, logs: logs, entries: entries)
        XCTAssertEqual(numbers(logs[0]), [135, 135, 135, 130, 45])
        XCTAssertEqual(numbers(logs[1]), [125, 125])
        XCTAssertEqual([entries[0].weightLbs, entries[0].bestWeightLbs], [135, 140])
        XCTAssertEqual(numbers(logs[2]), [30, 30], "another lift is untouched")
        XCTAssertEqual(entries[1].bestWeightLbs, 30)
        XCTAssertEqual(logs[0].decodedSetLogs.map(\.id), before.map(\.id))
        XCTAssertEqual(logs[0].decodedSetLogs.map(\.repsCompleted), before.map(\.repsCompleted))
        XCTAssertEqual(logs[0].decodedSetLogs.map(\.rir), before.map(\.rir))

        try BarWeightCorrection.add(45, toLift: key, logs: logs, entries: entries)
        XCTAssertEqual(numbers(logs[0]), [135, 135, 135, 130, 45], "a second tap adds nothing")
    }

    func testUndoRestoresTheOriginalNumbersUntilSomethingNewIsLogged() throws {
        var logs = [log(press, [90, 85], daysAgo: 2), log(press, [80], daysAgo: 9)]
        let entries = [entry(press, last: 90, best: 95)]
        let key = logs[0].canonicalExerciseKey, original = logs.map { numbers($0) }
        try BarWeightCorrection.add(45, toLift: key, logs: logs, entries: entries)
        XCTAssertEqual(BarWeightCorrection.lifts(logs: logs, entries: entries).first?.state, .corrected(barLbs: 45))
        try BarWeightCorrection.undo(lift: key, logs: logs, entries: entries)
        XCTAssertEqual(logs.map { numbers($0) }, original)
        XCTAssertEqual([entries[0].weightLbs, entries[0].bestWeightLbs, entries[0].addedBarLbs], [90, 95, 0])

        try BarWeightCorrection.add(45, toLift: key, logs: logs, entries: entries)
        logs.append(log(press, [140], daysAgo: 0))
        XCTAssertEqual(BarWeightCorrection.lifts(logs: logs, entries: entries).first?.state, .settled(barLbs: 45))
        try BarWeightCorrection.undo(lift: key, logs: logs, entries: entries)
        try BarWeightCorrection.add(45, toLift: key, logs: logs, entries: entries)
        XCTAssertEqual(logs.map { numbers($0)[0] }, [135, 125, 140], "a total logged later is never changed")
    }

    /// Text that cannot be read decodes to nothing; writing that back would erase the workout.
    func testAnUnreadableLogStopsEverything() {
        let logs = [log(press, [90], daysAgo: 2), log(press, [80], daysAgo: 9)]
        logs[1].setLogsJSON = "not json"
        let entries = [entry(press, last: 90, best: 95)]
        XCTAssertThrowsError(try BarWeightCorrection.add(45, toLift: logs[0].canonicalExerciseKey, logs: logs, entries: entries))
        XCTAssertEqual(numbers(logs[0]), [90, 90])
        XCTAssertEqual(logs[1].setLogsJSON, "not json")
        XCTAssertEqual(entries[0].weightLbs, 90)
    }

    func testOnlyBarbellLiftsAreListedAndOnlyStraightBarsAreAssumed() {
        let names = ["Back Squat", "EZ-Bar Curl", "Incline Smith Machine Press", "Trap Bar Deadlift", press,
                     "Dumbbell Bench Press", "Cable Fly", "Leg Press", "Hack Squat", "V-Bar Pressdown", "Chest-Supported T-Bar Row"]
        let listed = BarWeightCorrection.lifts(logs: names.map { log($0, [50], daysAgo: 1) }, entries: [])
        XCTAssertEqual(listed.map(\.name), ["Back Squat", "EZ-Bar Curl", press, "Incline Smith Machine Press", "Trap Bar Deadlift"])
        XCTAssertEqual(listed.filter { BarWeightCorrection.usualBar(for: $0.name).isStandard }.map(\.name), ["Back Squat", press])
    }

    func testARestoredOlderSessionGetsTheBarOnce() {
        let restored = log(press, [70], daysAgo: 30)
        BarWeightCorrection.correctRestored(restored, barLbs: 45)
        BarWeightCorrection.correctRestored(restored, barLbs: 45)
        XCTAssertEqual(numbers(restored), [115, 115])
    }
}
