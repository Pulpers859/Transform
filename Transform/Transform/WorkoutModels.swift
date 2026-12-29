import SwiftUI
import SwiftData
import Foundation

// MARK: - Workout Program (weekly progressive container)

@Model
class WorkoutProgram {
    var id: UUID
    var createdDate: Date
    var programName: String = ""
    var programSummary: String = ""
    var splitType: String = ""
    var daysPerWeek: Int = 5
    var totalDays: Int = 7
    var focusAreas: String = ""
    var sourceAnalysisDate: Date?
    var programJSON: String = ""
    var currentWeek: Int = 1
    var maxWeeks: Int = 4
    var analysisJSON: String = ""
    var validatorWarnings: String = ""
    var lastGenerationBundle: String = ""
    var weekSummariesJSON: String = ""
    var isArchived: Bool = false

    @Relationship(deleteRule: .cascade, inverse: \WorkoutDay.program)
    var days: [WorkoutDay] = []

    init(
        programName: String,
        programSummary: String,
        splitType: String,
        daysPerWeek: Int,
        totalDays: Int = 7,
        focusAreas: String,
        sourceAnalysisDate: Date? = nil,
        programJSON: String = "",
        currentWeek: Int = 1,
        maxWeeks: Int = 4,
        analysisJSON: String = "",
        validatorWarnings: String = "",
        lastGenerationBundle: String = "",
        weekSummariesJSON: String = ""
    ) {
        self.id = UUID()
        self.createdDate = .now
        self.programName = programName
        self.programSummary = programSummary
        self.splitType = splitType
        self.daysPerWeek = daysPerWeek
        self.totalDays = totalDays
        self.focusAreas = focusAreas
        self.sourceAnalysisDate = sourceAnalysisDate
        self.programJSON = programJSON
        self.currentWeek = currentWeek
        self.maxWeeks = maxWeeks
        self.analysisJSON = analysisJSON
        self.validatorWarnings = validatorWarnings
        self.lastGenerationBundle = lastGenerationBundle
        self.weekSummariesJSON = weekSummariesJSON
    }

    func weekSummary(for week: Int) -> String? {
        guard let data = weekSummariesJSON.data(using: .utf8),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else {
            return nil
        }
        return map[String(week)]
    }

    func setWeekSummary(_ summary: String, for week: Int) {
        var map: [String: String] = [:]
        if let data = weekSummariesJSON.data(using: .utf8),
           let existing = try? JSONDecoder().decode([String: String].self, from: data) {
            map = existing
        }
        map[String(week)] = summary
        if let encoded = try? JSONEncoder().encode(map),
           let json = String(data: encoded, encoding: .utf8) {
            weekSummariesJSON = json
        }
    }

    var sortedDays: [WorkoutDay] {
        days.sorted { $0.dayNumber < $1.dayNumber }
    }

    var canGenerateNextWeek: Bool {
        currentWeek < maxWeeks
    }

    var latestWeekDays: [WorkoutDay] {
        sortedDays.filter { $0.weekNumber == currentWeek }
    }

    var hasCompletedExercises: Bool {
        days.contains { day in
            day.exercises.contains { $0.isCompleted }
        }
    }

    /// Whether this program holds athlete-authored history worth preserving when a new
    /// program replaces it.
    ///
    /// Regeneration archives a program that has history and DELETES one that does not
    /// (see `WorkoutView.generateFirstWeek`). That decision used `hasCompletedExercises`,
    /// which is only `isCompleted`, and that is narrower than the history the app keeps.
    ///
    /// Each clause is here because some real athlete action sets it and nothing else does:
    ///
    ///  * `completionStatusRaw` — `.substituted` is the one settling status that deliberately
    ///    does NOT set `isCompleted` (`ExerciseCompletionStatus.marksExerciseFinished` returns
    ///    false, because a substitution is work still to be performed), while
    ///    `WorkoutView.recurringSkipHistory` counts `.substituted` and feeds it into every later
    ///    generation prompt. A program whose only input was substitutions read as an empty shell.
    ///  * `sessionStartedAt` — set by `SessionLifecycle.noteSetLogged` on the FIRST logged set,
    ///    and by the manual "start session" tap. This is what covers partial logging:
    ///    `autoCompleteAfterFinalSet` only sets `isCompleted` when the LAST prescribed set is
    ///    logged, so an athlete who logged two sets of four and stopped left no other mark.
    ///  * `feedbackSubmittedAt` and `WorkoutDay.isCompleted` — a rated or closed session.
    ///
    /// Deliberately NOT `WorkoutExercise.weightLogs`. That relationship reads like the obvious
    /// signal and is always empty: `summaryEntryOrCreate` fetches `ExerciseWeightEntry` globally
    /// by `canonicalExerciseKey` and never sets the inverse, so the only assignment to
    /// `ExerciseWeightEntry.exercise` in the whole tree is `survivor.exercise = nil`. A first
    /// version of this property tested it, which was a guard no producer could reach.
    ///
    /// `ExercisePerformanceLog` is not consulted either, and cannot be: it carries no program or
    /// day relationship, only a `workoutDayNumber` that repeats across programs. Matching it by
    /// canonical key would protect a brand-new empty program because the same lift was logged
    /// months ago under a different one, and the delete branch would never fire again.
    ///
    /// Covered by `ProgramRetentionTests`.
    var hasAthleteHistory: Bool {
        days.contains { day in
            day.isCompleted
                || day.sessionStartedAt != nil
                || day.feedbackSubmittedAt != nil
                || day.exercises.contains { exercise in
                    exercise.isCompleted || !exercise.completionStatusRaw.isEmpty
                }
        }
    }

    /// The most recent block the lifter actually trained. A block that was generated and then
    /// rebuilt before any session is skipped, so generation and the workout card carry over the
    /// same ratings. Covered by `ProgramRetentionTests`.
    static func lastTrained(in programs: [WorkoutProgram]) -> WorkoutProgram? {
        programs.sorted { $0.createdDate > $1.createdDate }.first(where: \.hasAthleteHistory)
    }
}

/// Which week of the mesocycle is the deload — in ONE place.
///
/// This was previously an unwritten convention: the phase prescription table, the exercise-count
/// target, and the rest-day pattern each tested `weekNumber == 4` independently, and the training
/// card did not test the week at all. It searched the day name, the day notes, and the exercise
/// notes for the literal word "deload", which failed in both directions:
///
/// * A week-3 note reading "the deload doesn't come until next week" flipped EVERY card on the
///   app's designated peak-stress day into "keep load light", discarding the real progression
///   banner on the hardest session of the block.
/// * A genuine week-4 note usually does not contain the word at all, because the prompt tells
///   the model not to repeat deload language in every note — so the deload week showed ordinary
///   "add load" coaching.
///
/// The phase is a structural fact about the program, not something to infer from prose.
enum MesocyclePhase {
    /// The week the generator programs as the deload: reduced sets, one fewer exercise, higher
    /// target RIR. Kept as a constant so the planner and the training card cannot drift apart.
    static let deloadWeek = 4

    static func isDeloadWeek(_ weekNumber: Int) -> Bool {
        weekNumber == deloadWeek
    }

    /// The week a program day falls in; the same arithmetic as `WorkoutDay.weekNumber`.
    static func weekNumber(forDayNumber dayNumber: Int) -> Int {
        ((dayNumber - 1) / 7) + 1
    }

    /// Whether a logged session was trained on a deload-week day, from
    /// `ExercisePerformanceLog.workoutDayNumber`. 0 is "not recorded" (legacy) and never counts.
    /// Pinned by DeloadReferenceTests.
    static func isDeloadSession(workoutDayNumber: Int) -> Bool {
        workoutDayNumber > 0 && isDeloadWeek(weekNumber(forDayNumber: workoutDayNumber))
    }

    /// The sessions that may serve as "what was lifted last time" for progression.
    ///
    /// A deload session is deliberately lighter and easier, so it says nothing about what the
    /// lifter can do. Owner, 2026-11-20: after finishing the week-4 deload, the new block's
    /// week 1 suggested weights and reps from the deload. So deload sessions are left out
    /// whenever at least one usable (`isUsable`) non-deload session remains; when none does
    /// (the exercise was only ever trained in a deload week) they are kept, because a light
    /// number is better than none. Order is preserved. Pinned by DeloadReferenceTests.
    /// Known gap (reasoned, not covered by a test): the full-week session is preferred however
    /// old it is, so an exercise trained only in the deload week of a block is graded from its
    /// last full-week session in an earlier block, and the card's 8-week "returning" hold reads
    /// the summary's date, which is the deload's.
    static func excludingDeloadSessions<T>(
        _ sessions: [T],
        workoutDayNumber: (T) -> Int,
        isUsable: (T) -> Bool
    ) -> [T] {
        let hasUsableFullWeek = sessions.contains {
            // Day check first: `isUsable` may decode stored sets.
            !isDeloadSession(workoutDayNumber: workoutDayNumber($0)) && isUsable($0)
        }
        guard hasUsableFullWeek else { return sessions }
        return sessions.filter { !isDeloadSession(workoutDayNumber: workoutDayNumber($0)) }
    }
}

// MARK: - Workout Day

