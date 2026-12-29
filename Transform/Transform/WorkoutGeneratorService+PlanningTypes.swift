import Foundation

extension ClaudeService {
    struct TrainingIntentPlan {
        let splitRecommendation: String
        let weeklyTrainingDays: Int?
        let programmingNotes: [String]
        let priorities: [MusclePriorityIntent]
        let topLeverageChange: String
        let posturalFocus: String
        let injuryRiskFocus: String
        let calibration: ProgramCalibrationProfile
    }

    struct MusclePriorityIntent {
        let area: String
        let priorityLevel: String
        let rank: Int
        let rationale: String
        let weeklyDayTarget: Int
        let weeklyExerciseTarget: Int
        var weeklyDirectSetTarget: Double
        var weeklyStimulusTarget: Double
        let preferredStyles: [String]
        let preferredMovementPatterns: [String]
        let coverageKeywords: [String]
        let accessoryCatalog: [(name: String, target: String)]
        let volumeBias: String
        let directWorkBias: String
    }

    struct PriorityCoverage {
        let label: String
        let dayMatches: Int
        let meaningfulDayMatches: Int
        let exerciseMatches: Int
        let variationCount: Int
        let directSets: Double
        let weightedStimulus: Double
        let peakSessionFatigue: Int
    }

    struct WeeklyVariationBucket {
        let label: String
        let primaryAreas: Set<String>
    }

    struct WeeklyVariationViolation {
        let area: String
        let bucket: String
        let count: Int
        let cap: Int
    }

    struct ProgramCalibrationProfile: Equatable {
        let lowPerformanceDataQuality: Bool
        let poorNutritionAdherence: Bool
        let recoveryConstrained: Bool
        /// Structured recovery tier from dated sleep-log numbers (RecoveryState.swift).
        /// `recoveryConstrained` stays as the downstream convenience flag
        /// (true for .constrained and .restricted).
        let recoveryTier: RecoveryTier
        /// Inputs-and-rule audit line for the applied tier (dashboard + Generator Workshop).
        let recoveryAudit: String
        let recompositionGoal: Bool
        let weeklyVolumeScale: Double
        let reduceExerciseSlotComplexity: Bool
        let defaultSessionTimeCapMinutes: Int
        let sessionTimeCapsByStyle: [String: Int]
        let programmingNotes: [String]
        var goalPolicy: WorkoutGoalPolicy? = nil
    }

    /// What exercise SELECTION is allowed to know about a day.
    ///
    /// It carried `targetSessionMinutes` until the session clock stopped constraining the program.
    /// Nothing read it once the short-session scoring preference went, and a field nothing reads
    /// is a standing invitation to re-introduce the behaviour it used to drive.
    struct ExerciseSelectionContext {
        let calibration: ProgramCalibrationProfile
        let injuryRiskFocus: String
        let style: String
    }

    struct PriorityFocusProfile {
        let label: String
        let triggerKeywords: [String]
        let coverageKeywords: [String]
        let preferredStyles: [String]
        let accessoryCatalog: [(name: String, target: String)]
    }

    struct ExerciseMetadata {
        let canonicalName: String
        let primaryAreas: [String]
        let secondaryAreas: [String]
        let movementPattern: String
        let fatigueCost: Int
        let equipment: String
        let exerciseClass: String
        let systemicFatigue: Int
        let stabilityDemand: Int
        let shoulderRisk: Int
        let preferredContexts: [String]
        let avoidContexts: [String]

        init(
            canonicalName: String,
            primaryAreas: [String],
            secondaryAreas: [String],
            movementPattern: String,
            fatigueCost: Int,
            equipment: String = "Unknown",
            exerciseClass: String = "Accessory",
            systemicFatigue: Int? = nil,
            stabilityDemand: Int = 2,
            shoulderRisk: Int = 1,
            preferredContexts: [String] = [],
            avoidContexts: [String] = []
        ) {
            self.canonicalName = canonicalName
            self.primaryAreas = primaryAreas
            self.secondaryAreas = secondaryAreas
            self.movementPattern = movementPattern
            self.fatigueCost = fatigueCost
            self.equipment = equipment
            self.exerciseClass = exerciseClass
            self.systemicFatigue = systemicFatigue ?? fatigueCost
            self.stabilityDemand = stabilityDemand
            self.shoulderRisk = shoulderRisk
            self.preferredContexts = preferredContexts
            self.avoidContexts = avoidContexts
        }
    }

