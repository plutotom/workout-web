import GrayedCore
import SwiftUI

struct PlateCalculatorView: View {
    let unit: WeightUnit
    let barHundredths: Int64
    let barLabel: String
    let onApply: ((Weight) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var editingBar = false
    @State private var customBar = ""
    @State private var first = ""
    @State private var second = ""
    @State private var operation = "+"
    @State private var session: PlateSessionState

    init(
        unit: WeightUnit,
        barHundredths: Int64,
        barLabel: String,
        startingHundredths: Int64,
        onApply: ((Weight) -> Void)? = nil
    ) {
        self.unit = unit
        self.barHundredths = barHundredths
        self.barLabel = barLabel
        self.onApply = onApply
        _session = State(
            initialValue: PlateComposition.createSession(
                targetHundredths: startingHundredths,
                unit: unit,
                barWeightHundredths: barHundredths
            )
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                if onApply == nil {
                    Section("Quick math") {
                        TextField("Starting weight", text: $first).keyboardType(.decimalPad)
                        Picker("Operation", selection: $operation) {
                            ForEach(["+", "−", "×", "÷"], id: \.self) { Text($0) }
                        }
                        .pickerStyle(.segmented)
                        TextField("Second number", text: $second).keyboardType(.decimalPad)
                        LabeledContent("Total", value: total)
                    }
                }
                Section {
                    Picker("Mode", selection: modeBinding) {
                        Text("Find plates").tag(PlateCalculatorMode.toPlates)
                        Text("Find total").tag(PlateCalculatorMode.toWeight)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    barPicker
                }
                if session.mode == .toPlates {
                    targetSection
                } else {
                    plateSteppers
                }
                Section("Result") {
                    result
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .liftForm()
            .navigationTitle(onApply == nil ? "Weight Calculator" : "Plate Calculator")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if onApply != nil {
                    ActionBar {
                        PrimaryAction(applicableWeight.map { "Use \($0.formattedWithUnit)" } ?? "Use Weight", action: apply)
                            .disabled(applicableWeight == nil)
                    }
                }
            }
        }
    }

    private var barPicker: some View {
        let presets = StandardPlates.barPresetsHundredths(for: unit)
        let current = Weight(hundredths: session.barHundredths, unit: unit)
        let custom = !presets.contains(session.barHundredths)
        return VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Bar weight (\(unit.rawValue))") {
                Text(session.barHundredths == 0 ? "No bar" :
                     session.barHundredths == barHundredths ? barLabel : current.formattedWithUnit)
                    .font(.subheadline)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 4) {
                ForEach(presets, id: \.self) { value in
                    barPill(Weight(hundredths: value, unit: unit).formattedValue,
                            selected: session.barHundredths == value) {
                        session = PlateComposition.changingBar(in: session, to: value)
                    }
                    .accessibilityLabel(value == 0 ? "No bar" : Weight(hundredths: value, unit: unit).formattedWithUnit)
                }
                barPill("+", selected: custom) {
                    customBar = custom ? WeightInput.text(for: current) : ""
                    editingBar = true
                }
                .accessibilityLabel("Custom bar weight")
            }
        }
        .padding(.vertical, 4)
        .alert("Custom bar weight (\(unit.rawValue))", isPresented: $editingBar) {
            TextField("Weight", text: $customBar).keyboardType(.decimalPad)
            Button("Cancel", role: .cancel) {}
            Button("Use Weight") {
                if let value = WeightInput.hundredths(from: customBar) {
                    session = PlateComposition.changingBar(in: session, to: value)
                }
            }
            .disabled(WeightInput.hundredths(from: customBar) == nil)
        }
    }