@Model
class WorkoutDay {
    var dayNumber: Int = 1
    var dayName: String = ""
    var muscleGroups: String = ""
    var isRestDay: Bool = false
    var notes: String = ""
    var isCompleted: Bool = false
    var feedbackSubmittedAt: Date?
    var sessionEffort: Int = 0
    var stimulusQuality: Int = 0
    var jointPain: Int = 0
    var performanceRatingRaw: String = ""
    var sessionFeedbackNotes: String = ""
    var sessionStartedAt: Date?
    var sessionEndedAt: Date?
    /// The session clock has been deliberately closed — every exercise resolved, or an
    /// explicit "Finish" tap. Separates a real end time from the provisional stamp that
    /// set-logging keeps pushing forward, so re-opening feedback an hour later can't
    /// inflate the recorded session. Defaults false, which is correct for every day
    /// written before this field existed (lightweight migration).
    var isSessionClosed: Bool = false

    @Relationship(deleteRule: .cascade, inverse: \WorkoutExercise.day)
    var exercises: [WorkoutExercise] = []

    var program: WorkoutProgram?

    init(
        dayNumber: Int,
        dayName: String,
        muscleGroups: String,
        isRestDay: Bool = false,
        notes: String = ""
    ) {
        self.dayNumber = dayNumber
        self.dayName = dayName
        self.muscleGroups = muscleGroups
        self.isRestDay = isRestDay
        self.notes = notes
        self.isCompleted = false
    }

    var sortedExercises: [WorkoutExercise] {
        exercises.sorted { $0.order < $1.order }
    }

    /// Replaced originals are preserved history segments, not extra planned slots.
    var activeExercises: [WorkoutExercise] {
        sortedExercises.filter { $0.replacementName.isEmpty }
    }

    var weekNumber: Int {
        MesocyclePhase.weekNumber(forDayNumber: dayNumber)
    }

    var isDeloadWeek: Bool {
        MesocyclePhase.isDeloadWeek(weekNumber)
    }

    /// The calendar dates this day's logged work can carry, most authoritative first.
    ///
    /// A set log is stamped with the wall-clock moment it was entered, but a card needs the
    /// sets belonging to THIS session. For a session being trained now that is today, which is
    /// why reading "today" worked for as long as anyone only ever looked at the day they were
    /// training. For a session trained last week it is that week's date, and asking for today
    /// there is why a finished day reported nothing logged while its sets sat in the database.
    ///
    /// Both stamps are offered, end first, because a session that runs past midnight ends on a
    /// different calendar day than it started and its later sets carry the later date.
    /// Empty for a day that was never opened — callers fall back to the date they were given.
    var sessionCalendarDates: [Date] {
        [sessionEndedAt, sessionStartedAt].compactMap { $0 }
    }

    var performanceRating: WorkoutPerformanceRating? {
        get { WorkoutPerformanceRating(rawValue: performanceRatingRaw) }
        set { performanceRatingRaw = newValue?.rawValue ?? "" }
    }

    var hasSessionFeedback: Bool {
        feedbackSubmittedAt != nil
    }

    /// This day's session rating in the form `WorkoutEffortGovernance` reads, or nil when the
    /// session was never rated (its fields are then zeroed defaults, not ratings).
    var ratedSessionFeedback: (week: Int, dayNumber: Int, feedback: WorkoutSessionFeedbackSnapshot)? {
        guard hasSessionFeedback else { return nil }
        return (weekNumber, dayNumber, WorkoutSessionFeedbackSnapshot(
            effort: sessionEffort,
            stimulus: stimulusQuality,
            jointPain: jointPain,
            performanceRawValue: performanceRatingRaw
        ))
    }

    /// Elapsed training time from the auto-tracked stamps: first logged set (minus the
    /// warm-up lead) → the moment the session was finished. nil until both exist and are
    /// ordered, so callers can fall back to a manual estimate rather than show "0 min".
    ///
    /// Rounds to nearest rather than truncating — a 22:50 session reading "22 min" looks
    /// like an off-by-one against the two clock times shown right above it.
    var sessionDurationMinutes: Int? {
        guard let start = sessionStartedAt, let end = sessionEndedAt, end > start else { return nil }
        return max(1, Int((end.timeIntervalSince(start) / 60).rounded()))
    }

    /// Every exercise has been completed, modified, or explicitly skipped. Empty days
    /// (rest days) are never auto-finished — `allSatisfy` on an empty collection is true,
    /// which would silently tick them off.
    var allExercisesResolved: Bool {
        !exercises.isEmpty && exercises.allSatisfy(\.isResolved)
    }

    /// A session is underway: the clock is running, not closed, and the day is not
    /// finished. Drives the live timing badge and its "Finish" escape hatch.
    var isSessionInProgress: Bool {
        sessionStartedAt != nil && !isCompleted && !isSessionClosed
    }

    /// There is a session worth reviewing — finished, closed early, or already rated. The
    /// feedback card keys off this rather than `isCompleted` alone so a day cut short for
    /// time is still reachable instead of stranding the ratings behind a day that will
    /// never be ticked complete.
    var hasReviewableSession: Bool {
        isCompleted || isSessionClosed || hasSessionFeedback
    }
}

enum WorkoutPerformanceRating: String, CaseIterable, Identifiable {
    case better = "Better"
    case same = "Same"
    case worse = "Worse"

    var id: String { rawValue }
}

enum ExerciseCompletionStatus: String, CaseIterable, Identifiable {
    case completed = "Completed"
    case completedModified = "Completed (modified)"
    case skippedTime = "Skipped — ran out of time"
    case skippedEquipment = "Skipped — equipment unavailable"
    case skippedPain = "Skipped — pain/discomfort"
    case substituted = "Substituted"

    var id: String { rawValue }

    /// Only actual skips belong in the Skip menu. Legacy substitution/modified values
    /// remain decodable; a status alone cannot identify or log a replacement exercise.
    static let skipChoices: [Self] = [.skippedTime, .skippedEquipment, .skippedPain]

    var skipEffect: String {
        switch self {
        case .skippedTime:
            return "Counts as missed today. Future sets and exercises don't change."
        case .skippedEquipment:
            return "Frequent equipment skips make future plans use it less."
        case .skippedPain:
            return "Records pain today. It stays out of new weeks until you mark it resolved; current workouts don't change. Tap Clear on this card to undo."
        default:
            return ""
        }
    }

    /// Whether choosing this status settles the exercise for today.
    ///
    /// Skips already did this; `.completed` and `.completedModified` did NOT, so picking
    /// "Completed" from the status menu left `isCompleted` false — the stored status said
    /// finished while the derived state said not started, and the day would not close.
    /// `.substituted` is deliberately absent: a substitution is work still to be performed.
    var marksExerciseFinished: Bool {
        switch self {
        case .completed, .completedModified, .skippedTime, .skippedEquipment, .skippedPain:
            return true
        case .substituted:
            return false
        }
    }

    var isSkipped: Bool {
        switch self {
        case .skippedTime, .skippedEquipment, .skippedPain: return true
        default: return false
        }
    }

    var shortLabel: String {
        switch self {
        case .completed: return "Done"
        case .completedModified: return "Modified"
        case .skippedTime: return "Skipped — No Time"
        case .skippedEquipment: return "Skipped — No Equip"
        case .skippedPain: return "Skipped — Pain"
        case .substituted: return "Substituted"
        }
    }

    /// Plain reason phrase used in longitudinal skip-history summaries fed to the generator.
    var historyReason: String {
        switch self {
        case .completed: return "completed"
        case .completedModified: return "modified"
        case .skippedTime: return "ran out of time"
        case .skippedEquipment: return "equipment unavailable"
        case .skippedPain: return "pain/discomfort"
        case .substituted: return "substituted"
        }
    }
}

// MARK: - Workout Exercise

/// Provenance of a single exercise's coaching note.
///
/// Program-level source labelling (`GeneratedContentSource`) answers "did the AI build this
/// week?". It cannot answer "did the AI write THIS cue?", because sanitization silently
/// substitutes a procedural cue whenever the model returns an unusable note for one
/// exercise. That mixed case is the one worth recording.
///
/// Raw values are persisted, so they are frozen — add cases, never rename these.
enum CoachingSource: String, Codable, CaseIterable {
    /// Written by the model and kept as-is.
    case aiCoach = "ai"
    /// Built by the deterministic generator for a procedurally-generated day.
    case procedural = "procedural"
    /// The day came from the model, but this exercise's note was unusable and was replaced
    /// with a procedural cue. The case the program-level label gets wrong.
    case substituted = "substituted"

    /// Shown only inside the per-exercise Details disclosure — never on the card face.
    var detailLabel: String {
        switch self {
        case .aiCoach: return "Written by AI Coach"
        case .procedural: return "Built by the training engine"
        case .substituted: return "Training-engine cue (AI note unusable)"
        }
    }
}

