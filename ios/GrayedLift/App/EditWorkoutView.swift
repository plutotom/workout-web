import GrayedCore
import GrayedStore
import SwiftUI

struct EditWorkoutView: View {
    let workoutId: String

    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var draft: WorkoutAggregate?
    @State private var selectedExerciseId: String?
    @State private var editingSet: WorkoutSet?
    @State private var plates: StoredPlateComposition?
    @State private var weightText = ""
    @State private var repsText = ""
    @State private var switching = DraftSwitch()
    @State private var pickedExercise: CatalogExercise?
    @State private var showPicker = false
    @State private var showPlates = false
    @State private var askDraft = false
    @State private var actionError: String?
    @FocusState private var focus: SetField?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let draft {
                        ForEach(draft.exercises, id: \.exercise.id) { section in
                            sectionView(section)
                                .padding(16)
                                .liftCard()
                        }
                        Button {
                            showPicker = true
                        } label: {
                            Label("Add Exercise", systemImage: "plus")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                            .buttonStyle(.bordered)
                    }
                }
                .padding()
            }
            .background(LiftStyle.canvas)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: focus) { _, newValue in
                guard let newValue else { return }
                withAnimation { proxy.scrollTo(newValue, anchor: .center) }
            }
        }
        .navigationTitle("Edit Workout")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            ActionBar { PrimaryAction("Save Changes", action: attemptSave) }
        }
        .confirmDraftSwitch($switching)
        .sheet(isPresented: $showPicker, onDismiss: {
            guard let exercise = pickedExercise else { return }
            pickedExercise = nil
            switching.request(hasDraft: hasDraft) { add(exercise) }
        }) {
            ExercisePickerView { pickedExercise = $0 }
        }
        .sheet(isPresented: $showPlates) {
            plateSheet
        }
        .sheet(item: $editingSet) { set in
            SetCorrection(set: set) { corrected in
                guard let i = draft?.exercises.firstIndex(where: { $0.exercise.id == set.workoutExerciseId }),
                      let j = draft?.exercises[i].sets.firstIndex(where: { $0.id == set.id }) else { return }
                draft?.exercises[i].sets[j] = corrected
            }
        }
        .alert("Log this set first?", isPresented: $askDraft) {
            Button("Log set") {
                if let selectedExerciseId { logSet(into: selectedExerciseId) }
                if !hasDraft { save() }
            }
            Button("Discard draft", role: .destructive) {
                clearDraft()
                save()
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Couldn’t save the workout", isPresented: errorPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .onAppear {
            if draft == nil {
                draft = container.workout(id: workoutId)
                selectedExerciseId = draft?.exercises.last?.exercise.id
            }
        }
    }

    @ViewBuilder
    private func sectionView(_ section: WorkoutExerciseAggregate) -> some View {
        let selected = selectedExerciseId == section.exercise.id
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(container.name(for: section.exercise.exerciseId))
                    .font(.headline)
                Spacer()
                if section.sets.isEmpty {
                    Button("Remove", role: .destructive) {
                        switching.request(hasDraft: selected && hasDraft) { removeExercise(section.exercise.id) }
                    }
                    .frame(minHeight: 44)
                    .font(.subheadline)
                }
            }
            ForEach(section.sets) { set in
                HStack {
                    Button {
                        editingSet = set
                    } label: {
                        Label(WorkoutFormat.setLine(set), systemImage: "pencil")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityHint("Edit set")
                    Button("Delete", role: .destructive) { removeSet(set.id) }
                        .font(.subheadline)
                }
                .frame(minHeight: 44)
            }
            if selected {
                SetEditor(
                    mode: section.exercise.mode,
                    loadType: WorkoutFormat.loadType(for: section.exercise.exerciseId),
                    unit: container.settings.defaultUnit,
                    showsPlates: WorkoutFormat.loadType(for: section.exercise.exerciseId) != .bodyweight,
                    weightText: Binding(get: { weightText }, set: { weightText = $0; plates = nil }),
                    repsText: $repsText,
                    focus: $focus,
                    onLog: { logSet(into: section.exercise.id) },
                    onPlates: { showPlates = true }
                )
            } else {
                Button("Log Set", systemImage: "plus.circle") {
                    switching.request(hasDraft: hasDraft) {
                        selectedExerciseId = section.exercise.id
                        clearDraft()
                        focus = WorkoutFormat.loadType(for: section.exercise.exerciseId) == .bodyweight ? .reps : .weight
                    }
                }
                .frame(minHeight: 44)
            }
        }
    }

    @ViewBuilder
    private var plateSheet: some View {
        let unit = container.settings.defaultUnit
        let bar = container.calculatorBar(for: unit)
        PlateCalculatorView(
            unit: unit,
            barHundredths: bar.hundredths,
            barLabel: bar.label,
            startingHundredths: WeightInput.hundredths(from: weightText) ?? 0,
            stored: plates,
            onApply: { weight, selected in
                plates = selected
                weightText = WeightInput.text(for: weight)
            }
        )
    }

    private var hasDraft: Bool {
        !weightText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !repsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })
    }

    private func add(_ exercise: CatalogExercise) {
        guard var draft else { return }
        let now = GrayedStore.nowMilliseconds()
        let row = WorkoutExercise(
            id: UUID().uuidString,
            ownerId: container.ownerId,
            workoutId: workoutId,
            position: draft.exercises.count,
            exerciseId: exercise.id,
            trackingMode: container.settings.mode(for: exercise.id), createdAt: now,
            updatedAt: now
        )
        draft.exercises.append(WorkoutExerciseAggregate(exercise: row, sets: []))
        selectedExerciseId = row.id
        clearDraft()
        focus = exercise.loadType == .bodyweight ? .reps : .weight
        self.draft = draft
    }

    private func logSet(into workoutExerciseId: String) {
        guard var draft, let index = draft.exercises.firstIndex(where: { $0.exercise.id == workoutExerciseId }) else { return }
        let mode = draft.exercises[index].exercise.mode
        guard let parsed = parsedSet(mode: mode, exerciseId: draft.exercises[index].exercise.exerciseId) else {
            actionError = WorkoutCommandError.invalidSet.localizedDescription
            return
        }
        let now = GrayedStore.nowMilliseconds()
        let set = WorkoutSet(
            id: UUID().uuidString,
            ownerId: container.ownerId,
            workoutExerciseId: workoutExerciseId,
            position: draft.exercises[index].sets.count,
            weight: parsed.weight,
            reps: mode == .reps ? parsed.reps : nil,
            plates: plates,
            completedAt: now,
            durationSeconds: mode == .time ? parsed.reps : nil,
            createdAt: now,
            updatedAt: now
        )
        draft.exercises[index].sets.append(set)
        self.draft = draft
        clearDraft()
    }

    private func parsedSet(mode: TrackingMode, exerciseId: String) -> (weight: Weight, reps: Int)? {
        let loadType = WorkoutFormat.loadType(for: exerciseId)
        let unit = container.settings.defaultUnit
        let trimmedWeight = weightText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hundredths: Int64?
        if (loadType == .bodyweight || mode == .time) && trimmedWeight.isEmpty {
            hundredths = 0
        } else {
            hundredths = WeightInput.hundredths(from: weightText)
        }
        guard let hundredths, let reps = Int(repsText.trimmingCharacters(in: .whitespacesAndNewlines)), mode.range.contains(reps) else {
            return nil
        }
        return (Weight(hundredths: hundredths, unit: unit), reps)
    }

    private func removeSet(_ setId: String) {
        guard var draft else { return }
        for index in draft.exercises.indices {
            draft.exercises[index].sets.removeAll { $0.id == setId }
            for setIndex in draft.exercises[index].sets.indices {
                draft.exercises[index].sets[setIndex].position = setIndex
            }
        }
        self.draft = draft
    }

    private func removeExercise(_ workoutExerciseId: String) {
        guard var draft else { return }
        draft.exercises.removeAll { $0.exercise.id == workoutExerciseId && $0.sets.isEmpty }
        if selectedExerciseId == workoutExerciseId {
            clearDraft()
            selectedExerciseId = draft.exercises.last?.exercise.id
        }
        self.draft = draft
    }

    private func attemptSave() {
        if hasDraft {
            askDraft = true
        } else {
            save()
        }
    }

    private func save() {
        guard let draft else { return }
        do {
            _ = try container.saveFinishedWorkout(draft)
            dismiss()
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func clearDraft() {
        plates = nil
        weightText = ""
        repsText = ""
    }
}

struct SetCorrection: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var field: SetField?
    @Environment(AppContainer.self) private var container
    @State private var plates: StoredPlateComposition?
    @State private var showPlates = false
    @State private var unit: WeightUnit
    @State private var weight: String
    @State private var reps: String
    let set: WorkoutSet
    let apply: (WorkoutSet) -> Void

    init(set: WorkoutSet, apply: @escaping (WorkoutSet) -> Void) {
        self.set = set
        self.apply = apply
        _unit = State(initialValue: set.weight.unit)
        _plates = State(initialValue: set.plates)
        _weight = State(initialValue: WeightInput.text(for: set.weight))
        _reps = State(initialValue: String(set.measurement))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Weight") {
                    Picker("Unit", selection: Binding(get: { unit }, set: { value in
                        if unit != value { plates = nil }
                        unit = value
                    })) {
                        ForEach(WeightUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    WorkoutNumberField(text: Binding(get: { weight }, set: { weight = $0; plates = nil }), active: field == .weight)
                        .focused($field, equals: .weight)
                        .keyboardType(.decimalPad)
                        .accessibilityLabel("Weight in \(unit.rawValue)")
                }
                Section {
                    Button(plates?.breakdown ?? "Plate Calculator") { showPlates = true }
                }
                .sheet(isPresented: $showPlates) {
                    let bar = container.calculatorBar(for: unit)
                    PlateCalculatorView(unit: unit, barHundredths: bar.hundredths, barLabel: bar.label,
                        startingHundredths: WeightInput.hundredths(from: weight) ?? 0, stored: plates) { value, setup in
                            weight = WeightInput.text(for: value)
                            plates = setup
                        }
                }
                Section(mode.label) {
                    WorkoutNumberField(text: $reps, active: field == .reps)
                        .focused($field, equals: .reps)
                        .keyboardType(.numberPad)
                        .accessibilityLabel(mode.label)
                }
                if corrected == nil {
                    Text("Enter a weight and \(mode.requirement).").foregroundStyle(.secondary)
                }
            }
            .liftForm()
            .navigationTitle("Edit Set \(set.position + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                ActionBar {
                    PrimaryAction("Apply Changes") {
                        guard let corrected else { return }
                        apply(corrected)
                        dismiss()
                    }
                    .disabled(corrected == nil)
                }
            }
        }
    }

    private var mode: TrackingMode { self.set.durationSeconds == nil ? .reps : .time }

    private var corrected: WorkoutSet? {
        guard let value = mode == .time && weight.isEmpty ? 0 : WeightInput.hundredths(from: weight),
              let count = Int(reps), mode.range.contains(count) else { return nil }
        var result = set
        result.weight = Weight(hundredths: value, unit: unit)
        result.plates = plates
        if mode == .time { result.durationSeconds = count } else { result.reps = count }
        result.updatedAt = GrayedStore.nowMilliseconds()
        return result
    }
}
