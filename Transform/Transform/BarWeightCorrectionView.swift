import SwiftUI
import SwiftData

/// Settings > Barbell Weights: a one-time correction for barbell lifts logged as plates only.
/// The arithmetic lives in `BarWeightCorrection`; this screen only picks lifts and saves.
struct BarWeightCorrectionView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var logs: [ExercisePerformanceLog]
    @Query private var entries: [ExerciseWeightEntry]
    @State private var picked: [String: Bool] = [:]
    @State private var bars: [String: String] = [:]
    @State private var showConfirm = false
    @State private var message: String?

    private var lifts: [BarWeightCorrection.Lift] { BarWeightCorrection.lifts(logs: logs, entries: entries) }

    private func isPicked(_ lift: BarWeightCorrection.Lift) -> Bool {
        picked[lift.key] ?? BarWeightCorrection.usualBar(for: lift.name).isStandard
    }

    private func bar(_ lift: BarWeightCorrection.Lift) -> Double? {
        guard let text = bars[lift.key] else { return BarWeightCorrection.usualBar(for: lift.name).lbs }
        guard let value = Double(text.replacingOccurrences(of: ",", with: ".")), (1...100).contains(value) else { return nil }
        return value
    }

    var body: some View {
        let all = lifts
        let waiting = all.filter { $0.state == .platesOnly }
        let chosen = waiting.filter { isPicked($0) && bar($0) != nil }
        Form {
            Section {
                Text("Transform reads barbell weights as the total, bar included. If you logged only the plates, switch on those lifts and add the bar once. From then on, log the total.")
                    .font(.subheadline)
            }
            if all.isEmpty {
                Text("No barbell exercises logged yet.")
            }
            if !waiting.isEmpty {
                Section("Logged as plates only") {
                    ForEach(waiting) { lift in row(lift) }
                }
                Section {
                    Button("Add the bar to \(chosen.count) \(chosen.count == 1 ? "exercise" : "exercises")") { showConfirm = true }
                        .disabled(chosen.isEmpty)
                } footer: {
                    Text("Changes every past set of the exercises you switched on. A backup is saved first, and you can undo it here until you log that exercise again.")
                }
            }
            let done = all.filter { $0.state != .platesOnly }
            if !done.isEmpty {
                Section("Bar added") {
                    ForEach(done) { lift in doneRow(lift) }
                }
            }
        }
        .navigationTitle("Barbell Weights")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Add the bar to your past logs?", isPresented: $showConfirm, titleVisibility: .visible) {
            Button("Add Bar Weight") { apply(chosen) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only do this for exercises where you never counted the bar.")
        }
        .alert("Barbell Weights", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private func row(_ lift: BarWeightCorrection.Lift) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(lift.name, isOn: Binding(get: { isPicked(lift) }, set: { picked[lift.key] = $0 }))
            HStack {
                Text("Bar")
                TextField("45", text: Binding(
                    get: { bars[lift.key] ?? formatWeight(BarWeightCorrection.usualBar(for: lift.name).lbs) },
                    set: { bars[lift.key] = $0 }
                ))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 60)
                Text("lb")
                Spacer()
                if let bar = bar(lift) {
                    Text("\(formatWeight(lift.lastWeightLbs)) → \(formatWeight(lift.lastWeightLbs + bar)) lb")
                } else {
                    Text("Enter 1 to 100").foregroundStyle(TFColor.danger)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func doneRow(_ lift: BarWeightCorrection.Lift) -> some View {
        switch lift.state {
        case .platesOnly:
            EmptyView()
        case .corrected(let barLbs):
            HStack {
                VStack(alignment: .leading) {
                    Text(lift.name)
                    Text("\(formatWeight(barLbs)) lb added. Last: \(formatWeight(lift.lastWeightLbs)) lb")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Undo") { undo(lift) }.buttonStyle(.borderless)
            }
        case .settled(let barLbs):
            VStack(alignment: .leading) {
                Text(lift.name)
                Text("\(formatWeight(barLbs)) lb added to older sessions.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func apply(_ chosen: [BarWeightCorrection.Lift]) {
        DataBackupManager.shared.writeAutomaticBackup(using: modelContext)
        change(success: "Done. From now on, log these with the bar included.") {
            for lift in chosen {
                guard let bar = bar(lift) else { continue }
                try BarWeightCorrection.add(bar, toLift: lift.key, logs: logs, entries: entries)
            }
        }
    }

    private func undo(_ lift: BarWeightCorrection.Lift) {
        change(success: "\(lift.name) is back to the weights you logged.") {
            try BarWeightCorrection.undo(lift: lift.key, logs: logs, entries: entries)
        }
    }

    private func change(success: String, _ work: () throws -> Void) {
        do {
            try work()
        } catch {
            modelContext.rollback()
            message = "One of these logs couldn't be read, so nothing was changed."
            return
        }
        guard PersistenceReporter.save(modelContext, operation: "barbell weight correction") else {
            modelContext.rollback()
            message = "Couldn't save, so nothing was changed."
            return
        }
        DataBackupManager.shared.writeAutomaticBackup(using: modelContext)
        TFHaptics.impact(.medium)
        message = success
    }
}
