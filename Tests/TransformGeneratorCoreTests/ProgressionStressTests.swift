import XCTest
@testable import Transform

/// Seeded random sessions run through the real `WorkoutProgressionEngine.evaluate`, checking
/// properties the add-load verdict must keep whatever the lifter logs. Added after the
/// 2026-12-09 back-off fix (15ef8e4) as its stress test; `BackOffSetProgressionTests` holds the
/// named shapes.
///
/// Properties deliberately NOT asserted, because they fail on purpose or for a reason outside
/// this verdict (found with a Python mirror before this file was written):
/// - Adding a light set can change which load `LoadOutlierRule` calls a typo, because the
///   rule is centred on the median. Property 2 therefore skips sessions where any set is an
///   anomaly before or after.
/// - Without a recorded prescription, entry order decides ramp vs back-off, so order
///   invariance is only asserted with a prescription.
@MainActor
final class ProgressionStressTests: XCTestCase {

    /// SplitMix64: deterministic, so a failure names a seed that reproduces it.
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private struct Session {
        var rows: [(weight: Double, reps: Int)]
        let range: RepRange
        let prescribedSets: Int?

        var logs: [SetLogEntry] {
            rows.enumerated().map { index, row in
                SetLogEntry(setNumber: index + 1, weightLbs: row.weight, repsCompleted: row.reps, rir: 2)
            }
        }
    }

    private static let ranges = [
        RepRange(low: 5, high: 8), RepRange(low: 8, high: 12), RepRange(low: 10, high: 14),
        RepRange(low: 12, high: 15), RepRange(low: 15, high: 20), RepRange(low: 10, high: 10),
    ]

    private func randomSession(_ rng: inout SeededGenerator) -> Session {
        let step = [2.5, 5.0, 10.0].randomElement(using: &rng)!
        let base = Double(Int.random(in: 4...40, using: &rng)) * step
        let range = Self.ranges.randomElement(using: &rng)!
        let count = Int.random(in: 1...7, using: &rng)
        let rows: [(weight: Double, reps: Int)] = (0..<count).map { _ in
            let roll = Double.random(in: 0..<1, using: &rng)
            let weight: Double
            if roll < 0.65 {
                weight = base
            } else if roll < 0.92 {
                weight = max(0, base - Double(Int.random(in: 1...8, using: &rng)) * step)
            } else {
                weight = base + step
            }
            return (weight, Int.random(in: max(1, range.low - 4)...(range.high + 3), using: &rng))
        }
        let choices: [Int?] = [nil, 0, 1, 2, 3, 4, 5, 6]
        let prescribed = choices.randomElement(using: &rng)!
        return Session(rows: rows, range: range, prescribedSets: prescribed)
    }

    private func verdict(_ session: Session) -> WorkoutProgressionDecision? {
        WorkoutProgressionEngine.evaluate(
            latestSetLogs: session.logs,
            summaryWeight: session.rows.map(\.weight).max(),
            summaryReps: session.rows.first?.reps,
            repRange: session.range,
            prescribedSets: session.prescribedSets
        )
    }

    private func rank(_ kind: ClaudeService.ProgressionVerdictKind) -> Int {
        switch kind {
        case .reduceLoad: return 0
        case .holdBelowRange, .holdForRecovery: return 1
        case .addRepsInRange: return 2
        case .addLoad: return 3
        }
    }

    private func majority(_ slots: Int) -> Int { max(1, Int(ceil(Double(slots) * 0.67))) }

    private let iterations = 4000

    /// 1. With a prescription, the order the rows were entered in never changes whether load is
    /// added. Hold vs add-reps may: a lighter row before the top load is a ramp and is not
    /// judged against the rep floor, one after it is a back-off and is (`judgedSets`; judging
    /// ramps typed into work rows held and dropped loads every real set had beaten).
    func testWithAPrescriptionRowOrderNeverChangesTheVerdict() {
        var rng = SeededGenerator(state: 1)
        for i in 0..<iterations {
            var session = randomSession(&rng)
            guard let prescribed = session.prescribedSets, prescribed > 0,
                  let original = verdict(session) else { continue }
            session.rows.shuffle(using: &rng)
            let shuffled = verdict(session)
            XCTAssertEqual(shuffled?.kind == .addLoad, original.kind == .addLoad,
                           "iteration \(i): \(session.rows) presc \(prescribed)")
        }
    }

