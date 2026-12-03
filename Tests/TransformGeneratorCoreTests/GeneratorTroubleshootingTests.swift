import Foundation
import Foundation
import XCTest
@testable import Transform

@MainActor
final class GeneratorTroubleshootingTests: XCTestCase {
    private struct Fixture: Decodable {
        struct Expected: Decodable {
            let trainingDays: Int
            let recoveryConstrained: Bool
            let poorNutritionAdherence: Bool
            let recompositionGoal: Bool
            let validatorIssues: [String]
            let forbiddenIssueFragments: [String]
            let menuSignature: [String]
        }

        let schemaVersion: Int
        let id: String
        let stage: String
        let analysis: BodyAnalysisResult
        let expected: Expected
    }

    private let service = ClaudeService.shared

    func testFiveMaintenanceErrorFixtureStaysResolved() throws {
        let fixture = try loadFixture()
        XCTAssertEqual(fixture.schemaVersion, 1)
        XCTAssertEqual(fixture.stage, "weekOne")
        let intent = service.trainingIntentPlan(from: fixture.analysis)
        let planningBlueprint = service.programBlueprint(for: intent, weekNumber: 1)
        let plan = service.preSelectedExercisePlan(
            for: planningBlueprint,
            trainingIntent: intent,
            weekNumber: 1,
            previousWeekDays: nil,
            exerciseHistory: nil
        )
        let blueprint = plan.blueprint
        let menus = plan.menus
        XCTAssertEqual(blueprint.calibration.recoveryConstrained, fixture.expected.recoveryConstrained)
        XCTAssertEqual(blueprint.calibration.poorNutritionAdherence, fixture.expected.poorNutritionAdherence)
        XCTAssertEqual(blueprint.calibration.recompositionGoal, fixture.expected.recompositionGoal)
        let program = try service.validatedProceduralWeekOneProgram(
            from: fixture.analysis,
            trainingIntent: intent,
            blueprint: blueprint,
            exerciseMenus: menus
        )
        let issues = service.validateProgramResponse(
            program,
            blueprint: blueprint,
            expectedExerciseMenus: menus
        )
        let signature = menuSignature(menus)
        let stimulus = service.buildWeekStimulusReport(from: program.days)
        for allocation in blueprint.priorityAllocations {
            let coverage = service.priorityCoverage(for: allocation, stimulusReport: stimulus)
            XCTAssertGreaterThanOrEqual(coverage.directSets + 0.01,
                floor(service.normalWeeklyPrioritySetCeiling(for: allocation)),
                "Removing a redundant appearance must preserve \(allocation.area)'s whole-set target")
            XCTAssertGreaterThanOrEqual(coverage.meaningfulDayMatches, allocation.targetFrequency,
                "Removing a redundant appearance must preserve \(allocation.area)'s meaningful frequency")
        }
        for exercise in program.days.flatMap(\.exercises) {
            XCTAssertGreaterThanOrEqual(exercise.sets, service.minimumSetFloor(for: exercise),
                "The original fixture may not contain an underfunded appearance: \(exercise.exerciseName)")
        }

        XCTAssertEqual(program.days.count, 7, "Regression fixture must produce a complete calendar week")
        XCTAssertEqual(
            program.days.filter { !$0.isRestDay }.count,
            fixture.expected.trainingDays,
            "Regression fixture changed its training-day contract"
        )
        XCTAssertEqual(issues, fixture.expected.validatorIssues, "Validator verdict drifted for the captured failure class")
        XCTAssertTrue(
            service.allocationLedgerConsistencyIssues(menus, blueprint: blueprint).isEmpty,
            "Allocator and validator direct-set ledgers diverged"
        )
        XCTAssertTrue(
            service.weeklyVariationViolations(in: program.days, blueprint: blueprint).isEmpty,
            "Regression fixture exceeded the shared weekly variation policy"
        )
        for fragment in fixture.expected.forbiddenIssueFragments {
            XCTAssertFalse(
                issues.contains { $0.localizedCaseInsensitiveContains(fragment) },
                "Historical validator failure returned: \(fragment)"
            )
        }

        if !fixture.expected.menuSignature.isEmpty {
            XCTAssertEqual(signature, fixture.expected.menuSignature, "Allocated menu snapshot drifted")
        }
        try writeArtifactIfRequested(
            signature.joined(separator: "\n"),
            environmentKey: "TRANSFORM_FIXTURE_SNAPSHOT_OUTPUT"
        )
    }

