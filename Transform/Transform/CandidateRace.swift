import Foundation

/// Runs the parallel generation candidates and decides how long to wait for them.
///
/// WHY THIS EXISTS
/// ---------------
/// `generateNextWeek` collected candidates with `for await result in group`, which waits for
/// EVERY candidate, so a week that had already come back sat behind a stuck sibling for as long
/// as that sibling's request lived (up to URLSession's 900 s cap). The owner's logged pairs finish
/// at most 9 s apart; `graceAfterFirstSuccess` is far above that and far below a stall.
///
/// A candidate that is still running when the grace ends is cancelled and reported as a
/// `CancellationError` failure. Failures never start the clock: the other candidate may still
/// bring the week. Pinned by StreamStallAndCandidateRaceTests.
nonisolated enum CandidateRace {
    static let graceAfterFirstSuccess: Duration = .seconds(60)

    static func run<T: Sendable>(
        count: Int,
        graceAfterFirstSuccess: Duration = CandidateRace.graceAfterFirstSuccess,
        operation: @escaping @Sendable (Int) async -> Result<T, Error>
    ) async -> [(Int, Result<T, Error>)] {
        let total = max(1, count)
        // nil is the grace timer going off; a candidate always reports (index, result).
        return await withTaskGroup(of: (Int, Result<T, Error>)?.self) { group in
            for i in 1...total {
                group.addTask { (i, await operation(i)) }
            }
            var results: [Int: Result<T, Error>] = [:]
            var graceStarted = false
            while let next = await group.next() {
                guard let (index, result) = next else { break }
                results[index] = result
                if results.count == total { break }
                if !graceStarted, case .success = result {
                    graceStarted = true
                    group.addTask {
                        try? await Task.sleep(for: graceAfterFirstSuccess)
                        return nil
                    }
                }
            }
            // Ends the grace timer, or the candidates it gave up on.
            group.cancelAll()
            return (1...total).map { ($0, results[$0] ?? .failure(CancellationError())) }
        }
    }
}