    /// 2. Once the prescription earned load, an extra lighter set afterwards does not take it away.
    func testAnExtraLighterSetAfterEarnedLoadKeepsAddLoad() {
        var rng = SeededGenerator(state: 2)
        var checked = 0
        for i in 0..<iterations {
            let session = randomSession(&rng)
            guard let prescribed = session.prescribedSets, prescribed > 0,
                  let original = verdict(session), original.kind == .addLoad,
                  WorkingSetAnalysis.analyze(session.logs).anomalies.isEmpty else { continue }
            for fraction in [0.5, 0.7, 0.9] {
                var extended = session
                let light = (original.workingWeight * fraction / 2.5).rounded(.down) * 2.5
                extended.rows.append((light, session.range.high + 5))
                guard WorkingSetAnalysis.analyze(extended.logs).anomalies.isEmpty else { continue }
                checked += 1
                XCTAssertEqual(verdict(extended)?.kind, .addLoad,
                               "iteration \(i): \(extended.rows) presc \(prescribed)")
            }
        }
        XCTAssertGreaterThan(checked, 100, "the property must actually be exercised")
    }

    /// 3. Add load only when enough sets reached the top of the range at the working load.
    func testAddLoadNeedsAMajorityOfTheJudgedSetsAtTheCeiling() {
        var rng = SeededGenerator(state: 3)
        for i in 0..<iterations {
            let session = randomSession(&rng)
            guard let decision = verdict(session), decision.usedPerSetEvidence else { continue }
            XCTAssertGreaterThanOrEqual(decision.setSlotCount, 1, "iteration \(i)")
            XCTAssertLessThanOrEqual(decision.ceilingSetCount, decision.workingSetCount, "iteration \(i)")
            if let prescribed = session.prescribedSets, prescribed > 0 {
                XCTAssertEqual(decision.setSlotCount, prescribed, "iteration \(i)")
            }
            if decision.kind == .addLoad {
                XCTAssertGreaterThanOrEqual(decision.ceilingSetCount, majority(decision.setSlotCount),
                                            "iteration \(i): \(session.rows) presc \(String(describing: session.prescribedSets))")
                // Every judged set was done at the working load.
                XCTAssertGreaterThanOrEqual(decision.workingSetCount, decision.setSlotCount,
                                            "iteration \(i): \(session.rows) presc \(String(describing: session.prescribedSets))")
            }
        }
    }

    /// 4. One more rep on a working-load set never makes the verdict less aggressive.
    func testMoreRepsAtTheWorkingLoadNeverMakeTheVerdictLessAggressive() {
        var rng = SeededGenerator(state: 4)
        for i in 0..<iterations {
            let session = randomSession(&rng)
            guard let original = verdict(session) else { continue }
            let analysis = WorkingSetAnalysis.analyze(session.logs)
            for working in analysis.workingSets {
                var improved = session
                improved.rows[working.setNumber - 1].reps += 1
                guard let after = verdict(improved) else { XCTFail("iteration \(i): verdict vanished"); continue }
                XCTAssertGreaterThanOrEqual(rank(after.kind), rank(original.kind),
                                            "iteration \(i): set \(working.setNumber) of \(session.rows)")
            }
        }
    }

    /// 7. Dropping the load on a later working-load set never earns load that the session did
    /// not already earn (stress review 2026-12-13: 180 x 15 x 3 then 180 x 10 held, while
    /// 180 x 15 x 3 then 175 x 4 said "Try 185"). Limited to sessions that logged no more
    /// working-load sets than were judged, and with no typo-flagged set before or after.
    func testDroppingTheLoadOnALaterSetNeverEarnsLoad() {
        var rng = SeededGenerator(state: 7)
        var checked = 0
        for i in 0..<iterations {
            let session = randomSession(&rng)
            let analysis = WorkingSetAnalysis.analyze(session.logs)
            guard let original = verdict(session), original.kind != .addLoad,
                  analysis.anomalies.isEmpty, analysis.workingSets.count >= 2,
                  original.workingSetCount <= original.setSlotCount,
                  let last = analysis.workingSets.map(\.setNumber).max() else { continue }
            var dropped = session
            dropped.rows[last - 1].weight *= 0.8
            // Lowering the only top-load set moves the working load itself (205 -> 200), which
            // is a different load to judge, not a drop below it. Found by mirror fuzzing.
            let droppedAnalysis = WorkingSetAnalysis.analyze(dropped.logs)
            guard droppedAnalysis.anomalies.isEmpty,
                  droppedAnalysis.workingWeight == analysis.workingWeight else { continue }
            checked += 1
            XCTAssertNotEqual(verdict(dropped)?.kind, .addLoad,
                              "iteration \(i): \(session.rows) -> \(dropped.rows) presc \(String(describing: session.prescribedSets))")
        }
        XCTAssertGreaterThan(checked, 100, "the property must actually be exercised")
    }