@Model
class WorkoutExercise {
    var order: Int = 0
    var exerciseName: String = ""
    var sets: Int = 0
    var reps: String = ""
    var tempo: String = ""
    var restSeconds: Int = 90
    var notes: String = ""
    var muscleTarget: String = ""
    var isCompleted: Bool = false
    var completionStatusRaw: String = ""
    /// A review changes the active restriction, never the historical pain disposition.
    /// Empty is an unreviewed legacy/new pain report; a new pain report resets it.
    var painReviewRaw: String = ""
    /// A replaced card remains a historical segment with its original name and logs.
    var replacementName: String = ""
    /// Explicit preference only; an incidental same-day swap never fills this field.
    var preferredReplacementName: String = ""
    /// Structured target reps-in-reserve from generation. Optional (lightweight
    /// migration): nil for programs generated before the field existed — display
    /// falls back to parsing the coaching note prose.
    var targetRIR: Int?
    /// Where this exercise's coaching note actually came from. Empty means unknown, which
    /// is correct for every exercise written before this field existed (lightweight
    /// migration) and is rendered as nothing at all.
    ///
    /// Program-level provenance already exists as a `[AI Coach]` / `[Recovery Engine]`
    /// prefix on `programSummary`, but it lies at the exercise level: when the model returns
    /// an unusable note for ONE exercise, sanitization substitutes a procedural cue and the
    /// program still reads `[AI Coach]`. This field closes that gap so a mixed day is
    /// auditable per card.
    ///
    /// Deliberately NOT surfaced on the day screen. A "fallback" badge over a workout is an
    /// apology label — it makes the day uglier without making it better, and the honest fix
    /// is cue quality, not disclosure. Provenance lives in the data, in the per-exercise
    /// Details disclosure, and in the generator Lab.
    var coachingSourceRaw: String = ""

    @Relationship(deleteRule: .nullify, inverse: \ExerciseWeightEntry.exercise)
    var weightLogs: [ExerciseWeightEntry] = []

    var day: WorkoutDay?

    init(
        order: Int,
        exerciseName: String,
        sets: Int,
        reps: String,
        tempo: String = "",
        restSeconds: Int = 90,
        notes: String = "",
        muscleTarget: String = "",
        targetRIR: Int? = nil,
        coachingSource: CoachingSource? = nil
    ) {
        self.order = order
        self.exerciseName = exerciseName
        self.sets = sets
        self.reps = reps
        self.tempo = tempo
        self.restSeconds = restSeconds
        self.notes = notes
        self.muscleTarget = muscleTarget
        self.targetRIR = targetRIR
        self.coachingSourceRaw = coachingSource?.rawValue ?? ""
        self.isCompleted = false
    }

    var completionStatus: ExerciseCompletionStatus? {
        get { ExerciseCompletionStatus(rawValue: completionStatusRaw) }
        set { completionStatusRaw = newValue?.rawValue ?? "" }
    }

    var coachingSource: CoachingSource? {
        get { CoachingSource(rawValue: coachingSourceRaw) }
        set { coachingSourceRaw = newValue?.rawValue ?? "" }
    }

    /// Whether this exercise still needs a decision from the athlete. "Resolved" is a
    /// wider idea than "completed": a lift that was skipped for time, equipment, or pain
    /// is finished business for today even though no work was done. Day completion is
    /// derived from this, not from `isCompleted` alone, so running out of time closes the
    /// session instead of leaving it open forever.
    ///
    /// Skips already set `isCompleted = true` at the call site; the status check keeps the
    /// definition honest if that ever changes.
    var isResolved: Bool {
        !replacementName.isEmpty || isCompleted || (completionStatus?.isSkipped ?? false)
    }

    /// Whether work actually happened here, as distinct from `isResolved` / `isCompleted`,
    /// which only mean the athlete has finished deciding about it.
    ///
    /// Every skip sets `isCompleted = true` so the day can close (see `SessionLifecycle`), so
    /// `isCompleted` answers "is this settled?", never "was this trained?". Any UI that
    /// congratulates the athlete has to ask the second question: a session where three lifts
    /// were abandoned for pain is fully resolved and was not a complete workout.
    var wasPerformed: Bool {
        isCompleted && !(completionStatus?.isSkipped ?? false)
    }
}

// MARK: - Load outlier rule

/// A lone load far above the session's robust centre: the progression filter's outlier test
/// (`WorkingSetAnalysis.analyze`), shared with the record-set rule (`ExerciseBestRule.recordTop`).
/// Requires >= 3 sets to establish a centre. Uses the MAD-based spread when it has signal,
/// otherwise a relative gap so an even split like 90/90/180/90 (MAD = 0) still flags 180. A load
/// is not an outlier when another set used (about) the same weight. Arithmetic unchanged from
/// `analyze` (moved 2026-11-24).
nonisolated enum LoadOutlierRule {
    /// `valid`: sets with weight >= 0 and reps > 0. Returns a test for one load.
    static func detector(for valid: [SetLogEntry]) -> (Double) -> Bool {
        let weights = valid.map(\.weightLbs).sorted()
        let median = medianOfSorted(weights)
        let mad = medianOfSorted(weights.map { abs($0 - median) }.sorted())
        let anomalyGap = max(mad * 3.0, median * 0.4)
        let count = valid.count
        return { w in
            let corroborated = valid.filter { abs($0.weightLbs - w) <= max(0.5, w * 0.02) }.count > 1
            return count >= 3 && w > median && (w - median) > anomalyGap && !corroborated
        }
    }

    private static func medianOfSorted(_ sorted: [Double]) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let n = sorted.count
        if n % 2 == 1 { return sorted[n / 2] }
        return (sorted[n / 2 - 1] + sorted[n / 2]) / 2.0
    }
}

// MARK: - Best record rule

/// One candidate for an exercise's best: a session's summary top, or a legacy summary record
/// that has no performance-log row behind it.
nonisolated struct ExerciseBestCandidate: Equatable {
    var date: Date
    var weightLbs: Double
    var reps: Int?
    var notes: String = ""
}

/// Which record is an exercise's best, and how one session's correction changes it. Pinned by
/// BestRecordRuleTests.
///
/// The ordering every path that writes a best uses (council review 2026-11-23, follow-up
/// 2026-11-24): heavier wins; at equal load more reps wins (the only way a bodyweight best,
/// always 0 lb, can improve); on a full tie the record set FIRST stays. Callers:
/// `ExerciseWeightEntry.applyLog`, the card and bulk-sheet revision
/// (`SetLoggingService.reviseBestIfThisSessionSetIt`), the history screen's rebuild, the day
/// reset (`SessionLifecycle`), duplicate-summary merging (`ExerciseWeightStore`) and backup merge
/// (`ExerciseWeightSnapshot.merge`). Several of those used to break equal-load ties by date
/// alone, so BW x 12 could replace BW x 20 and the next ordinary session announce a false best.
nonisolated enum ExerciseBestRule {
    static func isBetter(_ a: ExerciseBestCandidate, than b: ExerciseBestCandidate) -> Bool {
        if a.weightLbs > b.weightLbs + 0.001 { return true }
        if a.weightLbs < b.weightLbs - 0.001 { return false }
        let aReps = a.reps ?? 0, bReps = b.reps ?? 0
        if aReps != bReps { return aReps > bReps }
        // A full tie keeps the record where it was FIRST set (data review 2026-11-24). Letting
        // the newer tie win moved the best's date onto a session row, and a later correction of
        // that session then rebuilt the best from rows only, losing an older best with no row.
        return a.date < b.date
    }

    /// A session's record set: its HEAVIEST set (most reps among equals), from the sets as
    /// lifted. Exercise-evidence consult 2026-11-24, pick (a): records come from the raw sets,
    /// not the outlier-filtered progression top. That filter (`WorkingSetAnalysis.analyze`,
    /// lone load more than 40% over the median) flags a real 100x3 top set followed by 70x10
    /// back-offs, and the estimated-max top ranks 195x10 over 200x6; either way a real record was
    /// taken back seconds after its banner. The one exclusion kept is a likely typo: with 3 or
    /// more sets, a lone load (no other set within 2%) at 2x the session median or more AND at
    /// least `typoMinimumExcessLbs` over it (250 among 25s, 180 among 90s, 25 among 2.5s); the
    /// excess rule (round 3) keeps one ordinary light-dumbbell step, 5 -> 10 lb, a real record.
    /// The 20 lb figure is the consult's heuristic, not evidence. Pinned by BestRecordRuleTests.
    static let typoMinimumExcessLbs = 20.0

    static func recordTop(from sets: [SetLogEntry]) -> (weightLbs: Double, reps: Int?)? {
        let valid = sets.filter { $0.weightLbs >= 0 && $0.repsCompleted > 0 }
        guard !valid.isEmpty else { return nil }
        let weights = valid.map(\.weightLbs).sorted()
        let median = weights.count % 2 == 1
            ? weights[weights.count / 2]
            : (weights[weights.count / 2 - 1] + weights[weights.count / 2]) / 2
        // Both rules must agree (data review; consult approved 2026-11-24): the progression
        // filter must also call the set an outlier. Without that, a ramp to one heavy top set
        // (45, 85, 185) showed 185 as "Last" but never counted it as a best.
        let isProgressionOutlier = LoadOutlierRule.detector(for: valid)
        func isLikelyTypo(_ set: SetLogEntry) -> Bool {
            guard valid.count >= 3, median > 0, set.weightLbs >= median * 2,
                  set.weightLbs - median >= typoMinimumExcessLbs,
                  isProgressionOutlier(set.weightLbs) else { return false }
            let repeated = valid.contains { $0.id != set.id && abs($0.weightLbs - set.weightLbs) <= max(0.5, set.weightLbs * 0.02) }
            return !repeated
        }
        let kept = valid.filter { !isLikelyTypo($0) }
        guard let top = kept.max(by: { ($0.weightLbs, $0.repsCompleted) < ($1.weightLbs, $1.repsCompleted) }) else { return nil }
        return (top.weightLbs, top.repsCompleted)
    }

    static func best(of candidates: [ExerciseBestCandidate]) -> ExerciseBestCandidate? {
        candidates.reduce(nil) { best, candidate in
            guard let best else { return candidate }
            return isBetter(candidate, than: best) ? candidate : best
        }
    }

    /// The best after ONE session's sets were corrected (`revisedSession`) or stopped counting
    /// (`revisedSession` nil).
    ///
    /// The card's path used to only ever raise the best, so a typo (250 typed for 25) became a
    /// permanent best that the very warning on the card told the lifter to fix. Now, when the
    /// stored best was set by this session (its date is the session's stamp before this write,
    /// `sessionPreviousDate`), it is rebuilt from this session as corrected plus every other
    /// session. A best set by anything else, including a legacy summary with no log row behind
    /// it, is never lowered here: it can only be beaten.
    ///
    /// Known limit: a legacy best with no log row that this session overtook was overwritten
    /// when it was overtaken, so it cannot come back if this session is then corrected below it.
    static func revisedBest(
        storedBest: ExerciseBestCandidate?,
        sessionPreviousDate: Date,
        revisedSession: ExerciseBestCandidate?,
        otherSessions: [ExerciseBestCandidate]
    ) -> ExerciseBestCandidate? {
        guard let storedBest, storedBest.date == sessionPreviousDate else {
            return best(of: [storedBest, revisedSession].compactMap { $0 })
        }
        return best(of: otherSessions + [revisedSession].compactMap { $0 })
    }
}

