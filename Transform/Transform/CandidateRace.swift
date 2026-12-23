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
/// STUB: red-test commit. Waits for every candidate, exactly like the old loop.
enum CandidateRace {
    static let graceAfterFirstSuccess: Duration = .seconds(60)

    static func run<T: Sendable>(
        count: Int,
        graceAfterFirstSuccess: Duration = CandidateRace.graceAfterFirstSuccess,
        operation: @escaping @Sendable (Int) async -> Result<T, Error>
    ) async -> [(Int, Result<T, Error>)] {
        await withTaskGroup(of: (Int, Result<T, Error>).self) { group in
            for i in 1...max(1, count) {
                group.addTask { (i, await operation(i)) }
            }
            var results: [(Int, Result<T, Error>)] = []
            for await result in group {
                results.append(result)
            }
            return results.sorted { $0.0 < $1.0 }
        }
    }
}
