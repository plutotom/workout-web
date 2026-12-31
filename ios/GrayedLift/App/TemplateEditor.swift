import Foundation
import GrayedCore
import GrayedStore
import SwiftUI

struct TemplateEditor: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    private enum Field: Hashable {
        case name
        case weight(String, Int)
        case reps(String, Int)
        case note(String)
    }
    @FocusState private var focus: Field?
    @State private var name: String
    @State private var exercises: [ExerciseDraft]
    @State private var trackingChanges: [String: TrackingMode] = [:]
    @State private var showPicker = false
    @State private var deletingTemplate: Template?
    @State private var saveError: String?

    private let template: Template

    init(initial: TemplateAggregate? = nil, workout: WorkoutAggregate? = nil) {
        template = initial?.template ?? Template(
            id: UUID().uuidString,
            ownerId: AppContainer.localOwnerId,
            name: "",
            createdAt: 0,
            updatedAt: 0
        )
        _name = State(initialValue: initial?.template.name ?? "")

        if let initial {
            _exercises = State(initialValue: initial.exercises
                .filter { $0.deletedAt == nil }
                .sorted { $0.position < $1.position }
                .map { ExerciseDraft(
                    id: $0.id,
                    exerciseId: $0.exerciseId,
                    mode: $0.mode, targets: $0.resolvedTargets,
                    machineByPlace: $0.machineByPlace ?? [:],
                    stickyNote: $0.stickyNote ?? "",
                    createdAt: $0.createdAt
                ) })
        } else if let workout, workout.workout.status == .completed, workout.workout.deletedAt == nil {
            _exercises = State(initialValue: workout.exercises
                .filter { $0.exercise.deletedAt == nil }
                .sorted { $0.exercise.position < $1.exercise.position }
                .map { entry in
                    let sets = entry.sets.filter { $0.deletedAt == nil && $0.isCompleted }
                    let targets = sets.sorted { $0.position < $1.position }.prefix(100)
                        .map { $0.target }
                    var preferences: [String: String] = [:]
                    if let gym = workout.workout.placeId, let machine = entry.exercise.machineId {
                        preferences[gym] = machine
                    }
                    return ExerciseDraft(exerciseId: entry.exercise.exerciseId,
                                         mode: entry.exercise.mode, targets: targets.isEmpty ? [SetTarget()] : targets,
                                         machineByPlace: preferences)
                })
        } else {
            _exercises = State(initialValue: [])
        }
        isEditing = initial != nil
    }

    private let isEditing: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section("Template") {
                    TextField("Template name", text: $name)
                        .focused($focus, equals: .name)
                        .frame(minHeight: 44)
                        .textInputAutocapitalization(.words)
                }
                Section {
                    Button("Add Exercise", systemImage: "plus") {
                        focus = nil
                        showPicker = true
                    }
                    .frame(minHeight: 44)
                } footer: {
                    Text("Weight and targets are optional. Adding a set copies the last set.")
                }
                Section("Exercises") {
                    ForEach($exercises) { $exercise in
                        exerciseFields($exercise)
                    }
                    .onMove { exercises.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { exercises.remove(atOffsets: $0) }
                }
            }
            .onAppear { if !isEditing && name.isEmpty && exercises.isEmpty { focus = .name } }
            .scrollDismissesKeyboard(.interactively)
            .liftForm()
            .navigationTitle(isEditing ? "Edit Template" : "New Template")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    if case let .weight(id, number) = focus {
                        Button("Next") { focus = .reps(id, number) }
                    }
                    Spacer()
                    Button("Done") { focus = nil }
                }
                if isEditing {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("Template options", systemImage: "ellipsis") {
                            Button("Delete Template", systemImage: "trash", role: .destructive) {
                                focus = nil
                                deletingTemplate = template
                            }
                        }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    EditButton()
                        .disabled(exercises.isEmpty)
                }
            }
            .safeAreaInset(edge: .bottom) {
                ActionBar { PrimaryAction("Save Template", action: save) }
            }
            .sheet(isPresented: $showPicker) {
                ExercisePickerView { exercise in
                    exercises.append(ExerciseDraft(exerciseId: exercise.id, mode: trackingChanges[exercise.id] ?? container.settings.mode(for: exercise.id)))
                }
            }
            .modifier(TemplateDeletion(selection: $deletingTemplate) { dismiss() })
            .alert("Couldn’t save the template", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
        }
    }

    private func exerciseFields(_ exercise: Binding<ExerciseDraft>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label(container.name(for: exercise.wrappedValue.exerciseId), systemImage: "dumbbell.fill")
                    .font(.headline)
                    .foregroundStyle(LiftStyle.ink)
                    .padding(.vertical, 8)
                Spacer()
                Menu {
                    TrackingMenu(mode: exercise.wrappedValue.mode) { mode in
                        guard mode != exercise.wrappedValue.mode else { return }
                        focus = nil
                        exercise.wrappedValue.mode = mode
                        for i in exercise.wrappedValue.targets.indices {
                            exercise.wrappedValue.targets[i].reps = ""
                        }
                        trackingChanges[exercise.wrappedValue.exerciseId] = mode
                    }
                    if !container.places.isEmpty { machineDefaults(exercise) }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Options for \(container.name(for: exercise.wrappedValue.exerciseId))")
            }
            ForEach(container.places) { gym in
                if let id = exercise.wrappedValue.machineByPlace[gym.id],
                   let machine = container.machines(for: exercise.wrappedValue.exerciseId, at: gym.id)
                    .first(where: { $0.id == id }) {
                    Menu {
                        machineChoices(exercise, gym: gym)
                    } label: {
                        Label("\(gym.name) · \(machine.name)", systemImage: "chevron.up.chevron.down")
                            .font(.subheadline)
                            .frame(minHeight: 44)
                    }
                }
            }

            Stepper(value: Binding(
                get: { exercise.wrappedValue.targets.count },
                set: { count in
                    var targets = exercise.wrappedValue.targets
                    if count > targets.count {
                        targets.append(targets.last ?? SetDraft())
                    } else if count < targets.count {
                        targets.removeLast()
                    }
                    exercise.wrappedValue.targets = targets
                }
            ), in: 1...100) {
                Text("Sets (\(exercise.wrappedValue.targets.count))")
            }
            .frame(minHeight: 44)

            Text(exercise.wrappedValue.mode == .time ? "Weight × time (sec)" : "Weight × reps")
                .font(.caption.weight(.semibold)).foregroundStyle(LiftStyle.muted)
            ForEach(exercise.wrappedValue.targets.indices, id: \.self) { index in
                targetFields(exercise.targets[index], mode: exercise.wrappedValue.mode, id: exercise.wrappedValue.id, number: index + 1)
            }

            TextField("Sticky Note", text: exercise.stickyNote, axis: .vertical)
                .focused($focus, equals: .note(exercise.wrappedValue.id))
                .lineLimit(1...3)
                .frame(minHeight: 44)
        }
    }

    @ViewBuilder
    private func machineDefaults(_ exercise: Binding<ExerciseDraft>) -> some View {
        Section("Machine defaults by gym") {
            ForEach(container.places) { gym in
                Menu(gym.name) { machineChoices(exercise, gym: gym) }
            }
        }
    }

    @ViewBuilder
    private func machineChoices(_ exercise: Binding<ExerciseDraft>, gym: Place) -> some View {
        let choices = container.machines(for: exercise.wrappedValue.exerciseId, at: gym.id)
        let selected = exercise.wrappedValue.machineByPlace[gym.id]
        ForEach(choices) { machine in
            Button {
                exercise.wrappedValue.machineByPlace[gym.id] = machine.id
            } label: {
                if machine.id == selected { Label(machine.name, systemImage: "checkmark") }
                else { Text(machine.name) }
            }
        }
        if choices.isEmpty { Text("Add or link a machine during a workout.") }
        if selected != nil {
            Button("Clear Default", systemImage: "xmark.circle") {
                exercise.wrappedValue.machineByPlace[gym.id] = nil
            }
        }
    }

    private func targetFields(_ target: Binding<SetDraft>, mode: TrackingMode, id: String, number: Int) -> some View {
        AdaptiveRow {
            Text("Set \(number)").monospacedDigit().foregroundStyle(.secondary)
                .frame(minWidth: 24)
            TextField("Weight", text: target.weight)
                .frame(minHeight: 44)
                .focused($focus, equals: .weight(id, number))
                .keyboardType(.decimalPad)
                .accessibilityLabel("Set \(number) weight")
            Picker("Set \(number) unit", selection: Binding(
                get: { target.wrappedValue.unit ?? container.settings.defaultUnit },
                set: { target.wrappedValue.unit = $0 }
            )) {
                ForEach(WeightUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(minWidth: 44, minHeight: 44)
            TextField(mode == .time ? "Sec" : "Reps", text: target.reps)
                .frame(minHeight: 44)
                .focused($focus, equals: .reps(id, number))
                .keyboardType(.numberPad)
                .accessibilityLabel("Set \(number) \(mode.label)")
        }
        .textFieldStyle(.roundedBorder)
        .frame(minHeight: 48)
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            saveError = "Enter a template name."
            return
        }
        guard !exercises.isEmpty else {
            saveError = "Add at least one exercise."
            return
        }

        let now = GrayedStore.nowMilliseconds()
        var savedTemplate = template
        savedTemplate.ownerId = container.ownerId
        savedTemplate.name = trimmedName
        savedTemplate.updatedAt = now
        if !isEditing { savedTemplate.createdAt = now }

        var savedExercises: [TemplateExercise] = []
        for (position, exercise) in exercises.enumerated() {
            guard (1...100).contains(exercise.targets.count) else {
                saveError = "\(container.name(for: exercise.exerciseId)) needs 1 to 100 sets."
                return
            }
            var targets: [SetTarget] = []
            for (index, draft) in exercise.targets.enumerated() {
                let repsText = draft.reps.trimmingCharacters(in: .whitespacesAndNewlines)
                let reps = Int(repsText)
                let weightText = draft.weight.trimmingCharacters(in: .whitespacesAndNewlines)
                let hundredths = WeightInput.hundredths(from: weightText)
                guard repsText.isEmpty || exercise.mode.range.contains(reps ?? 0),
                      weightText.isEmpty || hundredths != nil else {
                    saveError = "\(container.name(for: exercise.exerciseId)), set \(index + 1) needs a valid weight and \(exercise.mode.requirement). You can leave either field blank."
                    return
                }
                let weight = hundredths.map { Weight(hundredths: $0, unit: draft.unit ?? container.settings.defaultUnit) }
                targets.append(SetTarget(reps: exercise.mode == .reps ? reps : nil,
                                         durationSeconds: exercise.mode == .time ? reps : nil, weight: weight))
            }
            let note = exercise.stickyNote
            var row = TemplateExercise(
                id: exercise.id,
                ownerId: savedTemplate.ownerId,
                templateId: savedTemplate.id,
                position: position,
                exerciseId: exercise.exerciseId,
                setCount: targets.count,
                machineByPlace: exercise.machineByPlace.isEmpty ? nil : exercise.machineByPlace,
                stickyNote: note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : note,
                trackingMode: exercise.mode, createdAt: exercise.createdAt ?? now,
                updatedAt: now
            )
            row.replaceTargets(targets)
            savedExercises.append(row)
        }

        do {
            try container.saveTemplate(TemplateAggregate(template: savedTemplate, exercises: savedExercises), trackingChanges: trackingChanges)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private struct ExerciseDraft: Identifiable {
        let id: String
        let exerciseId: String
        let createdAt: Int64?
        var machineByPlace: [String: String]
        var mode: TrackingMode
        var targets: [SetDraft]
        var stickyNote: String

        init(
            id: String = UUID().uuidString,
            exerciseId: String,
            mode: TrackingMode,
            targets: [SetTarget] = Array(repeating: SetTarget(), count: 3),
            machineByPlace: [String: String] = [:],
            stickyNote: String = "",
            createdAt: Int64? = nil
        ) {
            self.id = id
            self.exerciseId = exerciseId
            self.createdAt = createdAt
            self.machineByPlace = machineByPlace
            self.mode = mode
            self.targets = targets.map(SetDraft.init)
            self.stickyNote = stickyNote
        }
    }
}

struct TemplateDeletion: ViewModifier {
    @Environment(AppContainer.self) private var container
    @Binding var selection: Template?
    var onDelete: () -> Void = {}
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .alert("Delete template?", isPresented: Binding(
                get: { selection != nil }, set: { if !$0 { selection = nil } }
            ), presenting: selection) { template in
                Button("Delete Template", role: .destructive) {
                    do {
                        try container.deleteTemplate(template)
                        onDelete()
                    } catch {
                        failure = error.localizedDescription
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { template in
                Text("“\(template.name)” will be removed from Templates. Your workouts will be kept.")
            }
            .alert("Couldn’t delete template", isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }
}
