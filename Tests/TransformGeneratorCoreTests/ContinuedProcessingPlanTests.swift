import XCTest
@testable import Transform

/// The pure parts of background generation (`ContinuedProcessingClaim`, iOS 26). The
/// BackgroundTasks calls themselves only run on a phone; the Network Log's `[ContinuedProcessing]`
/// lines report what iOS did there.
final class ContinuedProcessingPlanTests: XCTestCase {

    /// Each generation registers a NEW identifier: registering the same one twice terminates the
    /// app (BGTaskScheduler `register` docs), and a second generation in one launch is ordinary.
    func testEachGenerationGetsItsOwnIdentifierUnderTheWildcard() {
        let permitted = ["Patrick-App.Transform.generation.*"]
        let first = ContinuedProcessingPlan.taskIdentifier(permitted: permitted, unique: "A")
        let second = ContinuedProcessingPlan.taskIdentifier(permitted: permitted, unique: "B")
        XCTAssertEqual(first, "Patrick-App.Transform.generation.A")
        XCTAssertEqual(second, "Patrick-App.Transform.generation.B")
    }

    /// No permitted wildcard means no background task, never a guessed identifier.
    func testWithoutAPermittedWildcardThereIsNoIdentifier() {
        XCTAssertNil(ContinuedProcessingPlan.taskIdentifier(permitted: nil, unique: "A"))
        XCTAssertNil(ContinuedProcessingPlan.taskIdentifier(permitted: [], unique: "A"))
        XCTAssertNil(ContinuedProcessingPlan.taskIdentifier(permitted: ["Patrick-App.Transform.refresh"], unique: "A"))
        XCTAssertNil(ContinuedProcessingPlan.taskIdentifier(permitted: [".*"], unique: "A"))
    }

    /// The Lock Screen bar must keep moving ("tasks that do not report any progress will be
    /// expired", WWDC25 227) and must not claim done before the work is.
    func testProgressKeepsMovingAndNeverClaimsDone() {
        var previous: Int64 = 0
        for second in stride(from: 0.0, through: 900, by: 2) {
            let percent = ContinuedProcessingPlan.estimatedPercent(elapsed: second)
            XCTAssertGreaterThanOrEqual(percent, previous, "went backwards at \(second) s")
            XCTAssertGreaterThanOrEqual(percent, 1)
            XCTAssertLessThanOrEqual(percent, 99, "claimed done at \(second) s")
            previous = percent
        }
        XCTAssertGreaterThan(ContinuedProcessingPlan.estimatedPercent(elapsed: 60),
                             ContinuedProcessingPlan.estimatedPercent(elapsed: 10))
        XCTAssertGreaterThan(ContinuedProcessingPlan.estimatedPercent(elapsed: 200),
                             ContinuedProcessingPlan.estimatedPercent(elapsed: 125))
    }
}