// MARK: - Logged Exercise Weight (for progression tracking)

@Model
class ExerciseWeightEntry {
    var loggedAt: Date
    var exerciseName: String = ""
    var normalizedExerciseName: String = ""
    var canonicalExerciseKey: String = ""
    var weightLbs: Double = 0
    var repsCompleted: Int?
    var notes: String = ""
    var bestWeightLbs: Double = 0
    var bestLoggedAt: Date?
    var bestRepsCompleted: Int?
    var bestNotes: String = ""
    /// Bar weight added by `BarWeightCorrection`; 0 when never corrected. Additive lightweight
    /// migration: a new column with a default, no stored row is read or rewritten.
    var addedBarLbs: Double = 0

    // Legacy relationship retained for schema compatibility. Weight summaries are
    // now resolved globally by canonical exercise key instead of belonging to a
    // single workout instance.
    var exercise: WorkoutExercise?

    init(
        loggedAt: Date = .now,
        exerciseName: String,
        weightLbs: Double,
        repsCompleted: Int? = nil,
        notes: String = ""
    ) {
        self.loggedAt = loggedAt
        self.exerciseName = exerciseName
        self.normalizedExerciseName = ExerciseWeightEntry.normalize(exerciseName)
        self.canonicalExerciseKey = ExerciseWeightEntry.canonicalLookupKey(exerciseName)
        self.weightLbs = weightLbs
        self.repsCompleted = repsCompleted
        self.notes = notes
        self.bestWeightLbs = weightLbs
        self.bestLoggedAt = loggedAt
        self.bestRepsCompleted = repsCompleted
        self.bestNotes = notes
    }

    /// The stored best as a rule candidate; nil when there is no best date.
    var bestCandidate: ExerciseBestCandidate? {
        bestLoggedAt.map { ExerciseBestCandidate(date: $0, weightLbs: bestWeightLbs, reps: bestRepsCompleted, notes: bestNotes) }
    }

    /// Writes `candidate` as the best (nil clears it, which `hasBestRecord` then reports).
    func setBest(_ candidate: ExerciseBestCandidate?) {
        bestWeightLbs = candidate?.weightLbs ?? 0
        bestLoggedAt = candidate?.date
        bestRepsCompleted = candidate?.reps
        bestNotes = candidate?.notes ?? ""
    }

    var hasBestRecord: Bool {
        // Rep-only records count: a bodyweight exercise's best lives in its reps
        // (weight 0 = bodyweight, not "no data").
        bestWeightLbs > 0 || (bestRepsCompleted ?? 0) > 0
    }

    /// `record`: the session's record set (`ExerciseBestRule.recordTop`) when it differs from the
    /// working-set top passed as `weightLbs`/`repsCompleted`. The best is raised by the record
    /// and "Last" keeps the working-set top (auditor round 3: raising the best by one reading and
    /// rebuilding it by the other fired a "New best" and then withdrew it). Nil: one reading.
    func applyLog(
        loggedAt: Date,
        exerciseName: String,
        weightLbs: Double,
        repsCompleted: Int?,
        notes: String,
        record: (weightLbs: Double, reps: Int?)? = nil
    ) {
        self.exerciseName = exerciseName
        self.normalizedExerciseName = ExerciseWeightEntry.normalize(exerciseName)
        self.canonicalExerciseKey = ExerciseWeightEntry.canonicalLookupKey(exerciseName)
        // "Last" follows the newest session only (data review 2026-11-24): correcting a set in a
        // session three weeks old used to make that session "Last" while newer ones existed.
        if loggedAt >= self.loggedAt {
            self.loggedAt = loggedAt
            self.weightLbs = weightLbs
            self.repsCompleted = repsCompleted
            self.notes = notes
        }

        // At equal load, more reps is the better record (this is also how a bodyweight best,
        // always weight 0, can improve at all); a full tie keeps the record where it was first
        // set. The ordering lives in `ExerciseBestRule` (BestRecordRuleTests).
        let bestWeight = record?.weightLbs ?? weightLbs
        let bestReps = record.map { $0.reps } ?? repsCompleted
        let shouldReplaceBest = !hasBestRecord || ExerciseBestRule.isBetter(
            ExerciseBestCandidate(date: loggedAt, weightLbs: bestWeight, reps: bestReps),
            than: ExerciseBestCandidate(date: bestLoggedAt ?? .distantPast, weightLbs: bestWeightLbs, reps: bestRepsCompleted)
        )

        if shouldReplaceBest {
            bestWeightLbs = bestWeight
            bestLoggedAt = loggedAt
            bestRepsCompleted = bestReps
            bestNotes = notes
        }
    }

    static func normalize(_ exerciseName: String) -> String {
        exerciseName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
    }

    static func canonicalLookupKey(_ exerciseName: String) -> String {
        let lowered = exerciseName
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()

        let normalizedCharacters = lowered.map { character -> Character in
            if character.isLetter || character.isNumber || character.isWhitespace {
                return character
            }
            return " "
        }

        let stopWords: Set<String> = [
            "the", "a", "an", "and", "or", "with", "for", "to",
            "week", "day", "set", "sets", "rep", "reps", "rir", "rpe"
        ]

        let normalizedText = String(normalizedCharacters)
        let tokens = normalizedText
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .map(String.init)
            .map { token in
                return stemForCanonicalKey(token)
            }
            .filter { token in
                !token.isEmpty && !stopWords.contains(token)
            }

        if tokens.isEmpty {
            return normalize(exerciseName)
        }

        return tokens.sorted().joined(separator: " ")
    }

    private static func stemForCanonicalKey(_ token: String) -> String {
        let stemmed = pluralStemForCanonicalKey(token)
        // Words whose singular ends in 'e' (raise, lunge, bridge, squeeze) only converge
        // with their plural if the trailing 'e' is dropped too: the -es rule turns
        // "raises" into "rais" while the untouched singular stays "raise", silently
        // splitting the weight history for that movement. Applied identically on every
        // write and read; the startup normalizers re-derive stored keys from names.
        if stemmed.count > 3 && stemmed.hasSuffix("e") {
            return String(stemmed.dropLast())
        }
        return stemmed
    }

    private static func pluralStemForCanonicalKey(_ token: String) -> String {
        guard token.count > 3 else { return token }
        if token.hasSuffix("sses") { return String(token.dropLast(2)) }
        if token.hasSuffix("ches") || token.hasSuffix("shes") || token.hasSuffix("xes") || token.hasSuffix("zes") {
            return String(token.dropLast(2))
        }
        if token.hasSuffix("ies") && token.count > 4 {
            return String(token.dropLast(3)) + "y"
        }
        if token.hasSuffix("es") && token.count > 4 {
            let beforeEs = token[token.index(token.endIndex, offsetBy: -3)]
            if "aeiou".contains(beforeEs) { return String(token.dropLast(1)) }
            return String(token.dropLast(2))
        }
        if token.hasSuffix("ss") { return token }
        if token.hasSuffix("s") { return String(token.dropLast()) }
        return token
    }
}

nonisolated struct SetLogEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var setNumber: Int
    var weightLbs: Double
    var repsCompleted: Int
    var notes: String = ""
    /// Optional reps-in-reserve captured after the set. This is intentionally optional so
    /// older JSON logs remain valid and legacy sessions never acquire invented effort data.
    var rir: Double? = nil
    /// Help from an assistance machine, in lb (more = easier), for a set done ASSISTED.
    /// `weightLbs` is 0 on such a set: no load was added to the body. Nil on every other
    /// set, including every set logged before this existed: older JSON has no key and
    /// decodes as nil, and a bodyweight set stays a plain bodyweight set
    /// (`AssistedProgression`, owner decision 2026-11-19: past BW logs are left as they are).
    var assistLbs: Double? = nil
}

