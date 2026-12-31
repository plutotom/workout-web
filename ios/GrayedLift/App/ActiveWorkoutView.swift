import GrayedCore
import GrayedStore
import SwiftUI
import Combine

struct ActiveWorkoutView: View {
    let workoutId: String
    let onFinished: (String) -> Void
    let onLeft: () -> Void

    @Environment(AppContainer.self) private var container
    @State private var workout: WorkoutAggregate?
    @State private var removingExercise: WorkoutExercise?
    @State private var machineExercise: WorkoutExercise?
    @State private var noteExercise: WorkoutExercise?
    @State private var noteText = ""
    @State private var pickedExercise: CatalogExercise?
    @State private var showPicker = false
    @State private var collapsed = false
    @State private var folds: WorkoutFolds?
    @State private var replacing: WorkoutExercise?
    @State private var keyboardVisible = false
    @State private var calculator = false
    @State private var askDraft = false
    @State private var askEmpty = false
    @State private var deletingSet: WorkoutSet?
    @State private var confirmDiscard = false
    @State private var actionError: String?
    private struct Entry: Hashable {
        let id: String
        let field: SetField
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var correcting: WorkoutSet?
    @State private var plateSet: WorkoutSet?
    @FocusState private var focus: Entry?

    private let accent = LiftStyle.accent