    /// 5. Every logged set gets exactly one role, and back-offs are never numbered before the
    /// first working-load set.
    func testEverySetHasOneRoleAndBackOffsFollowTheWorkingLoad() {
        var rng = SeededGenerator(state: 5)
        for i in 0..<iterations {
            let session = randomSession(&rng)
            let analysis = WorkingSetAnalysis.analyze(session.logs)
            let warmups = analysis.sets.filter { $0.role == .warmup }.count
            XCTAssertEqual(analysis.workingSets.count + analysis.backOffSets.count + analysis.anomalies.count + warmups,
                           analysis.sets.count, "iteration \(i)")
            if let first = analysis.workingSets.map(\.setNumber).min() {
                XCTAssertTrue(analysis.backOffSets.allSatisfy { $0.setNumber > first }, "iteration \(i)")
                XCTAssertTrue(analysis.sets.filter { $0.role == .warmup }.allSatisfy { $0.setNumber < first },
                              "iteration \(i)")
            }
        }
    }

    /// 6. Malformed or unusual input never crashes and never produces impossible counts.
    func testOddInputIsHandled() {
        let odd: [(String, [SetLogEntry], Int?)] = [
            ("empty", [], 4),
            ("only junk", [SetLogEntry(setNumber: 1, weightLbs: -5, repsCompleted: 10),
                           SetLogEntry(setNumber: 2, weightLbs: 100, repsCompleted: 0)], 2),
            ("duplicate set numbers", [SetLogEntry(setNumber: 1, weightLbs: 180, repsCompleted: 15),
                                       SetLogEntry(setNumber: 1, weightLbs: 175, repsCompleted: 15)], 2),
            ("set number zero", [SetLogEntry(setNumber: 0, weightLbs: 175, repsCompleted: 15),
                                 SetLogEntry(setNumber: 1, weightLbs: 180, repsCompleted: 15)], 2),
            ("negative prescription", [SetLogEntry(setNumber: 1, weightLbs: 180, repsCompleted: 15)], -3),
            ("huge prescription", [SetLogEntry(setNumber: 1, weightLbs: 180, repsCompleted: 15)], 100),
            ("bodyweight", [SetLogEntry(setNumber: 1, weightLbs: 0, repsCompleted: 15),
                            SetLogEntry(setNumber: 2, weightLbs: 0, repsCompleted: 15)], 2),
            ("weighted among bodyweight", [SetLogEntry(setNumber: 1, weightLbs: 25, repsCompleted: 10),
                                           SetLogEntry(setNumber: 2, weightLbs: 0, repsCompleted: 12),
                                           SetLogEntry(setNumber: 3, weightLbs: 0, repsCompleted: 12)], 3),
        ]
        for (name, logs, prescribed) in odd {
            let decision = WorkoutProgressionEngine.evaluate(
                latestSetLogs: logs, summaryWeight: nil, summaryReps: nil,
                repRange: RepRange(low: 12, high: 15), prescribedSets: prescribed)
            guard let decision else { continue }
            XCTAssertLessThanOrEqual(decision.ceilingSetCount, decision.workingSetCount, name)
            XCTAssertGreaterThanOrEqual(decision.setSlotCount, 1, name)
        }
        // A prescription of 100 cannot be met by one set.
        let huge = WorkoutProgressionEngine.evaluate(
            latestSetLogs: [SetLogEntry(setNumber: 1, weightLbs: 180, repsCompleted: 15)],
            summaryWeight: nil, summaryReps: nil, repRange: RepRange(low: 12, high: 15), prescribedSets: 100)
        XCTAssertEqual(huge?.kind, .addRepsInRange)
    }
}