/// User-facing load label. Bodyweight-equivalent loads render as "BW", not a number:
/// true 0-load sets AND the legacy "1 lb" stand-ins recorded before the logger allowed
/// bodyweight. This is the SAME reinterpretation the progression engine applies
/// (`WorkoutProgressionEngine.isBodyweightEquivalent`), so a card can never show "1 lb"
/// in its Last/Best history while the progression cue right below it says "at bodyweight".
/// Real added load on a bodyweight movement (e.g. a +25 lb weighted pull-up) shows its
/// actual value. Declared like `formatWeight(_:)` (same isolation) since it wraps it.
func formatLoad(_ weightLbs: Double) -> String {
    WorkoutProgressionEngine.isBodyweightEquivalent(weightLbs) ? "BW" : "\(formatWeight(weightLbs)) lb"
}

/// One logged set's load as shown anywhere a set is listed: "40 lb assist" for a set done on
/// an assistance machine (`SetLogEntry.assistLbs`), otherwise `formatLoad` ("BW" or "135 lb").
/// Every list of sets uses this, so an assisted set can never read as plain bodyweight.
func formatSetLoad(_ set: SetLogEntry) -> String {
    if let assist = set.assistLbs { return "\(formatWeight(assist)) lb assist" }
    return formatLoad(set.weightLbs)
}

/// Grammatical set count so prescriptions and cues read "1 set" / "2 sets", never "1 sets".
func setsLabel(_ count: Int) -> String {
    "\(count) set\(count == 1 ? "" : "s")"
}

@Model
class ExercisePerformanceLog {
    var loggedAt: Date
    var exerciseName: String = ""
    var normalizedExerciseName: String = ""
    var canonicalExerciseKey: String = ""
    var weightLbs: Double = 0
    var repsCompleted: Int?
    var notes: String = ""
    var muscleTarget: String = ""
    var setLogsJSON: String = ""
    /// The program day this session belongs to (`WorkoutDay.dayNumber`). Scopes the live
    /// "today's session" to the day actually being trained so a same-named exercise on a
    /// different day — or stray same-day data — can't show up as this card's progress.
    /// Defaults to 0 (lightweight migration); 0 means "unscoped / legacy", which never
    /// matches a real day (day numbers start at 1). Cross-session history keys off the
    /// exercise name, not this field, so progression continuity is unaffected.
    var workoutDayNumber: Int = 0
    /// What the program ASKED FOR on the day this session was trained.
    ///
    /// Nothing recorded the prescription, so afterwards a finished session and one cut short
    /// were indistinguishable — "2 of 2, done" and "2 of 3, stopped early" are the same two
    /// rows — and every past session was graded against whatever rep range the CURRENT
    /// program happens to prescribe, so changing a range silently re-scored work already
    /// done. Neither question is answerable from weights and reps alone; the prescription
    /// has to be written down beside them.
    ///
    /// The defaults mean "not recorded" (logged before this existed), NEVER a real
    /// prescription. Read them through `recordedPrescribedSets` / `recordedRepRange`, which
    /// return nil rather than letting 0 be mistaken for "zero sets prescribed" — a reader
    /// that compares against a bare 0 would call every legacy session complete.
    ///
    /// Additive lightweight migration, exactly like `workoutDayNumber` above: new columns
    /// with defaults. No stored row is read, rewritten, or reinterpreted.
    var prescribedSets: Int = 0
    var prescribedReps: String = ""
    /// The reps-in-reserve target the session was prescribed; -1 when not recorded (logged
    /// before this existed, or the exercise had no target). Recorded so effort can be judged
    /// against what was ASKED: logging the prescribed RIR 1 used to read as "repeated low RIR".
    /// Same additive lightweight migration as the two fields above. Read it through
    /// `recordedTargetRIR`.
    var prescribedTargetRIR: Int = -1
    /// Warm-up sets, kept apart from `setLogsJSON` on purpose (review of 2026-11-21).
    ///
    /// Every reader of a session's work (set counts, completion, progression, stall and
    /// effort checks, the Last/Best summary, history, generation input) reads
    /// `setLogsJSON`. A warm-up logged there would count as a working set: the card would tick
    /// itself done a set early and a light ramp set could be graded as a failed working set.
    /// Keeping warm-ups in their own column means none of those readers can see them, so none
    /// of them needed changing. Same additive lightweight migration as the fields above;
    /// "" means none. Carried in backups by `ExercisePerformanceLogSnapshot.warmupSetsJSON`.
    var warmupSetsJSON: String = ""
    /// Bar weight added by `BarWeightCorrection` to every set of this session; 0 when never
    /// corrected. Same additive lightweight migration as the fields above.
    var addedBarLbs: Double = 0

    init(
        loggedAt: Date = .now,
        exerciseName: String,
        weightLbs: Double,
        repsCompleted: Int? = nil,
        notes: String = "",
        muscleTarget: String = "",
        workoutDayNumber: Int = 0,
        prescribedSets: Int = 0,
        prescribedReps: String = "",
        prescribedTargetRIR: Int? = nil,
        setLogs: [SetLogEntry] = []
    ) {
        self.loggedAt = loggedAt
        self.exerciseName = exerciseName
        self.normalizedExerciseName = ExerciseWeightEntry.normalize(exerciseName)
        self.canonicalExerciseKey = ExerciseWeightEntry.canonicalLookupKey(exerciseName)
        self.weightLbs = weightLbs
        self.repsCompleted = repsCompleted
        self.notes = notes
        self.muscleTarget = muscleTarget
        self.workoutDayNumber = workoutDayNumber
        self.prescribedSets = prescribedSets
        self.prescribedReps = prescribedReps
        self.prescribedTargetRIR = prescribedTargetRIR ?? -1
        self.setLogsJSON = Self.encodeSetLogs(setLogs)
    }

    /// Whether this log records work that the weight summary should be rebuilt from.
    ///
    /// Load is not the test: a bodyweight set is stored as 0 lb and is real work. The history
    /// screen's summary rebuild used `weightLbs > 0`, which left a bodyweight-only exercise
    /// with nothing to rebuild from, so editing or deleting ONE of its sessions deleted the
    /// exercise's whole last/best summary.
    ///
    /// So a log counts when it carries a load (`weightLbs > 0`, exactly what the old filter
    /// kept, including a weighted session saved with blank reps, which the sheets store as
    /// 0 reps) OR it carries reps (a set with at least one rep, or a legacy summary-only log
    /// with reps), which is what admits bodyweight work. Only a log with neither, an empty
    /// shell, is left out. Pinned by SetEntryDraftTests.
    var holdsLoggedWork: Bool {
        if weightLbs > 0 { return true }
        guard weightLbs == 0 else { return false }
        if decodedSetLogs.contains(where: { $0.weightLbs >= 0 && $0.repsCompleted > 0 }) { return true }
        return (repsCompleted ?? 0) > 0
    }

    /// The sets the exercise's weight summary (Last/Best, and the history sent to workout
    /// generation) may be built from: every set without machine assistance. An assisted set is
    /// stored at 0 lb, so letting it in would rank "12 reps with 40 lb help" as a better
    /// bodyweight best than a real unassisted 8, overwriting the real one (independent audit
    /// of the assisted-logging feature, 2026-11-19). Pinned by AssistedProgressionTests.
    var summarySetLogs: [SetLogEntry] {
        AssistedProgression.summarySets(decodedSetLogs)
    }

    /// Whether this log may shape the weight summary: it records work (`holdsLoggedWork`) and
    /// it is not a session where every set was assisted.
    var countsTowardSummary: Bool {
        guard holdsLoggedWork else { return false }
        let sets = decodedSetLogs
        return sets.isEmpty || !AssistedProgression.summarySets(sets).isEmpty
    }

    /// This session as a "Last" record: its working-set (progression) top, the reading every
    /// "Last" path uses; nil when it does not count toward the summary.
    var lastCandidate: ExerciseBestCandidate? {
        guard countsTowardSummary else { return nil }
        let top = WorkingSetAnalysis.summaryTop(from: summarySetLogs)
        return ExerciseBestCandidate(date: loggedAt, weightLbs: top?.weightLbs ?? weightLbs,
                                     reps: top?.reps ?? repsCompleted, notes: notes)
    }

    /// This session as a best-rule candidate (its record set, `ExerciseBestRule.recordTop`), or
    /// nil when it does not count toward the summary. The card, the bulk sheet, the history
    /// rebuild and the day reset all read records through this.
    var summaryCandidate: ExerciseBestCandidate? {
        guard countsTowardSummary else { return nil }
        let top = ExerciseBestRule.recordTop(from: summarySetLogs)
        return ExerciseBestCandidate(date: loggedAt, weightLbs: top?.weightLbs ?? weightLbs,
                                     reps: top?.reps ?? repsCompleted, notes: notes)
    }

    /// The prescribed reps-in-reserve target, or nil when it was not recorded.
    var recordedTargetRIR: Int? {
        prescribedTargetRIR >= 0 ? prescribedTargetRIR : nil
    }

    /// The prescribed set count, or nil when this session predates the field. Never 0: a
    /// caller asking "did they finish?" must be able to tell "no prescription recorded"
    /// apart from a prescription that was met.
    var recordedPrescribedSets: Int? {
        prescribedSets > 0 ? prescribedSets : nil
    }

    /// The rep range this session was actually trained under, or nil when unrecorded or
    /// unparseable. Callers fall back to the current prescription — the old behaviour —
    /// rather than refusing to coach.
    var recordedRepRange: RepRange? {
        RepRange.parse(prescribedReps)
    }