    // Policy inverted 2026-07-19: sanitization used to APPEND a templated progression
    // cue to any note lacking one — manufacturing a second advice voice that could
    // contradict the deterministic progression banner. Notes are now execution-only,
    // so this pins the opposite: preserve the form cue, inject nothing.
    func testSanitizationKeepsNotesExecutionOnlyWithoutDiscardingFormCue() async throws {
        let response = WorkoutProgramResponse(
            programName: "Sanitization Test",
            programSummary: "A focused test response.",
            splitType: "Upper",
            daysPerWeek: 4,
            days: [
                WorkoutDayResponse(
                    dayNumber: 1,
                    dayName: "Upper",
                    muscleGroups: "Shoulders",
                    isRestDay: false,
                    notes: "Today's focus is controlled upper-body work. Warm-up: light cable raises and shoulder circles.",
                    exercises: [
                        WorkoutExerciseResponse(
                            exerciseName: "Cable Lateral Raise",
                            sets: 2,
                            reps: "12-15",
                            tempo: "2-0-1-0",
                            restSeconds: 75,
                            notes: "Keep a soft elbow bend and lift through the side delt.",
                            muscleTarget: "Lateral Deltoids"
                        )
                    ]
                )
            ]
        )

        let cleaned = try await service.sanitizeProgramResponse(response)
        let notes = try XCTUnwrap(cleaned.days.first?.exercises.first?.notes)

        XCTAssertTrue(notes.contains("soft elbow bend"), "Sanitization discarded the model's valid form cue")
        XCTAssertFalse(
            service.notesContainProgressionInstruction(notes),
            "Sanitization must not inject progression prose — the deterministic banner owns progression: \(notes)"
        )
        XCTAssertFalse(notes.contains("Baseline target:"), "The templated progression appendix must be gone")
    }

    func testProgressionEngineUsesAllWorkingSetsInsteadOfSummaryTopSet() throws {
        let range = try XCTUnwrap(RepRange.parse("10–14"))
        let logs = [14, 10, 10].enumerated().map { index, reps in
            SetLogEntry(setNumber: index + 1, weightLbs: 70, repsCompleted: reps)
        }

        let decision = try XCTUnwrap(
            WorkoutProgressionEngine.evaluate(
                latestSetLogs: logs,
                summaryWeight: 70,
                summaryReps: 14,
                repRange: range
            )
        )

        XCTAssertEqual(decision.kind, .addRepsInRange)
        XCTAssertEqual(decision.workingSetCount, 3)
        XCTAssertEqual(decision.ceilingSetCount, 1)
        XCTAssertTrue(decision.usedPerSetEvidence)
    }

    func testProgressionEngineAddsLoadOnlyWhenWorkingSetsAreReady() throws {
        let range = try XCTUnwrap(RepRange.parse("8-12"))
        let completeLogs = [12, 12, 12].enumerated().map { index, reps in
            SetLogEntry(setNumber: index + 1, weightLbs: 100, repsCompleted: reps)
        }
        let incompleteLogs = [12, 7, 12].enumerated().map { index, reps in
            SetLogEntry(setNumber: index + 1, weightLbs: 100, repsCompleted: reps)
        }

        let complete = try XCTUnwrap(
            WorkoutProgressionEngine.evaluate(
                latestSetLogs: completeLogs,
                summaryWeight: 100,
                summaryReps: 12,
                repRange: range
            )
        )
        let incomplete = try XCTUnwrap(
            WorkoutProgressionEngine.evaluate(
                latestSetLogs: incompleteLogs,
                summaryWeight: 100,
                summaryReps: 12,
                repRange: range
            )
        )

        XCTAssertEqual(complete.kind, .addLoad)
        XCTAssertEqual(incomplete.kind, .holdBelowRange)
        // 72.5, not 75: stacks moved from a flat 5 lb step to 2.5 lb once 2.5 lb add-ons were
        // confirmed available. On a light isolation lift the old step was a ~10% jump, enough to
        // knock the lifter out of the prescribed rep range in a single session.
        XCTAssertEqual(WorkoutProgressionEngine.nextLoad(from: 70, exerciseName: "Cable Lateral Raise"), 72.5)
        XCTAssertEqual(WorkoutProgressionEngine.nextLoad(from: 100, exerciseName: "Barbell Row"), 105)
    }

