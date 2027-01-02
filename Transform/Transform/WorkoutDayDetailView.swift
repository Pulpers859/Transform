import SwiftUI
import SwiftData
import Foundation

struct WorkoutDayDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \ExerciseWeightEntry.loggedAt, order: .reverse) private var allWeightLogs: [ExerciseWeightEntry]
    @Query(sort: \ExercisePerformanceLog.loggedAt, order: .reverse) private var allPerformanceLogs: [ExercisePerformanceLog]
    let day: WorkoutDay
    @State private var exerciseForWeightLogging: WorkoutExercise?
    @State private var feedbackDay: WorkoutDay?
    @State private var completionPromptExercise: WorkoutExercise?
    @State private var exerciseForReplacement: WorkoutExercise?
    @State private var showingResetConfirmation = false
    @State private var resetError: String?
    @State private var resetRevision = 0
    /// Which exercise cards are open. Manual open/close is authoritative; the one-time
    /// seed (see `seedExpansionIfNeeded`) opens only the current lift so a finished or
    /// returning day lands collapsed and calm.
    @State private var expandedExerciseIDs: Set<PersistentIdentifier> = []
    /// The exercise to scroll to once it has opened (`commitDisposition`).
    @State private var scrollTarget: PersistentIdentifier?
    /// Guards the one-time default so re-appearing (returning from a pushed Progression
    /// view) never re-collapses cards the lifter opened by hand.
    @State private var didSeedExpansion = false
    /// Session notes fold to three lines; notes generated before the 50-word rule run far longer
    /// (Day 22, 2026-11-03).
    @State private var showsFullSessionNotes = false

    var completedExerciseCount: Int {
        day.activeExercises.filter { $0.isCompleted }.count
    }

    var totalExerciseCount: Int {
        day.activeExercises.count
    }

    var exerciseProgress: Double {
        totalExerciseCount > 0 ? Double(completedExerciseCount) / Double(totalExerciseCount) : 0
    }

    var sessionNoteSections: SessionNoteSections {
        SessionNoteSections.parse(day.notes)
    }

    /// The day briefing, with load/rep progression sentences removed.
    ///
    /// This note sits at the TOP of the screen, above cards whose deterministic banners can say
    /// the opposite — and it was the one piece of coaching text in the app that no filter and no
    /// validator rule ever touched. A briefing reading "put 5 lb on the top set today" rendered
    /// directly above a card reading "Hold 100 lb", with nothing anywhere to prevent it.
    ///
    /// Only the prose summary is filtered; `warmupSteps` is a checklist of movements, never load
    /// advice, and must survive intact. Deload phrasing is also left alone here on purpose: at
    /// the day level "keep it light this week" is useful framing, not a competing instruction
    /// about a specific lift's load, which is the only thing the banner actually owns.
    var filteredSessionSummary: String {
        CoachingProse.filteredSentences(
            in: sessionNoteSections.summary,
            hideProgressionCue: true,
            hideDeloadCue: false
        ).joined(separator: " ")
    }

    /// Accent while there is work left, success once the day was genuinely trained. A full bar
    /// still painted in the in-progress accent reads as "not finished" against every other
    /// done-signal in the app, which are all green.
    ///
    /// "Resolved" is NOT the same as "performed", and the bar must not conflate them. Every
    /// skip — including a skip for pain — sets `isCompleted = true` so the day can close, and
    /// finishing an exercise as Modified with zero sets logged does too. Tinting on
    /// `completedExerciseCount` alone would paint a session where three lifts were abandoned
    /// for shoulder pain in the app's universal "you did it" colour. Green is reserved for a
    /// day where every exercise was actually worked.
    var progressTint: Color {
        guard totalExerciseCount > 0, completedExerciseCount == totalExerciseCount else {
            return TFColor.accent
        }
        return day.sortedExercises.allSatisfy(\.wasPerformed) ? TFColor.success : TFColor.accent
    }

    var body: some View {
        // The reader wraps the screen (its proxy scrolls the views it contains). The screen is
        // its own property: one expression holding the reader AND the screen's long modifier
        // chain overflowed the compiler's type-check time limit (CI build, 2026-11-24).
        ScrollViewReader { proxy in
            dayScreen
                // The lift that opened after the last one finished is brought into view (design
                // review 2026-11-24: the card above shrinking could leave it half off screen).
                .onChange(of: scrollTarget) { _, target in
                    guard let target else { return }
                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(target, anchor: .top) }
                    scrollTarget = nil
                }
        }
    }

    private var dayScreen: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                dayHeader
                sessionTimingBadge
                // Gated on what will actually RENDER, not on the raw note: a briefing made
                // entirely of progression sentences now filters down to nothing, and the old
                // `!day.notes.isEmpty` guard would have drawn an empty card around it.
                if !filteredSessionSummary.isEmpty || !sessionNoteSections.warmupSteps.isEmpty {
                    sessionNotes
                }
                if day.hasReviewableSession {
                    sessionFeedbackCard
                }
                exerciseList
                    .id(resetRevision)
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
        // The default soft scroll edge leaves card text readable straight through the
        // inline nav title on this dark theme; the hard edge keeps the bar legible.
        .scrollEdgeEffectStyle(.hard, for: .top)
        .workoutTabBarClearance()
        .onAppear { seedExpansionIfNeeded() }
        .navigationTitle("Day \(day.dayNumber)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !day.isRestDay && day.program?.isArchived == false {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(resetActionTitle, role: .destructive) { showingResetConfirmation = true }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Workout day options")
                }
            }
        }
        .confirmationDialog(resetActionTitle + "?", isPresented: $showingResetConfirmation, titleVisibility: .visible) {
            Button(resetActionTitle, role: .destructive) { resetWorkoutDay() }
            Button("Keep Workout", role: .cancel) { }
        } message: {
            Text("Clears this day's logged sets, skips, pain marks, timer, and feedback. Exercises and preferences stay. This can't be undone.")
        }
        .alert("Workout was not reset", isPresented: Binding(get: { resetError != nil }, set: { if !$0 { resetError = nil } })) {
            Button("OK", role: .cancel) { resetError = nil }
        } message: { Text(resetError ?? "") }
        .sheet(item: $exerciseForWeightLogging) { exercise in
            AddExerciseWeightSheet(
                exercise: exercise,
                weightSummary: weightSummary(for: exercise),
                latestSetLogs: latestSetLogs(for: exercise),
                sessionSetLogs: sessionSetLogs(for: exercise)
            )
        }
        .sheet(item: $feedbackDay) { selectedDay in
            WorkoutSessionFeedbackSheet(day: selectedDay, recap: sessionRecap(for: selectedDay))
        }
        .sheet(item: $exerciseForReplacement) { exercise in
            ExerciseReplacementView(exercise: exercise)
        }
        // Keep the phone from auto-locking between sets while this session is active
        // (`ScreenAwakePolicy`). Re-checked on every stamp change and once a minute, so an
        // abandoned session releases the screen; always released when the day is left.
        .onAppear(perform: updateScreenAwake)
        .onChange(of: day.sessionStartedAt) { _, _ in updateScreenAwake() }
        .onChange(of: day.sessionEndedAt) { _, _ in updateScreenAwake() }
        .onChange(of: day.isCompleted) { _, _ in updateScreenAwake() }
        .onChange(of: day.isSessionClosed) { _, _ in updateScreenAwake() }
        // Coming back to the app re-checks at once rather than at the next minute tick.
        .onChange(of: scenePhase) { _, phase in if phase == .active { updateScreenAwake() } }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                updateScreenAwake()
            }
        }
        .onDisappear { ScreenAwakePolicy.apply(false) }
        .alert(
            partialCompletionPromptTitle,
            isPresented: Binding(
                get: { completionPromptExercise != nil },
                set: { isPresented in
                    if !isPresented {
                        completionPromptExercise = nil
                    }
                }
            )
        ) {
            Button("Log Missing Set", role: .cancel) {
                if let exercise = completionPromptExercise {
                    exerciseForWeightLogging = exercise
                }
                completionPromptExercise = nil
            }
            Button(partialCompletionActionLabel) {
                if let exercise = completionPromptExercise {
                    completeExerciseAsModified(exercise)
                }
                completionPromptExercise = nil
            }
        } message: {
            Text(completionPromptMessage)
        }
    }

    // MARK: - Day Header

    private var resetActionTitle: String {
        SessionLifecycle.canCancelAccidentalStart(day, logs: allPerformanceLogs)
            ? "Cancel Accidental Start" : "Reset Workout Day"
    }

    private func resetWorkoutDay() {
        // Counted before the reset so the backup guard can be told exactly what this
        // confirmed action removed (`acknowledgeDeliberateRemoval` below). `reset` refuses
        // to run with unsaved edits pending, so nothing else changes between the two counts.
        let countsBeforeReset = try? DataBackupManager.shared.entryCounts(using: modelContext)
        do {
            try SessionLifecycle.reset(day, in: modelContext)
            feedbackDay = nil
            completionPromptExercise = nil
            exerciseForWeightLogging = nil
            exerciseForReplacement = nil
            resetRevision += 1
            expandedExerciseIDs = []
            didSeedExpansion = false
            seedExpansionIfNeeded()
            if let countsBeforeReset {
                DataBackupManager.shared.acknowledgeDeliberateRemoval(before: countsBeforeReset, using: modelContext)
            } else {
                DataBackupManager.shared.writeAutomaticBackupCoalesced(using: modelContext)
            }
            TFHaptics.success()
        } catch {
            resetError = error.localizedDescription
            TFHaptics.error()
        }
    }

    var dayHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(day.dayName)
                        .font(.title2.bold())
                    Text(day.muscleGroups)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    // A planning number for getting to the gym, so it shows only before the
                    // session starts. Once it starts the timing badge below shows the real
                    // clock, and two competing minute counts would be noise.
                    if day.sessionStartedAt == nil,
                       let minutes = ClaudeService.shared.displayedSessionMinutes(for: day) {
                        Label("About \(minutes) min", systemImage: "clock")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Estimated workout length about \(minutes) minutes")
                    }
                }
                Spacer()
                weekBadge
            }

            HStack(spacing: 8) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(progressTint.opacity(0.15))
                            .frame(height: 6)
                        Capsule()
                            .fill(progressTint)
                            .frame(width: geo.size.width * exerciseProgress, height: 6)
                            .animation(.easeOut(duration: 0.4), value: exerciseProgress)
                    }
                }
                .frame(height: 6)

                Text("\(completedExerciseCount)/\(totalExerciseCount)")
                    .font(.caption.bold())
                    .foregroundStyle(progressTint)
                    .frame(width: 36)
            }
        }
        .dashCard()
    }

    var weekBadge: some View {
        Text("Week \(day.weekNumber)")
            .font(.caption.bold())
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(TFColor.accent.opacity(0.15))
            .foregroundStyle(TFColor.accent)
            .clipShape(Capsule())
    }

    // MARK: - Session Timing

    /// Auto-tracking clock. Once the first set is logged the session start is stamped
    /// automatically (see `SessionLifecycle.noteSetLogged`) and this shows a live running
    /// duration. Before any set exists it offers an optional manual start for athletes who
    /// want a long warm-up counted — but starting is never required.
    ///
    /// The running badge also carries "Finish" — the escape hatch for a session that ends
    /// without every exercise being resolved. Without it, walking away mid-day left the
    /// clock running and the feedback sheet unreachable, since the feedback card only
    /// appears once the day is finished.
    @ViewBuilder
    var sessionTimingBadge: some View {
        if !day.isCompleted && !day.isSessionClosed {
            if let start = day.sessionStartedAt {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let minutes = max(0, Int(context.date.timeIntervalSince(start) / 60))
                    HStack(spacing: 8) {
                        Image(systemName: "stopwatch")
                            .font(.caption.bold())
                            .foregroundStyle(TFColor.accent)
                        Text("Session in progress")
                            .font(.caption.bold())
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("\(start.formatted(date: .omitted, time: .shortened)) · \(minutes) min")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Button(action: finishSessionEarly) {
                            Text("Finish")
                                .font(.caption.bold())
                                .foregroundStyle(TFColor.accent)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Finish session now")
                        .accessibilityHint("Stops the clock and opens session feedback")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(TFColor.accent.opacity(0.10))
                    .clipShape(Capsule())
                }
            } else {
                Button(action: startSessionManually) {
                    HStack(spacing: 8) {
                        Image(systemName: "stopwatch")
                            .font(.caption.bold())
                        Text("Start session timer")
                            .font(.caption.bold())
                        Spacer()
                        Text("or just log your first set")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(TFColor.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(TFColor.accent.opacity(0.08))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Start session timer")
            }
        }
    }

    private func updateScreenAwake() {
        ScreenAwakePolicy.apply(ScreenAwakePolicy.shouldKeepAwake(
            dayIsCompleted: day.isCompleted,
            sessionIsClosed: day.isSessionClosed,
            sessionStartedAt: day.sessionStartedAt,
            sessionEndedAt: day.sessionEndedAt,
            now: Date()
        ))
    }

    private func startSessionManually() {
        guard day.sessionStartedAt == nil else { return }
        // End is left nil so a started-but-unlogged session still defaults its finish to
        // "now" in the feedback sheet; the first logged set stamps the real end.
        day.sessionStartedAt = .now
        TFHaptics.impact(.light)
        guard PersistenceReporter.save(modelContext, operation: "manual session start") else {
            modelContext.rollback()
            return
        }
        TFHaptics.success()
    }

    // MARK: - Session Notes

    var sessionNotes: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Session Notes", systemImage: "note.text")
                .font(.headline)
                .foregroundStyle(TFColor.accent)

            if !filteredSessionSummary.isEmpty {
                Text(filteredSessionSummary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(showsFullSessionNotes ? nil : 3)
                // A rough length test, not a measurement of the rendered lines: about three
                // lines of subheadline text on a phone.
                if filteredSessionSummary.count > 120 {
                    Button(showsFullSessionNotes ? "Show less" : "Show more") {
                        showsFullSessionNotes.toggle()
                    }
                    .font(.caption.bold())
                    .foregroundStyle(TFColor.accent)
                }
            }

            if !sessionNoteSections.warmupSteps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Warm-up Checklist")
                        .font(.caption.bold())
                        .foregroundStyle(TFColor.accent)

                    ForEach(sessionNoteSections.warmupSteps, id: \.self) { step in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "circle.fill")
                                .font(.system(size: 5))
                                .foregroundStyle(TFColor.accent)
                                .padding(.top, 6)

                            Text(step)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding()
        .background(TFColor.surface)
        .clipShape(RoundedRectangle(cornerRadius: TFRadius.cardCompact))
    }

    var sessionFeedbackCard: some View {
        Button {
            feedbackDay = day
        } label: {
            HStack(spacing: 12) {
                Image(systemName: day.hasSessionFeedback ? "checkmark.bubble.fill" : "bubble.left.and.exclamationmark.bubble.right")
                    .foregroundStyle(day.hasSessionFeedback ? TFColor.success : TFColor.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(day.hasSessionFeedback ? "Session Feedback" : "Add Session Feedback")
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                    Text(sessionFeedbackSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)

                    // What the rating actually did. The numbers were already echoed back
                    // verbatim and nothing on the screen reacted to them — a session rated
                    // 2/5 for stimulus with non-zero pain looked identical to a great one.
                    // Feedback IS consumed (WorkoutEffortGovernance feeds generation), so the
                    // gap was visibility, not plumbing: rating something and observing no
                    // response is how a rating habit dies.
                    if let response = feedbackResponseText {
                        Text(response)
                            .font(.caption2)
                            .foregroundStyle(TFColor.accent)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding()
            .background(TFColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: TFRadius.cardCompact))
        }
        .buttonStyle(.plain)
    }

    /// The governance signal your ratings are currently producing, in plain language.
    ///
    /// `nil` when there is nothing to say — no feedback on this day yet, or a neutral signal,
    /// where inventing a reassurance would be noise. The signal needs at least two rated
    /// sessions to exist at all, so early in a block this is silent by design rather than
    /// broken.
    private var feedbackResponseText: String? {
        guard day.hasSessionFeedback else { return nil }
        // Scoped to THIS day's week, matching how generation actually builds the signal
        // (WorkoutView's next-week request filters to a single week before snapshotting).
        //
        // Reading every week instead produced a line that asserted a consequence which would
        // not happen: on the first rated day of a week, generation sees one session and stays
        // neutral, while an all-weeks read pulls in the tail of the previous week, crosses the
        // recovery threshold, and promises load changes nobody requested. It also let an old
        // day's card describe ratings recorded weeks AFTER the session being viewed.
        // Reads exactly the sessions that govern next week's weight suggestions
        // (`WorkoutEffortGovernance.signal(governingWeek:)`, same rule `holdsWeights`), so the line and the suggestions
        // cannot disagree (council review 2026-11-23: this line used to promise a hold that the
        // weight suggestions never applied).
        // Only where next week is an ordinary training week (`cardLine(for:ratedWeek:blockWeeks:)`):
        // not before the deload, and not in the block's last week, whose successor is a new
        // program reading only its own ratings.
        guard let program = day.program else { return nil }
        let rated = program.days.compactMap(\.ratedSessionFeedback)
        return WorkoutEffortGovernance.cardLine(
            forWeek: rated.filter { $0.week == day.weekNumber }.sorted { $0.dayNumber < $1.dayNumber }.map(\.feedback),
            ratedWeek: day.weekNumber,
            blockWeeks: program.maxWeeks
        )
    }

    /// Duration first (it's the auto-tracked highlight), then ratings or the prompt.
    private var sessionFeedbackSubtitle: String {
        let durationPrefix = day.sessionDurationMinutes.map { "\($0) min · " } ?? ""
        let body = day.hasSessionFeedback
            ? "Effort \(day.sessionEffort)/5 · Stimulus \(day.stimulusQuality)/5 · Pain \(day.jointPain)/5 · \(day.performanceRating?.rawValue ?? "Not rated")"
            : "Rate this session to tune next week."
        return durationPrefix + body
    }

    /// The previous block's last ratings, for week 1 only. The same rule generation applies
    /// (`makeProgressionLookup`), so the card and the AI's instructions agree.
    private var previousBlockRatings: WorkoutEffortGovernance.Signal {
        guard day.weekNumber == 1, let program = day.program else { return .neutral }
        let started = program.createdDate
        let earlier = FetchDescriptor<WorkoutProgram>(
            predicate: #Predicate { $0.createdDate < started },
            sortBy: [SortDescriptor(\.createdDate, order: .reverse)])
        let previous = WorkoutProgram.lastTrained(in: (try? modelContext.fetch(earlier)) ?? [])
        return WorkoutEffortGovernance.signal(
            startingBlockAfter: (previous?.days ?? []).compactMap(\.ratedSessionFeedback))
    }

    // MARK: - Exercise List

    var exerciseList: some View {
        // Resolved once per render, OUTSIDE the loop. Every card used to read the
        // `performanceLogSnapshots` computed property from inside `ForEach`, which decoded
        // every performance log in the database once per exercise — see the property's own
        // note for why that was the expensive way to answer a per-exercise question.
        let historyByKey = performanceSnapshotsByKey
        let startingRatings = previousBlockRatings
        let trainingDays = TrainingBreak.days(of: allPerformanceLogs.map(\.loggedAt))

        return VStack(alignment: .leading, spacing: 10) {
            TFSectionLabel(text: "Exercises")

            ForEach(day.activeExercises) { exercise in
                // Each of these scans the full log set, so they are resolved ONCE here and
                // handed down rather than recomputed inside the card.
                let entry = weightSummary(for: exercise)
                let previous = latestSetLogs(for: exercise)
                let today = sessionSetLogs(for: exercise)

                ExerciseCard(
                    exercise: exercise,
                    summary: sessionSummary(
                        for: exercise,
                        entry: entry,
                        previous: previous,
                        today: today
                    ),
                    weightSummary: entry,
                    latestSetLogs: previous,
                    sessionSetLogs: today,
                    sessionWarmupSets: SetLoggingService.loggedWarmups(for: exercise, in: allPerformanceLogs),
                    // Only this exercise's history. The card's single consumer
                    // (`WorkoutProgressionEngine.effortSignal`) filters to one canonical key
                    // and keeps three sessions, so handing it the whole database was work
                    // done purely to be discarded.
                    performanceHistory: historyByKey[
                        ExerciseWeightEntry.canonicalLookupKey(exercise.exerciseName)
                    ] ?? [],
                    previousPrescription: previousPrescription(for: exercise),
                    previousBlockRatings: startingRatings,
                    trainingDays: trainingDays,
                    isExpanded: expandedExerciseIDs.contains(exercise.persistentModelID),
                    onToggle: { toggleExercise(exercise) },
                    onToggleExpanded: { toggleExpanded(exercise) },
                    onFinalSetLogged: { autoCompleteAfterFinalSet(exercise) },
                    onLogWeight: { exerciseForWeightLogging = exercise },
                    onSetStatus: { setStatus($0, on: exercise) },
                    onReplace: { exerciseForReplacement = exercise },
                    onClearStatus: { clearStatus(on: exercise) }
                )
                .id(exercise.persistentModelID)
            }
            let replaced = day.sortedExercises.filter { !$0.replacementName.isEmpty }
            if !replaced.isEmpty {
                DisclosureGroup("Replacement history") {
                    ForEach(replaced) { exercise in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(exercise.exerciseName) → \(exercise.replacementName)").font(.subheadline)
                            Text("\(sessionSetLogs(for: exercise).count) of \(exercise.sets) sets logged before the swap.")
                                .font(.caption).foregroundStyle(.secondary)
                            if exercise.completionStatus == .skippedPain {
                                Text("Pain was reported on the original exercise.").font(.caption).foregroundStyle(TFColor.warning)
                            }
                            ForEach(sessionSetLogs(for: exercise)) { set in
                                Text("Set \(set.setNumber): \(set.weightLbs.formatted()) lb × \(set.repsCompleted)")
                                    .font(.caption)
                            }
                        }.padding(.vertical, 6)
                    }
                }
            }
        }
    }

    /// Resolves the one answer to "what happened on this exercise?" that every element of the
    /// card reads from.
    ///
    /// The best-date argument is the subtle part. `bestLoggedAt` is nil whenever the summary
    /// row has not yet promoted a separate best record — which is exactly the case where the
    /// row itself IS the current best, including a personal best set minutes ago. Passing it
    /// bare would report `wasSetToday == false` for the very case the flag was added for, and
    /// `resolve` would accept that silently because a missing date is documented as
    /// historical. Fall back to the row's own timestamp, matching what AddExerciseWeightSheet
    /// and DataBackupManager already do.
    func sessionSummary(
        for exercise: WorkoutExercise,
        entry: ExerciseWeightEntry?,
        previous: [SetLogEntry],
        today: [SetLogEntry]
    ) -> ExerciseSessionSummary {
        ExerciseSessionSummary.resolve(
            isCompleted: exercise.isCompleted,
            completionStatus: exercise.completionStatus,
            plannedSets: exercise.sets,
            reps: exercise.reps,
            targetRIR: exercise.targetRIR,
            loggedSets: today,
            previousSets: previous,
            bestWeightLbs: entry.map { $0.hasBestRecord ? $0.bestWeightLbs : $0.weightLbs },
            bestReps: entry.flatMap { $0.hasBestRecord ? ($0.bestRepsCompleted ?? $0.repsCompleted) : $0.repsCompleted },
            bestLoggedAt: entry.flatMap { $0.hasBestRecord ? $0.bestLoggedAt : $0.loggedAt }
        )
    }

    /// Opens only the current lift (the first not-yet-completed exercise) on first load,
    /// so a finished or returning day stays collapsed. Runs once per view lifetime; every
    /// manual open/close afterward wins.
    private func seedExpansionIfNeeded() {
        guard !didSeedExpansion else { return }
        didSeedExpansion = true
        if let current = day.sortedExercises.first(where: { !$0.isCompleted }) {
            expandedExerciseIDs = [current.persistentModelID]
        } else {
            expandedExerciseIDs = []
        }
    }

    private func toggleExpanded(_ exercise: WorkoutExercise) {
        let id = exercise.persistentModelID
        withAnimation(.easeInOut(duration: 0.2)) {
            if expandedExerciseIDs.contains(id) {
                expandedExerciseIDs.remove(id)
            } else {
                expandedExerciseIDs.insert(id)
            }
        }
    }

    var partialCompletionPromptTitle: String {
        guard let exercise = completionPromptExercise else {
            return "Finish as modified?"
        }
        let logged = sessionSetLogs(for: exercise).count
        return logged > 0 ? "Finish \(logged)/\(exercise.sets) sets?" : "Complete without logged sets?"
    }

    var partialCompletionActionLabel: String {
        guard let exercise = completionPromptExercise else {
            return "Finish Modified"
        }
        let logged = sessionSetLogs(for: exercise).count
        return logged > 0 ? "Finish \(logged)/\(exercise.sets)" : "Finish Modified"
    }

    var completionPromptMessage: String {
        guard let exercise = completionPromptExercise else {
            return "Logged sets guide future weights."
        }
        let logged = sessionSetLogs(for: exercise).count
        if logged > 0 {
            return "It will be marked Modified. Only logged sets count toward progress."
        }
        return "It will be marked Modified with no sets recorded."
    }

    func toggleExercise(_ exercise: WorkoutExercise) {
        if !exercise.isCompleted, exercise.sets > 0 {
            let logged = sessionSetLogs(for: exercise).count
            if logged < exercise.sets {
                completionPromptExercise = exercise
                TFHaptics.impact(.soft)
                return
            }
        }

        // Snapshot before mutating — it captures the exercise's own flags, so taking it
        // afterwards would "restore" the very values the rollback is meant to undo.
        let snapshot = DispositionSnapshot(exercise: exercise, day: day, status: exercise.completionStatus)
        exercise.isCompleted.toggle()
        if !exercise.isCompleted && snapshot.status == .completedModified {
            exercise.completionStatus = nil
        }
        commitDisposition(of: exercise, operation: "exercise completion toggle", restoring: snapshot)
    }

    /// Ticks the completion check the instant the last prescribed set is logged.
    ///
    /// Deliberately NOT routed through `toggleExercise`: that is a toggle, so a stray call on
    /// an already-finished lift would UN-finish it. This only ever moves an exercise forward.
    /// It also skips the partial-completion alert on purpose — the alert exists to ask about
    /// missing sets, and by definition none are missing here.
    func autoCompleteAfterFinalSet(_ exercise: WorkoutExercise) {
        guard !exercise.isCompleted else { return }
        let snapshot = DispositionSnapshot(exercise: exercise, day: day, status: exercise.completionStatus)
        exercise.isCompleted = true
        commitDisposition(
            of: exercise,
            operation: "final set auto-completion",
            restoring: snapshot,
            // Stated rather than looked up. The set that triggered this is already persisted,
            // but `allPerformanceLogs` is a `@Query` and republishes on its own schedule, so
            // re-reading it here can still come back empty — which on a single-set exercise
            // would leave the card sitting open on work it has just finished.
            knownToHaveLoggedWork: true
        )
    }

    func completeExerciseAsModified(_ exercise: WorkoutExercise) {
        let snapshot = DispositionSnapshot(exercise: exercise, day: day, status: exercise.completionStatus)
        exercise.isCompleted = true
        exercise.completionStatus = .completedModified
        commitDisposition(of: exercise, operation: "exercise modified completion", restoring: snapshot)
    }

    /// Records an exercise's disposition (completed / modified / skipped / cleared) that
    /// the caller has already applied, then re-derives the day through the one funnel that
    /// owns that decision. Every path that can finish a day lands here, so skipping the
    /// last lift closes the session exactly like ticking it off does.
    /// - Parameter knownToHaveLoggedWork: set by callers that know a set was just written and
    ///   cannot rely on the `@Query` having caught up yet. Only affects whether the card
    ///   closes itself; it never changes what is stored.
    func commitDisposition(
        of exercise: WorkoutExercise,
        operation: String,
        restoring snapshot: DispositionSnapshot,
        knownToHaveLoggedWork: Bool = false
    ) {
        let transition = SessionLifecycle.syncDayCompletion(for: day)

        guard PersistenceReporter.save(modelContext, operation: operation) else {
            modelContext.rollback()
            snapshot.restore(exercise: exercise, day: day)
            TFHaptics.error()
            return
        }

        DataBackupManager.shared.writeAutomaticBackupCoalesced(using: modelContext)
        TFHaptics.impact(.light)

        // A settled exercise with work behind it has nothing left to operate, so it closes
        // itself. Ticking the check used to leave a full-height card open — set logger, rest
        // band and all — and the lifter had to tap the same card a second time to get past it.
        //
        // The logged-sets condition is the exception that keeps this honest. A lift finished
        // with NOTHING logged renders a "Log what you did" remedy inside the open card and
        // nowhere else; collapsing it would hide the only way out of a state the app itself
        // just flagged as incomplete. Same for a skip cleared later — "Clear" lives in that
        // row too. So: resolved AND something to show for it collapses; resolved and empty
        // stays open holding its own fix.
        if exercise.isCompleted && (knownToHaveLoggedWork || !sessionSetLogs(for: exercise).isEmpty) {
            // ...and the next lift opens in its place (council review 2026-11-23: finishing one
            // exercise left every card closed, so each new lift began with a tap to open it).
            // The next unfinished lift after this one in day order, else the first unfinished
            // one. Not when the day just finished: that collapses everything below.
            let order = day.activeExercises
            let after = order.drop(while: { $0.persistentModelID != exercise.persistentModelID }).dropFirst()
            let next = transition == .justFinished ? nil
                : (after.first(where: { !$0.isCompleted }) ?? order.first(where: { !$0.isCompleted }))
            withAnimation(.easeInOut(duration: 0.2)) {
                expandedExerciseIDs.remove(exercise.persistentModelID)
                if let next { _ = expandedExerciseIDs.insert(next.persistentModelID) }
            }
            if let next { scrollTarget = next.persistentModelID }
        }

        if transition == .justFinished {
            // Training is over, so the day becomes something to review rather than operate.
            //
            // The one-time seed already lands a RETURNING finished day collapsed, but it runs
            // once per view lifetime and cannot help here: over a session the lifter opens
            // each card as they reach it, and by the last set all of them are open. Nothing
            // ever closed them again, so the moment of finishing left six full-height cards —
            // each still leading with a Log-sets button — between the lifter and the summary
            // they actually want.
            //
            // Collapsing here is the missing state transition, not a second default.
            withAnimation(.easeInOut(duration: 0.25)) {
                expandedExerciseIDs.removeAll()
            }
            feedbackDay = day
        } else if transition == .reopened {
            // Symmetry. Finishing collapses everything, so un-finishing has to give the lifter
            // somewhere to land — otherwise a mis-tap and an undo leaves six closed cards and
            // no indication of which one just re-opened.
            withAnimation(.easeInOut(duration: 0.25)) {
                // Discarded explicitly: `Set.insert` returns (inserted:memberAfterInsert:), and
                // as the closure's only statement that tuple becomes `withAnimation`'s return
                // value — which nothing reads, hence "result of call is unused". Whether the ID
                // was already present is genuinely irrelevant here; the card ends up open either
                // way.
                _ = expandedExerciseIDs.insert(exercise.persistentModelID)
            }
        }
    }

    /// Pre-change state for the rollback path. SwiftData's `rollback()` reverts the store,
    /// but the in-memory objects this view already mutated need restoring by hand.
    struct DispositionSnapshot {
        let exerciseCompleted: Bool
        let dayCompleted: Bool
        let sessionEndedAt: Date?
        let sessionClosed: Bool
        let status: ExerciseCompletionStatus?
        let painReviewRaw: String

        init(exercise: WorkoutExercise, day: WorkoutDay, status: ExerciseCompletionStatus?) {
            self.exerciseCompleted = exercise.isCompleted
            self.dayCompleted = day.isCompleted
            self.sessionEndedAt = day.sessionEndedAt
            self.sessionClosed = day.isSessionClosed
            self.status = status
            self.painReviewRaw = exercise.painReviewRaw
        }

        func restore(exercise: WorkoutExercise, day: WorkoutDay) {
            exercise.isCompleted = exerciseCompleted
            exercise.completionStatus = status
            exercise.painReviewRaw = painReviewRaw
            day.isCompleted = dayCompleted
            day.sessionEndedAt = sessionEndedAt
            day.isSessionClosed = sessionClosed
        }
    }

    /// "I'm done for today" with work still unresolved — ran out of time and walked away.
    /// Closes the clock and opens feedback so the session is recorded honestly, but
    /// deliberately does NOT mark the day complete: the untouched exercises are real
    /// missing work and skip/pain history feeds next week's programming.
    func finishSessionEarly() {
        if SessionLifecycle.canCancelAccidentalStart(day, logs: allPerformanceLogs) {
            showingResetConfirmation = true
            return
        }
        let previousEnd = day.sessionEndedAt
        let previousClosed = day.isSessionClosed
        SessionLifecycle.markSessionEnded(for: day)
        guard PersistenceReporter.save(modelContext, operation: "finish session early") else {
            modelContext.rollback()
            day.sessionEndedAt = previousEnd
            day.isSessionClosed = previousClosed
            TFHaptics.error()
            return
        }
        DataBackupManager.shared.writeAutomaticBackupCoalesced(using: modelContext)
        TFHaptics.impact(.light)
        feedbackDay = day
    }

    /// Skip / substitute / modified from the exercise's action menu. A skip resolves the
    /// exercise for today, so it can finish the day and trigger feedback just like the
    /// completion checkmark — the case that used to leave a timed-out session open.
    func setStatus(_ status: ExerciseCompletionStatus, on exercise: WorkoutExercise) {
        let snapshot = DispositionSnapshot(exercise: exercise, day: day, status: exercise.completionStatus)
        exercise.completionStatus = status
        if status == .skippedPain && exercise.painReviewRaw != "avoid" { exercise.painReviewRaw = "" }
        // Any settling status finishes the exercise, not just skips. Picking "Completed" from
        // the menu used to set the status and leave isCompleted false, so the card claimed to
        // be done while the resolver read it as not started and the day never closed.
        if status.marksExerciseFinished {
            exercise.isCompleted = true
        }
        commitDisposition(of: exercise, operation: "set exercise status", restoring: snapshot)
    }

    /// Undo a skip / substitution. Re-opens the day if that exercise was holding it shut,
    /// which the old inline handler never did — a cleared skip could leave the day ticked
    /// off with unresolved work in it.
    func clearStatus(on exercise: WorkoutExercise) {
        let snapshot = DispositionSnapshot(exercise: exercise, day: day, status: exercise.completionStatus)
        if exercise.completionStatus?.isSkipped == true {
            exercise.isCompleted = false
        }
        exercise.completionStatus = nil
        commitDisposition(of: exercise, operation: "clear exercise status", restoring: snapshot)
    }

    /// What the session did, shown above the ratings when it ends (council review 2026-11-23:
    /// finishing opened a sheet that only asked for ratings and said nothing back). A best is
    /// claimed only when the stored best was set on the session's day AND beats every earlier
    /// session for that exercise (`PersonalBestCheck.isImprovement`): a first-ever session or a
    /// tie is not a new best. Not covered by a test (view code over `@Query` data).
    func sessionRecap(for day: WorkoutDay) -> [WorkoutSessionFeedbackSheet.RecapLine] {
        // Start first: a best set before midnight in a session that ended after it is stamped
        // with the start's day (follow-up review 2026-11-24).
        let sessionDay = day.sessionStartedAt ?? day.sessionEndedAt ?? .now
        let calendar = Calendar.current
        return day.activeExercises.map { exercise in
            var newBest: String?
            if let entry = weightSummary(for: exercise), let bestDate = entry.bestLoggedAt,
               calendar.isDate(bestDate, inSameDayAs: sessionDay) {
                let key = ExerciseWeightEntry.canonicalLookupKey(exercise.exerciseName)
                let earlier = ExerciseBestRule.best(of: allPerformanceLogs
                    .filter { $0.canonicalExerciseKey == key && !calendar.isDate($0.loggedAt, inSameDayAs: bestDate) }
                    .compactMap(\.summaryCandidate))
                let after = PersonalBestCheck.Record(weightLbs: entry.bestWeightLbs, reps: entry.bestRepsCompleted)
                if let earlier {
                    let before = PersonalBestCheck.Record(weightLbs: earlier.weightLbs, reps: earlier.reps)
                    if PersonalBestCheck.isImprovement(after, over: before) {
                        newBest = PersonalBestCheck.text(after, over: before)
                    }
                }
            }
            return WorkoutSessionFeedbackSheet.RecapLine(
                name: exercise.exerciseName,
                loggedSets: sessionSetLogs(for: exercise).count,
                plannedSets: exercise.sets,
                skipped: exercise.completionStatus?.isSkipped ?? false,
                newBest: newBest
            )
        }
    }

    func weightSummary(for exercise: WorkoutExercise) -> ExerciseWeightEntry? {
        ExerciseWeightStore.summary(for: exercise, within: allWeightLogs)
    }

    /// The most recent completed session before the one on screen — the "last session"
    /// reference.
    func latestSetLogs(for exercise: WorkoutExercise) -> [SetLogEntry] {
        SetLoggingService.previousSets(for: exercise, in: allPerformanceLogs)
    }

    /// Sets logged for the session on screen: today's while training, that day's when looking
    /// back at a day already trained.
    func sessionSetLogs(for exercise: WorkoutExercise) -> [SetLogEntry] {
        SetLoggingService.loggedSets(for: exercise, in: allPerformanceLogs)
    }

    /// What the previous session recorded as its own prescription.
    ///
    /// Resolved through `SetLoggingService.previousLog`, the same call `latestSetLogs` goes
    /// through, so the prescription and the sets it describes always come from one session.
    func previousPrescription(for exercise: WorkoutExercise) -> RecordedPrescription {
        guard let log = SetLoggingService.previousLog(for: exercise, in: allPerformanceLogs) else {
            return .unrecorded
        }
        return RecordedPrescription(
            sets: log.recordedPrescribedSets, repRange: log.recordedRepRange,
            targetRIR: MesocyclePhase.isDeloadSession(workoutDayNumber: log.workoutDayNumber) ? nil : log.recordedTargetRIR)
    }

    /// Performance history sliced by canonical exercise key, built ONCE per render.
    ///
    /// `ExercisePerformanceLog.decodedSetLogs` runs a full `JSONDecoder` pass on every access.
    /// This used to be a flat array read from inside `exerciseList`'s `ForEach`, so a single
    /// render decoded every log in the database once per exercise card — and a card only ever
    /// looks at its OWN exercise, so the rest was decoded and thrown away.
    ///
    /// The cost landed at the worst possible moment. This view's body re-runs on every
    /// keystroke in the inline set logger and every minute from the session-timer
    /// `TimelineView`, so the waste compounded while the lifter was mid-set typing a weight,
    /// and it grew with every workout ever logged.
    ///
    /// Grouping by the log's stored `canonicalExerciseKey` while callers look up by
    /// `canonicalLookupKey(exerciseName)` is the same pairing `effortSignal` already relies
    /// on, and the startup normalizers re-derive stored keys from names each launch — so this
    /// introduces no assumption that was not already load-bearing.
    var performanceSnapshotsByKey: [String: [WorkoutPerformanceLogSnapshot]] {
        // Deload-week sessions drop out wherever a full-week one exists, matching
        // `SetLoggingService.previousLog` (owner, 2026-11-20).
        Dictionary(
            grouping: WorkoutProgressionEngine.progressionHistory(allPerformanceLogs.map {
                WorkoutPerformanceLogSnapshot(
                    canonicalExerciseKey: $0.canonicalExerciseKey,
                    loggedAt: $0.loggedAt,
                    setLogs: $0.decodedSetLogs,
                    prescribedReps: $0.prescribedReps,
                    prescribedSets: $0.prescribedSets,
                    prescribedTargetRIR: $0.recordedTargetRIR,
                    workoutDayNumber: $0.workoutDayNumber
                )
            }),
            by: \.canonicalExerciseKey
        )
    }
}

/// What a past session was PRESCRIBED, as that session recorded it.
///
/// Both fields are optional because sessions logged before the prescription was stored have
/// no answer, and an absent prescription must never be read as "0 sets" or "no rep range" —
/// a reader that treated 0 as real would call every legacy session unfinished.
struct RecordedPrescription: Equatable {
    let sets: Int?
    let repRange: RepRange?
    /// nil when not recorded, and for a deload session, whose easy sets were asked for.
    var targetRIR: Int? = nil

    static let unrecorded = RecordedPrescription(sets: nil, repRange: nil)
}

// MARK: - Exercise Card

struct ExerciseCard: View {
    @Environment(\.modelContext) private var modelContext
    let exercise: WorkoutExercise
    /// The resolved answer to "what happened here?", built once by the parent. Every element
    /// that used to read `exercise.isCompleted` directly reads this instead, so the card can
    /// no longer contradict itself.
    let summary: ExerciseSessionSummary
    let weightSummary: ExerciseWeightEntry?
    /// The most recent *completed* session before today — drives the "last session"
    /// panel and the progression suggestion.
    let latestSetLogs: [SetLogEntry]
    /// Sets already logged for today's in-progress session — drives the inline logger.
    let sessionSetLogs: [SetLogEntry]
    /// Warm-ups on today's session (`ExercisePerformanceLog.warmupSetsJSON`); never working sets.
    var sessionWarmupSets: [SetLogEntry] = []
    /// All decoded performance sessions, used for the exercise-specific effort signal.
    let performanceHistory: [WorkoutPerformanceLogSnapshot]
    /// What the PREVIOUS session was prescribed, from that session's own record.
    ///
    /// The card grades whichever session `progressionReferenceSets` selected. When that is
    /// the previous one, grading it against `exercise.reps` scores old work by today's
    /// programming — change a lift from 12-15 to 15-20 and last month's good 14-rep sets
    /// retroactively become failures. This is that session's own answer.
    let previousPrescription: RecordedPrescription
    /// What the previous block's last ratings do to this block's first week
    /// (`WorkoutEffortGovernance.signal(startingBlockAfter:)`); read only in week 1.
    var previousBlockRatings: WorkoutEffortGovernance.Signal = .neutral
    /// Every day with a log, for spotting a break (`TrainingBreak`).
    let trainingDays: [Date]
    /// Whether this card is open. Ownership lives in the parent so the default (only the
    /// current lift open) can reason across exercises; the card just renders the state.
    let isExpanded: Bool
    let onToggle: () -> Void
    let onToggleExpanded: () -> Void
    /// Fired once, on the log that fills the last outstanding set. The parent owns the
    /// completion decision (it has to re-derive the whole day from it), so the card only
    /// reports that the exercise ran out of work to do.
    let onFinalSetLogged: () -> Void
    let onLogWeight: () -> Void
    /// Skip / substitute / modified selections are applied by the parent, not here: the
    /// day's completion state has to be re-derived from the same funnel that the
    /// completion checkmark uses, and the card cannot see its siblings.
    let onSetStatus: (ExerciseCompletionStatus) -> Void
    let onReplace: () -> Void
    let onClearStatus: () -> Void
    @State private var showDetails = false
    @State private var pendingSkip: ExerciseCompletionStatus?
    /// "New best" banner after a set beats the stored best (`PersonalBestCheck`).
    @State private var newBestText: String?

    var latestWeightLog: ExerciseWeightEntry? {
        weightSummary
    }

    var bestWeightText: String? {
        guard let latestWeightLog else { return nil }
        let bestWeight = latestWeightLog.hasBestRecord ? latestWeightLog.bestWeightLbs : latestWeightLog.weightLbs
        return formatLoad(bestWeight)
    }

    var lastRepsTileText: String? {
        latestWeightLog?.repsCompleted.map { "\($0) reps" }
    }

    var bestRepsTileText: String? {
        guard let latestWeightLog else { return nil }
        let bestReps = latestWeightLog.hasBestRecord ? (latestWeightLog.bestRepsCompleted ?? latestWeightLog.repsCompleted) : latestWeightLog.repsCompleted
        return bestReps.map { "\($0) reps" }
    }

    var parsedPrescription: ExercisePrescription? {
        ExercisePrescription.parse(from: exercise.notes)
    }

    /// Previous-session analysis. Drives set-log PREFILL (chain the next set off last
    /// session's working load) and the "Last" panel. Deliberately NOT today's — prefilling
    /// from a set you just logged would fight the live draft chaining in InlineSetLogger.
    var workingSetAnalysis: WorkingSetAnalysis {
        WorkingSetAnalysis.analyze(latestSetLogs)
    }

    /// The session the progression cue and anomaly check must reason about: today's logged
    /// sets the instant they exist, otherwise the previous completed session. Progression
    /// answers "what next time," so once today is logged it MUST reflect today — not keep
    /// coaching off a session you've already beaten (the live bug: a 135 lb × 15 set that
    /// was told to "try 105 lb next session" because the cue was frozen on last week's 100).
    var progressionReferenceSets: [SetLogEntry] {
        sessionSetLogs.isEmpty ? latestSetLogs : sessionSetLogs
    }

    var progressionAnalysis: WorkingSetAnalysis {
        WorkingSetAnalysis.analyze(progressionReferenceSets)
    }

    /// The session-ratings signal (RATE-001) for the session this card's cue is ABOUT. Before
    /// today's sets the cue is for today, governed by last week's ratings; once today's sets are
    /// logged it grades them for next time, governed by THIS week's ratings, as next-week
    /// generation is (devil's advocate 2026-11-24: the card read the wrong week after logging).
    /// Past the block's last week the next session is a new program, which holds nothing.
    var sessionRatingsSignal: WorkoutEffortGovernance.Signal {
        guard let day = exercise.day, let program = day.program else { return .neutral }
        let target = day.weekNumber + (sessionSetLogs.isEmpty ? 0 : 1)
        guard target <= program.maxWeeks else { return .neutral }
        if target == 1 { return previousBlockRatings }
        return WorkoutEffortGovernance.signal(governingWeek: target,
                                              rated: program.days.compactMap(\.ratedSessionFeedback))
    }

    /// The prescription belonging to the session `progressionReferenceSets` chose.
    ///
    /// Today's sets are trained under today's card, so `exercise` is the right answer for
    /// them. The previous session was trained under whatever the program said THEN, which is
    /// the only fair thing to grade it by. Falls back to the current prescription when that
    /// session predates the recording, which is exactly the old behaviour — never a refusal
    /// to coach.
    var gradedSessionPrescription: (repRange: RepRange, prescribedSets: Int?)? {
        let gradingToday = !sessionSetLogs.isEmpty
        let currentRange = RepRange.parse(exercise.reps)
        if gradingToday {
            guard let currentRange else { return nil }
            return (currentRange, exercise.sets > 0 ? exercise.sets : nil)
        }
        guard let range = previousPrescription.repRange ?? currentRange else { return nil }
        return (range, previousPrescription.sets)
    }

    /// Cross-session sanity check on the just-logged session. The intra-session anomaly
    /// detector needs 3+ sets to establish a center, so single-set isolation work (a rear-
    /// delt machine, a raise) has NOTHING guarding a fat-fingered entry — and that entry
    /// silently becomes the Best and the next progression baseline. Compare today's working
    /// load with last session's: an implausible one-week jump earns a soft "confirm or fix"
    /// (it never blocks). The ~10 lb floor keeps tiny-weight ratios (5→10) from over-firing;
    /// a ≥25% single-session jump is far beyond any step the engine would ever recommend.
    var historicalLoadAnomaly: (setNumber: Int, weight: Double, reference: Double)? {
        let today = WorkingSetAnalysis.analyze(sessionSetLogs)
        guard let todayWeight = today.workingWeight, todayWeight > 0,
              let top = today.topWorkingSet else { return nil }
        let prior = WorkingSetAnalysis.analyze(latestSetLogs)
        guard let priorWeight = prior.workingWeight, priorWeight > 0 else { return nil }
        guard todayWeight >= priorWeight * 1.25, todayWeight - priorWeight >= 10 else { return nil }
        return (top.setNumber, todayWeight, priorWeight)
    }

    /// True when this exercise sits inside a deload block. Deload weeks intentionally pull
    /// load back (roughly 10% under the prior block, stopping shy of failure), so the
    /// "add load / go heavier" cue is wrong here and is replaced by hold-back coaching.
    ///
    /// Read from the PROGRAM STRUCTURE, never from prose. This used to search the day name,
    /// the day notes, and the exercise notes for the word "deload", which meant a week-3 note
    /// saying "the deload doesn't come until next week" silenced the real progression banner on
    /// every card of the block's hardest day — and a genuine week-4 note, which the prompt asks
    /// NOT to label as a deload, left the deload week coaching ordinary load increases.
    ///
    /// A missing `day` resolves to false. Every exercise reaching this card was loaded THROUGH
    /// its day, so the nil case is a broken object graph rather than a real training state —
    /// and of the two wrong answers, "not a deload" at least leaves the evidence-based banner
    /// in charge instead of overriding it with hold-back coaching derived from nothing.
    var isDeloadContext: Bool {
        exercise.day?.isDeloadWeek ?? false
    }

    /// The set count the coaching note explicitly prescribes for THIS exercise, if any
    /// (e.g. "complete 4 clean sets" → 4). Weekly-volume phrasing ("the 10 direct sets the
    /// blueprint prescribes") is deliberately excluded. Used to detect note-vs-structured
    /// drift left behind when the generator trimmed the set count without rewriting prose.
    var noteClaimedSetCount: Int? {
        let note = exercise.notes
        let patterns = [
            #"(?i)\ball\s+(\d+)\s+(?:clean\s+|quality\s+|working\s+|hard\s+)?sets\b"#,
            #"(?i)\bcomplete\s+(\d+)\s+(?:clean\s+|quality\s+|working\s+|hard\s+)?sets\b"#,
            #"(?i)\b(\d+)\s+(?:clean|quality|working|hard)\s+sets\b"#,
        ]
        var best: Int?
        for pattern in patterns {
            if let value = firstIntCapture(note, pattern) {
                best = max(best ?? value, value)
            }
        }
        return best
    }

    private func firstIntCapture(_ text: String, _ pattern: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: text) else { return nil }
        return Int(text[captureRange])
    }

    /// Defends the cue against a coaching note stored truncated mid-thought (seen live:
    /// "…chase reps first at"). A well-formed note ends in . ! or ? and is returned
    /// untouched; only text that trails off with no terminal punctuation AND ends on a
    /// connector/preposition gets its dangling tail trimmed so the card never renders a
    /// broken half-sentence. The real fix for the truncated DATA is regenerating the
    /// program (generator/parsing layer) — this just stops it from LOOKING broken.
    private func tidyTrailingFragment(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last, !".!?".contains(last) else { return trimmed }
        let danglers: Set<String> = [
            "at", "the", "a", "an", "and", "or", "to", "of", "for", "with", "in", "on",
            "before", "after", "then", "than", "as", "by", "up", "your", "you", "is",
            "are", "this", "that", "into", "from", "toward", "so", "but"
        ]
        func tailWord(_ words: [String]) -> String? {
            words.last?.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        }
        var words = trimmed.split(separator: " ").map(String.init)
        guard let tail = tailWord(words), danglers.contains(tail) else { return trimmed }
        while let tail = tailWord(words), danglers.contains(tail) { words.removeLast() }
        let rebuilt = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return rebuilt.isEmpty ? trimmed : "\(rebuilt)…"
    }

    /// Full-length coaching for the Details view. The progression banner owns load/rep
    /// advice, so an AI progression sentence surviving here can sit directly under a
    /// banner saying the opposite (seen live: "hold 70 lb" under an "Add load" banner
    /// after 3x14 beat a 10-12 prescription).
    private func detailedWorkoutInsight(
        from note: String,
        hideProgressionCue: Bool,
        hideDeloadCue: Bool
    ) -> String {
        tidyTrailingFragment(
            coachingSentences(
                from: note,
                hideProgressionCue: hideProgressionCue,
                hideDeloadCue: hideDeloadCue
            ).joined(separator: " ")
        )
    }

    /// Lives in `CoachingProse` so the day's session-note summary runs the SAME filter this
    /// card does. It previously existed only here, which is why the day note — rendered at the
    /// top of the very same screen — was the one piece of coaching text with no filter at all.
    private func coachingSentences(
        from note: String,
        hideProgressionCue: Bool,
        hideDeloadCue: Bool
    ) -> [String] {
        CoachingProse.filteredSentences(
            in: note,
            hideProgressionCue: hideProgressionCue,
            hideDeloadCue: hideDeloadCue
        )
    }

    /// The load for a week whose PRESCRIPTION changed, not just its numbers.
    ///
    /// The add / hold / reduce verdicts all assume the prescription stayed put — they compare
    /// last session's reps against a rep range and move the load a step. That assumption breaks
    /// the moment the generator writes a different range, which it is free to do every week,
    /// and the result was the failure this whole line of work exists to kill: maxing 2x10-14 at
    /// 35 lb produced "add load, try 37.5" printed beside a 3x15-20 prescription that needs
    /// about 30. Neither half was wrong on its own; nothing owned the sentence in between.
    ///
    /// Only for a PAST session. Today's sets were performed under today's card, so there is no
    /// translation to do — the ordinary verdicts are already correct for them.
    var crossPrescriptionSuggestion: ProgressionSuggestion? {
        guard sessionSetLogs.isEmpty,
              let currentRange = RepRange.parse(exercise.reps)
        else { return nil }

        let analysis = progressionAnalysis

        // Every session logged before the prescription was recorded has no stored answer, and
        // requiring one here made this whole path dead on arrival: it could only ever fire for
        // sessions logged AFTER the feature shipped, which is to say weeks in the future, while
        // the lifter kept being coached off the old same-prescription verdicts in the meantime.
        // That is exactly what shipped — a 2-set session at 77 lb x 12 met a 4-set prescription
        // and the card said "On track at 77 lb, build all sets to 15" for a load the honest
        // answer put near 67.5.
        //
        // Both fallbacks are observations, not inventions:
        //  * the set count is COUNTED from the session's own working sets, which is the best
        //    available evidence of the work that was actually done at that load;
        //  * the rep range falls back to the CURRENT one, i.e. assume it did not move. A range
        //    change that cannot be seen is not asserted, so this can never manufacture a
        //    translation out of nothing — an unrecorded session with an unchanged set count
        //    falls through to the ordinary verdicts exactly as before.
        let observedSets = analysis.workingSets.count
        let previousRange = previousPrescription.repRange ?? currentRange
        let previousSets = previousPrescription.sets ?? (observedSets > 0 ? observedSets : nil)

        guard WorkoutLoadTranslation.shouldTranslate(previousRange: previousRange, currentRange: currentRange,
                                                     previousSets: previousSets, currentSets: exercise.sets) else { return nil }
        // Bodyweight has no load to translate, and the legacy "1 lb" stand-in is not a real
        // load either — every other load path in the app consults this, so this one must too.
        guard let referenceLoad = analysis.workingWeight,
              !WorkoutProgressionEngine.isBodyweightEquivalent(referenceLoad),
              // On a bodyweight movement the logged number is ADDED load, not the resistance,
              // so there is nothing here to translate across rep ranges.
              !WorkoutProgressionEngine.isBodyweightBasedMovement(exercise.exerciseName),
              let freshest = analysis.workingSets.max(by: { $0.reps < $1.reps })
        else { return nil }

        let key = ExerciseWeightEntry.canonicalLookupKey(exercise.exerciseName)
        guard let outcome = WorkoutLoadTranslation.translate(
            reference: .init(
                loadLbs: referenceLoad,
                repsAchieved: freshest.reps,
                reserveReps: freshest.rir ?? 1,
                hitPrescribedCeiling: freshest.reps >= previousRange.high
            ),
            target: .init(
                sets: exercise.sets,
                repFloor: currentRange.low,
                targetRIR: Double(exercise.targetRIR ?? 1)
            ),
            fatigueDecayPerSet: WorkoutLoadTranslation.estimatedFatigueDecayPerSet(
                for: key, from: performanceHistory
            ),
            incrementLbs: WorkoutProgressionEngine.incrementLbs(forExerciseName: exercise.exerciseName)
        ) else { return nil }

        // A protected week (RATE-001) lets the translated load come down but not go up.
        let recommended = WorkoutEffortGovernance.cappedTranslatedLoad(
            outcome.recommendedLoadLbs, lastWorkingWeight: referenceLoad, sessionRatings: sessionRatingsSignal)
        let newLoad = formatWeight(recommended)
        let oldLoad = formatWeight(referenceLoad)
        // Only state the old range when it was actually RECORDED. For a session that predates
        // the recording the range fell back to the current one, and printing that as history
        // would assert a fact the app cannot see.
        let was = previousPrescription.repRange.map { " in the \($0.low)-\($0.high) range" } ?? ""
        let now = "\(exercise.sets)x\(currentRange.low)-\(currentRange.high)"

        // A swing this large is a red flag about the prescription, not a load to follow
        // confidently. Surfaced rather than silently obeyed, and never quietly clamped into
        // looking reasonable — the lifter is told the number AND that it looks wrong.
        guard !outcome.isImplausibleSwing else {
            return ProgressionSuggestion(
                icon: ProgressionSuggestion.doubleCheckIcon,
                text: "\(now) is a big jump from \(oldLoad) lb x \(freshest.reps)\(was). The estimate is about \(newLoad) lb — double-check it",
                color: TFColor.warning
            )
        }

        let heldForRecovery = recommended < outcome.recommendedLoadLbs
        let direction = heldForRecovery
            ? "would take more weight, but your recent session ratings flagged pain or a tough week, so hold it"
            : recommended < referenceLoad
                ? "needs less weight"
                : (recommended > referenceLoad ? "needs more weight" : "keeps the same weight")
        return ProgressionSuggestion(
            icon: recommended < referenceLoad ? "arrow.down.circle.fill" : "arrow.right.circle.fill",
            text: "Start at \(newLoad) lb — last time was \(oldLoad) lb x \(freshest.reps)\(was), and this week's \(now) \(direction)",
            color: TFColor.info,
            compactText: "Suggested start: \(newLoad) lb · \(currentRange.low)–\(currentRange.high) reps",
            suggestedLoad: recommended
        )
    }

    /// The load an untouched weight box starts at. The cue's own number wins, so the box never
    /// contradicts the sentence beside it, but only before the first set: once sets are logged the
    /// cue is about NEXT time, and the box must keep following today's sets.
    var startingWeight: Double? {
        guard !isDeloadContext else { return nil }
        let cueLoad = sessionSetLogs.isEmpty ? progressionSuggestion?.suggestedLoad : nil
        return cueLoad ?? workingSetAnalysis.workingWeight
    }

    /// Last session's assistance setting for an assisted pull-up, chin-up or dip
    /// (`AssistedProgression`); nil when that session was not assisted.
    var suggestedAssist: Double? {
        guard AssistedProgression.supportsAssistance(exercise.exerciseName) else { return nil }
        return AssistedProgression.suggestedAssist(from: latestSetLogs)
    }

    /// True when the session the cue grades was done on an assistance machine. Load-based
    /// coaching would read those sets as plain bodyweight and say "add load".
    var gradesAssistedSession: Bool {
        AssistedProgression.supportsAssistance(exercise.exerciseName)
            && AssistedProgression.workingSets(progressionReferenceSets) != nil
    }

    /// The cue for an assisted session: progress is LESS help. Pinned by
    /// AssistedProgressionTests (the decision and its sentence); the wiring is UI.
    func assistedSuggestion(repRange: RepRange, prescribedSets: Int?) -> ProgressionSuggestion? {
        guard let session = AssistedProgression.workingSets(progressionReferenceSets) else { return nil }
        let streak = AssistedProgression.belowFloorStreak(
            for: ExerciseWeightEntry.canonicalLookupKey(exercise.exerciseName),
            from: performanceHistory,
            assistLbs: session.assist,
            repFloor: repRange.low
        )
        guard let decision = AssistedProgression.evaluate(
            sets: progressionReferenceSets, repRange: repRange, belowFloorStreak: streak,
            protectRecovery: sessionRatingsSignal == .protectRecovery
        ) else { return nil }
        // Same rule as the load cue: an unfinished session has not earned the next step.
        if decision.verdict == .lessAssistance, let prescribedSets,
           progressionReferenceSets.count < prescribedSets {
            return ProgressionSuggestion(
                icon: "hand.raised.fill",
                text: "You logged \(progressionReferenceSets.count) of \(setsLabel(prescribedSets)). Finish all sets at this assistance before using less.",
                color: TFColor.warning
            )
        }
        let text = AssistedProgression.cue(for: decision, repRange: repRange)
        switch decision.verdict {
        case .lessAssistance:
            return ProgressionSuggestion(icon: "arrow.up.circle.fill", text: text, color: TFColor.success)
        case .buildReps:
            return ProgressionSuggestion(icon: "arrow.right.circle.fill", text: text, color: TFColor.info)
        case .holdAssistance, .moreAssistance:
            return ProgressionSuggestion(icon: "arrow.down.circle.fill", text: text, color: TFColor.warning)
        }
    }

    /// The usual advice, unless the lifter is back after a break (`TrainingBreak`). The rule and its
    /// wording are pinned by LoadGuardTests; this choice between the two is UI and is not.
    var progressionSuggestion: ProgressionSuggestion? {
        let suggestion = usualSuggestion
        guard sessionSetLogs.isEmpty, let usual = suggestion, !usual.isFirstSession, let log = latestWeightLog else { return suggestion }
        let lastDone = ([log.loggedAt] + performanceHistory.map(\.loggedAt)).max() ?? log.loggedAt
        guard let advice = TrainingBreak.advice(lastDone: lastDone, trainingDays: trainingDays, now: .now,
                                                isOlderAdult: AppSettingsStore.isOlderAdult),
              // Short of a cut, a break only stops weight from going up.
              advice.cut > 0 || usual.increasesLoad,
              // A rep change too big to translate has its own warning.
              usual.icon != ProgressionSuggestion.doubleCheckIcon,
              // The deload already goes about 10% lighter.
              !isDeloadContext || advice.cut > 0.10 else { return usual }
        if gradesAssistedSession, let session = AssistedProgression.workingSets(progressionReferenceSets) {
            return .afterBreak(text: TrainingBreak.assistedCue(advice, assistLbs: session.assist), load: nil)
        }
        let weight = progressionAnalysis.workingWeight ?? log.weightLbs
        // A new rep range may already ask for less weight; the break then comes off that.
        let base = min(weight, crossPrescriptionSuggestion?.suggestedLoad ?? weight)
        let load = TrainingBreak.startingLoad(from: base, cut: advice.cut, exerciseName: exercise.exerciseName)
        // Advice that already asks for less stands.
        if let lower = usual.suggestedLoad, base == weight, lower <= (load ?? weight), lower < weight { return usual }
        return .afterBreak(text: TrainingBreak.cue(advice, weight: load == nil ? base : weight, load: load), load: load ?? base)
    }

    private var usualSuggestion: ProgressionSuggestion? {
        // On a deload day, never tell the lifter to add weight — that contradicts the
        // prescription. Coach to hold the lighter load regardless of last session's reps.
        // On an assistance machine "lighter" means MORE help, so it gets its own sentence.
        if isDeloadContext {
            return gradesAssistedSession ? .assistedDeloadGuidance : .deloadGuidance
        }
        // Before any same-prescription verdict: those all assume the prescription held, and
        // saying "add load" under a rep range the lifter has never trained is the exact bug.
        if let translated = crossPrescriptionSuggestion { return translated }
        // A brand-new exercise has nothing to suggest from. Between-block rotation makes this
        // routine rather than rare, so say how to pick the first load instead of saying nothing.
        guard let log = latestWeightLog else { return .firstSession(targetRIR: exercise.targetRIR, exerciseName: exercise.exerciseName) }
        guard let graded = gradedSessionPrescription else { return nil }
        if gradesAssistedSession {
            return assistedSuggestion(repRange: graded.repRange, prescribedSets: graded.prescribedSets)
        }
        let suggestion = ProgressionSuggestion.evaluate(
            analysis: progressionAnalysis,
            summaryRepsCompleted: log.repsCompleted,
            repRange: graded.repRange,
            lastWeight: log.weightLbs,
            exerciseName: exercise.exerciseName,
            performanceHistory: performanceHistory,
            currentWeek: exercise.day?.weekNumber,
            sessionRatings: sessionRatingsSignal,
            prescribedSets: graded.prescribedSets,
            targetRIR: sessionSetLogs.isEmpty ? previousPrescription.targetRIR : exercise.targetRIR,
            // Before the first set the cue is for today's session, not the one after it.
            isForToday: sessionSetLogs.isEmpty,
            isLosingFat: AppSettingsStore.isLosingFat
        )
        // An unfinished session is not evidence that a load was easy. Before this, the
        // engine saw only the sets that exist and read "one good set" as a completed
        // prescription beaten — so stopping early was rewarded with heavier weight next
        // time. Gated on load increases alone: a hold or a reduce cue is still the right
        // answer mid-session, and only an increase can be *earned* by work not done.
        //
        // Silent when the prescription was never recorded. Comparing against today's set
        // count instead would accuse a lifter who correctly finished 2 of 2 last week of
        // quitting, purely because this week's card asks for 3.
        if let suggestion, suggestion.increasesLoad,
           let prescribed = graded.prescribedSets,
           progressionReferenceSets.count < prescribed {
            return .finishPrescribedSets(logged: progressionReferenceSets.count, prescribed: prescribed)
        }
        // Safety net for already-generated workouts where the note still prescribes more
        // sets than the (trimmed) structured count: don't let the generic heuristic
        // greenlight a load increase the written prescription says to hold. Self-correcting
        // — once prose and structured sets agree, this veto goes quiet.
        if let suggestion, suggestion.increasesLoad,
           let claimed = noteClaimedSetCount, claimed > exercise.sets {
            return .completePrescribedSets(claimed)
        }
        // Owner, 2026-11-19: his past pull-ups and dips were logged as BW though they were
        // done on the assistance machine (those logs stay as they are). Until an assisted set
        // is logged, the BW cue above says to add load, which is wrong for him; say how to
        // switch over, once, right beside it.
        if let suggestion, suggestion.increasesLoad,
           AssistedProgression.supportsAssistance(exercise.exerciseName),
           WorkoutProgressionEngine.isBodyweightEquivalent(log.weightLbs) {
            return ProgressionSuggestion(
                icon: suggestion.icon,
                text: suggestion.text + ". Using the assistance machine? Tap Assisted and log its help instead.",
                color: suggestion.color,
                compactText: suggestion.compactText,
                suggestedLoad: suggestion.suggestedLoad
            )
        }
        return suggestion
    }

    var cleanedCoachingNote: String {
        if let parsedPrescription {
            return parsedPrescription.cleanedNotes
        }
        return exercise.notes.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var detailedCoachingNote: String {
        detailedWorkoutInsight(
            from: cleanedCoachingNote,
            hideProgressionCue: progressionSuggestion.map { !$0.isFirstSession } ?? false,
            hideDeloadCue: isDeloadContext
        )
    }

    var displayTempo: String? {
        let structuredTempo = exercise.tempo.trimmingCharacters(in: .whitespacesAndNewlines)
        if !structuredTempo.isEmpty {
            return structuredTempo
        }
        return parsedPrescription?.tempo
    }

    /// Structured target RIR when generation provided it; prose-parsed fallback for
    /// programs generated before the structured field existed.
    var displayTargetRIR: String? {
        if let structured = exercise.targetRIR { return String(structured) }
        return parsedPrescription?.rir
    }

    var prescriptionItems: [ExercisePrescriptionPillData] {
        var items = [
            ExercisePrescriptionPillData(label: setsLabel(exercise.sets)),
            ExercisePrescriptionPillData(label: "\(exercise.reps) reps")
        ]
        if let tempo = displayTempo {
            items.append(
                ExercisePrescriptionPillData(
                    label: "Tempo \(tempo)",
                    explanation: tempoExplanation(tempo)
                )
            )
        }
        if let rir = displayTargetRIR {
            items.append(
                ExercisePrescriptionPillData(
                    label: "RIR \(rir)",
                    explanation: rirExplanation(rir)
                )
            )
        }
        return items
    }

    /// Reads the four digits back as the phases they represent, using this exercise's own
    /// numbers rather than a generic definition — "3-0-1-0" means nothing until someone says
    /// which 3 and which 1.
    private func tempoExplanation(_ tempo: String) -> String {
        // Trimmed per component: the structured field is compact, but the prose fallback
        // parsed out of a coaching note can arrive as "3 - 0 - 1 - 0" and would otherwise
        // render "Lower for 3  seconds".
        let phases = tempo
            .split(separator: "-")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard phases.count == 4 else {
            return "Seconds per phase of each rep: lowering, pause at the bottom, lifting, pause at the top."
        }
        func seconds(_ value: String) -> String {
            if value.uppercased() == "X" { return "as fast as you can control" }
            return value == "1" ? "1 second" : "\(value) seconds"
        }
        return """
        Seconds per phase of every rep:

        • Lower for \(seconds(phases[0]))
        • Pause at the bottom for \(seconds(phases[1]))
        • Lift for \(seconds(phases[2]))
        • Pause at the top for \(seconds(phases[3]))
        """
    }

    /// RIR is the effort target the whole programme is built on, so it earns a concrete
    /// reading rather than an expansion of the acronym.
    ///
    /// Takes a String because `displayTargetRIR` is one: the structured `targetRIR` field is
    /// an Int, but the prose fallback parsed out of the coaching note can be a range ("2-3").
    /// Read the leading number for the concrete sentence and fall back to the general
    /// definition when it isn't a plain integer.
    private func rirExplanation(_ rir: String) -> String {
        let leading = Int(rir.prefix { $0.isNumber })
        let tail: String
        switch leading {
        case 0: tail = "Take the set to the point where another rep would fail."
        case 1: tail = "Stop when you could manage one more rep, and no more."
        case 2: tail = "Stop when you could manage two more reps — hard, but not to failure."
        case 3: tail = "Stop well short of failure; this is a deliberate back-off."
        case .some(let value): tail = "Stop with \(value) reps still available."
        case nil: tail = "Stop before failure, leaving the listed number of reps in the tank."
        }
        return "Reps In Reserve: reps left in the tank when you rack the set.\n\n\(tail)"
    }

    /// The all-time best, with its reps, marked when it was set in THIS session.
    ///
    /// The marker is load-bearing and was nearly lost when the card-face strip that carried it
    /// was removed. "Last" excludes today and "Best" includes it, which is incoherent unless
    /// stated: a live card read "Last 40 lb x 15" above "Best 50 lb · 14 reps" where the 50 lb
    /// had been logged minutes earlier, while a notice four lines below asked the lifter to
    /// confirm that same 50 lb was not a mis-log. Saying which one it is costs three words.
    var bestSummaryText: String? {
        guard let bestWeightText else { return nil }
        let value = bestRepsTileText.map { "\(bestWeightText) · \($0)" } ?? bestWeightText
        return summary.best?.wasSetToday == true ? "\(value) — set today" : value
    }

    var body: some View {
        Group {
            if isExpanded {
                expandedBody
            } else {
                VStack(spacing: 0) {
                    collapsedRow
                    // A best set on the LAST set closes the card in the same moment (the
                    // exercise finishes itself), so the banner inside the open card was never
                    // seen; it is shown on the closed row instead (council review 2026-11-23).
                    if let newBestText {
                        Label(newBestText, systemImage: "trophy.fill")
                            .font(.caption.bold())
                            .foregroundStyle(TFColor.success)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 12)
                            .transition(.opacity)
                            .accessibilityAddTraits(.isStaticText)
                    }
                }
            }
        }
        // Owned here rather than by the banner, so the banner clears itself whether the card is
        // open or closed when it fires.
        .task(id: newBestText) {
            guard newBestText != nil else { return }
            // A cancelled wait returns early instead of falling through: the task restarts when
            // the card opens or closes, and when a second best replaces the first, and clearing
            // then would wipe the line the lifter is about to read (design review 2026-11-24).
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            withAnimation { newBestText = nil }
        }
        // Green fill is earned by performed work, not by the day being settled. A lift skipped
        // for pain or ticked off with nothing logged keeps the neutral surface.
        .background(summary.deservesCleanCompletionTreatment ? TFColor.success.opacity(0.05) : TFColor.surface)
        .clipShape(RoundedRectangle(cornerRadius: TFRadius.cardCompact))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(summary.deservesCleanCompletionTreatment ? TFColor.success.opacity(0.2) : Color.clear, lineWidth: 1)
        )
        // The last set completes the exercise and removes its rest card while that rest is
        // starting; this is what keeps a "Rest over" alert from buzzing for a finished lift.
        .onChange(of: exercise.isCompleted) { _, isDone in
            let key = RestEndAlerts.key(for: exercise)
            if isDone {
                RestEndAlerts.shared.exerciseFinished(exerciseKey: key)
            } else {
                RestEndAlerts.shared.exerciseReopened(exerciseKey: key)
            }
        }
    }

    /// Closed state, per the owner's spec: exercise name + prescription (`3×8-12`) only.
    /// The green fill (from `body`) is the "completed" signal, so nothing else competes
    /// here. The whole row is the tap target — a forgiving hit area for a sweaty gym thumb.
    private var collapsedRow: some View {
        HStack(spacing: 12) {
            Text(exercise.exerciseName)
                .font(.subheadline.bold())
                .foregroundStyle(exercise.isCompleted ? .secondary : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            Spacer(minLength: 8)

            Text(compactPrescription)
                .font(.caption.bold())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Image(systemName: "chevron.down")
                .font(.caption.bold())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        // The whole closed row is the target, not the caret in it — the caret is only the
        // affordance saying the row does something.
        .frame(minHeight: TFTapTarget.minimum)
        .contentShape(Rectangle())
        .onTapGesture { onToggleExpanded() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(exercise.exerciseName), \(compactPrescription)")
        .accessibilityHint("Double tap to expand")
    }

    /// Sets by rep range and nothing more — "3×8-12". Falls back to a bare set count if a
    /// program somehow has no rep string.
    private var compactPrescription: String {
        exercise.reps.isEmpty ? "\(exercise.sets) sets" : "\(exercise.sets)×\(exercise.reps)"
    }

    private var expandedBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            exerciseHeader

            VStack(alignment: .leading, spacing: 10) {
                ExercisePrescriptionPillRow(items: prescriptionItems)

                // A finished exercise has no rest left to run — hide the timer band. The
                // last set now completes the exercise on its own, so the band disappears
                // as that final rest would have started: there is no next set OF THIS
                // EXERCISE. The rest before the next exercise is not timed automatically; the
                // next card (opened on finish) starts with its own timer stopped.
                if exercise.restSeconds > 0 && !exercise.isCompleted {
                    ExerciseRestTimerView(
                        exercise: exercise,
                        loggedSets: sessionSetLogs,
                        suggestedWeight: startingWeight,
                        targetRepsPlaceholder: RepRange.parse(exercise.reps)?.high,
                        // Kept on deload days (unlike the load prefill): it decides whether the row
                        // starts assisted, and the deload cue already says to use more help.
                        suggestedAssist: suggestedAssist,
                        onLogSet: { setNumber, weight, reps, rir, assist in
                            logSetFromCard(setNumber: setNumber, weight: weight, reps: reps, rir: rir, assist: assist)
                        }
                    )
                }

                InlineSetLogger(
                    exercise: exercise,
                    loggedSets: sessionSetLogs,
                    suggestedWeight: startingWeight,
                    targetRepsPlaceholder: RepRange.parse(exercise.reps)?.high,
                    // Kept on deload days (unlike the load prefill): it decides whether the row
                        // starts assisted, and the deload cue already says to use more help.
                        suggestedAssist: suggestedAssist,
                    onLog: { setNumber, weight, reps, rir, assist in
                        logSetFromCard(setNumber: setNumber, weight: weight, reps: reps, rir: rir, assist: assist)
                    },
                    onClear: { setNumber in
                        SetLoggingService.clearSet(setNumber: setNumber, for: exercise, modelContext: modelContext)
                    },
                    warmupSets: sessionWarmupSets,
                    onLogWarmup: { weight, reps in
                        SetLoggingService.logWarmup(weightLbs: weight, reps: reps, for: exercise, modelContext: modelContext)
                    },
                    onClearWarmup: { number in
                        SetLoggingService.clearWarmup(number: number, for: exercise, modelContext: modelContext)
                    }
                )
                if let newBestText {
                    Label(newBestText, systemImage: "trophy.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(TFColor.success)
                        .clipShape(RoundedRectangle(cornerRadius: TFRadius.cardCompact))
                        .transition(.opacity)
                        .accessibilityAddTraits(.isStaticText)
                }

                // Last session's loads and the personal best deliberately do NOT appear on
                // the card face. They were a third tinted strip under the set logger saying
                // what `Details` already says in full — per-set, with warm-up and anomaly
                // roles marked — so the card face repeated the weaker version of it. Details
                // covers both shapes: `setLogBreakdown` when previous sets exist, and
                // `ExerciseWeightSnapshotTile` when only a summary row does.

                if let suggestion = progressionSuggestion {
                    ExerciseGuidanceCard(
                        suggestion: ProgressionSuggestion(icon: suggestion.icon, text: suggestion.compactText ?? suggestion.text, color: suggestion.color),
                        coachingText: ""
                    )
                }

                // One tile for every warning about today's logging, not one tile each. A
                // load-sanity check plus two adherence flags used to stack as three separate
                // tinted boxes — three alarms for what is one conversation about the same
                // session, and enough height to push the rest of the card off screen.
                if !setNotices.isEmpty {
                    SetAnomalyNotice(texts: setNotices)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 14)

            // Reads the resolved state, not the stored status. A lift ticked off with fewer
            // sets than prescribed carries no status at all, so the old condition left it
            // wearing a plain green check identical to five genuinely completed lifts.
            if let qualifier = summary.qualifierLabel {
                completionStatusRow(
                    qualifier,
                    isSkip: summary.completionStatus?.isSkipped ?? false,
                    isClearable: summary.completionStatus != nil,
                    // A lift marked done with nothing logged leaves no trace for future
                    // programming. Naming that in the qualifier and then offering no way to
                    // fix it is a dead end, so the row carries the remedy.
                    needsLogging: summary.needsLoggingPrompt
                )
            }

            if showDetails {
                Divider().padding(.horizontal, 14)
                detailContent
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }

            Divider().padding(.horizontal, 14)
            exerciseActionRow
        }
    }

    private func bestRecord(_ entry: ExerciseWeightEntry?) -> PersonalBestCheck.Record? {
        guard let entry, entry.hasBestRecord else { return nil }
        return PersonalBestCheck.Record(weightLbs: entry.bestWeightLbs, reps: entry.bestRepsCompleted)
    }

    /// The single place a set reaches storage from this card, used by BOTH the inline
    /// "Log sets" list and the full-screen rest timer's entry panel. Two entry points in the
    /// UI must never mean two ways of writing training data: they differ only in where the
    /// numbers were typed, so completion reporting and the rest-timer signal stay identical.
    @discardableResult
    private func logSetFromCard(setNumber: Int, weight: Double, reps: Int, rir: Double?, assist: Double?) -> Bool {
        // Read before the save: `weightSummary` is the stored entry the save updates in place.
        let bestBefore = bestRecord(weightSummary)
        guard SetLoggingService.logSet(
            setNumber: setNumber,
            weightLbs: weight,
            reps: reps,
            rir: rir,
            assistLbs: assist,
            for: exercise,
            modelContext: modelContext
        ) else { return false }
        // A finished set is when rest begins. The rest card decides what to do with this:
        // it starts a timer that is sitting still and leaves a running one alone.
        NotificationCenter.default.post(
            name: .tfWorkoutSetLogged,
            object: exercise.persistentModelID
        )
        reportFinalSetIfComplete(setNumber: setNumber)
        if let bestBefore, let bestAfter = bestRecord(weightSummary),
           PersonalBestCheck.isImprovement(bestAfter, over: bestBefore) {
            withAnimation { newBestText = PersonalBestCheck.text(bestAfter, over: bestBefore) }
            TFHaptics.success()
        }
        return true
    }

    /// Reports the log that fills the last outstanding set, so the exercise can tick itself
    /// off instead of asking the lifter to confirm what they just told the app.
    ///
    /// The count is derived from the set NUMBERS already on screen plus the one just written,
    /// not from a re-read: `sessionSetLogs` is the parent's `@Query`-backed array and does not
    /// yet include this set. That also makes the trigger idempotent — re-logging a set that
    /// was already filled leaves the union unchanged, so the "was it incomplete before?" test
    /// fails and nothing fires.
    private func reportFinalSetIfComplete(setNumber: Int) {
        // Never re-open a decision that is already made. A skipped lift is resolved too, and
        // logging a set on it must not silently convert the skip into a completion.
        guard !summary.state.isResolved else { return }

        // Mirrors `InlineSetLogger.programmedCount` so the tick lands exactly when the badge
        // reads N/N. Logging a set beyond the prescription raises the bar rather than leaving
        // a visibly unfinished counter on a card that has closed itself.
        func required(_ setNumbers: Set<Int>) -> Int {
            max(exercise.sets, setNumbers.max() ?? 0, 1)
        }

        let before = Set(sessionSetLogs.map { $0.setNumber })
        let after = before.union([setNumber])
        guard before.count < required(before), after.count >= required(after) else { return }
        onFinalSetLogged()
    }

    /// Every warning about today's logging, strongest signal first, for the single notice
    /// tile on the card face.
    ///
    /// An implausible load is decidable without any history, so it leads — it must not be
    /// shadowed by the two checks that need some. Only one load-sanity sentence is ever
    /// emitted: the three cases below are the same complaint seen through progressively
    /// weaker evidence, so saying all three would be saying it three times.
    ///
    /// The consequence differs by case and the copy must not overstate it. With 3+ sets the
    /// mis-log is ALSO an anomaly, so it is excluded from the working load that drives the next
    /// target — only a set that survived as `.working` is actually driving progression. Prefer
    /// that one when it exists so the sentence and the set it points at agree. Whether an
    /// anomaly counts toward the BEST is a separate rule since 2026-11-24
    /// (`ExerciseBestRule.recordTop`): a heavy top set flagged here can still be a record, so the
    /// anomaly sentence says which (design review wording, round 3 check).
    private var setNotices: [String] {
        var notices: [String] = []

        if let implausible = progressionAnalysis.implausibleSets.first(where: { $0.role == .working })
            ?? progressionAnalysis.implausibleSets.first {
            notices.append(
                implausible.role == .working
                    ? "Check Set \(implausible.setNumber): \(formatLoad(implausible.weightLbs)) looks like a typo. If left, it counts as your best and next target."
                    : "Check Set \(implausible.setNumber): \(formatLoad(implausible.weightLbs)) looks like a typo. It's left out of your progress."
            )
        } else if let anomaly = progressionAnalysis.anomalies.first {
            let reference = progressionAnalysis.workingWeight ?? anomaly.weightLbs
            let recordWeight = ExerciseBestRule.recordTop(from: progressionReferenceSets)?.weightLbs ?? reference
            notices.append(
                anomaly.weightLbs > recordWeight + 0.001
                    ? "Check Set \(anomaly.setNumber): \(formatLoad(anomaly.weightLbs)) looks like a typo next to your \(formatLoad(reference)) sets. It's left out of your best and your progress."
                    : "Set \(anomaly.setNumber): \(formatLoad(anomaly.weightLbs)) is well above your \(formatLoad(reference)) working sets. It counts toward your best, but next targets use the \(formatLoad(reference)) sets. If it's a typo, fix it."
            )
        } else if let hist = historicalLoadAnomaly {
            notices.append(
                "Check Set \(hist.setNumber): \(formatLoad(hist.weight)) is a big jump from last session's \(formatLoad(hist.reference)). A typo here would set a false best."
            )
        }

        // How today's work departed from what was prescribed. Descriptive only — the
        // progression bullet in the guidance tile above owns every statement about what to
        // load next. Still capped at two: grouping them removed the stacked boxes, not the
        // risk of a set-by-set list burying the card.
        notices.append(contentsOf: summary.adherence.prefix(2).map(\.noticeText))

        return notices
    }

    private var exerciseHeader: some View {
        HStack(spacing: 12) {
            Button {
                onToggle()
            } label: {
                // Three distinct marks, because "settled" and "performed" are different
                // things: a filled green check for work actually done as written, a filled
                // neutral check for a lift that is resolved but was skipped or left short,
                // and an empty circle for outstanding work.
                // Filled once resolved, but green ONLY for work performed as written. A lift
                // skipped for pain or ticked off with nothing logged reads as settled, not as
                // an achievement.
                Image(systemName: summary.state.isResolved ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(summary.deservesCleanCompletionTreatment ? TFColor.success : Color.secondary)
            }
            // A glyph is not a target. Both controls in this header were sized by their icon —
            // roughly 20pt for the circle and 12pt for the caret — sitting a few points apart
            // on the screen used mid-set with chalky hands. Missing the caret and hitting the
            // circle does not just fail, it marks the exercise complete.
            .frame(minWidth: TFTapTarget.minimum, minHeight: TFTapTarget.minimum)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
            .accessibilityLabel(exercise.isCompleted ? "Mark \(exercise.exerciseName) incomplete" : "Mark \(exercise.exerciseName) complete")

            VStack(alignment: .leading, spacing: 2) {
                // Completed exercises are dimmed, not struck through: a line through the
                // title reads as "deleted/cancelled," the opposite of "done." The green
                // check plus the muted color already communicate completion.
                Text(exercise.exerciseName)
                    .font(.subheadline.bold())
                    .foregroundStyle(summary.state.isResolved ? .secondary : .primary)

                if !exercise.muscleTarget.isEmpty {
                    Text(exercise.muscleTarget)
                        .font(.caption2)
                        .foregroundStyle(TFColor.accent)
                }
            }
            // Tapping the title area collapses the card (the completion circle to its left
            // is a separate Button, so it is unaffected). The caret is the visible
            // affordance; this just widens the hit area.
            .contentShape(Rectangle())
            .onTapGesture { onToggleExpanded() }

            Spacer()

            Text("#\(exercise.order + 1)")
                .font(.caption2.bold())
                .foregroundStyle(.tertiary)

            Button {
                onToggleExpanded()
            } label: {
                Image(systemName: "chevron.up")
                    .font(.caption.bold())
                    .foregroundStyle(.tertiary)
                    .frame(minWidth: TFTapTarget.minimum, minHeight: TFTapTarget.minimum)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Collapse \(exercise.exerciseName)")
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        // The name and the prescription pills are one unit — the pills say what to do with
        // the movement named directly above them. 10pt here plus 14pt of body padding put
        // 24pt between them, which read as two separate blocks.
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private var detailContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let suggestion = progressionSuggestion, suggestion.compactText != nil {
                ExerciseGuidanceCard(suggestion: suggestion, coachingText: "An estimate — adjust if it feels off.")
            }
            if !detailedCoachingNote.isEmpty {
                ExerciseGuidanceCard(suggestion: nil, coachingText: detailedCoachingNote)
            }

            if parsedPrescription != nil || displayTargetRIR != nil {
                HStack(alignment: .center) {
                    if let intensity = parsedPrescription?.intensity,
                       let label = parsedPrescription?.intensityLabel {
                        Text(label)
                            .font(intensity == .light ? .caption : .caption.bold())
                            .foregroundStyle(intensity.color)
                    }

                    Spacer()

                    if let rirValue = displayTargetRIR {
                        Text("RIR \(rirValue)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !latestSetLogs.isEmpty {
                setLogBreakdown
            } else if latestWeightLog != nil {
                ExerciseWeightSnapshotTile(
                    lastWeightText: latestWeightLog.map { formatLoad($0.weightLbs) } ?? "-",
                    lastRepsText: lastRepsTileText,
                    bestWeightText: bestWeightText ?? "-",
                    bestRepsText: bestRepsTileText
                )
            }

            if let latestWeightLog,
               !latestWeightLog.notes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("NOTES")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .tracking(1)
                    Text(latestWeightLog.notes)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Coaching provenance is deliberately NOT shown here. "Written by AI Coach" told
            // the lifter nothing they could act on mid-set, and its siblings ("Built by the
            // training engine") read as an apology for the cue they were about to follow.
            // `coachingSource` is still recorded on every exercise and still surfaced in the
            // generator lab, where auditing where a cue came from is the actual job.
        }
    }

    /// - Parameter isClearable: false when the qualifier was DERIVED rather than stored (a
    ///   lift ticked off with sets outstanding carries no `completionStatus`), in which case
    ///   there is nothing for a Clear button to clear.
    private func completionStatusRow(
        _ label: String,
        isSkip: Bool,
        isClearable: Bool,
        needsLogging: Bool = false
    ) -> some View {
        let tint = isSkip ? TFColor.danger : TFColor.warning
        return HStack(spacing: 6) {
            Image(systemName: isSkip ? "forward.fill" : "arrow.triangle.swap")
                .font(.caption2)
                .foregroundStyle(tint)
            Text(label)
                .font(.caption2.bold())
                .foregroundStyle(tint)
            Spacer()
            if needsLogging {
                Button {
                    onLogWeight()
                } label: {
                    Text("Log what you did")
                        .font(.caption2.bold())
                        .foregroundStyle(TFColor.accent)
                        .frame(minHeight: TFTapTarget.minimum)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if isClearable {
                Button {
                    onClearStatus()
                } label: {
                    Text("Clear")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(minHeight: TFTapTarget.minimum)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(tint.opacity(0.06))
    }

    private var exerciseActionRow: some View {
        HStack(spacing: 16) {
            Button {
                onLogWeight()
            } label: {
                Label("Edit", systemImage: "square.and.pencil")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            Menu {
                Button("Replace exercise", systemImage: "arrow.triangle.swap", action: onReplace)
                // Finishing early already existed behind the empty circle beside the name: a tap
                // there with sets missing asks "Finish 3/4 sets?". The owner did not find it
                // (2026-10-27) and asked for it beside Replace and Skip. It calls `onToggle`,
                // so it is the identical prompt and the same "Modified" record.
                if !exercise.isCompleted, !sessionSetLogs.isEmpty, sessionSetLogs.count < exercise.sets {
                    Button("Finish with \(sessionSetLogs.count) of \(exercise.sets) sets",
                           systemImage: "checkmark.circle", action: onToggle)
                }
                Divider()
                ForEach(ExerciseCompletionStatus.skipChoices) { status in
                    Button {
                        pendingSkip = status
                    } label: {
                        Text(status.rawValue)
                    }
                }
            } label: {
                Label("Options", systemImage: "ellipsis.circle")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
            }
            .alert("Skip \(exercise.exerciseName)?", isPresented: Binding(
                get: { pendingSkip != nil },
                set: { if !$0 { pendingSkip = nil } }
            ), presenting: pendingSkip) { status in
                Button("Cancel", role: .cancel) { pendingSkip = nil }
                Button("Record Skip") {
                    onSetStatus(status)
                    pendingSkip = nil
                }
            } message: { status in
                Text("\(status.skipEffect) Logged sets are kept.")
            }

            NavigationLink {
                ExerciseProgressionView(exerciseName: exercise.exerciseName)
            } label: {
                Label("Progression", systemImage: "chart.line.uptrend.xyaxis")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Button {
                withAnimation(.easeOut(duration: 0.18)) {
                    showDetails.toggle()
                }
            } label: {
                Label(showDetails ? "Hide" : "Details", systemImage: showDetails ? "chevron.up" : "chevron.down")
                    .font(.caption.bold())
                    .foregroundStyle(TFColor.accent)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    var setLogBreakdown: some View {
        let roles = workingSetAnalysis.rolesBySetID

        return VStack(alignment: .leading, spacing: 6) {
            Text("LAST SESSION")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.tertiary)
                .tracking(1)

            ForEach(latestSetLogs) { set in
                let role = roles[set.id] ?? .working
                HStack(spacing: 8) {
                    Text("Set \(set.setNumber)")
                        .font(.caption2.bold())
                        .foregroundStyle(role == .anomaly ? TFColor.warning : TFColor.accent)
                        .frame(width: 38, alignment: .leading)
                    Text(formatSetLoad(set))
                        .font(.caption.bold())
                        .foregroundStyle(role == .anomaly ? TFColor.warning : .primary)
                        .frame(minWidth: 65, alignment: .trailing)
                    Text("\u{00D7}")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Text("\(set.repsCompleted) reps")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if role == .warmup {
                        Text("warm-up")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(TFColor.accent.opacity(0.7))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(TFColor.accent.opacity(0.1))
                            .clipShape(Capsule())
                    } else if role == .anomaly {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(TFColor.warning)
                    }
                    Spacer()
                }
            }

            if let best = bestSummaryText {
                HStack(spacing: 4) {
                    Image(systemName: "trophy.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(TFColor.warning)
                    Text("Best: \(best)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: TFRadius.cardCompact))
    }


}

// MARK: - Exercise Compact Components

struct ExercisePrescriptionPillData: Identifiable {
    let label: String
    /// Plain-language meaning, shown on tap. `nil` for chips that need no gloss — a set count
    /// and a rep range explain themselves.
    ///
    /// "Tempo 3-0-1-0" and "RIR 2" do not. They were inert notation with no affordance to
    /// learn them: fine for the person who configured the programme, a wall for anyone else
    /// and for that same person on a lift they have not touched in three months.
    var explanation: String? = nil

    /// Labels are unique within one prescription (one sets chip, one reps chip, one tempo,
    /// one RIR), so the label is the identity. This used to be keyed by the leading SF Symbol
    /// as well, which no longer exists.
    var id: String { label }
}

struct ExercisePrescriptionPillRow: View {
    let items: [ExercisePrescriptionPillData]

    /// Which chip is currently explaining itself. Held here rather than per-chip so opening
    /// one closes any other.
    @State private var explainingID: String?

    /// At accessibility sizes a chip cannot hold its line in half the card width, so the grid
    /// drops to one column rather than shrinking text toward illegibility.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var columnCount: Int { dynamicTypeSize >= .accessibility1 ? 1 : 2 }

    /// One line at normal text sizes; the stacked grid only at accessibility sizes.
    ///
    /// HISTORY — read before "restoring" the grid
    /// ------------------------------------------
    /// Three layouts have shipped here. The first packed chips left-to-right and wrapped when
    /// full, which stranded RIR alone on a second row and — because chip widths follow their
    /// content ("6-10 reps" is narrower than "10-14 reps") — moved the wrap point and every
    /// x-position from card to card, so no two cards lined up while scrolling a day.
    ///
    /// The fix was a fixed two-column grid, which made position independent of content. That
    /// solved alignment but spent two 44pt rows plus spacing (~95pt) on four short values, on
    /// the one screen used mid-set. On a real day — see the Day 16 report — the prescription
    /// alone pushed the log button, the last-session panel and the cue below the fold, so
    /// reading what to do required scrolling away from the thing being read.
    ///
    /// This is the third: a single row, leading SF Symbols removed (they cost roughly 20pt of
    /// width each and carried no information the label did not already carry). It costs the
    /// cross-card column alignment the grid bought, which is a real loss but a smaller one —
    /// with a single row the chips still share a left edge, and only the interior boundaries
    /// drift. It buys back ~51pt on every exercise card.
    ///
    /// The 44pt tap target on the explainer chips is NOT part of the trade and must survive
    /// any future tightening here: it is what makes Tempo and RIR learnable rather than inert
    /// notation. Height is unchanged at 44pt; only the second row is gone.
    ///
    /// Accessibility sizes keep the stacked layout. One row cannot hold four chips once the
    /// text is that large, and shrinking to fit is precisely the wrong response to someone
    /// asking for bigger text.
    ///
    /// `ViewThatFits` rather than a width guess. A four-chip prescription carrying a full tempo
    /// string ("Tempo 3-0-1-0") measures within a few points of the card's content width on a
    /// standard phone and over it on a small one, so committing unconditionally to one row would
    /// buy the height back by scaling caption2 toward 8pt — unreadable at arm's length, mid-set,
    /// which is the only moment this row is ever read. One row when it genuinely fits, the
    /// stacked pair when it does not.
    var body: some View {
        if dynamicTypeSize >= .accessibility1 {
            stackedRows
        } else {
            ViewThatFits(in: .horizontal) {
                singleRow
                stackedRows
            }
        }
    }

    /// Natural widths, not equal cells: four equal columns would size every chip to the widest
    /// ("Tempo 3-0-1-0") and overflow the card, while natural widths let the short values stay
    /// short and leave the slack where it is needed.
    ///
    /// `fixedSize` on the horizontal axis is what makes `ViewThatFits` able to reject this
    /// layout: without it the chips would compress to fit any width offered, the row would
    /// always "fit", and the stacked fallback would be dead code.
    private var singleRow: some View {
        HStack(spacing: 6) {
            ForEach(items) { item in
                chip(for: item, fillsCell: false)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var stackedRows: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 7) {
                    // Cell sizing lives in `chip(for:)` so it applies uniformly rather than
                    // being reapplied here per placement.
                    ForEach(row) { item in
                        chip(for: item, fillsCell: true)
                    }
                    // Keeps a short final row's cells the same width as every other row's, so
                    // a 3-chip prescription still aligns with a 4-chip one. At most one
                    // filler is ever needed (two columns, so a short row holds exactly one),
                    // which avoids a ForEach over a computed range.
                    if row.count < columnCount {
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    private var rows: [[ExercisePrescriptionPillData]] {
        stride(from: 0, to: items.count, by: columnCount).map { start in
            Array(items[start..<min(start + columnCount, items.count)])
        }
    }

    @ViewBuilder
    private func chip(for item: ExercisePrescriptionPillData, fillsCell: Bool) -> some View {
        let content = HStack(spacing: 4) {
            Text(item.label)
                .font(.caption2.bold())
                .foregroundStyle(.primary)
                .lineLimit(1)
                // The single row does NOT get a lower floor. `ViewThatFits` hands the row to
                // the stacked layout when it will not fit at this size, so scaling stays a
                // rounding allowance rather than the mechanism that makes one row possible —
                // which is what would have driven caption2 toward 8pt on a small phone.
                .minimumScaleFactor(0.82)
            // A quiet affordance: without it a tappable chip is indistinguishable from an
            // inert one, which is the state the whole row was in.
            if item.explanation != nil {
                Image(systemName: "questionmark.circle")
                    .font(.caption2.bold())
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, fillsCell ? 9 : 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.04))
        .clipShape(Capsule())

        // EVERY chip gets the same cell, interactive or not.
        //
        // The tap-target fix originally applied this minimum height only to chips that could
        // explain themselves, which made Tempo and RIR 44pt tall while "sets" and "reps"
        // stayed around 26pt. The layout top-aligns its items, so a taller chip renders its
        // capsule centred — roughly 9pt below its shorter neighbours. That is the misalignment
        // on the card: the two chips carrying a "?" visibly sat lower than the two without.
        //
        // Grouping equal-height chips into the same grid row would hide it, but only by luck
        // of the pairing. Uniform cells make alignment a property of every chip rather than of
        // how they happen to be arranged, so it holds for any future set of chips.
        //
        // Filling the cell width also gives the interactive chips a target of roughly the
        // half-card width rather than the glyph — comfortably past the 44pt minimum in the
        // dimension that is hard to hit — without adding any height to do it.
        //
        // In the single row there is no cell to fill: `maxWidth: .infinity` there would force
        // four equal columns and blow past the card's width. The chip takes its natural width
        // instead, which is still well past 44pt horizontally for every label shown here
        // ("RIR 1", the shortest, is ~68pt with its "?" and padding). The 44pt MINIMUM HEIGHT
        // stays on every chip in both layouts — that is the part that is load-bearing for
        // touch, and dropping it to save a few more points would re-break the tap target and
        // the top-alignment defect described above.
        let cell = content
            .frame(
                // Spelled `CGFloat.infinity` rather than `.infinity`: the parameter is
                // `CGFloat?`, and the leading-dot form does not infer through the Optional.
                maxWidth: fillsCell ? CGFloat.infinity : nil,
                minHeight: TFTapTarget.minimum,
                alignment: .leading
            )

        if let explanation = item.explanation {
            Button {
                TFHaptics.impact(.light)
                explainingID = item.id
            } label: {
                cell.contentShape(Rectangle())
            }
                .buttonStyle(.plain)
                .popover(
                    isPresented: Binding(
                        get: { explainingID == item.id },
                        // Guarded on identity: a dismissal callback arriving after another
                        // chip has claimed `explainingID` would otherwise close the new
                        // popover instead of the one that actually went away.
                        set: { if !$0, explainingID == item.id { explainingID = nil } }
                    )
                ) {
                    Text(explanation)
                        .font(.callout)
                        .multilineTextAlignment(.leading)
                        .padding()
                        .frame(maxWidth: 300)
                        .presentationCompactAdaptation(.popover)
                }
                .accessibilityLabel(item.label)
                .accessibilityHint("Double tap to explain")
        } else {
            cell.accessibilityElement(children: .combine)
        }
    }
}


// MARK: - Exercise Stat

struct ExerciseStat: View {
    let icon: String
    let label: String
    let value: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.subheadline.bold())
                .foregroundStyle(TFColor.accent)
                .frame(height: 16)

            Text(value)
                .font(.subheadline.bold())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

            Text(label.uppercased())
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.tertiary)
                .tracking(1)
        }
        .frame(maxWidth: .infinity)
        .padding(12)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: TFRadius.cardCompact))
    }
}

struct ExerciseWeightSnapshotTile: View {
    let lastWeightText: String
    let lastRepsText: String?
    let bestWeightText: String
    let bestRepsText: String?

    var body: some View {
        HStack(spacing: 0) {
            weightColumn(title: "Last", value: lastWeightText, reps: lastRepsText)
            Divider()
                .padding(.vertical, 10)
            weightColumn(title: "Best", value: bestWeightText, reps: bestRepsText)
        }
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: TFRadius.cardCompact))
    }

    func weightColumn(title: String, value: String, reps: String?) -> some View {
        VStack(spacing: 5) {
            Text(value)
                .font(.subheadline.bold())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

            if let reps, !reps.isEmpty {
                Text(reps)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }

            Text(title.uppercased())
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.tertiary)
                .tracking(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
    }
}

struct ExerciseRestTimerView: View {
    let exercise: WorkoutExercise
    /// Handed straight through to the full-screen timer's set-entry panel: the panel shows
    /// this session's sets and writes through `onLogSet`, which is the card's one and only
    /// save path. Nothing about set logging is duplicated here.
    let loggedSets: [SetLogEntry]
    let suggestedWeight: Double?
    let targetRepsPlaceholder: Int?
    /// Last session's assistance setting (`AssistedProgression`), handed to the full-screen panel.
    let suggestedAssist: Double?
    /// Last argument: machine assistance in lb for an assisted set, else nil.
    let onLogSet: (Int, Double, Int, Double?, Double?) -> Bool

    /// The countdown's rules live in `RestTimerClock` (headless, pinned by
    /// RestEndAlertTests); this view only drives them and draws them.
    @State private var clock: RestTimerClock
    @State private var restTimerTask: Task<Void, Never>?
    @State private var showExpandedRestTimer = false

    init(
        exercise: WorkoutExercise,
        loggedSets: [SetLogEntry],
        suggestedWeight: Double?,
        targetRepsPlaceholder: Int?,
        suggestedAssist: Double?,
        onLogSet: @escaping (Int, Double, Int, Double?, Double?) -> Bool
    ) {
        self.exercise = exercise
        self.loggedSets = loggedSets
        self.suggestedWeight = suggestedWeight
        self.suggestedAssist = suggestedAssist
        self.targetRepsPlaceholder = targetRepsPlaceholder
        self.onLogSet = onLogSet
        _clock = State(initialValue: RestTimerClock(restSeconds: exercise.restSeconds))
    }

    private var isRestTimerActive: Bool { clock.isActive }
    private var remainingRestSeconds: Int { clock.remainingSeconds }
    private var didCompleteRestTimer: Bool { clock.didComplete }

    private var alertKey: String { RestEndAlerts.key(for: exercise) }

    var restDisplayText: String {
        if didCompleteRestTimer { return "00:00" }
        if isRestTimerActive { return formatCountdown(remainingRestSeconds) }
        if clock.isPausedPartWay { return formatCountdown(remainingRestSeconds) }
        return formatRest(clock.restSeconds)
    }

    var restStatusLabel: String {
        if didCompleteRestTimer { return "Complete" }
        if isRestTimerActive { return "Running" }
        if clock.isPausedPartWay { return "Paused" }
        return "Rest"
    }

    var restProgress: Double {
        guard clock.restSeconds > 0 else { return 0 }
        if didCompleteRestTimer { return 1 }
        let clampedRemaining = min(max(remainingRestSeconds, 0), clock.restSeconds)
        return 1 - (Double(clampedRemaining) / Double(clock.restSeconds))
    }

    var timerAccent: Color {
        if didCompleteRestTimer { return TFColor.success }
        if isRestTimerActive { return remainingRestSeconds <= 15 ? TFColor.danger : TFColor.accent }
        if clock.isPausedPartWay { return TFColor.warning }
        return TFColor.accent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isRestTimerActive ? "Rest running" : restStatusLabel)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(timerAccent.opacity(0.85))
                        .tracking(1)
                    Text(restDisplayText)
                        .font(.subheadline.bold())
                        .foregroundStyle(timerAccent)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }

                Spacer(minLength: 0)

                Button {
                    toggleRestTimer()
                } label: {
                    Label(isRestTimerActive ? "Pause" : (remainingRestSeconds != clock.restSeconds ? "Resume" : "Start rest"), systemImage: isRestTimerActive ? "pause.fill" : "play.fill")
                        .font(.caption.bold())
                        .labelStyle(.titleAndIcon)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(timerAccent)
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                if remainingRestSeconds != clock.restSeconds || isRestTimerActive || didCompleteRestTimer {
                    Button {
                        resetRestTimer()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                            .padding(7)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reset rest timer")
                }

                Button {
                    showExpandedRestTimer = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                        .padding(7)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open full-screen rest timer")
            }

            if isRestTimerActive || remainingRestSeconds != clock.restSeconds || didCompleteRestTimer {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(timerAccent.opacity(0.14))
                        Capsule()
                            .fill(timerAccent)
                            .frame(width: geo.size.width * max(0, min(restProgress, 1)))
                    }
                }
                .frame(height: 5)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(timerAccent.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: TFRadius.cardCompact))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Rest timer: \(restStatusLabel), \(restDisplayText)")
        .onAppear {
            if isRestTimerActive && restTimerTask == nil {
                startRestTimer()
            }
            syncRestEndAlert()
        }
        .onDisappear {
            if !showExpandedRestTimer {
                // The alert is deliberately left armed: switching tabs or collapsing the card
                // does not end the rest. Stopping the loop is what lets its banner show instead.
                // A finished exercise is cleared by the card (`exerciseFinished`).
                stopRestTimer()
            }
        }
        // The one place the rest-over alert is armed or cleared: it follows the clock, so no
        // button handler can forget it.
        .onChange(of: clock) { _, _ in
            syncRestEndAlert()
        }
        .onReceive(NotificationCenter.default.publisher(for: .tfWorkoutSetLogged)) { note in
            // A confirmed set starts rest only if the clock is sitting still. It used to
            // restart from full unconditionally, which broke the common order of events:
            // finish the set, hit start yourself, then log the numbers a few seconds later
            // — and watch the countdown you were already running jump back to the top.
            // A timer that is already counting down is now left completely alone.
            guard let id = note.object as? PersistentIdentifier,
                  id == exercise.persistentModelID else { return }
            if clock.startAfterLoggedSet(now: Date()) {
                startRestTimer()
            }
        }
        .fullScreenCover(isPresented: $showExpandedRestTimer) {
            RestTimerFullscreen(
                exerciseName: exercise.exerciseName,
                prescriptionLabel: "\(exercise.sets) sets x \(exercise.reps) reps",
                timeText: restDisplayText,
                accent: timerAccent,
                isTimerActive: isRestTimerActive,
                progress: restProgress,
                programmedSets: exercise.sets,
                loggedSets: loggedSets,
                suggestedWeight: suggestedWeight,
                targetRepsPlaceholder: targetRepsPlaceholder,
                suggestedAssist: suggestedAssist,
                supportsAssistance: AssistedProgression.supportsAssistance(exercise.exerciseName),
                onLogSet: onLogSet,
                onToggle: { toggleRestTimer() },
                onReset: { resetRestTimer() },
                onClose: { showExpandedRestTimer = false }
            )
        }
    }

    func toggleRestTimer() {
        if clock.toggle(now: Date()) {
            startRestTimer()
            TFHaptics.impact(.light)
        } else {
            stopRestTimer()
        }
    }

    func startRestTimer() {
        stopRestTimer()
        RestEndAlerts.shared.setTicking(true, exerciseKey: alertKey)
        restTimerTask = Task { @MainActor in
            while isRestTimerActive && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { return }
                tickRestTimer()
            }
        }
    }

    func stopRestTimer() {
        restTimerTask?.cancel()
        restTimerTask = nil
        RestEndAlerts.shared.setTicking(false, exerciseKey: alertKey)
    }

    func resetRestTimer() {
        clock.reset(now: Date())
        stopRestTimer()
    }

    func tickRestTimer() {
        guard isRestTimerActive else {
            stopRestTimer()
            return
        }
        if clock.tick(now: Date()) {
            stopRestTimer()
            TFHaptics.success()
        }
    }

    private func syncRestEndAlert() {
        RestEndAlerts.shared.sync(
            exerciseKey: alertKey,
            exerciseName: exercise.exerciseName,
            clock: clock,
            now: Date()
        )
    }

    func formatCountdown(_ seconds: Int) -> String {
        let clamped = max(seconds, 0)
        let min = clamped / 60
        let sec = clamped % 60
        return String(format: "%02d:%02d", min, sec)
    }

    func formatRest(_ seconds: Int) -> String {
        if seconds >= 60 {
            let min = seconds / 60
            let sec = seconds % 60
            return sec > 0 ? "\(min)m \(sec)s" : "\(min)m"
        }
        return "\(seconds)s"
    }
}

/// Full-screen rest timer with an inline set-entry panel.
///
/// The panel exists so a working set never costs a swipe: the countdown stays on screen
/// while the numbers for the set just finished are typed and confirmed. It writes through
/// `onLogSet`, which is the card's SAME save path as the inline "Log sets" list — there is
/// deliberately no second way for training data to reach storage. A set confirmed here is
/// indistinguishable from one confirmed in the list, and appears there immediately.
///
/// Status text ("Paused"/"Running") and the "Exercise N" line are intentionally absent. The
/// clock and its buttons already say what state it is in, and the exercise name says which
/// lift it is; the space they used belongs to the set entry.
struct RestTimerFullscreen: View {
    let exerciseName: String
    let prescriptionLabel: String
    let timeText: String
    let accent: Color
    let isTimerActive: Bool
    let progress: Double
    let programmedSets: Int
    /// This session's sets, live from the card's query — so stepping back to an already
    /// logged set shows what was actually stored, not a stale local copy.
    let loggedSets: [SetLogEntry]
    let suggestedWeight: Double?
    let targetRepsPlaceholder: Int?
    /// Last session's assistance setting, prefilled in assisted mode (`AssistedProgression`).
    let suggestedAssist: Double?
    /// Whether this exercise offers the Assisted switch (pull-up, chin-up, dip family).
    let supportsAssistance: Bool
    /// Last argument: machine assistance in lb for an assisted set, else nil.
    let onLogSet: (Int, Double, Int, Double?, Double?) -> Bool
    let onToggle: () -> Void
    let onReset: () -> Void
    let onClose: () -> Void

    @State private var currentSet = 1
    @State private var didPickStartingSet = false
    @State private var logError: String?
    /// "Set 2 saved", shown briefly after a successful Log so the lifter SEES the save rather
    /// than inferring it from the set number changing.
    @State private var savedConfirmation: String?
    @State private var draftWeight: [Int: String] = [:]
    @State private var draftReps: [Int: String] = [:]
    @State private var draftRIR: [Int: String] = [:]
    /// Per-set assisted mode; absent means "derive from the stored set or last session".
    @State private var draftAssisted: [Int: Bool] = [:]
    @FocusState private var focusedField: FieldKey?

    enum FieldKey: Hashable {
        case weight
        case reps
        case rir
    }

    /// Typing is the one state that reshapes this screen: the number pad covers the lower
    /// half of the phone, so the clock shrinks and the transport controls stand down rather
    /// than letting the countdown disappear behind the keyboard.
    private var isEditing: Bool { focusedField != nil }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color.black, accent.opacity(0.6)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { focusedField = nil }

            VStack(spacing: isEditing ? 12 : 20) {
                HStack {
                    Button("Done") {
                        focusedField = nil
                        onClose()
                    }
                    .font(.headline.bold())
                    .foregroundStyle(.white.opacity(0.9))

                    Spacer()
                }

                Spacer(minLength: 0)

                Text(exerciseName)
                    .font(.title3.bold())
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                Text(prescriptionLabel)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(accent)

                setEntryPanel

                Text(timeText)
                    // Rounded, not the default face: at 92pt the stock system digits read as
                    // a stopwatch readout dropped onto the screen. `monospacedDigit` still
                    // applies, so the clock keeps a fixed width and does not twitch as the
                    // seconds roll over.
                    .font(.system(size: isEditing ? 34 : 92, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)

                if !isEditing {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(0.14))
                            Capsule()
                                .fill(Color.white)
                                .frame(width: geo.size.width * max(0, min(progress, 1)))
                        }
                    }
                    .frame(height: 12)

                    HStack(spacing: 12) {
                        Button {
                            onToggle()
                        } label: {
                            Label(isTimerActive ? "Pause" : "Start / Resume", systemImage: isTimerActive ? "pause.fill" : "play.fill")
                                .font(.headline.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 18)
                                .background(Color.white)
                                .foregroundStyle(accent)
                                .clipShape(RoundedRectangle(cornerRadius: 18))
                        }

                        Button {
                            onReset()
                        } label: {
                            Label("Reset", systemImage: "arrow.counterclockwise")
                                .font(.headline.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 18)
                                .background(Color.white.opacity(0.12))
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 18))
                        }
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(20)
            .animation(.easeOut(duration: 0.2), value: isEditing)
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focusedField = nil }
            }
        }
        .onAppear {
            // Once per presentation. Re-picking on every redraw would drag the panel off a
            // set being edited the moment the query refreshed underneath it.
            guard !didPickStartingSet else { return }
            didPickStartingSet = true
            currentSet = firstUnloggedSet()
            prepareCurrentSet()
        }
        .statusBarHidden()
        .onReceive(NotificationCenter.default.publisher(for: .persistenceSaveFailed)) { notification in
            logError = notification.userInfo?[PersistenceReporter.messageUserInfoKey] as? String
                ?? "Your entries are still here. Try again."
        }
        .alert("Set not logged", isPresented: Binding(get: { logError != nil }, set: { if !$0 { logError = nil } })) {
            Button("OK", role: .cancel) { logError = nil }
        } message: { Text(logError ?? "") }
    }

    // MARK: - Set entry

    private var setEntryPanel: some View {
        VStack(spacing: 10) {
            if let savedConfirmation {
                Label(savedConfirmation, systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .transition(.opacity)
            }

            // Every other line on this screen is centred, so the set stepper is too. The
            // "n/n logged" readout that used to sit at the trailing edge is gone: the card
            // this cover was opened from already carries that count, and here it only
            // competed for attention with the number actually being typed.
            HStack(spacing: 2) {
                stepButton("chevron.left", enabled: currentSet > 1) { step(-1) }

                Text("Set \(currentSet)")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    // Fixed width so reaching set 10 does not shove the two chevrons apart.
                    .frame(minWidth: 62)

                stepButton("chevron.right", enabled: currentSet < totalSets) { step(1) }
            }

            // Sized to survive the narrowest phone once the trailing Spacer went away:
            // centred content has no slack to give back, so the fields and gaps are tighter
            // than the leading-aligned row they replaced.
            HStack(spacing: 6) {
                entryField(text: weightBinding, placeholder: isAssisted(currentSet) ? "help lb" : "lb", key: .weight, wholeNumbers: false, width: 72)

                Text("\u{00D7}")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.45))

                entryField(text: repsBinding, placeholder: repsPlaceholder, key: .reps, wholeNumbers: true, width: 58)

                Text("reps")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.55))
                    // A fixed gap, not a Spacer: a Spacer in a centred row expands and
                    // throws the whole group back out to the screen edges.
                    .padding(.trailing, 8)

                Text("RIR")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.55))

                entryField(text: rirBinding, placeholder: "\u{2014}", key: .rir, wholeNumbers: false, width: 48)

                Button {
                    confirmCurrentSet()
                } label: {
                    Text(isCurrentSetLogged ? "Save" : "Log")
                        .font(.caption.bold())
                        .frame(minWidth: 44, minHeight: TFTapTarget.minimum)
                        .foregroundStyle(canConfirm ? Color.white : Color.white.opacity(0.3))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isCurrentSetLogged ? "Update set \(currentSet)" : "Confirm set \(currentSet)")
            }

            HStack(spacing: 8) {
                if !isAssisted(currentSet) { bodyweightToggle }
                if supportsAssistance { assistedToggle }
            }
            if isAssisted(currentSet) {
                Text("Assisted: type the machine's help in lb (more = easier).")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }

    /// Assisted pull-ups, chin-ups and dips (`AssistedProgression`): the weight box then takes
    /// the assistance machine's help in lb, and the set is stored at 0 lb with that help.
    /// Filled while on, like the Bodyweight toggle. UI only, not covered by a test.
    private var assistedToggle: some View {
        Button {
            focusedField = nil
            TFHaptics.impact(.light)
            let turningOn = !isAssisted(currentSet)
            draftAssisted[currentSet] = turningOn
            // The number means something different in each mode, so it never carries over.
            draftWeight[currentSet] = turningOn ? (suggestedAssist.map(formatWeight) ?? "") : ""
            focusedField = .weight
        } label: {
            Label("Assisted", systemImage: "arrow.up.and.down.circle")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(isAssisted(currentSet) ? accent : Color.white.opacity(0.75))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(isAssisted(currentSet) ? Color.white : Color.white.opacity(0.12))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Assisted, machine help in pounds")
        .accessibilityHint(isAssisted(currentSet) ? "Turns assistance off" : "The weight box takes the machine's help")
    }

    /// Whether set `n` is being entered as assisted: the owner's choice on this screen if
    /// made, otherwise the stored set's mode, otherwise the previous set's, otherwise last
    /// session's (a non-nil `suggestedAssist` means last session was assisted).
    private func isAssisted(_ n: Int) -> Bool {
        guard supportsAssistance else { return false }
        if let chosen = draftAssisted[n] { return chosen }
        if let logged = loggedSet(n) { return logged.assistLbs != nil }
        if let previous = loggedSets.last { return previous.assistLbs != nil }
        return suggestedAssist != nil
    }

    /// Bodyweight is a choice you make, not a consolation prize for leaving the field blank.
    ///
    /// It used to appear only while the weight field was empty, which hid it in the two
    /// states that matter most: the field PRE-FILLS from history, so a movement loaded last
    /// session but done with no load today offered no way in at all, and a bodyweight set
    /// restored from history showed nothing to confirm that is what it was. The decimal pad
    /// cannot type "BW", so there was no fallback either.
    ///
    /// So it is always on screen and reads its own state: filled means this set is logging as
    /// bodyweight, tapping again empties the field so a number can be typed instead.
    private var bodyweightToggle: some View {
        Button {
            toggleBodyweight()
        } label: {
            Label("Bodyweight", systemImage: "figure.core.training")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(isBodyweightSelected ? accent : Color.white.opacity(0.75))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(isBodyweightSelected ? Color.white : Color.white.opacity(0.12))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Bodyweight, no external load")
        .accessibilityHint(isBodyweightSelected ? "Clears the weight so a load can be typed" : "Logs this set with no external load")
    }

    private var isBodyweightSelected: Bool {
        weightBinding.wrappedValue
            .trimmingCharacters(in: .whitespaces)
            .caseInsensitiveCompare("BW") == .orderedSame
    }

    private func toggleBodyweight() {
        focusedField = nil
        TFHaptics.impact(.light)
        guard !isBodyweightSelected else {
            // Empty string, NOT nil: nil falls back to the history prefill, which is what
            // put "BW" there in the first place, so clearing would appear to do nothing.
            draftWeight[currentSet] = ""
            return
        }
        draftWeight[currentSet] = "BW"
        focusedField = .reps
    }

    /// Bare chevrons. The filled circles behind them read as two more controls parked next
    /// to the set number instead of part of it. Losing the circle loses the only thing that
    /// showed how big the target was, so the target is stated outright — and it is now the
    /// full 44pt minimum rather than the 30pt the artwork used to imply.
    private func stepButton(_ systemName: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(enabled ? Color.white.opacity(0.7) : Color.white.opacity(0.18))
                .frame(width: TFTapTarget.minimum, height: TFTapTarget.minimum)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(systemName == "chevron.left" ? "Previous set" : "Next set")
    }

    private func entryField(text: Binding<String>, placeholder: String, key: FieldKey, wholeNumbers: Bool, width: CGFloat) -> some View {
        TextField("", text: text, prompt: Text(placeholder).foregroundStyle(Color.white.opacity(0.35)))
            .keyboardType(wholeNumbers ? .numberPad : .decimalPad)
            .focused($focusedField, equals: key)
            .font(.system(size: 20, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .tint(.white)
            .multilineTextAlignment(.center)
            .frame(width: width)
            .padding(.vertical, 9)
            .background(Color.white.opacity(0.14))
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func step(_ delta: Int) {
        focusedField = nil
        currentSet = min(max(currentSet + delta, 1), totalSets)
        prepareCurrentSet()
    }

    private func prepareCurrentSet() {
        guard draftWeight[currentSet] == nil else { return }
        draftWeight[currentSet] = defaultWeightText(currentSet)
        draftReps[currentSet] = defaultRepsText(currentSet)
        draftRIR[currentSet] = defaultRIRText(currentSet)
    }

    private func confirmCurrentSet() {
        // Felt the instant the tap lands, before anything can fail. The owner has reported this
        // button "doing nothing" through two fixes that could not find a cause by reading the
        // code, so every outcome now has its own feel: a tick then a success buzz (saved, plus
        // a "Set N saved" label, except on the final set, where this screen closes and the card
        // ticks itself off instead), a tick then an error buzz plus a message (refused), or
        // nothing at all, which can only mean the tap never reached this function. On
        // 2026-10-23 the owner reported Log working on his phone with this build (96cd75d or
        // later); the original cause was never identified. Not covered by a test: this file is
        // outside the headless test target.
        TFHaptics.selection()
        let draft = currentDraft
        guard draft.canLog, let weight = draft.parsedWeight, let reps = draft.parsedReps else {
            TFHaptics.error()
            logError = draft.isAssisted
                ? "Enter the machine's help in lb (above 0) and reps. RIR is optional, 0–6."
                : "Enter weight (or tap Bodyweight) and reps. RIR is optional, 0–6."
            return
        }
        let confirmed = currentSet
        logError = nil
        guard onLogSet(confirmed, weight, reps, draft.parsedRIR, draft.parsedAssist) else {
            TFHaptics.error()
            if logError == nil { logError = "Your entries are still here. Try again." }
            return
        }
        focusedField = nil
        TFHaptics.success()
        let confirmation = "Set \(confirmed) saved"
        withAnimation(.easeOut(duration: 0.2)) { savedConfirmation = confirmation }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if savedConfirmation == confirmation {
                withAnimation(.easeOut(duration: 0.2)) { savedConfirmation = nil }
            }
        }

        // The set that fills the prescription finishes the exercise, and the card owning this
        // cover collapses itself the instant that happens (`autoCompleteAfterFinalSet`) —
        // taking the presenter, and therefore this screen, with it. Leaving under our own
        // power turns a view yanked out mid-animation into an ordinary dismissal.
        let remaining = Set(1...totalSets).subtracting(Set(loggedSets.map(\.setNumber)).union([confirmed]))
        if remaining.isEmpty {
            onClose()
            return
        }

        // `loggedSets` has not refreshed yet at this instant, so the set just written is
        // added by hand when choosing where to land next.
        let next = firstUnloggedSet(alsoLogged: [confirmed])
        guard next != confirmed else { return }
        currentSet = next
        // Preserve an unfinished draft. A newly selected set may reuse only the load (or, for
        // an assisted set, the assistance).
        if draftWeight[next] == nil {
            if let assist = draft.parsedAssist {
                draftAssisted[next] = true
                draftWeight[next] = SetEntryDraft(suggestedAssist: assist).weight
            } else {
                draftAssisted[next] = false
                draftWeight[next] = SetEntryDraft(suggestedWeight: weight).weight
            }
            draftReps[next] = ""
            draftRIR[next] = ""
        }
    }

    // MARK: - Set bookkeeping

    /// Mirrors `InlineSetLogger.programmedCount`: a set logged beyond the prescription
    /// raises the bar rather than becoming unreachable from this panel.
    private var totalSets: Int {
        max(programmedSets, loggedSets.map(\.setNumber).max() ?? 0, 1)
    }

    private func loggedSet(_ n: Int) -> SetLogEntry? {
        loggedSets.first { $0.setNumber == n }
    }

    private var isCurrentSetLogged: Bool { loggedSet(currentSet) != nil }

    private func firstUnloggedSet(alsoLogged extra: Set<Int> = []) -> Int {
        let done = Set(loggedSets.map(\.setNumber)).union(extra)
        for n in 1...totalSets where !done.contains(n) { return n }
        return totalSets
    }

    // MARK: - Drafts & parsing (same rules as the inline logger)

    private var repsPlaceholder: String {
        targetRepsPlaceholder.map(String.init) ?? "reps"
    }

    private func defaultWeightText(_ n: Int) -> String {
        // Assisted mode shows the help, never "BW": re-saving a stored assisted set from here
        // must not turn it into plain bodyweight.
        if isAssisted(n) {
            if let help = loggedSet(n)?.assistLbs { return formatWeight(help) }
            if let help = loggedSets.last?.assistLbs ?? suggestedAssist { return formatWeight(help) }
            return ""
        }
        if let logged = loggedSet(n) {
            return WorkoutProgressionEngine.isBodyweightEquivalent(logged.weightLbs) ? "BW" : formatWeight(logged.weightLbs)
        }
        // nil = no history at all; leave it empty rather than inventing a load.
        guard let w = loggedSets.last?.weightLbs ?? suggestedWeight else { return "" }
        return WorkoutProgressionEngine.isBodyweightEquivalent(w) ? "BW" : formatWeight(w)
    }

    private func defaultRepsText(_ n: Int) -> String {
        if let logged = loggedSet(n) { return "\(logged.repsCompleted)" }
        return ""
    }

    private func defaultRIRText(_ n: Int) -> String {
        guard let rir = loggedSet(n)?.rir else { return "" }
        return rir.rounded() == rir ? String(Int(rir)) : String(format: "%.1f", rir)
    }

    private var weightBinding: Binding<String> {
        let n = currentSet
        return Binding(get: { draftWeight[n] ?? defaultWeightText(n) }, set: { draftWeight[n] = $0 })
    }

    private var repsBinding: Binding<String> {
        let n = currentSet
        return Binding(get: { draftReps[n] ?? defaultRepsText(n) }, set: { draftReps[n] = $0 })
    }

    private var rirBinding: Binding<String> {
        let n = currentSet
        return Binding(get: { draftRIR[n] ?? defaultRIRText(n) }, set: { draftRIR[n] = $0 })
    }

    private var currentDraft: SetEntryDraft {
        var draft = SetEntryDraft()
        draft.isAssisted = isAssisted(currentSet)
        draft.weight = weightBinding.wrappedValue
        draft.reps = repsBinding.wrappedValue
        draft.rir = rirBinding.wrappedValue
        return draft
    }
    private var canConfirm: Bool { currentDraft.canLog }
}

enum WorkoutIntensity: String {
    case light
    case moderate
    case heavy

    var color: Color {
        switch self {
        case .light: return TFColor.success
        case .moderate: return TFColor.warning
        case .heavy: return TFColor.danger
        }
    }
}

struct ExercisePrescription {
    let week: Int?
    /// Optional: many generated notes carry RIR/tempo without an intensity word.
    /// The parse used to bail entirely without one, which silently discarded a
    /// perfectly parseable "2 RIR" (seen live: Back Squat had no RIR chip while
    /// Hanging Knee Raise did).
    let intensity: WorkoutIntensity?
    let rir: String?
    let tempo: String?
    let cleanedNotes: String

    var intensityLabel: String? {
        guard let intensity else { return nil }
        var left = ""
        if let week {
            left = "Week \(week)"
        }

        let intensityText: String
        switch intensity {
        case .light:
            intensityText = "Light Weight"
        case .moderate:
            intensityText = "Moderate Weight"
        case .heavy:
            intensityText = "Heavy Weight"
        }

        if left.isEmpty {
            return intensityText
        }
        return "\(left) \(intensityText)"
    }

    static func parse(from rawNotes: String) -> ExercisePrescription? {
        let trimmed = rawNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let weekString = firstCapture(in: trimmed, pattern: #"(?i)\bweek\s*(\d+)\b"#)
        let week = weekString.flatMap(Int.init)

        // Only the LABEL form ("Moderate Weight:", "Week 2 Heavy Weight") is a prescription.
        // A bare adjective is ordinary coaching prose — "use a moderate load", "don't go heavy
        // here" — and reading it as a prescription both mislabels the exercise and, worse, used
        // to license the unconditional strip below that deleted the word out of the sentence.
        let intensity = firstCapture(in: trimmed, pattern: #"(?i)\b(light|moderate|heavy)\s+weight\b"#)
            .flatMap { WorkoutIntensity(rawValue: $0.lowercased()) }

        // Range-aware ("2-3 RIR", "2-3 reps in reserve"): capturing only the single
        // trailing digit used to read "2-3 reps in reserve" as RIR 3 AND leave a
        // dangling "2-" behind after cleaning (seen shipping: "finish sets with 2-
        // and log a load…").
        let rirNumber = #"\d+(?:\.\d+)?(?:\s*-\s*\d+(?:\.\d+)?)?"#
        let rir = firstCapture(in: trimmed, pattern: "(?i)\\bRIR\\b\\s*[:\\-]?\\s*(\(rirNumber))\\b")
            ?? firstCapture(in: trimmed, pattern: "(?i)\\b(\(rirNumber))\\s*RIR\\b")
            ?? firstCapture(in: trimmed, pattern: "(?i)\\b(\(rirNumber))\\s*reps?\\s+in\\s+reserve\\b")
        let tempo = firstCapture(in: trimmed, pattern: #"(?i)\btempo\b\s*[:\-]?\s*([0-9Xx](?:\s*-\s*[0-9Xx]){3})\b"#)?
            .replacingOccurrences(of: " ", with: "")
            .uppercased()

        var cleaned = trimmed
        cleaned = cleaned.replacingOccurrences(of: #"(?i)\bweek\s*\d+\s*(light|moderate|heavy)\s+weight\b\s*[:\-]?\s*"#, with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"(?i)\b(light|moderate|heavy)\s+weight\b\s*[:\-]?\s*"#, with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"(?i)\bweek\s*\d+\b\s*[:\-]?\s*"#, with: "", options: .regularExpression)
        // NO bare-adjective strip here. The two label forms above already remove the
        // prescription header. Deleting every "light"/"moderate"/"heavy" from the note body
        // rewrote real coaching into nonsense on the card — "Use a moderate load and control
        // the eccentric" rendered as "Use a load and control the eccentric", and "Don't go
        // heavy here" rendered as "Don't go here", which inverts a caution into an instruction.
        cleaned = cleaned.replacingOccurrences(of: "(?i)\\bRIR\\b\\s*[:\\-]?\\s*\(rirNumber)\\b", with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: "(?i)\\b\(rirNumber)\\s*RIR\\b", with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: "(?i)\\b\(rirNumber)\\s*reps?\\s+in\\s+reserve\\b", with: "", options: .regularExpression)
        // Connector left behind when an embedded RIR phrase is removed
        // ("finish sets with [2-3 reps in reserve] and log…").
        cleaned = cleaned.replacingOccurrences(of: #"(?i)\bwith\s+and\b"#, with: "and", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"(?i)\btempo\b\s*[:\-]?\s*[0-9Xx](?:\s*-\s*[0-9Xx]){3}\b"#, with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"\.\s*[:\-]\s*"#, with: ". ", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"^\s*[:\-]\s*"#, with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-"))

        // A prescription with no parsed values adds nothing over the raw note.
        guard week != nil || intensity != nil || rir != nil || tempo != nil else { return nil }

        return ExercisePrescription(
            week: week,
            intensity: intensity,
            rir: rir,
            tempo: tempo,
            cleanedNotes: cleaned
        )
    }

    private static func firstCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: text) else {
            return nil
        }

        let value = String(text[captureRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

// MARK: - Progression Suggestion

struct ProgressionSuggestion {
    let icon: String
    let text: String
    let color: Color
    var compactText: String? = nil
    var suggestedLoad: Double? = nil

    /// True for cues that tell the lifter to add weight. Used so a written prescription can
    /// veto a generic "add load" cue that would contradict it.
    var increasesLoad: Bool { icon == "arrow.up.circle.fill" }

    /// Shown when the coaching note prescribes more working sets than have been completed
    /// (note-vs-structured drift): finish the prescription before adding weight.
    static func completePrescribedSets(_ count: Int) -> ProgressionSuggestion {
        ProgressionSuggestion(
            icon: "hand.raised.fill",
            text: "Your note says \(count) sets — finish them all at this weight before adding more",
            color: TFColor.warning
        )
    }

    /// Shown when the graded session logged fewer sets than it was prescribed: the load was
    /// never tested against the full prescription, so nothing about it has been earned yet.
    ///
    /// Distinct from `completePrescribedSets`, which resolves a disagreement between an AI
    /// note and the structured set count. This one is a fact about work actually done.
    static func finishPrescribedSets(logged: Int, prescribed: Int) -> ProgressionSuggestion {
        ProgressionSuggestion(
            icon: "hand.raised.fill",
            text: "You logged \(logged) of \(setsLabel(prescribed)) — finish all sets at this weight before adding more",
            color: TFColor.warning
        )
    }

    /// Shown when an exercise has no history at all, which between-block rotation makes routine.
    /// It says how to choose a first load; it does not own progression, so it does not hide the
    /// coaching note's own progression wording (`isFirstSession`).
    static func firstSession(targetRIR: Int?, exerciseName: String) -> ProgressionSuggestion {
        let spare = max(targetRIR ?? 2, 1)
        let bar = WorkoutProgressionEngine.isBarbellLift(exerciseName) ? " Count the bar in the weight." : ""
        return ProgressionSuggestion(
            icon: firstSessionIcon,
            text: "New exercise. Pick a weight (or an easier version, if bodyweight) you can do for the target reps with about \(spare) reps to spare, then log it.\(bar) Next time the app suggests one.",
            color: TFColor.info
        )
    }

    static let firstSessionIcon = "sparkles"
    static let doubleCheckIcon = "exclamationmark.triangle.fill"
    var isFirstSession: Bool { icon == Self.firstSessionIcon }

    static func afterBreak(text: String, load: Double?) -> ProgressionSuggestion {
        ProgressionSuggestion(icon: "arrow.uturn.backward.circle.fill", text: text, color: TFColor.info, suggestedLoad: load)
    }

    /// The deload sentence for an assisted session: on an assistance machine "lighter" means
    /// MORE help, so `deloadGuidance`'s "go about 10% lighter" would read backwards.
    static var assistedDeloadGuidance: ProgressionSuggestion {
        ProgressionSuggestion(
            icon: "arrow.down.right.circle.fill",
            text: "Deload week: use a bit more machine help than last time and stop 2–3 reps short of failure",
            color: TFColor.info
        )
    }

    /// Shown on deload days in place of a load-progression cue: the block is deliberately
    /// lighter, so the correct coaching is to hold back, not to add weight.
    static var deloadGuidance: ProgressionSuggestion {
        ProgressionSuggestion(
            icon: "arrow.down.right.circle.fill",
            text: "Deload week: go about 10% lighter and stop 2–3 reps short of failure",
            color: TFColor.info
        )
    }

    /// "both sets finished under 15" vs "1 of 3 sets finished under 15".
    ///
    /// The distinction is the entire point of the sentence. One slipped set is an ordinary
    /// session and the load is fine; every set under the floor means the load is wrong for
    /// the prescribed range. The previous single phrasing ("a working set dropped to N")
    /// described both cases identically, so the harder one read as the milder one.
    ///
    /// Only ever called on the per-set branch, where `holdBelowRange` guarantees at least
    /// one miss; the zero case is defensive, not expected.
    private static func belowFloorPhrase(missed: Int, of total: Int, floor: Int) -> String {
        guard missed > 0, total > 0 else { return "a working set finished under \(floor)" }
        if missed < total {
            return "\(missed) of \(setsLabel(total)) finished under \(floor)"
        }
        switch total {
        case 1: return "your working set finished under \(floor)"
        case 2: return "both sets finished under \(floor)"
        default: return "all \(total) sets finished under \(floor)"
        }
    }

    static func evaluate(
        analysis: WorkingSetAnalysis,
        summaryRepsCompleted: Int?,
        repRange: RepRange,
        lastWeight: Double,
        exerciseName: String,
        performanceHistory: [WorkoutPerformanceLogSnapshot] = [],
        currentWeek: Int? = nil,
        sessionRatings: WorkoutEffortGovernance.Signal = .neutral,
        prescribedSets: Int? = nil,
        targetRIR: Int? = nil,
        isForToday: Bool = false,
        isLosingFat: Bool = false
    ) -> ProgressionSuggestion? {
        let when = isForToday ? "today" : "next session"
        let key = ExerciseWeightEntry.canonicalLookupKey(exerciseName)
        let liftHistory = performanceHistory.filter { $0.canonicalExerciseKey == key }
        let repsSignal = WorkoutProgressionEngine.effortSignal(
            for: key,
            from: performanceHistory,
            currentWeek: currentWeek
        )
        // Last week's session ratings can hold the weight too (SessionRatingHoldTests).
        let effortSignal = WorkoutEffortGovernance.mergedEffortSignal(repsSignal, sessionRatings: sessionRatings)
        // Derived from `analysis` rather than from the decision, because the decision needs
        // it: whether this session is a one-off miss or a stall is part of what the verdict
        // IS, not a detail added afterwards.
        let belowFloorStreak = analysis.workingWeight.map {
            WorkoutProgressionEngine.belowFloorStreak(
                for: key,
                from: performanceHistory,
                workingWeight: $0,
                repFloor: repRange.low
            )
        } ?? 0
        guard let decision = WorkoutProgressionEngine.evaluate(
            analysis: analysis,
            summaryWeight: lastWeight,
            summaryReps: summaryRepsCompleted,
            repRange: repRange,
            effortSignal: effortSignal,
            belowFloorStreak: belowFloorStreak,
            prescribedSets: prescribedSets,
            exerciseName: exerciseName,
            targetRIR: targetRIR,
            farMissLoad: WorkoutProgressionEngine.loadAfterFarMiss(
                analysis, history: liftHistory, repRange: repRange, prescribedSets: prescribedSets,
                targetRIR: targetRIR, exerciseName: exerciseName)
        ) else { return nil }

        let startingLoad = WorkoutProgressionEngine.startingLoad(for: decision, exerciseName: exerciseName)
        // The reps that earn more load: past the range when the next step is a big jump.
        let repGoal = decision.extendedRepGoal ?? repRange.high
        let weightText = formatWeight(decision.workingWeight)
        let nextText = formatWeight(
            WorkoutProgressionEngine.nextLoad(from: decision.workingWeight, exerciseName: exerciseName)
        )

        // Bodyweight-equivalent history (true 0-load logs, or the legacy "1 lb"
        // stand-ins from before the logger allowed BW) gets bodyweight coaching:
        // percentage math off a fake base produced advice like "1 lb felt
        // complete. Try 2.5 lb" while the movement's real progression is reps,
        // then a first external increment.
        let isBodyweight = WorkoutProgressionEngine.isBodyweightEquivalent(decision.workingWeight)
        let atLoad = isBodyweight ? "at bodyweight" : "at \(weightText) lb"
        let holdLabel = isBodyweight ? "Hold bodyweight" : "Hold \(weightText) lb"

        // The sets the verdict was judged against (prescribed, else logged incl. back-offs),
        // so the majority below is the engine's own. "N of M sets" never shows fewer sets
        // than were logged at the working load.
        let judgedSlots = decision.setSlotCount > 0 ? decision.setSlotCount : decision.workingSetCount
        let setSlots = max(judgedSlots, decision.workingSetCount)
        switch decision.kind {
        case .addLoad:
            if let easyLoad = decision.easySetsLoad {
                return ProgressionSuggestion(
                    icon: "arrow.up.circle.fill",
                    text: "Too easy — every set \(atLoad) had plenty of reps left. Try \(formatWeight(easyLoad)) lb \(when)",
                    color: TFColor.success,
                    suggestedLoad: easyLoad
                )
            }
            if isBodyweight, WorkoutProgressionEngine.takesNoAddedWeight(exerciseName) {
                return ProgressionSuggestion(
                    icon: "arrow.up.circle.fill",
                    text: "You own this rep range. Make it harder \(when): reach further and pause 2 seconds at the hardest point",
                    color: TFColor.success
                )
            }
            if decision.workingSetCount > 0 && decision.ceilingSetCount < setSlots {
                return ProgressionSuggestion(
                    icon: "arrow.up.circle.fill",
                    text: isBodyweight
                        ? "Add load — \(decision.ceilingSetCount) of \(setsLabel(setSlots)) hit \(repGoal) \(atLoad). Add ~\(nextText) lb external (ankle weight or dumbbell) \(when)"
                        : "Add load — \(decision.ceilingSetCount) of \(setsLabel(setSlots)) hit \(repGoal) \(atLoad). Try \(nextText) lb \(when)",
                    color: TFColor.success,
                    suggestedLoad: startingLoad
                )
            }
            return ProgressionSuggestion(
                icon: "arrow.up.circle.fill",
                text: {
                    if isBodyweight {
                        return "Bodyweight is maxing the rep range — add ~\(nextText) lb external (ankle weight or dumbbell) \(when)"
                    }
                    return decision.usedPerSetEvidence
                        ? "Add load — \(weightText) lb felt complete. Try \(nextText) lb \(when)"
                        : "Increase to \(nextText) lb \(when)"
                }(),
                color: TFColor.success,
                suggestedLoad: startingLoad
            )
        case .holdBelowRange:
            let reps = decision.lowestJudgedReps ?? decision.minimumWorkingReps ?? repRange.low
            let judgedTotal = decision.judgedSetCount > 0 ? decision.judgedSetCount : decision.workingSetCount
            return ProgressionSuggestion(
                icon: "arrow.down.circle.fill",
                text: decision.usedPerSetEvidence
                    ? "\(holdLabel) — \(belowFloorPhrase(missed: decision.belowFloorSetCount, of: judgedTotal, floor: repRange.low)) (lowest \(reps)); get every set to \(repRange.low) first"
                    : "Stay \(atLoad), focus on form and full ROM",
                color: TFColor.warning
            )
        case .reduceLoad:
            // A bodyweight movement has no load to take off, so the honest advice is to
            // regress the movement. The app must not name a specific regression it cannot
            // verify the lifter can do, so it says what it actually knows.
            guard !isBodyweight else {
                return ProgressionSuggestion(
                    icon: "arrow.down.circle.fill",
                    text: "Under \(repRange.low) reps \(decision.belowFloorStreak) sessions in a row — switch to an easier version",
                    color: TFColor.warning
                )
            }
            if let load = decision.farMissLoad {
                return ProgressionSuggestion(
                    icon: "arrow.down.circle.fill",
                    text: "\(weightText) lb is too heavy for \(repRange.low) to \(repRange.high) reps for now. Use \(formatWeight(load)) lb from here",
                    color: TFColor.warning,
                    suggestedLoad: load
                )
            }
            let easier = WorkoutProgressionEngine.reducedLoad(from: decision.workingWeight, exerciseName: exerciseName)
            // At the smallest increment the equipment makes, there is no smaller load to drop
            // to, so "Drop to 5 lb — 5 lb has finished under 15 reps" is not advice. Say the
            // thing that IS true: the load cannot come down, so the movement has to change.
            guard easier < decision.workingWeight else {
                return ProgressionSuggestion(
                    icon: "arrow.down.circle.fill",
                    text: "\(weightText) lb is the lightest step and fell under \(repRange.low) reps \(decision.belowFloorStreak) sessions in a row — switch to an easier version",
                    color: TFColor.warning
                )
            }
            let easierText = formatWeight(easier)
            // The misses may have been on sets the lifter had already lightened (`judgedSets`),
            // in either session, so the sentence names the sessions' working load, not the load
            // each missed set was done at; "180 lb fell under 12" was false when 180 got 15.
            return ProgressionSuggestion(
                icon: "arrow.down.circle.fill",
                text: "Drop to \(easierText) lb — \(decision.belowFloorStreak) sessions in a row at \(weightText) lb had sets under \(repRange.low) reps",
                color: TFColor.warning,
                suggestedLoad: startingLoad
            )
        case .holdForRecovery:
            return ProgressionSuggestion(
                icon: "arrow.down.right.circle.fill",
                text: "\(holdLabel) — \(WorkoutEffortGovernance.holdReason(repsSignal: repsSignal, sessionRatings: sessionRatings))",
                color: TFColor.warning
            )
        case .addRepsInRange:
            if decision.isMaxedOut {
                return ProgressionSuggestion(
                    icon: "arrow.right.circle.fill",
                    text: WorkoutProgressionEngine.unusableStepCue(weight: decision.workingWeight),
                    color: TFColor.info
                )
            }
            let majority = max(1, Int(ceil(Double(judgedSlots) * 0.67)))
            // Not every judged set was done at the working load: some were lighter, or are not
            // logged yet. State the whole target, which stays the same set after set until every
            // judged set is at the working load, rather than a count of sets still to hit (that
            // read "1 more set" after set 2 of 4, then "finish all sets" after set 3).
            if decision.workingSetCount > 0 && decision.workingSetCount < judgedSlots {
                let stay = isBodyweight ? "Stay at bodyweight" : "Stay at \(weightText) lb"
                let every = judgedSlots == 2 ? "both" : "all \(judgedSlots)"
                let target = majority >= judgedSlots
                    ? "get \(every) sets to \(repGoal) reps here"
                    : "do all \(judgedSlots) sets here, \(majority) of them for \(repGoal) reps,"
                return ProgressionSuggestion(
                    icon: "arrow.right.circle.fill",
                    text: "\(stay): \(target) before adding",
                    color: TFColor.info
                )
            }
            if isForToday || prescribedSets != nil,
               let sessions = WorkoutProgressionEngine.sessionsWithoutProgress(
                liftHistory, workingWeight: decision.workingWeight, repRange: repRange) {
                return ProgressionSuggestion(
                    icon: "flame.fill",
                    text: WorkoutProgressionEngine.plateauCue(
                        sessions: sessions, weight: decision.workingWeight, isLosingFat: isLosingFat),
                    color: TFColor.accent
                )
            }
            if let goal = decision.extendedRepGoal {
                return ProgressionSuggestion(
                    icon: "arrow.right.circle.fill",
                    text: WorkoutProgressionEngine.extendedRepCue(
                        weight: decision.workingWeight, repRange: repRange, goal: goal, exerciseName: exerciseName),
                    color: TFColor.info
                )
            }
            if decision.ceilingSetCount > 0 && decision.workingSetCount > 0 {
                if decision.ceilingSetCount < majority {
                    let needed = majority - decision.ceilingSetCount
                    return ProgressionSuggestion(
                        icon: "flame.fill",
                        text: "Strong top set \(atLoad) — hit \(repRange.high) on \(needed) more set\(needed == 1 ? "" : "s") before adding",
                        color: TFColor.accent
                    )
                }
            }
            let reps = decision.minimumWorkingReps ?? repRange.low
            let text = decision.workingSetCount > 0
                ? "On track \(atLoad) — build all sets to \(repRange.high) reps (lowest was \(reps))"
                : "On track — aim for \(reps + 1)-\(repRange.high) reps \(when)"
            return ProgressionSuggestion(
                icon: "arrow.right.circle.fill",
                text: text,
                // Token, not a raw Color — every other suggestion here uses one (INC-7).
                color: TFColor.info
            )
        }
    }
}

/// The two things the card says about *how to train this lift*, in one tile: what to do
/// about load next time, and how to execute the reps.
///
/// They used to be two separately tinted banners with the last-session strip between them.
/// Under a single set logger that read as three competing coloured boxes mid-set, which is
/// exactly when the lifter has the least attention to spend deciding which one matters.
/// Nothing was cut — each sentence still gets its own bulleted line and its own icon — the
/// card just presents one block of guidance instead of a stack.
///
/// The tile is deliberately neutral rather than tinted. Two bullets that mean different
/// things cannot share one honest tint, and the icon still carries the colour signal:
/// green for "add load", amber for "hold", the lightbulb for the cue.
struct ExerciseGuidanceCard: View {
    /// Absent when there is not enough history to say anything about load yet.
    let suggestion: ProgressionSuggestion?
    /// Empty when the exercise carries no usable coaching note; the bullet is then omitted.
    let coachingText: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let suggestion {
                bullet(
                    kind: "Progression",
                    icon: suggestion.icon,
                    tint: suggestion.color,
                    text: suggestion.text
                )
            }

            if !coachingText.isEmpty {
                // Only between two bullets — a leading or trailing rule on a single-bullet
                // tile would be a divider dividing nothing. Inset past the icon column so it
                // separates the sentences rather than boxing them.
                if suggestion != nil {
                    Divider().padding(.leading, 32)
                }
                bullet(
                    kind: "Coaching cue",
                    icon: "lightbulb.fill",
                    tint: TFColor.warning,
                    text: coachingText
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// Fixed-width icon column so both bullets hang their text off the same left edge no
    /// matter how wide the two glyphs are.
    ///
    /// - Parameter kind: what this bullet IS — spoken by VoiceOver, never drawn. The two
    ///   sentences used to sit in separately tinted boxes with written headings ("Cue",
    ///   "Coaching"), which is how a screen reader told them apart. Sighted users get that
    ///   from the icon and the divider once they share a tile; a screen reader gets nothing
    ///   from either, so the heading has to survive as a label or the distinction is lost.
    private func bullet(kind: String, icon: String, tint: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(tint)
                .frame(width: 14, alignment: .center)
                .padding(.top, 1)
            Text(text)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(kind): \(text)")
    }
}

/// One warning tile carrying one or more sentences about today's logging.
///
/// Several warnings can be true of the same session at once. Each in its own tinted box read
/// as a pile of separate alarms; one box with a rule between the lines reads as what it is —
/// a short list of things to check before moving on.
struct SetAnomalyNotice: View {
    let texts: [String]

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption2)
                .foregroundStyle(TFColor.warning)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(texts.enumerated()), id: \.offset) { index, text in
                    if index > 0 {
                        Divider().opacity(0.5)
                    }
                    Text(text)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TFColor.warning.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

extension Notification.Name {
    /// Posted after a set is persisted; object is the exercise's PersistentIdentifier.
    /// The exercise's rest timer listens and auto-starts its countdown.
    static let tfWorkoutSetLogged = Notification.Name("tfWorkoutSetLogged")
}

// MARK: - Set Logging Service

/// Incremental, session-aware set logging. A "session" is a single
/// `ExercisePerformanceLog` for one exercise, scoped to one program day
/// (`WorkoutDay.dayNumber`) and to that day's own calendar date, so a same-named exercise
/// on a different day — or stray data from another date — never shows up as this card's
/// progress. Inline set-by-set logging and the bulk sheet both funnel through here so they
/// share one log per session instead of fragmenting it — which would skew the summary, the
/// personal best, and the anomaly analysis. The "previous session" lookup deliberately stays
/// cross-day so progression continuity tracks the exercise across the whole program.
///
/// "That day's own calendar date" is load-bearing, and it formerly read "today" instead. See
/// `sessionLog` for what that cost: every finished day reported that nothing had been logged.
///
/// Reads take a `@Query`-backed array (reactive UI). Writes fetch fresh from the
/// context so two quick taps cannot create a duplicate session log before the query
/// republishes.
@MainActor
enum SetLoggingService {

    // MARK: Reads (from a query-backed array)

    /// The one performance log holding this card's session, or nil when there is none.
    ///
    /// THE BUG THIS EXISTS TO FIX
    /// --------------------------
    /// This resolution used to be a single line — key, day number, and `loggedAt` on the same
    /// calendar day as `.now` — which silently encoded "the session being trained right now".
    /// Opening any day already trained therefore matched nothing, so a finished day showed
    /// "0/3", the "marked done with no sets logged" warning, and "Done · nothing logged", while
    /// the sets themselves sat untouched in the database. The giveaway on screen was the panel
    /// directly beneath, which rendered those very sets as "Last" — `previousSets` deliberately
    /// looks at other days, so the one lookup scoped to today found nothing and the one scoped
    /// to everything else found the session.
    ///
    /// Reads and writes both come through here so a card can never display one session and
    /// write into another.
    static func sessionLog(
        for exercise: WorkoutExercise,
        among logs: [ExercisePerformanceLog],
        on date: Date
    ) -> ExercisePerformanceLog? {
        ExerciseSessionLog.resolve(for: exercise, among: logs, on: date)
    }

    /// Sets logged for this card's session — today's while training, that day's when looking
    /// back at a day already trained.
    static func loggedSets(
        for exercise: WorkoutExercise,
        in logs: [ExercisePerformanceLog],
        on date: Date = .now
    ) -> [SetLogEntry] {
        let log = sessionLog(for: exercise, among: logs, on: date)
        return (log?.decodedSetLogs ?? []).sorted { $0.setNumber < $1.setNumber }
    }

    /// Most recent completed session strictly before THIS card's session — used for the "last
    /// session" panel and the progression suggestion (which targets the next session).
    ///
    /// Anchored to the day being viewed rather than to today. Anchoring to today was harmless
    /// only while the card could not show a past day's own sets: now that it can, a day trained
    /// three weeks ago would otherwise show a session from LAST week as what came "last" —
    /// a reference from that day's future, sitting under a progression suggestion built from it.
    static func previousSets(
        for exercise: WorkoutExercise,
        in logs: [ExercisePerformanceLog],
        on date: Date = .now
    ) -> [SetLogEntry] {
        (previousLog(for: exercise, in: logs, on: date)?.decodedSetLogs ?? [])
            .sorted { $0.setNumber < $1.setNumber }
    }

    /// The session `previousSets` reads from, as the log itself.
    ///
    /// Split out so callers can also ask what that session was PRESCRIBED, which is the only
    /// way to grade it against the range it actually ran under rather than today's. The
    /// resolution is unchanged and deliberately shared — two copies of this cutoff logic
    /// would be two chances for the sets and the prescription to come from different
    /// sessions.
    static func previousLog(
        for exercise: WorkoutExercise,
        in logs: [ExercisePerformanceLog],
        on date: Date = .now
    ) -> ExercisePerformanceLog? {
        let key = ExerciseWeightEntry.canonicalLookupKey(exercise.exerciseName)
        let current = sessionLog(for: exercise, among: logs, on: date)
        let cutoff = SessionLogResolution.previousSessionCutoff(
            currentSessionDate: current?.loggedAt,
            sessionDates: exercise.day?.sessionCalendarDates ?? [],
            viewingDate: date
        )
        let earlier = logs
            .filter {
                $0.canonicalExerciseKey == key
                    && !$0.setLogsJSON.isEmpty
                    // Identity is what guarantees the session on screen is never also the
                    // session before it. The cutoff is a chronology test, not a self-exclusion
                    // test; keeping the two jobs apart is what lets the cutoff stay tight
                    // enough to admit a genuinely earlier session from the same evening.
                    && $0 !== current
                    && $0.loggedAt < cutoff
            }
        // A deload session is not "last time" while an earlier full-week session exists: the
        // first week of a new block used to grade, prefill and suggest from the deload
        // (owner, 2026-11-20). The rule is `MesocyclePhase.excludingDeloadSessions`, pinned
        // by DeloadReferenceTests; this call site is UI and not covered by a test.
        return MesocyclePhase.excludingDeloadSessions(
            earlier,
            workoutDayNumber: { $0.workoutDayNumber },
            isUsable: { !$0.decodedSetLogs.isEmpty }
        )
        .max { $0.loggedAt < $1.loggedAt }
    }

    // MARK: Writes (fetch fresh, then persist)

    @discardableResult
    static func logSet(
        setNumber: Int,
        weightLbs: Double,
        reps: Int,
        rir: Double? = nil,
        assistLbs: Double? = nil,
        for exercise: WorkoutExercise,
        modelContext: ModelContext,
        on date: Date = .now
    ) -> Bool {
        // Weight 0 is an explicit bodyweight set; only negative weight or
        // non-positive reps are rejected.
        guard weightLbs >= 0, reps > 0 else { return false }
        // An assisted set (`AssistedProgression`) adds no load and needs real help.
        if let assistLbs { guard weightLbs == 0, assistLbs > 0, assistLbs.isFinite else { return false } }
        // Fetch first: whether this is the live session depends on what is already recorded
        // here, so the log has to be resolved before anything is decided about it.
        let dayLogs = storedDayLogs(for: exercise, modelContext: modelContext)
        let existing = sessionLog(for: exercise, among: dayLogs, on: date)
        let markers = sessionMarkers(for: exercise, dayLogs: dayLogs)
        let isLive = sessionIsLive(for: exercise, markers: markers, date: date)
        let stamp = sessionStamp(existing: existing, markers: markers, date: date, isLive: isLive)
        let log = existing ?? insertSessionLog(for: exercise, at: stamp, modelContext: modelContext)
        var sets = log.decodedSetLogs.filter { $0.setNumber != setNumber }
        sets.append(SetLogEntry(setNumber: setNumber, weightLbs: weightLbs, repsCompleted: reps, rir: rir,
                                assistLbs: assistLbs))
        return apply(sets.sorted { $0.setNumber < $1.setNumber }, to: log, exercise: exercise, modelContext: modelContext, date: stamp, liveClockDate: isLive ? date : nil)
    }

    @discardableResult
    static func clearSet(
        setNumber: Int,
        for exercise: WorkoutExercise,
        modelContext: ModelContext,
        on date: Date = .now
    ) -> Bool {
        let dayLogs = storedDayLogs(for: exercise, modelContext: modelContext)
        guard let log = sessionLog(for: exercise, among: dayLogs, on: date) else { return true }
        let sets = log.decodedSetLogs.filter { $0.setNumber != setNumber }.sorted { $0.setNumber < $1.setNumber }
        if sets.isEmpty {
            // A session that still holds warm-ups keeps its row, emptied of working sets,
            // so clearing the last working set does not silently delete them too.
            removeWorkingSets(of: log, modelContext: modelContext)
            return persist(modelContext)
        }
        let markers = sessionMarkers(for: exercise, dayLogs: dayLogs)
        let isLive = sessionIsLive(for: exercise, markers: markers, date: date)
        let stamp = sessionStamp(existing: log, markers: markers, date: date, isLive: isLive)
        return apply(sets, to: log, exercise: exercise, modelContext: modelContext, date: stamp, liveClockDate: isLive ? date : nil)
    }

    /// Replace this card's session with a full set list (the bulk sheet's save path).
    @discardableResult
    static func replaceSessionSets(
        _ sets: [SetLogEntry],
        for exercise: WorkoutExercise,
        modelContext: ModelContext,
        on date: Date = .now
    ) -> Bool {
        guard !sets.isEmpty else { return clearAllSessionSets(for: exercise, modelContext: modelContext, date: date) }
        let dayLogs = storedDayLogs(for: exercise, modelContext: modelContext)
        let existing = sessionLog(for: exercise, among: dayLogs, on: date)
        let markers = sessionMarkers(for: exercise, dayLogs: dayLogs)
        let isLive = sessionIsLive(for: exercise, markers: markers, date: date)
        let stamp = sessionStamp(existing: existing, markers: markers, date: date, isLive: isLive)
        let log = existing ?? insertSessionLog(for: exercise, at: stamp, modelContext: modelContext)
        return apply(sets.sorted { $0.setNumber < $1.setNumber }, to: log, exercise: exercise, modelContext: modelContext, date: stamp, liveClockDate: isLive ? date : nil)
    }

    // MARK: Internals

    private static func clearAllSessionSets(for exercise: WorkoutExercise, modelContext: ModelContext, date: Date) -> Bool {
        if let log = storedSessionLog(for: exercise, modelContext: modelContext, date: date) {
            removeWorkingSets(of: log, modelContext: modelContext)
        }
        return persist(modelContext)
    }

    /// Deletes the session row, or empties it when it still holds warm-ups, and then takes back
    /// a best (and a "Last" record) that this session had set: a typo cleared away must not stay
    /// behind as the exercise's best.
    private static func removeWorkingSets(of log: ExercisePerformanceLog, modelContext: ModelContext) {
        let key = log.canonicalExerciseKey
        let previousStamp = log.loggedAt
        let logID = log.persistentModelID
        let deleted = log.decodedWarmupSets.isEmpty
        if deleted { modelContext.delete(log) } else { emptyWorkingSets(of: log) }
        reviseBestIfThisSessionSetIt(key: key, session: deleted ? nil : log, excluding: logID,
                                     previousStamp: previousStamp, modelContext: modelContext)
    }

    /// When this session set the exercise's stored best (or its "Last" record) and has just
    /// been corrected or cleared, rebuilds them from the session as it now stands plus every
    /// other session (`ExerciseBestRule.revisedBest`, BestRecordRuleTests). A best set by
    /// anything else is left alone: the write above has already given this session its chance
    /// to beat it. Council review 2026-11-23: before this, the card's path only ever raised the
    /// best, so a typo of 250 for 25 stayed the best after it was corrected.
    ///
    /// "Set it" is recognised by date: whenever a session raises the best, the best's date is
    /// the session's stamp, and every later write to that session runs through here and keeps
    /// the two equal. Also called by the bulk "Log/Edit sets" sheet (`AddExerciseWeightSheet`),
    /// which writes sessions on its own path. Not covered by a test (SwiftData + view-file code);
    /// the rule it applies is.
    static func reviseBestIfThisSessionSetIt(
        key: String,
        session: ExercisePerformanceLog?,
        excluding excludedID: PersistentIdentifier? = nil,
        previousStamp: Date,
        modelContext: ModelContext
    ) {
        let summaryDescriptor = FetchDescriptor<ExerciseWeightEntry>(predicate: #Predicate { $0.canonicalExerciseKey == key })
        guard let summary = (try? modelContext.fetch(summaryDescriptor))?.max(by: { $0.loggedAt < $1.loggedAt }) else { return }
        let revised = session?.summaryCandidate
        let sessionLast = session?.lastCandidate
        let ownsBest = summary.bestLoggedAt == previousStamp
        // "Last" was this session's and the session no longer counts, or moved EARLIER (the bulk
        // sheet's date picker; `applyLog` never rewinds "Last", so it would otherwise keep numbers
        // stamped with a date no log has: auditor round 3).
        let ownsLast = summary.loggedAt == previousStamp && (sessionLast.map { $0.date < previousStamp } ?? true)

        // A best set by something else can only be beaten. Callers have already raised it by
        // the record set (`applyLog(record:)`), so this is a safety net for any caller that did
        // not; it keeps the summary's own notes as `applyLog` does.
        if !ownsBest {
            if let revised, ExerciseBestRule.isBetter(revised, than: summary.bestCandidate
                ?? ExerciseBestCandidate(date: .distantPast, weightLbs: summary.bestWeightLbs, reps: summary.bestRepsCompleted)) {
                summary.setBest(ExerciseBestCandidate(date: revised.date, weightLbs: revised.weightLbs,
                                                      reps: revised.reps, notes: summary.notes))
            }
            guard ownsLast else { return }
        }

        let excluded = excludedID ?? session?.persistentModelID
        let logDescriptor = FetchDescriptor<ExercisePerformanceLog>(predicate: #Predicate { $0.canonicalExerciseKey == key })
        let otherLogs = ((try? modelContext.fetch(logDescriptor)) ?? []).filter { $0.persistentModelID != excluded }
        let others = otherLogs.compactMap(\.summaryCandidate)

        if ownsBest {
            let best = ExerciseBestRule.revisedBest(storedBest: summary.bestCandidate, sessionPreviousDate: previousStamp,
                                                    revisedSession: revised, otherSessions: others)
            // A session's notes are not the summary's best notes; keep the stored text when the
            // same record survives.
            summary.setBest(best.map { ExerciseBestCandidate(date: $0.date, weightLbs: $0.weightLbs, reps: $0.reps,
                                                             notes: $0.date == summary.bestLoggedAt ? summary.bestNotes : $0.notes) })
        }
        if ownsLast {
            // The newest session (this one if it still counts), read as every "Last" path reads it
            // (`lastCandidate`, the working-set top), else the stored best (a legacy record with no
            // row) rather than leaving the cleared session's numbers behind as "Last".
            let lastCandidates = otherLogs.compactMap(\.lastCandidate) + [sessionLast].compactMap { $0 }
            if let latest = lastCandidates.max(by: { $0.date < $1.date }) ?? (ownsBest ? nil : summary.bestCandidate) {
                summary.loggedAt = latest.date
                summary.weightLbs = latest.weightLbs
                summary.repsCompleted = latest.reps
                summary.notes = latest.notes
            }
        }
        // Nothing left that counts: the summary describes no work at all (the day reset and the
        // history screen remove it in the same case).
        if others.isEmpty && revised == nil && ownsBest && ownsLast && summary.bestCandidate == nil {
            modelContext.delete(summary)
        }
    }

    /// A row with no working sets reads exactly like no row to every working-set reader:
    /// empty `setLogsJSON` (skipped by `previousLog` and `latestUsableSetLogs`), 0 lb and no
    /// reps (so `holdsLoggedWork` is false and the history list leaves it out).
    private static func emptyWorkingSets(of log: ExercisePerformanceLog) {
        log.setLogsJSON = ""
        log.weightLbs = 0
        log.repsCompleted = nil
    }

    // MARK: Warm-ups (`ExercisePerformanceLog.warmupSetsJSON`)

    /// Records a warm-up set on this card's session. Warm-ups live in their own column, so
    /// nothing that counts or grades working sets sees them. Like a working set, the first
    /// one of a live session starts the session clock.
    @discardableResult
    static func logWarmup(
        weightLbs: Double,
        reps: Int,
        for exercise: WorkoutExercise,
        modelContext: ModelContext,
        on date: Date = .now
    ) -> Bool {
        guard weightLbs >= 0, weightLbs.isFinite, reps > 0 else { return false }
        let dayLogs = storedDayLogs(for: exercise, modelContext: modelContext)
        let existing = sessionLog(for: exercise, among: dayLogs, on: date)
        let markers = sessionMarkers(for: exercise, dayLogs: dayLogs)
        let isLive = sessionIsLive(for: exercise, markers: markers, date: date)
        let stamp = sessionStamp(existing: existing, markers: markers, date: date, isLive: isLive)
        let log = existing ?? insertSessionLog(for: exercise, at: stamp, modelContext: modelContext)
        var warmups = log.decodedWarmupSets
        let number = (warmups.map(\.setNumber).max() ?? 0) + 1
        warmups.append(SetLogEntry(setNumber: number, weightLbs: weightLbs, repsCompleted: reps))
        log.warmupSetsJSON = ExercisePerformanceLog.encodeSetLogs(warmups)
        if isLive {
            SessionLifecycle.noteSetLogged(for: exercise, at: date)
        }
        return persist(modelContext)
    }

    /// Removes one warm-up. A row left with neither warm-ups nor working sets is deleted.
    @discardableResult
    static func clearWarmup(
        number: Int,
        for exercise: WorkoutExercise,
        modelContext: ModelContext,
        on date: Date = .now
    ) -> Bool {
        let dayLogs = storedDayLogs(for: exercise, modelContext: modelContext)
        guard let log = sessionLog(for: exercise, among: dayLogs, on: date) else { return true }
        let warmups = log.decodedWarmupSets.filter { $0.setNumber != number }
        log.warmupSetsJSON = ExercisePerformanceLog.encodeSetLogs(warmups)
        if warmups.isEmpty && log.setLogsJSON.isEmpty {
            modelContext.delete(log)
        }
        return persist(modelContext)
    }

    /// Warm-ups recorded on this card's session.
    static func loggedWarmups(
        for exercise: WorkoutExercise,
        in logs: [ExercisePerformanceLog],
        on date: Date = .now
    ) -> [SetLogEntry] {
        (sessionLog(for: exercise, among: logs, on: date)?.decodedWarmupSets ?? [])
            .sorted { $0.setNumber < $1.setNumber }
    }

    /// Everything already recorded against this exercise's DAY, fetched fresh from the context
    /// rather than from the query-backed array, so two quick taps cannot create a duplicate
    /// session log before the query republishes.
    ///
    /// The whole day, not just this exercise: `sessionMarkers` needs day-level evidence of when
    /// the session happened, and one fetch serves both that and the per-exercise lookup.
    private static func storedDayLogs(for exercise: WorkoutExercise, modelContext: ModelContext) -> [ExercisePerformanceLog] {
        let dayNumber = exercise.day?.dayNumber ?? 0
        let descriptor = FetchDescriptor<ExercisePerformanceLog>(
            predicate: #Predicate { $0.workoutDayNumber == dayNumber }
        )
        let logs = (try? modelContext.fetch(descriptor)) ?? []
        let programStart = exercise.day?.program?.createdDate
        return logs.filter {
            SessionLogResolution.belongsToProgram(logDate: $0.loggedAt, programStart: programStart)
        }
    }

    private static func storedSessionLog(for exercise: WorkoutExercise, modelContext: ModelContext, date: Date) -> ExercisePerformanceLog? {
        sessionLog(for: exercise, among: storedDayLogs(for: exercise, modelContext: modelContext), on: date)
    }

    /// Everything known about when this day's session happened — see
    /// `SessionLogResolution.sessionMarkers`.
    private static func sessionMarkers(for exercise: WorkoutExercise, dayLogs: [ExercisePerformanceLog]) -> [Date] {
        SessionLogResolution.sessionMarkers(
            clockStamps: exercise.day?.sessionCalendarDates ?? [],
            recordedLogDates: dayLogs.map(\.loggedAt)
        )
    }

    /// Whether the write is landing on the session being trained right now.
    ///
    /// Computed ONCE per write and threaded into everything that depends on it, so the stamp and
    /// the session clock can never disagree about which session this is.
    private static func sessionIsLive(
        for exercise: WorkoutExercise,
        markers: [Date],
        date: Date
    ) -> Bool {
        guard let day = exercise.day else { return false }
        // Open means "not deliberately finished and not yet rated" — necessary for a session to
        // be live, but nowhere near sufficient on its own. `SessionLogResolution.sessionIsLive`
        // explains why recency has to carry the rest.
        return SessionLogResolution.sessionIsLive(
            dayIsOpen: !day.isSessionClosed && day.feedbackSubmittedAt == nil,
            sessionDates: markers,
            writeDate: date
        )
    }

    /// When the work being recorded actually happened — see `SessionLogResolution.stamp` for
    /// the cases and why this is not simply `date`.
    private static func sessionStamp(
        existing: ExercisePerformanceLog?,
        markers: [Date],
        date: Date,
        isLive: Bool
    ) -> Date {
        SessionLogResolution.stamp(
            existingDate: existing?.loggedAt,
            sessionDates: markers,
            writeDate: date,
            sessionIsLive: isLive
        )
    }

    private static func insertSessionLog(for exercise: WorkoutExercise, at stamp: Date, modelContext: ModelContext) -> ExercisePerformanceLog {
        let log = ExercisePerformanceLog(
            loggedAt: stamp,
            exerciseName: exercise.exerciseName,
            weightLbs: 0,
            repsCompleted: nil,
            muscleTarget: exercise.muscleTarget,
            workoutDayNumber: exercise.day?.dayNumber ?? 0,
            prescribedSets: exercise.sets,
            prescribedReps: exercise.reps,
            prescribedTargetRIR: exercise.targetRIR
        )
        modelContext.insert(log)
        return log
    }

    /// A NEW summary's best starts from the session's record set when one is given (auditor
    /// round 3 check: the init copies the working-set top into the best, and `applyLog` can only
    /// raise it, so a first session of 20/40/60/100 started with a best of 100 the record rule
    /// excludes).
    private static func summaryEntryOrCreate(for exercise: WorkoutExercise, weight: Double, reps: Int?,
                                             record: (weightLbs: Double, reps: Int?)? = nil,
                                             date: Date, modelContext: ModelContext) -> ExerciseWeightEntry {
        let key = ExerciseWeightEntry.canonicalLookupKey(exercise.exerciseName)
        let descriptor = FetchDescriptor<ExerciseWeightEntry>(predicate: #Predicate { $0.canonicalExerciseKey == key })
        if let existing = (try? modelContext.fetch(descriptor))?.max(by: { $0.loggedAt < $1.loggedAt }) {
            return existing
        }
        let entry = ExerciseWeightEntry(loggedAt: date, exerciseName: exercise.exerciseName, weightLbs: weight, repsCompleted: reps)
        if let record {
            entry.setBest(ExerciseBestCandidate(date: date, weightLbs: record.weightLbs, reps: record.reps))
        }
        modelContext.insert(entry)
        return entry
    }

    /// - Parameters:
    ///   - date: WHEN THE WORK HAPPENED — the session's stamp. Drives the log's own date and the
    ///     weight-summary record, so correcting a set on an old session leaves that session
    ///     where it belongs in the history.
    ///   - liveClockDate: WHEN THE TAP HAPPENED — real wall-clock — or nil when this write is not
    ///     landing on the session being trained right now.
    ///
    /// Two separate values because the session clock and the history stamp answer different
    /// questions, and each is wrong for the other's job:
    ///
    ///  * Passing the STAMP to `SessionLifecycle.noteSetLogged` freezes a live session's duration
    ///    the moment it crosses midnight — `noteSetLogged` ignores any date that is not today,
    ///    and a live session's stamp sits on yesterday from midnight onward.
    ///  * Passing the wall clock UNCONDITIONALLY corrupts old sessions. `noteSetLogged`'s own
    ///    guards are "not rated, not closed, date is today" — and the wall clock is always today,
    ///    while a day trained three weeks ago and never rated or finished passes the other two.
    ///    Correcting one of its sets would push its `sessionEndedAt` to now and report the
    ///    session as three weeks long. That path was hard to reach before, because a finished
    ///    day showed nothing logged to correct; this change is exactly what makes it ordinary.
    ///
    /// So liveness is decided once, by `sessionIsLive`, and the clock is only touched when the
    /// answer is yes.
    private static func apply(
        _ sets: [SetLogEntry],
        to log: ExercisePerformanceLog,
        exercise: WorkoutExercise,
        modelContext: ModelContext,
        date: Date,
        liveClockDate: Date?
    ) -> Bool {
        // Summary / best come from the qualified working set so an anomalous entry never
        // becomes a false PR; raw per-set data is preserved on the log.
        let top = WorkingSetAnalysis.summaryTop(from: sets)
        let topWeight = top?.weightLbs ?? sets.first?.weightLbs ?? 0
        let topReps = top?.reps
        let previousStamp = log.loggedAt

        log.loggedAt = date
        log.weightLbs = topWeight
        log.repsCompleted = topReps
        log.setLogsJSON = ExercisePerformanceLog.encodeSetLogs(sets)
        // Backfill only. A session already carrying a prescription keeps it: this same
        // funnel is how an OLD session gets corrected, and overwriting there would stamp
        // today's programming onto work done under a different one — the exact rewriting
        // of history this field exists to prevent.
        if log.recordedPrescribedSets == nil {
            log.prescribedSets = exercise.sets
        }
        if log.recordedTargetRIR == nil, let target = exercise.targetRIR {
            log.prescribedTargetRIR = target
        }
        if log.prescribedReps.isEmpty {
            log.prescribedReps = exercise.reps
        }

        // The Last/Best summary is built from unassisted sets only
        // (`ExercisePerformanceLog.summarySetLogs`). An all-assisted session leaves it alone,
        // so a real bodyweight best is never replaced by reps done with machine help.
        let summarySets = AssistedProgression.summarySets(sets)
        if !summarySets.isEmpty {
            let summaryTop = WorkingSetAnalysis.summaryTop(from: summarySets)
            let summaryWeight = summaryTop?.weightLbs ?? summarySets[0].weightLbs
            let summaryReps = summaryTop?.reps
            let record = ExerciseBestRule.recordTop(from: summarySets)
            let summary = summaryEntryOrCreate(for: exercise, weight: summaryWeight, reps: summaryReps, record: record,
                                               date: date, modelContext: modelContext)
            summary.applyLog(loggedAt: date, exerciseName: exercise.exerciseName, weightLbs: summaryWeight, repsCompleted: summaryReps, notes: summary.notes,
                             record: record)
        }
        reviseBestIfThisSessionSetIt(key: log.canonicalExerciseKey, session: log, previousStamp: previousStamp, modelContext: modelContext)

        if let liveClockDate {
            SessionLifecycle.noteSetLogged(for: exercise, at: liveClockDate)
        }

        return persist(modelContext)
    }

    private static func persist(_ modelContext: ModelContext) -> Bool {
        guard PersistenceReporter.save(modelContext, operation: "inline set logging") else {
            modelContext.rollback()
            TFHaptics.error()
            return false
        }
        // The SwiftData save above is durable. The automatic backup is a full export
        // (photos + all data), so coalesce it: logging set-by-set during a workout must
        // not trigger one heavy export per tap. The recovery snapshot tolerates a short lag.
        DataBackupManager.shared.writeAutomaticBackupCoalesced(using: modelContext)
        return true
    }
}

// MARK: - Inline Set Logger

/// Compact, collapsed-by-default set tracker shown on each exercise card. Expands to
/// Idle rows contain no results. Selecting a row prepares only its load, never reps.
/// Saved rows come exclusively from persisted session data.
struct InlineSetLogger: View {
    let exercise: WorkoutExercise
    let loggedSets: [SetLogEntry]
    /// Load only, prepared after selecting a row. Reps are always entered explicitly.
    let suggestedWeight: Double?
    let targetRepsPlaceholder: Int?
    /// Last session's assistance setting, prefilled in assisted mode (`AssistedProgression`).
    var suggestedAssist: Double? = nil
    /// Last argument: machine assistance in lb for an assisted set, else nil.
    let onLog: (Int, Double, Int, Double?, Double?) -> Bool
    let onClear: (Int) -> Bool
    /// Warm-ups (`SetLoggingService.logWarmup`): stored apart from working sets, so they never
    /// count toward the prescription, the progress cue or bests. Review of 2026-11-21.
    var warmupSets: [SetLogEntry] = []
    var onLogWarmup: (Double, Int) -> Bool = { _, _ in false }
    var onClearWarmup: (Int) -> Bool = { _ in false }

    /// nil until the lifter taps the header: then the set list starts OPEN for an exercise that
    /// is not finished yet (council review 2026-11-23: it started folded, so every exercise began
    /// with a "Log sets" tap) and closed for a finished one.
    @State private var expandedChoice: Bool?
    private var expanded: Bool { expandedChoice ?? !exercise.isCompleted }
    /// The open warm-up entry, if any. Weight and reps only; no RIR.
    @State private var warmupDraft: SetEntryDraft?
    @State private var editing: Set<Int> = []
    @State private var drafts: [Int: SetEntryDraft] = [:]
    @State private var activeSet: Int?
    @State private var logError: String?
    /// Sets whose Log tap already asked for a missing RIR (`SetEntryDraft.shouldAskForRIR`).
    /// Cleared when the set is saved or cleared, when its weight or reps change, and when any
    /// row is opened, so the ask is never used up by an earlier visit.
    @State private var askedForRIR: Set<Int> = []
    @FocusState private var focusedField: FieldKey?

    enum FieldKey: Hashable {
        case weight(Int)
        case reps(Int)
        case rir(Int)
        case warmupWeight
        case warmupReps
    }

    private var programmedCount: Int {
        max(exercise.sets, loggedSets.map(\.setNumber).max() ?? 0, 1)
    }

    private var loggedCount: Int { loggedSets.count }
    private var allLogged: Bool { loggedCount >= programmedCount }

    private func loggedSet(_ n: Int) -> SetLogEntry? {
        loggedSets.first { $0.setNumber == n }
    }

    var body: some View {
        VStack(spacing: 8) {
            header
            if expanded {
                Text("Tap a set. Enter reps completed.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                warmupSection
                VStack(spacing: 6) {
                    ForEach(1...programmedCount, id: \.self) { n in
                        setRow(n)
                    }
                }
            }
        }
        .padding(expanded ? 10 : 0)
        .background(expanded ? Color.primary.opacity(0.04) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: TFRadius.cardCompact))
    }

    private var header: some View {
        Button {
            withAnimation(.easeOut(duration: 0.18)) { expandedChoice = !expanded }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checklist")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                Text("Log sets")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                Text("\(loggedCount)/\(programmedCount)")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.18))
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
                Spacer()
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.bold())
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(allLogged ? TFColor.success : TFColor.accent)
            .clipShape(RoundedRectangle(cornerRadius: TFRadius.cardCompact))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Log sets, \(loggedCount) of \(programmedCount) logged")
        .accessibilityHint(expanded ? "Collapses the set logger" : "Expands the set logger")
    }

    @ViewBuilder
    private func setRow(_ n: Int) -> some View {
        let state = SetEntryDraft.rowState(hasSavedSet: loggedSet(n) != nil, isActive: activeSet == n, isEditing: editing.contains(n))
        if let logged = loggedSet(n), state == .saved {
            loggedRow(n, logged)
        } else if state == .entry {
            entryRow(n)
        } else {
            Button {
                if drafts[n] == nil {
                    drafts[n] = freshDraft()
                }
                // The RIR ask re-arms whenever a row is reopened (or its weight or reps change).
                askedForRIR.removeAll()
                activeSet = n
                focusedField = .reps(n)
            } label: {
                HStack {
                    setLabel(n)
                    Text(drafts[n] == nil ? "—" : "Draft")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "pencil").foregroundStyle(.secondary)
                }
                .font(.caption)
                .padding(.horizontal, 8)
                .frame(minHeight: TFTapTarget.minimum)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Set \(n), not logged. Tap to enter results")
        }
    }

    // MARK: Warm-ups

    @ViewBuilder
    private var warmupSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Warm-up")
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(warmupSets) { set in
                            Button {
                                _ = onClearWarmup(set.setNumber)
                            } label: {
                                HStack(spacing: 4) {
                                    Text("\(formatSetLoad(set)) × \(set.repsCompleted)")
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                }
                                .font(.caption2.bold())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.primary.opacity(0.06))
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Warm-up \(set.setNumber): \(formatSetLoad(set)) for \(set.repsCompleted). Tap to remove")
                        }
                    }
                }
                if warmupDraft == nil {
                    Button {
                        warmupDraft = SetEntryDraft(suggestedWeight: nil)
                        focusedField = .warmupWeight
                    } label: {
                        Label("Add", systemImage: "plus")
                            .font(.caption2.bold())
                            .foregroundStyle(TFColor.accent)
                            .padding(.horizontal, 10)
                            .frame(minHeight: TFTapTarget.minimum)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add a warm-up set. Warm-ups do not count toward your working sets")
                }
            }
            if warmupDraft != nil {
                HStack(alignment: .bottom, spacing: 8) {
                    labeledField("lb", text: Binding(get: { warmupDraft?.weight ?? "" }, set: { warmupDraft?.weight = $0 }),
                                 placeholder: "—", key: .warmupWeight, isReps: false)
                    labeledField("Reps", text: Binding(get: { warmupDraft?.reps ?? "" }, set: { warmupDraft?.reps = $0 }),
                                 placeholder: "reps", key: .warmupReps, isReps: true)
                    Button("Cancel") {
                        warmupDraft = nil
                        focusedField = nil
                    }
                    .font(.caption)
                    .frame(minHeight: TFTapTarget.minimum)
                    Button {
                        logWarmup()
                    } label: {
                        Text("Log")
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .frame(minHeight: TFTapTarget.minimum)
                            .background(warmupDraft?.canLog == true ? TFColor.accent : Color.secondary.opacity(0.4))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(warmupDraft?.canLog != true)
                    .accessibilityLabel("Log warm-up set")
                }
            }
        }
    }

    private func logWarmup() {
        guard let draft = warmupDraft, let weight = draft.parsedWeight, let reps = draft.parsedReps else { return }
        guard onLogWarmup(weight, reps) else {
            logError = "Your warm-up entries are still here. Try again."
            return
        }
        TFHaptics.impact(.light)
        warmupDraft = nil
        focusedField = nil
    }

    /// A new row's draft: chained off the last set logged today, otherwise last session.
    /// An assisted previous set (or an assisted last session) starts the row assisted with
    /// that setting (`AssistedProgression`).
    private func freshDraft() -> SetEntryDraft {
        let previous = loggedSets.sorted { $0.setNumber < $1.setNumber }.last
        if supportsAssistance {
            if let help = previous?.assistLbs { return SetEntryDraft(suggestedAssist: help) }
            if previous == nil, let help = suggestedAssist { return SetEntryDraft(suggestedAssist: help) }
        }
        return SetEntryDraft(suggestedWeight: previous?.weightLbs ?? suggestedWeight)
    }

    private var supportsAssistance: Bool {
        AssistedProgression.supportsAssistance(exercise.exerciseName)
    }

    private func isAssisted(_ n: Int) -> Bool {
        drafts[n]?.isAssisted == true
    }

    private func loggedRow(_ n: Int, _ set: SetLogEntry) -> some View {
        HStack(spacing: 8) {
            setLabel(n)
            Text(formatSetLoad(set))
                .font(.caption.bold())
            Text("\u{00D7}").font(.caption2).foregroundStyle(.tertiary)
            Text("\(set.repsCompleted) reps").font(.caption).foregroundStyle(.secondary)
            if let rir = set.rir {
                Text("RIR \(formatRIR(rir))").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            if editing.contains(n) {
                Text("Draft").font(.caption2).foregroundStyle(.secondary)
                    .accessibilityLabel("Unsaved edits; shown values are saved")
            }
            Button {
                // An assisted set reopens assisted, showing its help, so re-saving it can never
                // turn it into plain bodyweight.
                var draft = set.assistLbs.map { SetEntryDraft(suggestedAssist: $0) } ?? SetEntryDraft(suggestedWeight: set.weightLbs)
                draft.reps = "\(set.repsCompleted)"
                draft.rir = set.rir.map { formatRIR($0) } ?? ""
                if drafts[n] == nil { drafts[n] = draft }
                editing.insert(n)
                askedForRIR.removeAll()
                activeSet = n
            } label: {
                Image(systemName: "pencil").font(.caption2).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit set \(n)")
            Button {
                if onClear(n) { resetDraft(n) }
            } label: {
                Image(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear set \(n)")
            Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(TFColor.success)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(Color(.systemBackground).opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// Owner, 2026-11-04: taps meant for the weight box hit "Bodyweight", and the row closed
    /// before RIR was entered. The old row put a 38-point RIR box directly beside "Log" (RIR
    /// is optional, so a slightly-missed tap logged the set and closed the row) and the
    /// bodyweight button directly under a 50-point weight box, appearing whenever that box
    /// was focused. Now the three boxes are full tap-target height on their own line; Log sits
    /// a line below, and its first tap with RIR empty asks for RIR instead of saving
    /// (`SetEntryDraft.shouldAskForRIR`, tested); Bodyweight shows only while the weight box is
    /// empty, so it never sits over a prefilled load. Layout is UI only, not covered by a test.
    private func entryRow(_ n: Int) -> some View {
        let verb = editing.contains(n) ? "Save" : "Log"
        let asking = askedForRIR.contains(n) && (drafts[n]?.rir ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        let logTitle = asking ? "\(verb) without RIR" : "\(verb) set"
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom, spacing: 8) {
                setLabel(n)
                    .frame(minHeight: TFTapTarget.minimum)
                labeledField(isAssisted(n) ? "Help lb" : "lb", text: weightBinding(n), placeholder: "—", key: .weight(n), isReps: false)
                labeledField("Reps", text: repsBinding(n), placeholder: repsPlaceholder, key: .reps(n), isReps: true)
                labeledField("RIR", text: rirBinding(n), placeholder: "—", key: .rir(n), isReps: false)
            }
            // One tap fills this row with an earlier set's load and reps (review of 2026-11-21:
            // every set needed reps and RIR typed). It is the lifter's own action, labelled with
            // the numbers it copies; RIR is not copied, and a Log tap still saves.
            if !editing.contains(n), let source = SetEntryDraft.repeatSource(for: n, in: loggedSets) {
                // Load and reps only: RIR is not copied (`SetEntryDraft.repeating`).
                let summary = "\(formatSetLoad(source)) × \(source.repsCompleted)"
                Button {
                    // Keep an RIR the lifter already typed in this row.
                    var filled = SetEntryDraft.repeating(source)
                    filled.rir = drafts[n]?.rir ?? ""
                    drafts[n] = filled
                    askedForRIR.remove(n)
                    focusedField = nil
                } label: {
                    Label("Same as set \(source.setNumber): \(summary)", systemImage: "arrow.uturn.down")
                        .font(.caption.bold())
                        .foregroundStyle(TFColor.accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: TFTapTarget.minimum)
                        .background(TFColor.accent.opacity(0.12))
                        .clipShape(Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Fill set \(n) with set \(source.setNumber): \(summary). Then enter RIR and tap Log.")
            }
            HStack(spacing: 8) {
                // The decimal keyboard can't type "BW", so the option is offered explicitly,
                // but only while the weight box is empty: a stray tap then cannot overwrite a
                // prefilled load with 0 lb. For a load prefilled from history on a day done
                // without one, clear the box and the option appears.
                if !isAssisted(n), weightBinding(n).wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button {
                        drafts[n, default: SetEntryDraft()].weight = "BW"
                        // Selecting a load never asserts that any reps were performed.
                        focusedField = .reps(n)
                    } label: {
                        Label("Bodyweight", systemImage: "figure.core.training")
                            .font(.caption.bold())
                            .foregroundStyle(TFColor.accent)
                            .padding(.horizontal, 12)
                            .frame(minHeight: TFTapTarget.minimum)
                            .background(TFColor.accent.opacity(0.12))
                            .clipShape(Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Set \(n): bodyweight, no external load")
                }
                if supportsAssistance {
                    // Assisted pull-ups, chin-ups and dips (`AssistedProgression`). The box then
                    // takes the machine's help, so its number never carries across modes.
                    Button {
                        var draft = drafts[n, default: SetEntryDraft()]
                        draft.isAssisted.toggle()
                        draft.weight = draft.isAssisted ? (suggestedAssist.map(formatWeight) ?? "") : ""
                        drafts[n] = draft
                        askedForRIR.remove(n)
                        focusedField = .weight(n)
                    } label: {
                        Label("Assisted", systemImage: "arrow.up.and.down.circle")
                            .font(.caption.bold())
                            .foregroundStyle(isAssisted(n) ? Color.white : TFColor.accent)
                            .padding(.horizontal, 12)
                            .frame(minHeight: TFTapTarget.minimum)
                            .background(isAssisted(n) ? AnyShapeStyle(TFColor.accent) : AnyShapeStyle(TFColor.accent.opacity(0.12)))
                            .clipShape(Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isAssisted(n) ? "Set \(n): assisted, turn off" : "Set \(n): assisted, machine help in pounds")
                }
                Spacer(minLength: 8)
                Button {
                    logRow(n)
                } label: {
                    Text(logTitle)
                        .font(.subheadline.bold())
                        .foregroundStyle(canLog(n) ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
                        .padding(.horizontal, 22)
                        .frame(minHeight: TFTapTarget.minimum)
                        .background(canLog(n) ? AnyShapeStyle(TFColor.accent) : AnyShapeStyle(Color.primary.opacity(0.08)))
                        .clipShape(Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(logTitle), set \(n)")
                .alert("Set not logged", isPresented: Binding(get: { logError != nil }, set: { if !$0 { logError = nil } })) {
                    Button("OK", role: .cancel) { logError = nil }
                } message: { Text(logError ?? "") }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(Color(.systemBackground).opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func labeledField(_ title: String, text: Binding<String>, placeholder: String, key: FieldKey, isReps: Bool) -> some View {
        VStack(spacing: 3) {
            Text(title)
                .font(.caption2.bold())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            field(text: text, placeholder: placeholder, key: key, isReps: isReps)
                .accessibilityLabel(title == "lb" ? "Weight in pounds" : (title == "Help lb" ? "Machine help in pounds" : title))
        }
        .frame(maxWidth: .infinity)
    }

    private func setLabel(_ n: Int) -> some View {
        Text("Set \(n)")
            .font(.caption2.bold())
            .foregroundStyle(TFColor.accent)
            .frame(width: 38, alignment: .leading)
    }

    private func field(text: Binding<String>, placeholder: String, key: FieldKey, isReps: Bool) -> some View {
        TextField(placeholder, text: text)
            .keyboardType(isReps ? .numberPad : .decimalPad)
            .focused($focusedField, equals: key)
            .font(.system(size: 18, weight: .bold, design: .rounded))
            .multilineTextAlignment(.center)
            // The whole box is the target, at least 44 points tall (TFTapTarget.minimum).
            .frame(maxWidth: .infinity, minHeight: TFTapTarget.minimum)
            .background(Color(.systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(focusedField == key ? TFColor.accent : Color.clear, lineWidth: 1.5)
            }
    }

    // MARK: Drafts & parsing

    /// Placeholder for the reps field: the programmed target, visibly a suggestion.
    /// A target is a hint only and cannot be submitted as performed reps.
    private var repsPlaceholder: String {
        targetRepsPlaceholder.map(String.init) ?? "reps"
    }

    private func weightBinding(_ n: Int) -> Binding<String> {
        Binding(get: { drafts[n]?.weight ?? "" }, set: {
            // Only a real edit re-arms the RIR ask; a setter call with the same text (focus
            // moving away) must not, or "Log without RIR" could never save.
            if (drafts[n]?.weight ?? "") != $0 { askedForRIR.remove(n) }
            drafts[n, default: SetEntryDraft()].weight = $0
        })
    }

    private func repsBinding(_ n: Int) -> Binding<String> {
        Binding(get: { drafts[n]?.reps ?? "" }, set: {
            // Only a real edit re-arms the RIR ask; a setter call with the same text (focus
            // moving away) must not, or "Log without RIR" could never save.
            if (drafts[n]?.reps ?? "") != $0 { askedForRIR.remove(n) }
            drafts[n, default: SetEntryDraft()].reps = $0
        })
    }

    private func rirBinding(_ n: Int) -> Binding<String> {
        Binding(get: { drafts[n]?.rir ?? "" }, set: { drafts[n, default: SetEntryDraft()].rir = $0 })
    }

    private func canLog(_ n: Int) -> Bool {
        drafts[n]?.canLog == true
    }

    private func logRow(_ n: Int) {
        if drafts[n]?.shouldAskForRIR(alreadyAsked: askedForRIR.contains(n)) == true {
            askedForRIR.insert(n)
            focusedField = .rir(n)
            return
        }
        guard var draft = drafts[n], draft.canLog else {
            logError = isAssisted(n)
                ? "Enter the machine's help in lb (above 0) and reps. RIR is optional, 0–6."
                : "Enter weight (or tap Bodyweight) and reps. RIR is optional, 0–6."
            return
        }
        let saved = draft
        let wasNewSet = !editing.contains(n)
        guard draft.save(assisted: { onLog(n, $0, $1, $2, $3) }) else {
            logError = "Your entries are still here. Try again."
            return
        }
        focusedField = nil
        TFHaptics.impact(.light)
        resetDraft(n)
        // Open the next unlogged row straight away, without the keyboard (it would cover the
        // rest timer), with the load chained off the set just saved, as `freshDraft` would.
        // `loggedSets` has not been refreshed with set n yet, so it is added here.
        if wasNewSet, let next = SetEntryDraft.nextSetToOpen(
            after: n, loggedSetNumbers: Set(loggedSets.map(\.setNumber)).union([n]), programmedCount: programmedCount) {
            if drafts[next] == nil {
                drafts[next] = saved.isAssisted
                    ? SetEntryDraft(suggestedAssist: saved.parsedAssist ?? 0)
                    : SetEntryDraft(suggestedWeight: saved.parsedWeight)
            }
            askedForRIR.removeAll()
            activeSet = next
        }
    }

    private func resetDraft(_ n: Int) {
        drafts[n] = nil
        askedForRIR.remove(n)
        if activeSet == n { activeSet = nil }
        editing.remove(n)
    }

    private func formatRIR(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
    }

}
