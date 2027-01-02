// swift-tools-version: 5.9
import PackageDescription

// Headless test harness for Transform's deterministic workout-generation core.
//
// WHY THIS EXISTS
// ---------------
// The iOS app is validated by building in Xcode and running on a physical iPhone.
// That leaves the generator's pure planning logic (menu-lock -> weekly set allocation
// -> validation -> procedural fallback) with NO automated regression coverage, so every
// change ships "correct-by-inspection". This package compiles ONLY the network-free,
// UI-free generator core + its model dependencies so it can be exercised with plain
// `swift test` on any macOS machine or a GitHub `macos` runner — no simulator, no device.
//
// It does NOT copy source. The library target compiles the real app files in place, so
// the tests always run against the shipping code. The Xcode app target is untouched.
//
// FIRST-RUN NOTE (source closure)
// -------------------------------
// The `sources` list below is the deterministic-generator dependency closure determined
// by inspection. Swift's transitive type resolution can only be finalized by a compiler.
// If `swift build` reports "cannot find type X in scope", add the file that defines X to
// the `sources` list (all such files live under Transform/Transform and are Foundation /
// SwiftData / SwiftUI only — no UIKit). See docs/generator-test-harness.md.
let package = Package(
    name: "TransformGeneratorHarness",
    platforms: [
        // SwiftData / @Model model types require macOS 14+.
        .macOS(.v14)
    ],
    targets: [
        // The target is named "Transform" to match the iOS app's module name, so that
        // module-qualified references in the sources (e.g. `Transform.formatWeight`)
        // resolve within this module.
        .target(
            name: "Transform",
            path: "Transform/Transform",
            sources: [
                // Service base + networking (ClaudeService's UIKit photo path is guarded
                // behind #if canImport(UIKit), so it compiles cleanly off-device).
                "ClaudeService.swift",
                "AnthropicClient.swift",
                // SSE reassembly for the streamed Messages API response. Here because the
                // structured tool-use path is how every paid week is produced: if the tool input
                // does not come back out of the stream byte-identical to the non-streaming
                // envelope, a generation the owner paid for is lost. That is only provable by
                // running scripted transcripts through it.
                "AnthropicStreamAssembler.swift",
                // When a stream that only sends pings has stopped making progress (INC-11), and
                // how long the parallel candidates are waited for. Pure, so the rules are pinned
                // by scripted timelines instead of a real stall.
                "AnthropicStreamStallWatch.swift",
                "CandidateRace.swift",
                // Background generation (BGContinuedProcessingTask, iOS 26). The BackgroundTasks
                // calls are iOS-only and compiled out here; the identifier and progress rules are
                // pure and pinned by ContinuedProcessingPlanTests.
                "ContinuedProcessingClaim.swift",
                "AnthropicAPIKeyStore.swift",
                "Config.swift",
                "WorkoutGoalPolicy.swift",
                // Harness-only shims for free functions that live in UIKit/SwiftUI files
                // (e.g. formatWeight in DesignSystem.swift) which are excluded here.
                // Guarded so it is empty in the iOS app build.
                "HarnessShims.swift",
                // Peripheral types referenced by the files above: AppLifecycleSnapshot
                // (AnthropicClient error diagnostics; UIKit already guarded in-file) and
                // AdaptiveMacroOverride (Config macro-target calc). Both Foundation-safe.
                "AppLifecycleMonitor.swift",
                "AdaptiveInsights.swift",
                "NutritionGeneratorService.swift",
                // Structured sleep-recovery state + tier policy (Foundation-only) consumed
                // by the calibration pass; written on-device by SleepTracking.swift.
                "RecoveryState.swift",
                // Day-anchored sleep aggregation math + quick-log wake-date crediting
                // (Foundation-only core behind SleepTrendBuilder).
                "SleepAggregationCore.swift",
                // Foundation-only reconciliation core for importing sleep from an
                // external timing source (HealthKit): coalescing + plausibility +
                // never-overwrite-manual reconcile. The HKHealthStore I/O that feeds
                // it lives in SleepHealthKitService.swift and is NOT in this closure.
                "SleepHealthImportCore.swift",

                // Shared model layer. (Models.swift — the sleep/nutrition/weight
                // persistence models — is intentionally NOT here: nothing in the
                // generator closure references it, and it drags in unrelated types.)
                "BodyAnalysisModels.swift",
                "WorkoutModels.swift",
                "ExercisePainReview.swift",
                "ExerciseReplacement.swift",
                "WorkoutExerciseSnapshot.swift",
                // Backup pieces moved out of DataBackupManager.swift (a SwiftUI file this
                // package cannot compile) so they have executed coverage: the data-drop guard
                // and launch-recovery rules, and the settings half of a backup. Both are
                // Foundation-only. Bug audit 2026-11-17, F2/F4/F5.
                "BackupEntryCounts.swift",
                "ProfileSettingsBackup.swift",
                // Execution-cue authoring: movement-pattern/equipment keying plus the
                // day-scoped uniqueness pass. Foundation-only, and the content it emits must
                // survive the validator's execution-only rules — a banned fragment here is a
                // HARD generation failure that discards a paid AI week, so it gets real
                // regression coverage rather than shipping correct-by-inspection.
                "CoachingVoice.swift",
                // Exercise-name disambiguation + the rename map the startup re-keying
                // migration consumes. Foundation-only, and squarely on the path that
                // silently erased logged weights once before (INC-2), so it gets executed
                // regression coverage rather than mental tracing.
                "ExerciseNameDisambiguation.swift",
                // Single source of truth for the banned-prose fragment lists. Previously
                // retyped in three places, one of which had already drifted.
                "ProgressionProseFragments.swift",
                // The two operations performed ON those fragment lists: whole-phrase matching
                // and decimal-safe sentence splitting. Here because both defects it fixes were
                // invisible without execution — a banned fragment matching as the prefix of an
                // innocent word discards a paid AI week, and a sentence split inside "22.5"
                // both shows the lifter a wrong load and blinds the contradiction check.
                "CoachingProse.swift",
                "ShoulderSymptomText.swift",
                // One resolved answer to "what happened on this exercise?". Replaces four
                // independently-read data sources on different time windows, which is how the
                // card came to contradict itself on screen (a Best set TODAY presented beside
                // a Last that excludes today, a zero-set Modified lift wearing the same green
                // check as one actually performed). Foundation-only.
                "ExerciseSessionSummary.swift",
                // Which recorded session belongs to the day on screen. Extracted from
                // SetLoggingService (a SwiftUI file, outside this closure) precisely because
                // its one-line predecessor — "same calendar day as now" — made every day
                // already trained report that nothing had been logged. Foundation-only, so
                // the rule that broke is pinned by tests rather than by inspection.
                "SessionLogResolution.swift",
                "ExerciseSessionLog.swift",
                // Session completion / clock state machine. Foundation + SwiftData only
                // (all its UI callers stay out of this closure), so the rules that decide
                // when a day is finished and when the clock closes get real regression
                // coverage instead of shipping correct-by-inspection.
                "SessionLifecycle.swift",
                // Rest countdown rules and the rest-over alert that mirrors them. Foundation-only
                // (the notification-center adapter stays in the app), so the alert's "exactly one,
                // always matching the clock" rule is driven by tests, including a randomized one.
                "RestEndAlert.swift",
                // What past sessions say about which movements to avoid, which to push down
                // the list, and how long the next session should be. Extracted from WorkoutView
                // (a SwiftUI file, outside this closure) because it is keyed on
                // `canonicalLookupKey` and had no executed coverage, and because its
                // no-such-thing-as-old-evidence bug turned the session-clock trim into a
                // one-way ratchet the lifter could never earn back.
                "ExerciseHistoryAggregation.swift",
                "WorkoutProgressionEngine.swift",
                // Every logged lift, and the rep range the app keeps for it (LoggedLiftTests).
                "WorkoutLoggedLifts.swift",
                // Breaks, far-too-heavy first weights and plateaus (LoadGuardTests).
                "WorkoutLoadGuards.swift",
                // Keeps corrected barbell weights intact across backups (BarWeightCorrectionTests).
                "BarWeightCorrection.swift",
                // Assisted pull-up/chin-up/dip progression (progress = less machine help).
                // Foundation-only; owner request 2026-11-19.
                "AssistedProgression.swift",
                // Cross-prescription load translation. Here because it decides what the lifter
                // is told to pick up when the rep range or set count CHANGES — arithmetic that
                // is invisible to inspection and was previously nobody's job at all.
                "WorkoutLoadTranslation.swift",
                "SetEntryDraft.swift",
                // When a workout day keeps the screen from auto-locking (owner, 2026-11-21).
                "ScreenAwakePolicy.swift",
                // Off-phone backup copy rules (owner, 2026-11-21).
                "OffPhoneBackup.swift",
                "WorkoutEffortGovernance.swift",
                // Dashboard "Workout Timing" card rules (council review 2026-11-23).
                "WorkoutTimingInsights.swift",

                // Deterministic workout generator (the menu-locked planning core).
                "WorkoutGeneratorDebugModels.swift",
                "WorkoutGenerationDiagnostics.swift",
                "WorkoutGeneratorService.swift",
                "WorkoutGeneratorService+PlanningTypes.swift",
                "WorkoutGeneratorService+MetadataProfiles.swift",
                "WorkoutGeneratorService+PriorityIntent.swift",
                "WorkoutGeneratorService+TrainingIntentBlueprint.swift",
                "WorkoutGeneratorService+ExerciseSelection.swift",
                "WorkoutAppearancePlanner.swift",
                "WorkoutGeneratorService+AppearancePlanning.swift",
                // Lifts the pain note names, offered as Leave out switches (NamedPainLiftTests).
                "WorkoutGeneratorService+NamedPainLifts.swift",
                "WorkoutGeneratorService+SetAccounting.swift",
                "WorkoutGeneratorService+MinimumDosePlanning.swift",
                "WorkoutGeneratorService+SubstitutionPlanning.swift",
                "WorkoutGeneratorService+AccessoryRelocation.swift",
                "WorkoutGeneratorService+WeekShape.swift",
                "WorkoutGeneratorService+CrossDayTriceps.swift",
                "WorkoutSetBudgetPolicy.swift",
                "WorkoutGeneratorService+FocusCoachingContext.swift",
                "WorkoutGeneratorService+ParsingValidation.swift",
                "WorkoutGeneratorService+FallbackCore.swift",
                "WorkoutGeneratorService+Requests.swift",
                // Presentation-side translation of validator findings into user-facing copy.
                // Foundation-only. It is here because its correctness is a BRANCH-ORDER
                // property: every rule matches on a raw-string substring, so a generic pattern
                // sitting ahead of a specific one silently shows confidently wrong advice
                // rather than degrading to the unclassified notice. That is only provable by
                // running the real validator strings through it.
                "WorkoutValidatorNotice.swift"
            ]
        ),
        .testTarget(
            name: "TransformGeneratorCoreTests",
            dependencies: ["Transform"],
            path: "Tests/TransformGeneratorCoreTests",
            resources: [
                .process("Fixtures")
            ]
        )
    ]
)
