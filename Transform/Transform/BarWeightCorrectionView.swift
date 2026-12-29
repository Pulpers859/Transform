import SwiftUI
import SwiftData

/// Settings > Barbell Weights: a one-time correction for barbell lifts logged as plates only.
/// The arithmetic lives in `BarWeightCorrection`; this screen only picks lifts and saves. Every
/// switch starts off, because a lift that was logged correctly looks the same as one that was not.
struct BarWeightCorrectionView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var logs: [ExercisePerformanceLog]
    @Query private var entries: [ExerciseWeightEntry]
    @State private var picked = Set<String>()
    @State private var bars: [String: String] = [:]
    @State private var showConfirm = false
    @State private var message: String?
    @State private var lastChange: BarWeightCorrection.Change?

    private func bar(_ lift: BarWeightCorrection.Lift) -> Double? {
        guard let text = bars[lift.key] else { return BarWeightCorrection.usualBar(for: lift.name) }
        guard let value = Double(text.replacingOccurrences(of: ",", with: ".")), (1...100).contains(value) else { return nil }
        return value
    }

    var body: some View {
        let all = BarWeightCorrection.lifts(logs: logs, entries: entries)
        let waiting = all.filter { $0.barLbs == nil }
        let done = all.filter { $0.barLbs != nil }
        let chosen = waiting.filter { picked.contains($0.key) }
        Form {
            Section {
                Text("Transform reads barbell weights as the total, bar included. Switch on the exercises where you logged only the plates, every time. Leave off any where you already counted the bar.")
                    .font(.subheadline)
            }
            if all.isEmpty {
                Text("No barbell exercises logged yet.")
            }
            if !waiting.isEmpty {
                Section("Your barbell exercises") {
                    ForEach(waiting) { lift in row(lift) }
                }
                Section {
                    Button("Add the bar to \(chosen.count) \(chosen.count == 1 ? "exercise" : "exercises")") { showConfirm = true }
                        .disabled(chosen.isEmpty || chosen.contains { bar($0) == nil })
                } footer: {
                    Text("This changes every past set of the exercises you switched on, and works once per exercise. After it, log the total weight.")
                }
            }
            if !done.isEmpty {
                Section {
                    ForEach(done) { lift in
                        VStack(alignment: .leading) {
                            Text(lift.name)
                            Text("\(formatWeight(lift.barLbs ?? 0)) lb added. Last: \(formatWeight(lift.lastWeightLbs)) lb")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if lastChange != nil {
                        Button("Undo last change", action: undo)
                    }
                } header: {
                    Text("Bar added")
                } footer: {
                    if lastChange != nil { Text("Check the numbers now. Undo is only here until you leave this screen.") }
                }
            }
        }
        .navigationTitle("Barbell Weights")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Add the bar to your past logs?", isPresented: $showConfirm, titleVisibility: .visible) {
            Button("Add Bar Weight") { apply(chosen) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(chosen.map { "\($0.name): \(formatWeight(bar($0) ?? 0)) lb" }.joined(separator: "\n")
                + "\nCheck the numbers right after. You can only undo this before leaving the screen.")
        }
        .alert("Barbell Weights", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private func row(_ lift: BarWeightCorrection.Lift) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(lift.name, isOn: Binding(
                get: { picked.contains(lift.key) },
                set: { isOn in if isOn { picked.insert(lift.key) } else { picked.remove(lift.key) } }
            ))
            if let first = lift.firstLogged, let last = lift.lastLogged {
                Text("\(lift.sessions) \(lift.sessions == 1 ? "session" : "sessions"), \(first.formatted(date: .abbreviated, time: .omitted)) to \(last.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if picked.contains(lift.key) {
                HStack {
                    Text("Bar")
                    TextField("45", text: Binding(
                        get: { bars[lift.key] ?? formatWeight(BarWeightCorrection.usualBar(for: lift.name)) },
                        set: { bars[lift.key] = $0 }
                    ))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 60)
                    Text("lb")
                    Spacer()
                    if let bar = bar(lift) {
                        Text("Last: \(formatWeight(lift.lastWeightLbs)) → \(formatWeight(lift.lastWeightLbs + bar)) lb")
                    } else {
                        Text("Enter 1 to 100").foregroundStyle(TFColor.danger)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            } else {
                Text("Last: \(formatWeight(lift.lastWeightLbs)) lb").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func apply(_ chosen: [BarWeightCorrection.Lift]) {
        do {
            try DataBackupManager.shared.writeSafetyCopy(using: modelContext, named: "Transform_BeforeBarWeights")
        } catch {
            message = "Couldn't save a copy of your data first, so nothing was changed."
            return
        }
        let weights = Dictionary(chosen.compactMap { lift in bar(lift).map { (lift.key, $0) } }, uniquingKeysWith: { first, _ in first })
        do {
            let change = try BarWeightCorrection.add(weights, logs: logs, entries: entries)
            guard PersistenceReporter.save(modelContext, operation: "barbell weight correction") else {
                // Put the numbers back by hand: rollback alone may not refresh what is on screen.
                try? BarWeightCorrection.undo(change)
                modelContext.rollback()
                message = "Couldn't save, so nothing was changed."
                return
            }
            lastChange = change
            picked = []
            DataBackupManager.shared.writeAutomaticBackup(using: modelContext)
            TFHaptics.impact(.medium)
            message = "Done. Check the numbers below. From now on, log these with the bar included."
        } catch {
            message = "One of these logs couldn't be read, so nothing was changed."
        }
    }

    private func undo() {
        guard let change = lastChange else { return }
        do {
            try BarWeightCorrection.undo(change)
        } catch {
            message = "Something was logged since, so this can't be undone here."
            return
        }
        guard PersistenceReporter.save(modelContext, operation: "undoing the barbell weight correction") else {
            lastChange = nil
            modelContext.rollback()
            message = "Couldn't save the undo. Close the app, open it again and check these exercises."
            return
        }
        lastChange = nil
        DataBackupManager.shared.writeAutomaticBackup(using: modelContext)
        message = "Back to the weights you logged."
    }
}