    enum FocusStimulusKind {
        case prime
        case secondary
        case support
        case none
    }

    struct FocusStimulusSummary {
        let matchedExercises: Int
        let primeExercises: Int
        let supportExercises: Int
        let qualityDirectSets: Double
        let firstMatchedKind: FocusStimulusKind
        let firstPrimeIndex: Int?
    }

    struct PreviousWeekDecodeResult {
        let days: [WorkoutDayResponse]
        let weekSummary: String?
        let warning: String?
    }

    struct AnalysisDecodeResult {
        let analysis: BodyAnalysisResult?
        let warning: String?
    }

    struct HypertrophyEvidenceProfile {
        let version: String
        let defaultTrainingDays: Int
        let allowedStyles: [String]
        let frequencyTargetsByPriority: [String: Int]
        let exerciseSlotTargetsByPriority: [String: Int]
        let directSetTargetsByPriority: [String: ClosedRange<Double>]
        let directSetTargetsByVolumeBias: [String: Double]
        let directWorkBiasAdjustments: [String: Double]
        let phasePrescriptionsByWeek: [Int: EvidencePhasePrescription]
        let restSecondsByRole: [String: Int]
        let sessionFatigueCapsByStyle: [String: Int]
        let maxSessionPriorityFatigue: Int
        let focusSessionDirectSetShareByPriority: [String: Double]
        let weightedStimulusBonusDirect: Double
        let weightedStimulusBonusIndirect: Double
    }

    struct EvidencePhasePrescription {
        let anchorSets: Int
        let secondarySets: Int
        let accessorySets: Int
        let coreSets: Int
        let anchorRepRange: String
        let secondaryRepRange: String
        let accessoryRepRange: String
        let coreRepRange: String
    }

    struct BlueprintPriorityAllocation: Equatable {
        let area: String
        let priorityLevel: String
        let rationale: String
        let targetFrequency: Int
        let targetExerciseSlots: Int
        let directSetTarget: Double
        let weightedStimulusTarget: Double
        let maxPerSessionDirectSets: Double
        let maxFocusSessionDirectSets: Double
        let preferredStyles: [String]
        let preferredMovementPatterns: [String]
        let volumeBias: String
        let directWorkBias: String
    }

    struct BlueprintDayPlan: Equatable {
        let dayIndex: Int
        let style: String
        let focusArea: String?
        let supportAreas: [String]
        let targetFatigueCap: Int
        let targetSessionMinutes: Int
        let targetPrioritySlots: Int
        let emphasisPatterns: [String]
        let isRestDay: Bool
    }

    struct ProgramBlueprint: Equatable {
        let evidenceVersion: String
        let splitRecommendation: String
        let weeklyTrainingDays: Int
        let priorityAllocations: [BlueprintPriorityAllocation]
        let dayPlans: [BlueprintDayPlan]
        let topLeverageChange: String
        let posturalFocus: String
        let injuryRiskFocus: String
        let programmingNotes: [String]
        let calibration: ProgramCalibrationProfile
        /// True once `deloadBlueprint` has cut the priority targets to the deload dose, so readers
        /// explain and grade a deliberately light week as one.
        var isDeloadDose: Bool = false
    }

    struct WeekStimulusReport {
        var entries: [WeekStimulusEntry] = []
        var directSets: [String: Double] = [:]
        var directSetsByDay: [String: [Int: Double]] = [:]
        var weightedStimulus: [String: Double] = [:]
        var exposureDays: [String: Set<Int>] = [:]
        var exerciseMatches: [String: Int] = [:]
        var exerciseKeys: [String: Set<String>] = [:]
        var exerciseNames: [String: Set<String>] = [:]
        var directExerciseNames: [String: Set<String>] = [:]
        var peakSessionFatigue: [String: Int] = [:]
        var dailyFatigue: [Int: Int] = [:]
    }

    struct WeekStimulusEntry {
        let dayNumber: Int
        let exercise: WorkoutExerciseResponse
    }

    struct StimulusCredit {
        let directSets: Double
        let weightedStimulus: Double

        static let none = StimulusCredit(directSets: 0, weightedStimulus: 0)
    }

    enum ProceduralExerciseRole: String {
        case anchor
        case secondary
        case accessory
        case core
    }