    var body: some View {
        ScrollViewReader { proxy in
            List {
                if let workout {
                    Section {
                        Button {
                            focus = nil
                            withAnimation { collapsed.toggle() }
                        } label: {
                            HStack {
                                disclosure(collapsed)
                                sessionHeader(workout)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
                        if !collapsed { gymPicker(workout).font(.subheadline) }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    if !collapsed {
                        if workout.exercises.isEmpty {
                            ContentUnavailableView("Your first exercise", systemImage: "dumbbell",
                                description: Text("Add an exercise, enter your numbers, then tap Log."))
                        }
                        ForEach(workout.exercises, id: \.exercise.id) { section in
                            exerciseSection(section)
                        }
                        Button {
                            focus = nil
                            showPicker = true
                        } label: {
                            Label("Add Exercise", systemImage: "plus.circle.fill")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(.bordered)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                    }
                }
            }
            .liftForm()
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: focus) { _, entry in
                if let entry { withAnimation { proxy.scrollTo(entry.id, anchor: .center) } }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardVisible = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                if let focus { withAnimation { proxy.scrollTo(focus.id, anchor: .center) } }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardVisible = false
            }
        }
        .navigationTitle("Workout")
        .navigationBarTitleDisplayMode(.inline)
        .tint(LiftStyle.tint)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Weight Calculator", systemImage: "plus.forwardslash.minus") {
                    focus = nil
                    calculator = true
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Workout options", systemImage: "ellipsis") {
                    Button("Discard Workout", systemImage: "trash", role: .destructive) { confirmDiscard = true }
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                if let focus {
                    if focus.field == .weight {
                        Button("Next") { self.focus = Entry(id: focus.id, field: .reps) }
                    } else if let row = pendingRows.first(where: { $0.set.id == focus.id }) {
                        Button("Log Set") { log(row.set, in: row.section) }
                    }
                }
                Spacer()
                Button("Done") { focus = nil }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !keyboardVisible {
                ActionBar { PrimaryAction("Finish Workout", action: attemptFinish).tint(LiftStyle.tint) }
            }
        }
        .sheet(isPresented: $calculator) {
            let unit = container.settings.defaultUnit
            let bar = container.calculatorBar(for: unit)
            PlateCalculatorView(unit: unit, barHundredths: bar.hundredths, barLabel: bar.label,
                                startingHundredths: 0)
        }
        .sheet(item: $machineExercise) { exercise in
            MachinePicker(exerciseId: exercise.id, workout: $workout)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $noteExercise) { exercise in
            NavigationStack {
                Form {
                    Section {
                        TextField("Sticky note", text: $noteText, axis: .vertical)
                            .lineLimit(2...6)
                    } header: { Text(container.name(for: exercise.exerciseId)) } footer: {
                        Text("Changes apply to this exercise in the original template.")
                    }
                }
                .liftForm()
                .navigationTitle("Sticky Note")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { noteExercise = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            do {
                                try container.updateNote(workoutId: workoutId, exerciseId: exercise.id, note: noteText)
                                noteExercise = nil
                            } catch {
                                actionError = error.localizedDescription
                            }
                        }
                    }
                }
                .alert("Couldn’t save note", isPresented: errorPresented) {
                    Button("OK", role: .cancel) {}
                } message: { Text(actionError ?? "") }
            }
        }
        .sheet(isPresented: $showPicker, onDismiss: {
            defer { replacing = nil }
            guard let exercise = pickedExercise else { return }
            pickedExercise = nil
            add(exercise)
        }) {
            ExercisePickerView(replacing: replacing?.exerciseId) { pickedExercise = $0 }
        }
        .sheet(item: $plateSet) { set in plateSheet(set) }
        .sheet(item: $correcting) { set in
            SetCorrection(set: set) { saveSet($0, weight: $0.weight, reps: $0.reps, seconds: $0.durationSeconds) }
        }
        .confirmationDialog("Remove this exercise and its unlogged sets?", isPresented: Binding(
            get: { removingExercise != nil }, set: { if !$0 { removingExercise = nil } }
        ), titleVisibility: .visible, presenting: removingExercise) { exercise in
            Button("Remove Exercise", role: .destructive) { removeExercise(exercise.id) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Log your edited sets first?", isPresented: $askDraft) {
            Button("Log and Finish") { logDraftThenFinish() }
            Button("Discard Edits", role: .destructive) { finishNow() }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text(editedRows.count == 1
                 ? "One edited set is still open. Untouched sets will be skipped."
                 : "\(editedRows.count) edited sets are still open. Untouched sets will be skipped.")
        }
        .alert("No sets logged", isPresented: $askEmpty) {
            Button("Discard workout", role: .destructive) { discard() }
            Button("Keep going", role: .cancel) {}
        }
        .confirmationDialog("Delete this set?", isPresented: Binding(
            get: { deletingSet != nil }, set: { if !$0 { deletingSet = nil } }
        ), titleVisibility: .visible, presenting: deletingSet) { set in
            Button("Delete Set", role: .destructive) { removeSet(set.id) }
            Button("Cancel", role: .cancel) {}
        } message: { set in
            Text(set.isCompleted ? "Set \(set.position + 1) · \(WorkoutFormat.setLine(set))" : "Set \(set.position + 1)")
        }
        .confirmationDialog("Discard this workout?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { discard() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Couldn’t update the workout", isPresented: errorPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .onAppear {
            folds = WorkoutFolds(ownerId: container.ownerId, workoutId: workoutId)
            workout = container.workout(id: workoutId)
        }
    }

    private func disclosure(_ closed: Bool) -> some View {
        Image(systemName: "chevron.right")
            .font(.subheadline.bold())
            .foregroundStyle(LiftStyle.muted)
            .rotationEffect(.degrees(closed ? 0 : 90))
            .accessibilityHidden(true)
    }

    private func move(_ exercise: WorkoutExercise, by offset: Int) {
        focus = nil
        do { workout = try container.move(exercise, to: exercise.position + offset) }
        catch { actionError = error.localizedDescription }
    }

    private func sessionHeader(_ workout: WorkoutAggregate) -> some View {
        let start = Date(timeIntervalSince1970: Double(workout.workout.startedAt) / 1000)
        let title = workout.workout.details?.title ?? container.templateName(for: workout.workout.templateId)
        let total = workout.exercises.reduce(0) { $0 + $1.sets.count }
        return VStack(alignment: .leading, spacing: 10) {
            AdaptiveRow {
                Text(title ?? "Quick Start")
                    .font(.system(.largeTitle, design: .serif, weight: .medium))
                    .foregroundStyle(LiftStyle.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 5) {
                    Image(systemName: "stopwatch")
                    Text(start, style: .timer)
                        .monospacedDigit().fixedSize()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(accent)
                .accessibilityElement(children: .combine)
            }
            if total > 0 {
                HStack(spacing: 12) {
                    ProgressView(value: Double(loggedSetCount), total: Double(total))
                        .tint(accent)
                        .accessibilityHidden(true)
                    Text("\(loggedSetCount) of \(total) sets")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(LiftStyle.muted)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(.horizontal, 4)
    }

    private func exerciseSection(_ section: WorkoutExerciseAggregate) -> some View {
        let exercise = section.exercise
        let logged = section.sets.filter(\.isCompleted).count
        let title = container.name(for: exercise.exerciseId)
        let equipment = container.customExercises.first { $0.id == exercise.exerciseId }?.equipment
        let name = equipment.map { "\(title) · \($0)" } ?? title
        let closed = folds?.folded.contains(exercise.id) == true
        return Section {
            HStack(spacing: 10) {
                Button {
                    focus = nil
                    withAnimation { folds?.toggle(exercise.id) }
                } label: {
                    HStack {
                        disclosure(closed)
                        Text(name).font(.headline).foregroundStyle(LiftStyle.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if closed { Text("\(logged)/\(section.sets.count)").font(.caption) }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(closed ? "Collapsed" : "Expanded")
                Menu {
                    TrackingMenu(mode: exercise.mode) { mode in
                        guard mode != exercise.mode else { return }
                        focus = nil
                        do { workout = try container.changeTracking(mode, exercise: exercise) }
                        catch { actionError = error.localizedDescription }
                    }
                    .disabled(logged > 0)
                    Button("Replace Exercise", systemImage: "arrow.triangle.2.circlepath") {
                        focus = nil
                        replacing = exercise
                        showPicker = true
                    }
                    Button("Move Up", systemImage: "arrow.up") { move(exercise, by: -1) }
                        .disabled(exercise.position == 0)
                    Button("Move Down", systemImage: "arrow.down") { move(exercise, by: 1) }
                        .disabled(exercise.position + 1 >= (workout?.exercises.count ?? 0))
                    Button(selectedMachine(exercise) == nil ? "Select Machine" : "Change Machine",
                           systemImage: "switch.2") {
                        focus = nil
                        machineExercise = exercise
                    }
                    preferenceAction(exercise)
                    Divider()
                    ForEach(section.sets) { set in
                        Button("Delete Set \(set.position + 1)", systemImage: "trash", role: .destructive) {
                            deletingSet = set
                        }
                    }
                    if logged == 0 {
                        Button("Remove Exercise", systemImage: "minus.circle", role: .destructive) {
                            removingExercise = exercise
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Options for \(name)")
            }
            if !closed {
                equipmentAndNote(exercise).font(.subheadline)
                let showPlates = WorkoutFormat.loadType(for: exercise.exerciseId) != .bodyweight
                    || section.sets.contains { ($0.isCompleted ? $0.plates : entry(for: $0).plates) != nil }
                if !typeSize.isAccessibilitySize && !section.sets.isEmpty {
                    HStack(spacing: 4) {
                        Text("Set").frame(width: 28)
                        Text(WorkoutFormat.weightLabel(for: WorkoutFormat.loadType(for: exercise.exerciseId)))
                            .frame(maxWidth: .infinity)
                        if showPlates { Color.clear.frame(width: 44, height: 1) }
                        Text(exercise.mode.label).frame(width: exercise.mode == .time ? 70 : 54)
                        Text("Status").frame(width: 48)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 4)
                }
                ForEach(section.sets) { set in
                    setRow(set, in: section, showPlates: showPlates)
                        .id(set.id)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Delete", role: .destructive) { removeSet(set.id) }
                        }
                        .contextMenu {
                            Button("Delete Set", systemImage: "trash", role: .destructive) { deletingSet = set }
                        }
                }
                suggestions(section)
                AdaptiveRow {
                    Button {
                        addSet(to: section)
                    } label: {
                        Label("Add Set", systemImage: "plus")
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(Rectangle())
                    }
                    .accessibilityHint("Adds another set to \(name)")
                }
            }
        }
        .listRowBackground(LiftStyle.paper)
        .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
        .listRowSeparator(.hidden)
        .buttonStyle(.borderless)
    }

    @ViewBuilder
    private func setRow(_ set: WorkoutSet, in section: WorkoutExerciseAggregate, showPlates: Bool) -> some View {
        let number = set.position + 1
        let load = WorkoutFormat.loadType(for: section.exercise.exerciseId)
        let unit = entry(for: set).unit ?? container.settings.defaultUnit
        let large = typeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                           : AnyLayout(HStackLayout(spacing: 4))
        let setup = set.isCompleted ? set.plates : entry(for: set).plates
        layout {
            Text(large ? "Set \(number)" : "\(number)")
                .font(.body.monospacedDigit().weight(.semibold))
                .frame(width: large ? nil : 28)
                .allowsHitTesting(false)
                .accessibilityHidden(set.isCompleted)
            if set.isCompleted {
                Text(set.weight.formattedWithUnit).frame(maxWidth: .infinity)
                    .allowsHitTesting(false).accessibilityHidden(true)
            } else {
                numberField(set, field: .weight, label: WorkoutFormat.weightLabel(for: load), unit: unit)
            }
            if setup != nil || load != .bodyweight {
                Button {
                    focus = nil
                    plateSet = set
                } label: {
                    Image(systemName: "circle.circle")
                        .font(.title3)
                        .foregroundStyle(setup == nil ? LiftStyle.muted : accent)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Plate calculator for set \(number)")
                .accessibilityValue([
                    setup?.breakdown,
                    previousSet(for: set, in: section)?.plates.flatMap { setup?.changes(from: $0) }
                ].compactMap { $0 }.joined(separator: ", "))
            } else if showPlates && !large {
                Color.clear.frame(width: 44, height: 1).allowsHitTesting(false)
            }
            if set.isCompleted {
                Text(set.measurementText + (large && set.durationSeconds == nil ? " reps" : ""))
                    .frame(width: large ? nil : (section.exercise.mode == .time ? 70 : 54))
                    .allowsHitTesting(false).accessibilityHidden(true)
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(LiftStyle.complete)
                    .frame(width: 48, height: 44)
                    .allowsHitTesting(false).accessibilityHidden(true)
            } else {
                numberField(set, field: .reps, label: section.exercise.mode.label)
                    .frame(width: large ? nil : (section.exercise.mode == .time ? 70 : 54))
                Button {
                    log(set, in: section)
                } label: {
                    Text("Log").font(.subheadline.bold()).frame(minWidth: 48, minHeight: 44)
                        .foregroundStyle(accent)
                        .background(LiftStyle.accentWash, in: RoundedRectangle(cornerRadius: 12))
                }
                .accessibilityLabel("Log set \(number)")
            }
        }
        .background {
            // Keep the entire logged row editable without nesting the calculator button.
            if set.isCompleted {
                Button {
                    focus = nil
                    correcting = set
                } label: {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit logged set \(number), \(WorkoutFormat.setLine(set))")
            }
        }
    }

    private func numberField(_ set: WorkoutSet, field: SetField, label: String, unit: WeightUnit? = nil) -> some View {
        let key = Entry(id: set.id, field: field)
        let path: WritableKeyPath<SetDraft, String> = field == .weight ? \.weight : \.reps
        let text = Binding(get: { entry(for: set)[keyPath: path] }, set: { value in
            var draft = entry(for: set)
            draft[keyPath: path] = value
            container.activeSetDrafts[set.id] = draft
        })
        return HStack(spacing: 2) {
            if typeSize.isAccessibilitySize { Text(label).font(.caption) }
            WorkoutNumberField(text: text, active: focus == key)
                .keyboardType(field == .weight ? .decimalPad : .numberPad)
                .focused($focus, equals: key)
                .accessibilityLabel("Set \(set.position + 1) \(label) \(unit?.rawValue ?? "")")
            if let unit {
                Menu {
                    ForEach(WeightUnit.allCases, id: \.self) { choice in
                        Button(choice.rawValue) {
                            var draft = entry(for: set)
                            draft.unit = choice
                            container.activeSetDrafts[set.id] = draft
                        }
                    }
                } label: {
                    Text(unit.rawValue).font(.caption).frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Set \(set.position + 1) weight unit, \(unit.rawValue)")
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, unit == nil ? 6 : 0)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(LiftStyle.field, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(focus == key ? accent : .clear, lineWidth: 2))
        .id(key)
    }

    private func gymPicker(_ workout: WorkoutAggregate) -> some View {
        AdaptiveRow {
            Picker("Gym", selection: Binding(
                get: { workout.workout.placeId },
                set: { id in
                    do { self.workout = try container.switchPlace(workoutId: workoutId, placeId: id) }
                    catch { actionError = error.localizedDescription }
                }
            )) {
                Text("No gym").tag(String?.none)
                ForEach(container.places) { place in Text(place.name).tag(Optional(place.id)) }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            NavigationLink("Manage Gyms") { PlacesView() }
                .frame(minHeight: 44)
        }
        .frame(minHeight: 44)
    }

    private func selectedMachine(_ exercise: WorkoutExercise) -> Machine? {
        guard let id = exercise.machineId, let gym = workout?.workout.placeId else { return nil }
        return container.machines(for: exercise.exerciseId, at: gym).first { $0.id == id }
    }

    private func templateRow(_ exercise: WorkoutExercise) -> TemplateExercise? {
        guard let origin = exercise.templateExerciseId,
              let template = container.templates.first(where: { $0.template.id == workout?.workout.templateId })
        else { return nil }
        return template.exercises.first { $0.id == origin && $0.exerciseId == exercise.exerciseId && $0.deletedAt == nil }
    }

    @ViewBuilder
    private func preferenceAction(_ exercise: WorkoutExercise) -> some View {
        if let gym = workout?.workout.placeId, let row = templateRow(exercise),
           row.machineByPlace?[gym] != exercise.machineId {
            Button(exercise.machineId == nil ? "Clear Template Default Here" : "Set as Template Default Here",
                   systemImage: "bookmark") {
                do { try container.saveMachinePreference(for: exercise) }
                catch { actionError = error.localizedDescription }
            }
        }
    }

    @ViewBuilder
    private func equipmentAndNote(_ exercise: WorkoutExercise) -> some View {
        if let machine = selectedMachine(exercise) {
            Button {
                focus = nil
                machineExercise = exercise
            } label: {
                HStack(spacing: 6) {
                    Text(machine.name)
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }
                .frame(minHeight: 44)
            }
            .accessibilityLabel("Change machine, \(machine.name)")
        }
        if let row = templateRow(exercise) {
            Button {
                noteText = row.stickyNote ?? ""
                noteExercise = exercise
            } label: {
                Label(row.stickyNote ?? "Add sticky note", systemImage: "note.text")
                    .multilineTextAlignment(.leading)
            }
            .frame(minHeight: 44)
        }
    }

    @ViewBuilder
    private func suggestions(_ section: WorkoutExerciseAggregate) -> some View {
        if let set = section.sets.first(where: { !$0.isCompleted }), entry(for: set).isEmpty {
            if let previous = section.sets.last(where: \.isCompleted) {
                suggestion("Repeat last set", set: set, weight: previous.weight, reps: previous.reps, seconds: previous.durationSeconds, plates: previous.plates)
            } else if let workout, let match = RememberedWeightSelector.suggestion(
                in: container.history, workout: workout.workout, section: section,
                defaultPlaceId: container.places.first(where: \.isDefault)?.id, hasDraft: false
            ) {
                suggestion("Last time", set: set, weight: match.weight, reps: match.reps, seconds: match.durationSeconds, plates: match.plates)
            }
            if let target = set.templateSlot?.target, !SetDraft(target).isEmpty {
                Button("Restore template values") { container.activeSetDrafts[set.id] = nil }.frame(minHeight: 44)
            }
        }
    }

    private func suggestion(_ label: String, set: WorkoutSet, weight: Weight, reps: Int?, seconds: Int?, plates: StoredPlateComposition?) -> some View {
        Button {
            var draft = SetDraft(SetTarget(reps: reps, durationSeconds: seconds, weight: weight))
            draft.plates = plates
            container.activeSetDrafts[set.id] = draft
        } label: {
            Label("\(label) · \(weight.formattedWithUnit) × \(seconds.map(TrackingMode.time.format) ?? String(reps ?? 0))", systemImage: "arrow.up.circle")
                .font(.subheadline)
                .frame(minHeight: 44)
        }
    }

    private func previousSet(for set: WorkoutSet, in section: WorkoutExerciseAggregate) -> WorkoutSet? {
        section.sets.last { $0.position < set.position && $0.isCompleted }
    }

    private func plateSheet(_ set: WorkoutSet) -> some View {
        let editor = entry(for: set)
        let unit = editor.unit ?? container.settings.defaultUnit
        let bar = container.calculatorBar(for: unit)
        return PlateCalculatorView(
            unit: unit,
            barHundredths: bar.hundredths,
            barLabel: bar.label,
            startingHundredths: WeightInput.hundredths(from: editor.weight) ?? 0,
            stored: editor.plates,
            previous: workout?.exercises.first { $0.exercise.id == set.workoutExerciseId }
                .flatMap { previousSet(for: set, in: $0)?.plates },
            onApply: { weight, plates in
                do {
                    workout = try container.applyPlates(workoutId: workoutId, setId: set.id, weight: weight, plates: plates)
                } catch {
                    actionError = error.localizedDescription
                    return
                }
                guard !set.isCompleted else { return }
                var edited = editor
                edited.weight = WeightInput.text(for: weight)
                edited.unit = weight.unit
                edited.plates = plates
                container.activeSetDrafts[set.id] = edited
            }
        )
    }

    private func entry(for set: WorkoutSet) -> SetDraft {
        if let draft = container.activeSetDrafts[set.id] { return draft }
        if set.isCompleted || (set.templateSlot == nil && set.measurement > 0) {
            var draft = SetDraft(set.target)
            draft.plates = set.plates
            return draft
        }
        var draft = SetDraft(pending: set)
        if draft.plates == nil, let workout,
           let section = workout.exercises.first(where: { $0.exercise.id == set.workoutExerciseId }) {
            if let previous = previousSet(for: set, in: section) {
                draft.suggest(previous.weight, plates: previous.plates)
            } else if let match = RememberedWeightSelector.suggestion(in: container.history, workout: workout.workout,
               section: section, defaultPlaceId: container.places.first(where: \.isDefault)?.id, hasDraft: false) {
                draft.suggest(match.weight, plates: match.plates)
            }
        }
        return draft
    }

    private var loggedSetCount: Int {
        workout?.exercises.reduce(0) { $0 + $1.sets.filter(\.isCompleted).count } ?? 0
    }

    private typealias PendingRow = (section: WorkoutExerciseAggregate, set: WorkoutSet)

    private var pendingRows: [PendingRow] {
        workout?.exercises.flatMap { section in
            section.sets.filter { !$0.isCompleted }.map { (section, $0) }
        } ?? []
    }

    private var editedRows: [PendingRow] {
        pendingRows.filter { container.activeSetDrafts[$0.set.id]?.isEmpty == false }
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })
    }

    private func focusRow(_ set: WorkoutSet, load: LoadType) {
        focus = Entry(id: set.id, field: load == .bodyweight ? .reps : .weight)
    }

    private func add(_ exercise: CatalogExercise) {
        do {
            if let replacing {
                let updated = try container.replace(replacing, with: exercise.id)
                workout = updated
                if let set = updated.exercises[replacing.position].sets.first { focusRow(set, load: exercise.loadType) }
                return
            }
            let updated = try container.addExercise(workoutId: workoutId, exerciseId: exercise.id)
            workout = updated
            if let set = updated.exercises.last?.sets.first { focusRow(set, load: exercise.loadType) }
        } catch { actionError = error.localizedDescription }
    }

    private func addSet(to section: WorkoutExerciseAggregate) {
        do {
            let id = section.exercise.id
            let updated = try container.addPendingSet(workoutId: workoutId, workoutExerciseId: id)
            workout = updated
            if let set = updated.exercises.first(where: { $0.exercise.id == id })?.sets.last {
                focusRow(set, load: WorkoutFormat.loadType(for: section.exercise.exerciseId))
            }
        } catch { actionError = error.localizedDescription }
    }

    private func parsed(_ set: WorkoutSet, in section: WorkoutExerciseAggregate) -> (Weight, Int)? {
        let draft = entry(for: set)
        let bodyweight = WorkoutFormat.loadType(for: section.exercise.exerciseId) == .bodyweight
        let raw = draft.weight.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = (bodyweight || section.exercise.mode == .time) && raw.isEmpty ? 0 : WeightInput.hundredths(from: raw),
              let reps = Int(draft.reps.trimmingCharacters(in: .whitespacesAndNewlines)),
              section.exercise.mode.range.contains(reps) else { return nil }
        return (Weight(hundredths: value, unit: draft.unit ?? container.settings.defaultUnit), reps)
    }

    private func log(_ set: WorkoutSet, in section: WorkoutExerciseAggregate) {
        guard let (weight, reps) = parsed(set, in: section) else {
            actionError = "\(container.name(for: section.exercise.exerciseId)), set \(set.position + 1) needs a valid weight and \(section.exercise.mode.requirement)."
            return
        }
        saveSet(set, weight: weight, reps: section.exercise.mode == .reps ? reps : nil,
                seconds: section.exercise.mode == .time ? reps : nil)
    }

    private func saveSet(_ set: WorkoutSet, weight: Weight, reps: Int?, seconds: Int?) {
        do {
            workout = try container.logSet(workoutId: workoutId, workoutExerciseId: set.workoutExerciseId,
                                           setId: set.id, weight: weight, reps: reps, durationSeconds: seconds,
                                           plates: set.isCompleted ? set.plates : entry(for: set).plates)
            focus = nil
        } catch { actionError = error.localizedDescription }
    }

    private func removeSet(_ setId: String) {
        do {
            workout = try container.removeSet(workoutId: workoutId, setId: setId)
        } catch { actionError = error.localizedDescription }
    }

    private func removeExercise(_ id: String) {
        do {
            workout = try container.removeExercise(workoutId: workoutId, workoutExerciseId: id)
        } catch { actionError = error.localizedDescription }
    }

    private func attemptFinish() {
        if editedRows.isEmpty { finishNow() } else { askDraft = true }
    }

    private func logDraftThenFinish() {
        let rows = editedRows
        if let invalid = rows.first(where: { parsed($0.set, in: $0.section) == nil }) {
            log(invalid.set, in: invalid.section)
            return
        }
        for row in rows {
            log(row.set, in: row.section)
            if actionError != nil { return }
        }
        finishNow()
    }

    private func finishNow() {
        guard loggedSetCount > 0 else {
            askEmpty = true
            return
        }
        do {
            _ = try container.finishWorkout(workoutId: workoutId)
            onFinished(workoutId)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func discard() {
        do {
            try container.discardWorkout(workoutId: workoutId)
            onLeft()
        } catch {
            actionError = error.localizedDescription
        }
    }

}

struct WorkoutNumberField: View {
    @Binding var text: String
    let active: Bool
    @State private var selection: TextSelection?

    var body: some View {
        TextField("–", text: $text, selection: $selection)
            .font(.body.monospacedDigit().weight(.medium))
            .multilineTextAlignment(.center)
            .frame(minHeight: 44)
            .onChange(of: active) { _, focused in
                guard focused, !text.isEmpty else { return }
                selection = TextSelection(range: text.startIndex..<text.endIndex)
            }
    }
}

struct SetEditor: View {
    let mode: TrackingMode
    let loadType: LoadType
    let unit: WeightUnit
    let showsPlates: Bool
    @Binding var weightText: String
    @Binding var repsText: String
    var focus: FocusState<SetField?>.Binding
    var onLog: () -> Void
    var onPlates: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AdaptiveRow {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(WorkoutFormat.weightLabel(for: loadType)) (\(unit.rawValue))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("0", text: $weightText)
                        .keyboardType(.decimalPad)
                        .accessibilityLabel("\(WorkoutFormat.weightLabel(for: loadType)) in \(unit.rawValue)")
                        .focused(focus, equals: .weight)
                        .id(SetField.weight)
                        .textFieldStyle(.roundedBorder)
                        .frame(minHeight: 44)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(mode.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("0", text: $repsText)
                        .keyboardType(.numberPad)
                        .accessibilityLabel(mode.label)
                        .focused(focus, equals: .reps)
                        .id(SetField.reps)
                        .textFieldStyle(.roundedBorder)
                        .frame(minHeight: 44)
                }
            }
            AdaptiveRow {
                if showsPlates {
                    Button("Plate Calculator", action: onPlates)
                        .frame(minHeight: 44)
                }
                PrimaryAction("Log Set", action: onLog)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if focus.wrappedValue == .weight {
                    Button("Next") { focus.wrappedValue = .reps }
                } else {
                    Button("Log Set", action: onLog)
                }
                Spacer()
                Button("Done") { focus.wrappedValue = nil }
            }
        }
    }
}

struct ExercisePickerView: View {
    @Environment(AppContainer.self) private var container
    var replacing: String? = nil
    let onSelect: (CatalogExercise) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            let custom = container.customExercises.filter { $0.archivedAt == nil }.map {
                CatalogExercise(id: $0.id, name: $0.name, shortName: $0.name,
                                muscleGroup: $0.muscleGroups.first ?? "other", equipment: $0.equipment,
                                usesBar: $0.usesBar, loadType: $0.loadType)
            }
            let catalog = BuiltInExerciseCatalog(exercises: custom + BuiltInExerciseCatalog.shared.exercises)
            let groups = catalog.movements(query: query)
            let current = replacing.flatMap { catalog.exercise(id: $0) }
            List {
                if let current, query.isEmpty,
                   let group = groups.first(where: { $0.id == current.movement }), group.variations.count > 1 {
                    Section("Other \(current.movement) variations") {
                        choices(group.variations.filter { $0.id != current.id })
                    }
                }
                Section("All movements") {
                    ForEach(groups) { group in
                        if group.variations.count > 1 {
                            NavigationLink {
                                List { choices(group.variations) }
                                    .liftForm()
                                    .navigationTitle(group.id)
                            } label: {
                                LabeledContent(group.id, value: "\(group.variations.count) variations")
                            }
                        } else {
                            choices(group.variations)
                        }
                    }
                }
            }
            .liftForm()
            .overlay {
                if groups.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .scrollDismissesKeyboard(.interactively)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search exercises")
            .navigationTitle(replacing == nil ? "Add Exercise" : "Replace Exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
    private func choices(_ variations: [CatalogExercise]) -> some View {
        ForEach(variations) { exercise in
            Button {
                onSelect(exercise)
                dismiss()
            } label: {
                VStack(alignment: .leading) {
                    Text(exercise.name)
                    if let equipment = exercise.equipment {
                        Text(equipment).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .disabled(exercise.id == replacing)
            .buttonStyle(.plain)
        }
    }

}

private struct MachinePicker: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    let exerciseId: String
    @Binding var workout: WorkoutAggregate?
    @State private var adding = false
    @State private var didAdd = false
    @State private var renaming: Machine?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let exercise = workout?.exercises.first(where: { $0.exercise.id == exerciseId })?.exercise {
                    if let gym = container.places.first(where: { $0.id == workout?.workout.placeId }) {
                        stations(exercise, gym: gym)
                    } else {
                        Section {
                            ForEach(container.places) { gym in
                                Button(gym.name) {
                                    do { workout = try container.switchPlace(workoutId: exercise.workoutId, placeId: gym.id) }
                                    catch { self.error = error.localizedDescription }
                                }
                            }
                            NavigationLink("Manage Gyms") { PlacesView() }
                        } header: { Text("Choose a gym for this workout") }
                    }
                }
            }
            .liftForm()
            .navigationTitle("Select Machine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            .alert("Couldn’t select machine", isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    @ViewBuilder
    private func stations(_ exercise: WorkoutExercise, gym: Place) -> some View {
        let choices = container.machines(for: exercise.exerciseId, at: gym.id)
        let unassigned = container.machines.filter {
            $0.placeId == gym.id && $0.exerciseId == nil && container.legacyMachineLifts[$0.id] == nil
        }
        Section {
            ForEach(choices) { machine in
                Button {
                    select(machine.id, for: exercise)
                } label: {
                    HStack {
                        Text(machine.name)
                        Spacer()
                        if machine.id == exercise.machineId { Image(systemName: "checkmark") }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(machine.id == exercise.machineId ? .isSelected : [])
            }
            if exercise.machineId != nil {
                Button("Clear Selection", systemImage: "xmark.circle") { select(nil, for: exercise) }
            }
            Button("Add Machine", systemImage: "plus") { adding = true }
            if !choices.isEmpty {
                Menu("Rename Machine", systemImage: "pencil") {
                    ForEach(choices) { machine in
                        Button(machine.name) { renaming = machine }
                    }
                }
            }
            if !unassigned.isEmpty {
                Menu("Link Unassigned Machine", systemImage: "link") {
                    ForEach(unassigned) { machine in
                        Button(machine.name) {
                            do {
                                workout = try container.addAndSelectMachine(for: exercise, placeId: gym.id,
                                                                            name: machine.name, existingId: machine.id)
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                }
            }
        } header: {
            Text("\(container.name(for: exercise.exerciseId)) · \(gym.name)")
        } footer: {
            if exercise.templateExerciseId != nil {
                Text("Changes apply to this workout. Use the exercise menu to change the template default for this gym.")
            }
        }
        .sheet(isPresented: $adding, onDismiss: {
            if didAdd { dismiss() }
        }) {
            PlaceNameEditor(title: "Add Machine", name: "") { name, _ in
                workout = try container.addAndSelectMachine(for: exercise, placeId: gym.id, name: name)
                didAdd = true
            }
        }
        .sheet(item: $renaming) { machine in
            PlaceNameEditor(title: "Rename Machine", name: machine.name) { name, _ in
                try container.saveMachine(id: machine.id, placeId: gym.id, name: name)
            }
        }
    }

    private func select(_ id: String?, for exercise: WorkoutExercise) {
        do {
            workout = try container.selectMachine(workoutId: exercise.workoutId, exerciseId: exercise.id, machineId: id)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