    private func barPill(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(selected ? LiftStyle.paper : LiftStyle.ink)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(selected ? LiftStyle.tint : LiftStyle.field, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var total: String {
        guard let a = WeightInput.hundredths(from: first), let b = WeightInput.hundredths(from: second)
        else { return "–" }
        let result: Decimal
        switch operation {
        case "−": result = Decimal(a - b) / 100
        case "×": result = Decimal(a * b) / 10000
        case "÷":
            guard b != 0 else { return "Can’t divide by zero" }
            result = Decimal(a) / Decimal(b)
        default: result = Decimal(a + b) / 100
        }
        return result.formatted(.number.precision(.fractionLength(0...2))) + " " + unit.rawValue
    }

    private var targetSection: some View {
        Section("Total with bar (\(unit.rawValue))") {
            TextField("Target weight", text: targetBinding)
                .keyboardType(.decimalPad)
                .frame(minHeight: 44)
            if let solved, solved.feasible {
                ForEach(solved.perSide, id: \.plateHundredths) { plate in
                    Text("\(plate.count) × \(Weight(hundredths: plate.plateHundredths, unit: unit).formattedWithUnit) per side")
                }
                if solved.perSide.isEmpty {
                    Text(session.barHundredths == 0 ? "No plates" : "Empty bar")
                }
            }
        }
    }

    private var plateSteppers: some View {
        Section("Per side") {
            ForEach(plates, id: \.self) { plate in
                Stepper(value: countBinding(plate), in: 0...20) {
                    Text("\(Weight(hundredths: plate, unit: unit).formattedWithUnit) × \(session.counts[plate] ?? 0)")
                        .frame(minHeight: 44, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private var result: some View {
        if session.mode == .toWeight {
            Text(Weight(hundredths: PlateComposition.sessionTotalHundredths(session), unit: unit).formattedWithUnit)
        } else if let solved {
            if !solved.feasible {
                Text("Below the bar. Nothing to load.")
            } else if solved.exact {
                Text(Weight(hundredths: solved.loadedTotalHundredths, unit: unit).formattedWithUnit)
            } else {
                Text("Loads \(Weight(hundredths: solved.loadedTotalHundredths, unit: unit).formattedWithUnit). \(Weight(hundredths: solved.remainderHundredths, unit: unit).formattedWithUnit) short.")
            }
        } else {
            Text("Enter a total weight to see the plates per side.")
        }
    }

    private var plates: [Int64] {
        StandardPlates.config(for: unit).platesHundredths
    }

    private var config: PlateConfig {
        PlateComposition.sessionConfig(
            barHundredths: session.barHundredths,
            countBar: session.countBar,
            platesHundredths: plates
        )
    }

    private var targetHundredths: Int64? {
        let separator = Locale.current.decimalSeparator ?? "."
        let normalized = session.draft.replacingOccurrences(of: separator, with: ".")
        return WeightInput.hundredths(from: normalized, locale: Locale(identifier: "en_US_POSIX"))
    }

    private var solved: WeightToPlates? {
        guard let targetHundredths else { return nil }
        return PlateCalculator.solveWeightToPlates(targetHundredths: targetHundredths, config: config)
    }

    private var modeBinding: Binding<PlateCalculatorMode> {
        Binding(
            get: { session.mode },
            set: { session = PlateComposition.reduce(session, action: .setMode($0)) }
        )
    }

    private var targetBinding: Binding<String> {
        Binding(
            get: { session.draft.replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".") },
            set: { newValue in
                let separator = Locale.current.decimalSeparator ?? "."
                let normalized = newValue.replacingOccurrences(of: separator, with: ".")
                session = PlateComposition.reduce(session, action: .setTargetDraft(normalized))
            }
        )
    }

    private func countBinding(_ plate: Int64) -> Binding<Int> {
        Binding(
            get: { session.counts[plate] ?? 0 },
            set: { newValue in
                let current = session.counts[plate] ?? 0
                let delta = newValue - current
                guard delta != 0 else { return }
                session = PlateComposition.reduce(
                    session,
                    action: .changeCount(plateHundredths: plate, delta: delta)
                )
            }
        )
    }

    private var applicableWeight: Weight? {
        let hundredths: Int64
        if session.mode == .toWeight {
            hundredths = PlateComposition.sessionTotalHundredths(session)
        } else if let solved, solved.feasible {
            hundredths = solved.loadedTotalHundredths
        } else {
            return nil
        }
        return Weight(hundredths: hundredths, unit: unit)
    }

    private func apply() {
        guard let applicableWeight else { return }
        onApply?(applicableWeight)
        dismiss()
    }
}