    struct PreSelectedExercise {
        let exerciseName: String
        let muscleTarget: String
        let movementPattern: String
        let role: ProceduralExerciseRole
        var prescribedSets: Int
        /// The rep range the app keeps for this lift; nil when the AI picks it
        /// (`lockingRepRanges`).
        var repRange: String? = nil
        /// What the lifter last did on this lift; nil for a new one.
        var lastResult: String? = nil
    }

    /// Deterministic double-progression verdict for one logged exercise, mirroring the
    /// ProgressionSuggestion banner. Built by `loggedLifts` and passed into validation so the
    /// validator can reject AI coaching cues that contradict the logged history.
    enum ProgressionVerdictKind: String, Equatable {
        case addLoad
        case addRepsInRange
        case holdBelowRange
        case holdForRecovery
        /// The load itself is wrong for the prescribed range — not a session to grind out.
        ///
        /// Until this existed the engine's whole vocabulary was add / hold / add-reps, so a
        /// lifter stuck under the rep floor was told to hold and build reps no matter how
        /// many times holding had already failed. "Try the same thing again" was the only
        /// sentence available, which is why a load that was simply too heavy could sit
        /// unchallenged for weeks.
        case reduceLoad
    }

    struct ExerciseProgressionVerdict {
        let canonicalKey: String
        let exerciseName: String
        let kind: ProgressionVerdictKind
        let weightLbs: Double
        /// The range this exercise was last actually TRAINED at, so the validator can see how
        /// far a new prescription moved. Rides on the verdict because verdicts already reach
        /// every validation path; a parallel argument would be a second thing to forget to pass.
        var previousRepRange: RepRange?
    }

    struct ExerciseHistoryContext {
        let painExercises: Set<String>
        let equipmentSkipExercises: Set<String>
        let priorMesocycleExercises: Set<String>
        /// How many earlier blocks precede the one being planned. Informational: it no longer
        /// drives selection (`recentBlockDaysByStyle` does), but it is pinned by tests.
        let mesocycleIndex: Int
        var preferredReplacements: [String: String] = [:]
        /// The lineups of the most recent earlier blocks, newest first (at most two), as canonical
        /// exercises per training style and per occurrence of that style in the week. Read by
        /// `blockRotationInput`: the newest block is the lineup to rebuild and swap from
        /// (`swapAccessoriesForNewBlock`), the one before only steers swap choices away from
        /// recently used exercises.
        var recentBlockDaysByStyle: [[String: [[BlockExercise]]]] = []
    }

    /// One exercise as it appeared in an earlier block's (or week's) lineup.
    struct BlockExercise: Equatable {
        let name: String
        let target: String
        var key: String { ExerciseWeightEntry.canonicalLookupKey(name) }
    }

    /// What `blockRotatedCatalog` needs for one training day.
    struct BlockRotationInput {
        /// The reference lineup in order: last block's day (week 1) or this block's previous
        /// week (weeks 2-4). Rebuilt from these names, not from the style catalogue, because a
        /// swap can bring in an exercise the catalogue does not hold.
        let lineup: [BlockExercise]
        /// Keys of `lineup`: last block's day in week 1, this block's previous week in weeks 2-4.
        var lastBlock: Set<String> { Set(lineup.map(\.key)) }
        /// The same day in the block before that.
        let blockBefore: Set<String>
        /// Every exercise in the last block, on any day. A movement another day trained last
        /// block is not "fresh" here: taking it would just move it between days.
        let lastBlockAnyDay: Set<String>
        /// Every exercise in the block before, on any day.
        let blockBeforeAnyDay: Set<String>
        let focusArea: String?
        /// Exercises the lifter chose himself (saved replacements); never retired.
        let protectedKeys: Set<String>
        /// True for week 1 of a block, where `lastBlock` is last block's day and 1-2 deliberate
        /// swaps are made. False for weeks 2-4, where `lastBlock` is this block's previous week
        /// and the lineup is simply held.
        let allowsSwaps: Bool
    }

    struct WeekDiffEntry: Identifiable {
        let id = UUID()
        let dayNumber: Int
        let dayName: String
        let kind: WeekDiffKind
        let exerciseName: String
        let detail: String
    }

    enum WeekDiffKind: String {
        case added = "Added"
        case removed = "Removed"
        case setsChanged = "Sets Changed"
        case repsChanged = "Reps Changed"
    }

}