    func testProgressionEngineFallsBackToLegacySummaryWithoutSetLogs() throws {
        let range = try XCTUnwrap(RepRange.parse("8-12"))
        let decision = try XCTUnwrap(
            WorkoutProgressionEngine.evaluate(
                latestSetLogs: [],
                summaryWeight: 80,
                summaryReps: 12,
                repRange: range
            )
        )

        XCTAssertEqual(decision.kind, .addLoad)
        XCTAssertEqual(decision.workingWeight, 80)
        XCTAssertEqual(decision.workingSetCount, 0)
        XCTAssertFalse(decision.usedPerSetEvidence)
    }

    func testProgressionEngineUsesLatestUsablePerformanceLog() throws {
        let key = "barbell-row"
        let older = WorkoutPerformanceLogSnapshot(
            canonicalExerciseKey: key,
            loggedAt: Date(timeIntervalSince1970: 100),
            setLogs: [SetLogEntry(setNumber: 1, weightLbs: 90, repsCompleted: 12)]
        )
        let newerMalformed = WorkoutPerformanceLogSnapshot(
            canonicalExerciseKey: key,
            loggedAt: Date(timeIntervalSince1970: 200),
            setLogs: []
        )
        let unrelated = WorkoutPerformanceLogSnapshot(
            canonicalExerciseKey: "bench-press",
            loggedAt: Date(timeIntervalSince1970: 300),
            setLogs: [SetLogEntry(setNumber: 1, weightLbs: 185, repsCompleted: 8)]
        )

        let logs = WorkoutProgressionEngine.latestUsableSetLogs(
            for: key,
            from: [older, newerMalformed, unrelated]
        )

        XCTAssertEqual(logs, older.setLogs)
    }

    func testEffortGovernanceRequiresRepeatedRecoverySignals() {
        let singleFlag = WorkoutSessionFeedbackSnapshot(
            effort: 5,
            stimulus: 3,
            jointPain: 0,
            performanceRawValue: "Same"
        )
        let painFlag = WorkoutSessionFeedbackSnapshot(
            effort: 3,
            stimulus: 2,
            jointPain: 3,
            performanceRawValue: "Same"
        )

        XCTAssertEqual(
            WorkoutEffortGovernance.signal(from: [singleFlag]),
            .neutral
        )
        XCTAssertEqual(
            WorkoutEffortGovernance.signal(from: [singleFlag, painFlag]),
            .protectRecovery
        )
        XCTAssertTrue(
            // Wording changed 2026-11-24 (exercise-evidence consult, round 3): the app holds the
            // loads itself, and the AI is no longer asked to cut a set.
            WorkoutEffortGovernance.guidance(for: .protectRecovery).contains("The app is holding load progression")
        )
    }

    func testEffortGovernanceRecognizesRepeatedProgressionHeadroom() {
        let headroom = WorkoutSessionFeedbackSnapshot(
            effort: 3,
            stimulus: 4,
            jointPain: 0,
            performanceRawValue: "Better"
        )

        XCTAssertEqual(
            WorkoutEffortGovernance.signal(from: [headroom, headroom]),
            .progressionHeadroom
        )
        XCTAssertTrue(
            WorkoutEffortGovernance.guidance(for: .progressionHeadroom).contains("add reps before load")
        )
    }