    var decodedSetLogs: [SetLogEntry] {
        guard !setLogsJSON.isEmpty else { return [] }
        do {
            return try JSONDecoder().decode([SetLogEntry].self, from: Data(setLogsJSON.utf8))
        } catch {
            print("[ExerciseLog] Failed to decode set logs for '\(exerciseName)': \(error.localizedDescription)")
            return []
        }
    }

    var decodedWarmupSets: [SetLogEntry] {
        guard !warmupSetsJSON.isEmpty else { return [] }
        return (try? JSONDecoder().decode([SetLogEntry].self, from: Data(warmupSetsJSON.utf8))) ?? []
    }

    static func encodeSetLogs(_ logs: [SetLogEntry]) -> String {
        guard !logs.isEmpty,
              let data = try? JSONEncoder().encode(logs),
              let json = String(data: data, encoding: .utf8) else { return "" }
        return json
    }

    static func topSetWeight(from logs: [SetLogEntry]) -> Double? {
        logs.max(by: { $0.weightLbs < $1.weightLbs })?.weightLbs
    }

    static func topSetReps(from logs: [SetLogEntry]) -> Int? {
        guard let maxWeight = topSetWeight(from: logs) else { return nil }
        return logs.filter { abs($0.weightLbs - maxWeight) < 0.01 }
            .max(by: { $0.repsCompleted < $1.repsCompleted })?.repsCompleted
    }
}

// MARK: - Working Set Analysis

/// Robust, read-time interpretation of a single session's logged sets.
///
/// The old logic assumed the heaviest set *was* the working weight, then matched it
/// exactly — so one outlier (a mis-log, or a lone heavy single) hijacked progression
/// and every other set became invisible. This type instead treats a session as a set
/// of (weight, reps) efforts and separates three roles:
///
/// - `warmup`   : a ramp set below the working load, logged before it.
/// - `working`  : the genuine working sets at the top sustained load.
/// - `backOff`  : a set below the working load logged AFTER the first working-load set.
/// - `anomaly`  : a lone load far above the robust center (median), e.g. `180` among
///                `90`s. Surfaced for confirmation rather than silently trusted.
///
/// Strength is compared with estimated 1RM (the same blend the progression chart uses)
/// so back-off sets, rep changes, and ramps are handled coherently. This is a pure
/// value type with no SwiftData/SwiftUI dependency so it can be smoke-checked off-device.
struct WorkingSetAnalysis {
    enum Role {
        case warmup
        case working
        /// Lighter than the working load and logged after it (by set number): the load was
        /// dropped, or an extra lighter set was added. Never a warm-up.
        ///
        /// Before this role existed such sets were `.warmup`, so a session of 180 x 15 then
        /// 175 x 15, 175 x 12, 115 x 15 against 4 x 12-15 was graded on its first set alone
        /// and told to add load (owner session 2026-12-09, BackOffSetProgressionTests).
        case backOff
        case anomaly
    }

    struct AnalyzedSet: Identifiable {
        let id: UUID
        let setNumber: Int
        let weightLbs: Double
        let reps: Int
        let rir: Double?
        let estimatedOneRepMax: Double
        let role: Role
    }

    let sets: [AnalyzedSet]
    let workingSets: [AnalyzedSet]
    /// Sets dropped below the working load after it was reached. Kept OUT of `workingSets`,
    /// so the effort signal, stall streak, top set and load translation read top-load sets
    /// only. The progression verdict uses them only when no set count was prescribed, as
    /// sets that did not reach the rep ceiling at the working load
    /// (`WorkoutProgressionEngine.evaluate`).
    let backOffSets: [AnalyzedSet]
    let anomalies: [AnalyzedSet]
    /// Representative top working load (heaviest non-anomalous weight). `nil` when no
    /// usable sets were logged.
    let workingWeight: Double?
    /// Highest estimated-1RM working set — the effort progression keys off.
    let topWorkingSet: AnalyzedSet?

    var hasAnomaly: Bool { !anomalies.isEmpty }

    /// The app's ONE estimated-1RM implementation. Brzycki is unstable as reps approach its
    /// 37-rep asymptote, so it is only blended in its reliable range and Epley alone is used
    /// for high-rep sets.
    ///
    /// `ExerciseProgressionView` calls this instead of holding its own copy. It previously
    /// had one that blended Brzycki to 15 reps, so the same set was reported as two different
    /// estimates depending on the screen — while this comment asserted the two matched. Any
    /// new caller must call in here rather than restate the formula.
    static func estimatedOneRepMax(weight: Double, reps: Int) -> Double {
        guard weight > 0, reps > 0 else { return 0 }
        let r = Double(reps)
        let epley = weight * (1.0 + r / 30.0)
        if reps <= 12 {
            let brzycki = weight * 36.0 / (37.0 - r)
            return (epley + brzycki) / 2.0
        }
        return epley
    }

    static func analyze(_ logs: [SetLogEntry]) -> WorkingSetAnalysis {
        // Weight 0 is a valid bodyweight set (reps still required); negative is junk.
        let valid = logs.filter { $0.weightLbs >= 0 && $0.repsCompleted > 0 }
        guard !valid.isEmpty else {
            return WorkingSetAnalysis(sets: [], workingSets: [], backOffSets: [], anomalies: [],
                                      workingWeight: nil, topWorkingSet: nil)
        }

        // The outlier rule lives in `LoadOutlierRule` so the record-set rule
        // (`ExerciseBestRule.recordTop`, nonisolated) can share it without calling into this
        // main-actor type (auditor 2026-11-24).
        let outlier = LoadOutlierRule.detector(for: valid)
        func isAnomaly(_ w: Double) -> Bool { outlier(w) }

        let workingWeight = valid.filter { !isAnomaly($0.weightLbs) }.map(\.weightLbs).max()
        let band = (workingWeight ?? 0) * 0.025
        func isAtWorkingLoad(_ w: Double) -> Bool {
            guard let ww = workingWeight, !isAnomaly(w) else { return false }
            return w >= ww - band - 0.001
        }
        // Order is the lifter's set number, the "Set N" they logged. A lighter set numbered
        // after the first working-load set is a back-off; one numbered before it is a ramp.
        let firstWorkingSetNumber = valid.filter { isAtWorkingLoad($0.weightLbs) }.map(\.setNumber).min()

        let analyzed: [AnalyzedSet] = valid.map { s in
            let e1rm = estimatedOneRepMax(weight: s.weightLbs, reps: s.repsCompleted)
            let role: Role
            if isAnomaly(s.weightLbs) {
                role = .anomaly
            } else if isAtWorkingLoad(s.weightLbs) {
                role = .working
            } else if let first = firstWorkingSetNumber, s.setNumber > first {
                role = .backOff
            } else {
                role = .warmup
            }
            return AnalyzedSet(id: s.id, setNumber: s.setNumber, weightLbs: s.weightLbs,
                               reps: s.repsCompleted, rir: s.rir, estimatedOneRepMax: e1rm, role: role)
        }

        let working = analyzed.filter { $0.role == .working }
        return WorkingSetAnalysis(
            sets: analyzed,
            workingSets: working,
            backOffSets: analyzed.filter { $0.role == .backOff },
            anomalies: analyzed.filter { $0.role == .anomaly },
            workingWeight: workingWeight,
            // Reps break e1RM ties so bodyweight sessions (every e1RM is 0) still
            // surface the highest-rep set as the top set.
            topWorkingSet: working.max(by: {
                ($0.estimatedOneRepMax, $0.reps) < ($1.estimatedOneRepMax, $1.reps)
            })
        )
    }

}

extension WorkingSetAnalysis {
    /// The session's progression-worthy top set: the highest estimated-1RM *working*
    /// set, after warm-ups and anomalies are excluded. Returns `nil` when there is no
    /// usable per-set data so callers can fall back to the raw top set for legacy logs.
    ///
    /// Use this — not `ExercisePerformanceLog.topSetWeight` — anywhere a personal best,
    /// summary load, or stored session weight is derived, so a lone mis-log (e.g. 180 lb
    /// among 90 lb sets) can never become a false PR. It must be applied in every
    /// derivation path (save, edit, and summary recompute); guarding only one lets the
    /// recompute re-promote the anomaly.
    static func qualifiedTop(from logs: [SetLogEntry]) -> (weightLbs: Double, reps: Int)? {
        guard let top = analyze(logs).topWorkingSet else { return nil }
        return (top.weightLbs, top.reps)
    }

    /// Role of each analyzed set keyed by its stable set-log ID, for views that
    /// badge individual sets (warm-up / anomaly) without re-deriving the
    /// analysis per row. Lives here — not as a private helper on some view —
    /// so every renderer of per-set roles reads the same derivation.
    var rolesBySetID: [UUID: Role] {
        // Non-trapping on the (corrupt-data) chance of duplicate set IDs.
        Dictionary(sets.map { ($0.id, $0.role) }, uniquingKeysWith: { first, _ in first })
    }

    /// A load this high is far more likely to be a typing slip — a 175 entered as 1755, or a
    /// dropped decimal — than a lift. Chosen to sit above ordinary loaded-sled work rather
    /// than above every conceivable load: a heavily plate-loaded leg press or calf machine
    /// CAN read this high, which is exactly why crossing it only ever raises a question and
    /// never changes, blocks, or discards what was logged.
    static let implausibleLoadLbs: Double = 1200

