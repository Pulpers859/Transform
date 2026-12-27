import SwiftUI
import SwiftData

/// User-initiated, network-free replacement. Logs retain their identity; returning to an
/// earlier exercise reuses its card and adds only outstanding work to its logged sets.
struct ExerciseReplacementView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var programs: [WorkoutProgram]
    let exercise: WorkoutExercise
    @State private var selection = ""
    @State private var preferFuture = false
    @State private var equipmentAvailable = false
    @State private var errorMessage: String?

    private var candidates: [String] {
        ExerciseReplacement.candidates(for: exercise, avoidedKeys: avoidedKeys)
    }

    /// Marked painful in the app, or named as painful in the Settings pain note. A swap must not
    /// offer back a lift that new weeks leave out.
    private var avoidedKeys: Set<String> {
        ExercisePainReview.activeKeys(from: programs).union(
            ClaudeService.shared.namedPainLifts(in: AppSettingsStore.currentPainHistory)
                .excluded.map(ExerciseWeightEntry.canonicalLookupKey))
    }

    /// Alternatives without a note first, then the ones that are harder or work different primary areas.
    private struct Choice: Identifiable {
        let name: String
        let note: String?
        var id: String { name }
    }

    private var orderedCandidates: [Choice] {
        let all = candidates.map {
            Choice(name: $0, note: ExerciseReplacement.liveSwapNote(originalName: exercise.exerciseName, candidateName: $0))
        }
        return all.filter { $0.note == nil } + all.filter { $0.note != nil }
    }

    private var loggedSets: [SetLogEntry] {
        let logs = (try? modelContext.fetch(FetchDescriptor<ExercisePerformanceLog>())) ?? []
        return SetLoggingService.loggedSets(for: exercise, in: logs)
    }

    private var canPreferFuture: Bool {
        ExerciseReplacement.compatible(originalName: exercise.exerciseName, candidateName: selection)
    }

    var body: some View {
        NavigationStack {
            Form {
                // Owner, 2026-11-04: three paragraphs here was far too much; one line covers
                // what changes for him. The rules they described are unchanged.
                Section("Replacing \(exercise.exerciseName)") {
                    Text("\(max(0, exercise.sets - Set(loggedSets.map(\.setNumber)).count)) sets left on the new exercise, which keeps its own weights. Stop if it hurts.")
                }
                Section("Choose an available alternative") {
                    if candidates.isEmpty {
                        Text(ExerciseReplacement.emptyCandidateExplanation(for: exercise,
                            avoidedKeys: avoidedKeys))
                    }
                    ForEach(orderedCandidates) { candidate in
                        let name = candidate.name
                        Button {
                            selection = name
                            equipmentAvailable = false
                            preferFuture = false
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(name)
                                    if let note = candidate.note {
                                        Text(note).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if selection == name { Image(systemName: "checkmark").foregroundStyle(TFColor.accent) }
                            }
                        }.foregroundStyle(.primary)
                            .accessibilityAddTraits(selection == name ? .isSelected : [])
                    }
                }
                if !selection.isEmpty {
                    Section("Scope") {
                        Toggle("Equipment is available to me", isOn: $equipmentAvailable)
                        Toggle("Prefer this in future workouts", isOn: $preferFuture)
                            .disabled(!canPreferFuture)
                        if !canPreferFuture {
                            Text("Today only. It can't be set as a future preference.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text(preferFuture
                             ? "Used in future plans when it fits. Change it in Exercise Preferences."
                             : "Just for today.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(TFColor.danger) }
            }
            .navigationTitle("Replace Exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Replace") { replace() }
                        .disabled(selection.isEmpty || !equipmentAvailable || !candidates.contains(selection))
                }
            }
        }
    }

    private func replace() {
        do {
            // Fetch again when committing: the picker snapshot is not authority for logs.
            let logs = try modelContext.fetch(FetchDescriptor<ExercisePerformanceLog>())
            let numbers = Set(SetLoggingService.loggedSets(for: exercise, in: logs).map(\.setNumber))
            _ = try ExerciseReplacement.replace(exercise, with: selection, loggedSetNumbers: numbers,
                preferFuture: preferFuture, avoidedKeys: ExercisePainReview.activeKeys(from: programs), modelContext: modelContext)
            DataBackupManager.shared.writeAutomaticBackupCoalesced(using: modelContext)
            TFHaptics.impact(.light)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            TFHaptics.error()
        }
    }
}