    func testExerciseEffortSignalRequiresRepeatedCompleteRIRHistory() throws {
        let key = "barbell-row"
        let range = try XCTUnwrap(RepRange.parse("8-12"))
        let closeSession = { (timestamp: TimeInterval) in
            WorkoutPerformanceLogSnapshot(
                canonicalExerciseKey: key,
                loggedAt: Date(timeIntervalSince1970: timestamp),
                // Both sets at RIR 0 against the default target of 1: a full rep closer to
                // failure than asked, the threshold since 2026-11-21 (half a rep before).
                setLogs: [
                    SetLogEntry(setNumber: 1, weightLbs: 100, repsCompleted: 12, rir: 0),
                    SetLogEntry(setNumber: 2, weightLbs: 100, repsCompleted: 12, rir: 0)
                ]
            )
        }
        let headroomSession = WorkoutPerformanceLogSnapshot(
            canonicalExerciseKey: key,
            loggedAt: Date(timeIntervalSince1970: 300),
            setLogs: [
                SetLogEntry(setNumber: 1, weightLbs: 100, repsCompleted: 12, rir: 4),
                SetLogEntry(setNumber: 2, weightLbs: 100, repsCompleted: 12, rir: 3)
            ]
        )

        XCTAssertEqual(
            WorkoutProgressionEngine.effortSignal(for: key, from: [closeSession(100)]),
            .insufficientEvidence
        )
        XCTAssertEqual(
            WorkoutProgressionEngine.effortSignal(for: key, from: [closeSession(100), closeSession(200)]),
            .protectRecovery
        )
        XCTAssertEqual(
            WorkoutProgressionEngine.effortSignal(for: key, from: [headroomSession, closeSession(200), closeSession(100)]),
            .protectRecovery
        )

        let decision = try XCTUnwrap(
            WorkoutProgressionEngine.evaluate(
                latestSetLogs: closeSession(200).setLogs,
                summaryWeight: 100,
                summaryReps: 12,
                repRange: range,
                effortSignal: .protectRecovery
            )
        )
        XCTAssertEqual(decision.kind, .holdForRecovery)
    }

    func testExerciseEffortSignalRecognizesRepeatedHeadroomAndFiltersExerciseKey() {
        let key = "barbell-row"
        func snapshot(_ timestamp: TimeInterval, key: String, rir: Double) -> WorkoutPerformanceLogSnapshot {
            WorkoutPerformanceLogSnapshot(
                canonicalExerciseKey: key,
                loggedAt: Date(timeIntervalSince1970: timestamp),
                setLogs: [
                    SetLogEntry(setNumber: 1, weightLbs: 100, repsCompleted: 10, rir: rir),
                    SetLogEntry(setNumber: 2, weightLbs: 100, repsCompleted: 10, rir: rir)
                ]
            )
        }

        XCTAssertEqual(
            WorkoutProgressionEngine.effortSignal(
                for: key,
                from: [snapshot(300, key: "bench-press", rir: 5), snapshot(200, key: key, rir: 4), snapshot(100, key: key, rir: 3)]
            ),
            .progressionHeadroom
        )
    }