    /// The single predicate both consumers ask. The pre-save sheet judges a typed draft and
    /// the exercise card judges a saved set, so the comparison lives here rather than being
    /// written out at each call site where the two could drift apart.
    static func isImplausibleLoad(_ weightLbs: Double) -> Bool {
        weightLbs >= implausibleLoadLbs
    }

    /// Sets whose load is implausible on its own terms, with no history required.
    ///
    /// SCOPE — read this before assuming mis-logs are handled. This closes the EXTREME TAIL
    /// of one specific hole, not mis-logging in general:
    ///
    /// - Once an exercise has one prior session, `historicalLoadAnomaly` already catches
    ///   ordinary-magnitude typos (a 25 lb curl entered as 250 is a >=25% and >=10 lb jump).
    /// - With 3+ sets in the session, the center-based `anomalies` rule catches a lone
    ///   outlier and keeps it out of `workingWeight`.
    /// - Neither can run on the FIRST session of an exercise logged with 1-2 sets: there is
    ///   no center and nothing to compare against, yet that entry still becomes the stored
    ///   best and the next session's target. This rule is the only guard in that case.
    ///
    /// Because a first-ever session carries no reference load, only an absolute ceiling is
    /// decidable there — so a first-ever 25 lb curl entered as 250 is still NOT caught and
    /// cannot be without inventing a per-exercise expectation the app does not have. That is
    /// a known, accepted limit, not an oversight.
    ///
    /// Surfaced for confirmation only; like the other two it never blocks a save, because
    /// "implausible" is a judgement the lifter gets to overrule.
    var implausibleSets: [AnalyzedSet] {
        sets.filter { Self.isImplausibleLoad($0.weightLbs) }
    }

    /// Anomaly-aware summary stats for a session: the qualified working top when it
    /// exists, otherwise the raw heaviest set. `nil` only when `logs` is empty, so
    /// callers supply their own final fallback. This is the single place the
    /// qualified-vs-raw decision lives, so save, edit, and recompute stay in sync.
    static func summaryTop(from logs: [SetLogEntry]) -> (weightLbs: Double, reps: Int?)? {
        if let qualified = qualifiedTop(from: logs) {
            return (qualified.weightLbs, qualified.reps)
        }
        guard let weight = ExercisePerformanceLog.topSetWeight(from: logs) else { return nil }
        return (weight, ExercisePerformanceLog.topSetReps(from: logs))
    }
}

@MainActor
enum ExerciseWeightStore {
    @discardableResult
    static func normalizeAndConsolidate(in modelContext: ModelContext) throws -> Bool {
        let descriptor = FetchDescriptor<ExerciseWeightEntry>()
        let fetched = try modelContext.fetch(descriptor)
        guard !fetched.isEmpty else {
            return false
        }

        var changed = false

        // Disambiguation renames run BEFORE grouping, because the grouping key is derived from
        // the name. Renaming first is what lets a pre-rename "Hammer Curl" summary and a
        // post-rename "Dumbbell Hammer Curl" summary land in the same group and consolidate
        // into one record with the true all-time best preserved. Renaming after would leave
        // two separate identities for the same lift, each with half the history.
        for entry in fetched {
            let resolvedName = ExerciseNameDisambiguation.resolved(entry.exerciseName)
            if entry.exerciseName != resolvedName {
                entry.exerciseName = resolvedName
                changed = true
            }
        }

        let grouped = Dictionary(grouping: fetched) { entry in
            ExerciseWeightEntry.canonicalLookupKey(entry.exerciseName)
        }

        for (canonicalKey, entries) in grouped {
            let latestEntry = entries.max {
                lhs, rhs in
                lhs.loggedAt < rhs.loggedAt
            } ?? entries[0]

            var records: [BestRecord] = []
            records.reserveCapacity(entries.count)
            for entry in entries {
                records.append(bestRecord(from: entry))
            }
            // The shared best ordering (`ExerciseBestRule`): this used to rank equal loads by
            // date alone, so merging duplicates could keep BW x 12 over an older BW x 20.
            let bestRecord = records.reduce(nil as BestRecord?) { kept, record in
                guard let kept else { return record }
                let candidate = ExerciseBestCandidate(date: record.loggedAt ?? .distantPast,
                                                      weightLbs: record.weightLbs, reps: record.repsCompleted)
                let current = ExerciseBestCandidate(date: kept.loggedAt ?? .distantPast,
                                                    weightLbs: kept.weightLbs, reps: kept.repsCompleted)
                return ExerciseBestRule.isBetter(candidate, than: current) ? record : kept
            } ?? bestRecord(from: latestEntry)

            let survivor = latestEntry
            let desiredBestNotes = bestRecord.notes ?? ""

            if survivor.canonicalExerciseKey != canonicalKey {
                survivor.canonicalExerciseKey = canonicalKey
                changed = true
            }
            let normalizedLatestName = ExerciseWeightEntry.normalize(latestEntry.exerciseName)
            if survivor.normalizedExerciseName != normalizedLatestName {
                survivor.normalizedExerciseName = normalizedLatestName
                changed = true
            }
            if survivor.bestWeightLbs != bestRecord.weightLbs {
                survivor.bestWeightLbs = bestRecord.weightLbs
                changed = true
            }
            if survivor.bestLoggedAt != bestRecord.loggedAt {
                survivor.bestLoggedAt = bestRecord.loggedAt
                changed = true
            }
            if survivor.bestRepsCompleted != bestRecord.repsCompleted {
                survivor.bestRepsCompleted = bestRecord.repsCompleted
                changed = true
            }
            if survivor.bestNotes != desiredBestNotes {
                survivor.bestNotes = desiredBestNotes
                changed = true
            }
            if survivor.exercise != nil {
                survivor.exercise = nil
                changed = true
            }

            for duplicate in entries where duplicate !== survivor {
                modelContext.delete(duplicate)
                changed = true
            }
        }

        return changed
    }

    static func summary(for exercise: WorkoutExercise, within entries: [ExerciseWeightEntry]) -> ExerciseWeightEntry? {
        let canonicalKey = ExerciseWeightEntry.canonicalLookupKey(exercise.exerciseName)

        let exactMatches = entries.filter { $0.canonicalExerciseKey == canonicalKey }
        if let match = exactMatches.max(by: { $0.loggedAt < $1.loggedAt }) {
            return match
        }

        let normalizedName = ExerciseWeightEntry.normalize(exercise.exerciseName)
        let legacyMatches = entries.filter { $0.normalizedExerciseName == normalizedName }
        if let match = legacyMatches.max(by: { $0.loggedAt < $1.loggedAt }) {
            return match
        }
        return nil
    }

    @discardableResult
    static func normalizePerformanceLogs(in modelContext: ModelContext) throws -> Bool {
        let descriptor = FetchDescriptor<ExercisePerformanceLog>()
        let fetched = try modelContext.fetch(descriptor)
        guard !fetched.isEmpty else { return false }

        var changed = false
        for log in fetched {
            // Names first, keys second. Disambiguating an exercise ("Hammer Curl" ->
            // "Dumbbell Hammer Curl") changes what `canonicalLookupKey` derives, because
            // equipment words are not stop words and the key is built from the name. Renaming
            // the catalog WITHOUT this pass would leave every previously logged set filed
            // under the old key — still on the device, never found again. That is INC-2 with a
            // different trigger.
            //
            // Rewriting the stored name here makes the key follow by itself, and
            // `normalizeAndConsolidate` (run immediately after this at startup) merges the
            // renamed record with any history already under the new name. `resolved` is
            // idempotent, so a launch after the migration has settled changes nothing.
            let resolvedName = ExerciseNameDisambiguation.resolved(log.exerciseName)
            if log.exerciseName != resolvedName {
                log.exerciseName = resolvedName
                changed = true
            }

            let correctKey = ExerciseWeightEntry.canonicalLookupKey(log.exerciseName)
            if log.canonicalExerciseKey != correctKey {
                log.canonicalExerciseKey = correctKey
                changed = true
            }
            let correctNorm = ExerciseWeightEntry.normalize(log.exerciseName)
            if log.normalizedExerciseName != correctNorm {
                log.normalizedExerciseName = correctNorm
                changed = true
            }
        }
        return changed
    }

    nonisolated private struct BestRecord {
        let weightLbs: Double
        let loggedAt: Date?
        let repsCompleted: Int?
        let notes: String?
    }

    private static func bestRecord(from entry: ExerciseWeightEntry) -> BestRecord {
        if entry.hasBestRecord {
            return BestRecord(
                weightLbs: entry.bestWeightLbs,
                loggedAt: entry.bestLoggedAt,
                repsCompleted: entry.bestRepsCompleted,
                notes: entry.bestNotes
            )
        }

        return BestRecord(
            weightLbs: entry.weightLbs,
            loggedAt: entry.loggedAt,
            repsCompleted: entry.repsCompleted,
            notes: entry.notes
        )
    }

}

// MARK: - Generation Result Wrappers

struct WorkoutProgramGenerationResult {
    let response: WorkoutProgramResponse
    let validatorWarnings: [String]
    let bundleText: String
}

struct WorkoutWeekGenerationResult {
    let response: WorkoutWeekResponse
    let validatorWarnings: [String]
    let bundleText: String
}

// MARK: - JSON Codable Structs for API Response Parsing