    func testLiveWeekOneStructuredContract() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["TRANSFORM_RUN_LIVE_ANTHROPIC_SMOKE"] == "1" else {
            throw XCTSkip("Live Anthropic smoke test is manual and API-billed.")
        }
        guard let rawKey = environment["TRANSFORM_HEADLESS_ANTHROPIC_API_KEY"],
              !rawKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            XCTFail("TRANSFORM_HEADLESS_ANTHROPIC_API_KEY is required when the live smoke test is enabled.")
            return
        }

        let fixture = try loadFixture()
        do {
            let analysisSummary = service.analysisContext(from: fixture.analysis)
            let intent = service.trainingIntentPlan(from: fixture.analysis)
            let planningBlueprint = service.programBlueprint(for: intent, weekNumber: 1)
            let plan = service.preSelectedExercisePlan(
                for: planningBlueprint,
                trainingIntent: intent,
                weekNumber: 1,
                previousWeekDays: nil,
                exerciseHistory: nil
            )
            let blueprint = plan.blueprint
            let menus = plan.menus
            let intentSummary = service.trainingIntentContext(from: intent, blueprint: blueprint)
            let blueprintSummary = service.blueprintContext(from: blueprint)
            let context = service.generationContext(
                analysisSummary: analysisSummary,
                trainingIntentSummary: intentSummary,
                blueprintSummary: blueprintSummary
            )
            let menuContext = service.exerciseMenuContext(from: menus, blueprint: blueprint)
            let config = ClaudeService.GenerationConfig(
                model: Config.claudeModelLite,
                maxTokens: 8192,
                timeout: 180
            )
            let systemPrompt = service.weekOneSystemPrompt()
            let userPrompt = service.weekOneUserPrompt(
                context: context,
                exerciseMenuContext: menuContext
            )
            let requestContext = service.workoutRequestContext(
                phase: "headless_live_smoke",
                weekNumber: 1,
                analysisContext: context,
                previousWeekReference: nil,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt
            )
            let requestBody = service.structuredRequestBody(
                config: config,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                toolName: service.programToolName,
                toolSchema: service.programToolSchema()
            )
            let rawJSON = try await AnthropicClient.shared.sendStructuredRequest(
                body: requestBody,
                toolName: service.programToolName,
                timeout: config.timeout,
                context: requestContext,
                attemptLimit: 1
            )
            let decoded = try service.decodeJSONPayload(WorkoutProgramResponse.self, from: rawJSON)
            let cleaned = service.applyingPreselectedSetPrescription(
                to: try await service.sanitizeProgramResponse(decoded),
                menus: menus
            )
            let issues = service.validateProgramResponse(
                cleaned,
                blueprint: blueprint,
                expectedExerciseMenus: menus
            )
            try writeArtifactIfRequested(
                liveSummary(fixtureID: fixture.id, program: cleaned, issues: issues),
                environmentKey: "TRANSFORM_LIVE_SMOKE_OUTPUT"
            )

            XCTAssertEqual(cleaned.days.count, 7, "Live generation did not return a complete week")
            XCTAssertEqual(
                cleaned.days.filter { !$0.isRestDay }.count,
                fixture.expected.trainingDays,
                "Live generation changed the requested training-day count"
            )
            XCTAssertEqual(issues, fixture.expected.validatorIssues, "Live model output did not pass the captured validator contract")
            for fragment in fixture.expected.forbiddenIssueFragments {
                XCTAssertFalse(
                    issues.contains { $0.localizedCaseInsensitiveContains(fragment) },
                    "Live generation reproduced a historical maintenance-volume failure: \(fragment)"
                )
            }
        } catch {
            try? writeArtifactIfRequested(
                "Live structured-contract smoke test failed: \(error.localizedDescription)\n",
                environmentKey: "TRANSFORM_LIVE_SMOKE_OUTPUT"
            )
            throw error
        }
    }

    func testMaintenanceVolumeGuardPositiveControls() throws {
        let fixture = try loadFixture()
        let intent = service.trainingIntentPlan(from: fixture.analysis)
        let planningBlueprint = service.programBlueprint(for: intent, weekNumber: 1)
        let plan = service.preSelectedExercisePlan(
            for: planningBlueprint,
            trainingIntent: intent,
            weekNumber: 1,
            previousWeekDays: nil,
            exerciseHistory: nil
        )
        let blueprint = plan.blueprint
        let menus = plan.menus
        let baseline = try service.validatedProceduralWeekOneProgram(
            from: fixture.analysis,
            trainingIntent: intent,
            blueprint: blueprint,
            exerciseMenus: menus
        )
        let controls = [
            (label: "Back", exercise: "Lat Pulldown", target: "Lats"),
            (label: "Triceps", exercise: "Rope Triceps Pressdown", target: "Triceps"),
            (label: "Quads", exercise: "Leg Extension", target: "Quads"),
            (label: "Hamstrings", exercise: "Leg Curl", target: "Hamstrings"),
            (label: "Glutes", exercise: "Hip Thrust", target: "Glutes")
        ]

        for control in controls {
            let inflated = appendingOvervolumeExercise(
                to: baseline,
                exerciseName: control.exercise,
                muscleTarget: control.target
            )
            let issues = service.validateProgramResponse(inflated, blueprint: blueprint)
            let expected = "Non-priority muscle group '\(control.label)' exceeds the maintenance weekly volume ceiling"
            XCTAssertTrue(
                issues.contains { $0.localizedCaseInsensitiveContains(expected) },
                "Maintenance validator failed its positive control for \(control.label): \(issues.joined(separator: " | "))"
            )
        }
    }

    private func loadFixture() throws -> Fixture {
        guard let url = Bundle.module.url(
            forResource: "five-maintenance-errors",
            withExtension: "json"
        ) else {
            XCTFail("Bundled generator regression fixture is missing")
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    private func menuSignature(_ menus: [[ClaudeService.PreSelectedExercise]]) -> [String] {
        menus.enumerated().map { offset, menu in
            let slots = menu.map {
                "\($0.exerciseName)#\($0.prescribedSets)#\($0.muscleTarget)"
            }.joined(separator: " | ")
            return "Day \(offset + 1): \(slots.isEmpty ? "REST" : slots)"
        }
    }

    private func liveSummary(
        fixtureID: String,
        program: WorkoutProgramResponse,
        issues: [String]
    ) -> String {
        let issueLines = issues.isEmpty
            ? ["- None"]
            : issues.enumerated().map { "- \($0.offset + 1): \($0.element)" }
        return ([
            "Fixture: \(fixtureID)",
            "Request count: 1 logical request, 1 maximum HTTP attempt",
            "Calendar days: \(program.days.count)",
            "Training days: \(program.days.filter { !$0.isRestDay }.count)",
            "Exercise count: \(program.days.reduce(0) { $0 + $1.exercises.count })",
            "Validator issues: \(issues.count)",
            "Issues:"
        ] + issueLines).joined(separator: "\n") + "\n"
    }

    private func appendingOvervolumeExercise(
        to program: WorkoutProgramResponse,
        exerciseName: String,
        muscleTarget: String
    ) -> WorkoutProgramResponse {
        var days = program.days
        guard let dayIndex = days.firstIndex(where: { !$0.isRestDay }) else {
            return program
        }
        let day = days[dayIndex]
        let extra = WorkoutExerciseResponse(
            exerciseName: exerciseName,
            sets: 12,
            reps: "8-12",
            tempo: "2-0-1-0",
            restSeconds: 90,
            notes: "Synthetic validator positive control only.",
            muscleTarget: muscleTarget
        )
        days[dayIndex] = WorkoutDayResponse(
            dayNumber: day.dayNumber,
            dayName: day.dayName,
            muscleGroups: day.muscleGroups,
            isRestDay: day.isRestDay,
            notes: day.notes,
            exercises: day.exercises + [extra]
        )
        return WorkoutProgramResponse(
            programName: program.programName,
            programSummary: program.programSummary,
            splitType: program.splitType,
            daysPerWeek: program.daysPerWeek,
            days: days
        )
    }

    private func writeArtifactIfRequested(_ contents: String, environmentKey: String) throws {
        guard let path = ProcessInfo.processInfo.environment[environmentKey], !path.isEmpty else {
            return
        }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - Interrupted generation message

    /// Owner screenshot, 2026-12-03, after a long wait for week 2: "API error: The network
    /// connection dropped before Anthropic returned a complete structured response while
    /// generating week 2. No recovery-engine week was applied, so you can safely retry."
    /// It names internals ("structured response", "recovery-engine") and never says the likely
    /// cause he can act on: the phone locking or leaving the app ends the connection.
    func testDroppedConnectionMessageSaysWhyAndWhatToDo() {
        let text = service.terminalGenerationError(
            while: "generating week 2",
            underlying: URLError(.networkConnectionLost)
        ).localizedDescription
        XCTAssertTrue(text.contains("week 2"), text)
        XCTAssertTrue(text.localizedCaseInsensitiveContains("lock"), "names the phone locking: \(text)")
        XCTAssertTrue(text.contains("Nothing was changed"), text)
        XCTAssertTrue(text.localizedCaseInsensitiveContains("try again"), text)
    }

    /// Every transport failure that ends a generation reads in plain words, without the client's
    /// internal vocabulary.
    func testInterruptedGenerationMessagesCarryNoInternalJargon() {
        let failures: [Error] = [
            URLError(.networkConnectionLost),
            URLError(.timedOut),
            URLError(.notConnectedToInternet),
            URLError(.cancelled),
            URLError(.badServerResponse),
            ClaudeError.parseError("Envelope parse failure: missing content array")
        ]
        for failure in failures {
            let text = service.terminalGenerationError(while: "generating week 2", underlying: failure)
                .localizedDescription
            for jargon in ["API error", "recovery-engine", "structured response", "envelope", "transport"] {
                XCTAssertFalse(text.localizedCaseInsensitiveContains(jargon), "\(failure): \(text)")
            }
            XCTAssertTrue(text.contains("Nothing was changed"), "\(failure): \(text)")
        }
    }
}