nonisolated struct WorkoutProgramResponse: Codable {
    let programName: String
    let programSummary: String
    let splitType: String
    let daysPerWeek: Int
    let days: [WorkoutDayResponse]

    init(
        programName: String,
        programSummary: String,
        splitType: String,
        daysPerWeek: Int,
        days: [WorkoutDayResponse]
    ) {
        self.programName = programName
        self.programSummary = programSummary
        self.splitType = splitType
        self.daysPerWeek = daysPerWeek
        self.days = days
    }

    private enum CodingKeys: String, CodingKey {
        case programName
        case programSummary
        case splitType
        case daysPerWeek
        case days
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedDays = container.decodeFlexibleArray(WorkoutDayResponse.self, forKey: .days)

        let trainingDayCount = decodedDays.filter { !$0.isRestDay }.count
        let fallbackDaysPerWeek = trainingDayCount > 0 ? trainingDayCount : 5

        self.programName = container.decodeFlexibleString(
            forKey: .programName,
            default: "Custom 4-Week Program"
        )
        self.programSummary = container.decodeFlexibleString(
            forKey: .programSummary,
            default: "Progressive 4-week hypertrophy mesocycle."
        )
        self.splitType = container.decodeFlexibleString(
            forKey: .splitType,
            default: "Custom Split"
        )
        self.daysPerWeek = container.decodeFlexibleInt(
            forKey: .daysPerWeek,
            default: fallbackDaysPerWeek,
            minimum: 1
        )
        self.days = decodedDays
    }
}

nonisolated struct WorkoutDayResponse: Codable {
    let dayNumber: Int
    let dayName: String
    let muscleGroups: String
    let isRestDay: Bool
    let notes: String
    let exercises: [WorkoutExerciseResponse]

    init(
        dayNumber: Int,
        dayName: String,
        muscleGroups: String,
        isRestDay: Bool,
        notes: String,
        exercises: [WorkoutExerciseResponse]
    ) {
        self.dayNumber = dayNumber
        self.dayName = dayName
        self.muscleGroups = muscleGroups
        self.isRestDay = isRestDay
        self.notes = notes
        self.exercises = exercises
    }

    private enum CodingKeys: String, CodingKey {
        case dayNumber
        case dayName
        case muscleGroups
        case isRestDay
        case notes
        case exercises
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let parsedExercises = container.decodeFlexibleArray(WorkoutExerciseResponse.self, forKey: .exercises)

        let parsedDayNumber = container.decodeFlexibleInt(forKey: .dayNumber, default: 1, minimum: 1)
        let explicitRest = container.decodeFlexibleBool(forKey: .isRestDay)
        let resolvedRestDay = explicitRest ?? parsedExercises.isEmpty

        self.dayNumber = parsedDayNumber
        self.dayName = container.decodeFlexibleString(forKey: .dayName, default: "Day \(parsedDayNumber)")
        self.muscleGroups = container.decodeFlexibleString(
            forKey: .muscleGroups,
            default: resolvedRestDay ? "Recovery" : "Primary Training"
        )
        self.isRestDay = resolvedRestDay
        self.notes = container.decodeFlexibleString(
            forKey: .notes,
            default: resolvedRestDay
                ? "Active recovery, mobility work, and light cardio."
                : "Prime your setup, execute with controlled tempo, and progress load only if rep quality stays high."
        )
        self.exercises = resolvedRestDay ? [] : parsedExercises
    }
}

nonisolated struct WorkoutExerciseResponse: Codable {
    let exerciseName: String
    let sets: Int
    let reps: String
    let tempo: String
    let restSeconds: Int
    let notes: String
    let muscleTarget: String
    /// Structured target reps-in-reserve. Optional: absent in pre-field programs
    /// and replay JSON, in which case display falls back to prose parsing.
    let targetRIR: Int?
    /// Provenance of `notes`. The model never sends this — it is stamped by the generator
    /// (procedural build) or by sanitization (note substituted). Optional so replay JSON and
    /// stored fixtures written before the field decode unchanged.
    let coachingSource: CoachingSource?

    init(
        exerciseName: String,
        sets: Int,
        reps: String,
        tempo: String,
        restSeconds: Int,
        notes: String,
        muscleTarget: String,
        targetRIR: Int? = nil,
        coachingSource: CoachingSource? = nil
    ) {
        self.exerciseName = exerciseName
        self.sets = sets
        self.reps = reps
        self.tempo = tempo
        self.restSeconds = restSeconds
        self.notes = notes
        self.muscleTarget = muscleTarget
        self.targetRIR = targetRIR
        self.coachingSource = coachingSource
    }

    private enum CodingKeys: String, CodingKey {
        case exerciseName
        case sets
        case reps
        case tempo
        case restSeconds
        case notes
        case muscleTarget
        case targetRIR
        case coachingSource
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        self.exerciseName = container.decodeFlexibleString(forKey: .exerciseName, default: "Exercise")
        self.sets = container.decodeFlexibleInt(forKey: .sets) ?? 0
        self.reps = container.decodeFlexibleString(forKey: .reps, default: "")
        self.tempo = container.decodeFlexibleString(forKey: .tempo, default: "")
        self.restSeconds = container.decodeFlexibleInt(forKey: .restSeconds) ?? 0
        // Execution-only. The previous default ("...and add load only after you own every
        // rep") contained "add load", which `notesContainProgressionInstruction` treats as a
        // HARD validation failure — so a model response that merely omitted `notes` got the
        // entire paid week discarded and fell back to the procedural generator. The default
        // that fills a gap must never be the thing that fails the validation.
        self.notes = container.decodeFlexibleString(
            forKey: .notes,
            default: WorkoutExerciseResponse.absentNoteDefault
        )
        self.muscleTarget = container.decodeFlexibleString(forKey: .muscleTarget, default: "Primary Target")
        // Clamped to the sane coaching range; junk values are dropped, not stored.
        self.targetRIR = container.decodeFlexibleInt(forKey: .targetRIR).flatMap { (0...5).contains($0) ? $0 : nil }
        // Never sent by the model; stamped by the generator or by sanitization.
        self.coachingSource = try container.decodeIfPresent(CoachingSource.self, forKey: .coachingSource)
    }

    /// Stand-in used when a response omits `notes` entirely.
    ///
    /// Exposed rather than inlined so sanitization can RECOGNISE it. It is long enough to
    /// clear the five-word "too short" threshold, which meant a note the model never wrote was
    /// classified as `.aiCoach` and the Details disclosure reported "Written by AI Coach" over
    /// a hard-coded constant — provenance lying in precisely the case the field exists for.
    static let absentNoteDefault =
        "Control the lowering phase, keep full range, and repeat the same setup on every rep."
}

// MARK: - Week-Only Response (for generating subsequent weeks)

nonisolated struct WorkoutWeekResponse: Codable {
    let weekSummary: String
    let days: [WorkoutDayResponse]

    init(weekSummary: String, days: [WorkoutDayResponse]) {
        self.weekSummary = weekSummary
        self.days = days
    }

    private enum CodingKeys: String, CodingKey {
        case weekSummary
        case days
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.weekSummary = container.decodeFlexibleString(
            forKey: .weekSummary,
            default: "Progressive overload adjustments applied for this week."
        )
        self.days = container.decodeFlexibleArray(WorkoutDayResponse.self, forKey: .days)
    }
}

nonisolated private extension KeyedDecodingContainer {
    func decodeFlexibleString(forKey key: Key) -> String? {
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return String(value)
        }
        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            return String(value)
        }
        if let value = try? decodeIfPresent(Bool.self, forKey: key) {
            return value ? "true" : "false"
        }
        return nil
    }

    func decodeFlexibleString(forKey key: Key, default fallback: String) -> String {
        (decodeFlexibleString(forKey: key) ?? "").cleanedOr(default: fallback)
    }

    func decodeFlexibleInt(forKey key: Key) -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            return Int(value.rounded())
        }
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return Int.fromFlexibleString(value)
        }
        return nil
    }

    func decodeFlexibleInt(forKey key: Key, default fallback: Int, minimum: Int? = nil) -> Int {
        let decoded = decodeFlexibleInt(forKey: key) ?? fallback
        guard let minimum else { return decoded }
        return max(minimum, decoded)
    }

    func decodeFlexibleBool(forKey key: Key) -> Bool? {
        if let value = try? decodeIfPresent(Bool.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return value != 0
        }
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            let lowered = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["true", "yes", "y", "1"].contains(lowered) || lowered.contains("rest") {
                return true
            }
            if ["false", "no", "n", "0"].contains(lowered) {
                return false
            }
        }
        return nil
    }

    func decodeFlexibleArray<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T] {
        if let values = try? decodeIfPresent([T].self, forKey: key) {
            return values
        }
        return []
    }
}

nonisolated private extension String {
    func cleanedOr(default fallback: String) -> String {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }
}

nonisolated private extension Int {
    static func fromFlexibleString(_ value: String) -> Int? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = Int(trimmed) {
            return direct
        }
        if let directDouble = Double(trimmed) {
            return Int(directDouble.rounded())
        }

        let pattern = "-?\\d+(?:\\.\\d+)?"
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let match = regex.firstMatch(in: trimmed, options: [], range: range),
              let numberRange = Range(match.range, in: trimmed) else {
            return nil
        }
        let numericSubstring = String(trimmed[numberRange])
        if let number = Double(numericSubstring) {
            return Int(number.rounded())
        }
        return nil
    }
}
