import GrayedCore
import SwiftUI

struct WorkoutDetailView: View {
    let workoutId: String
    let justFinished: Bool
    let onDeleted: () -> Void

    @Environment(AppContainer.self) private var container
    @State private var updateResolved = false
    @State private var updateMessage: String?
    @State private var saveTemplate = false
    @State private var confirmDelete = false
    @State private var actionError: String?

    private var workout: WorkoutAggregate? {
        container.workout(id: workoutId)
    }

    var body: some View {
        Group {
            if let workout {
                List {
                    summary(workout)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    if justFinished && workout.workout.templateId == nil {
                        Section("Save your workout") {
                            Text("Save this workout as a template?")
                                .font(.headline)
                            Text("Use today’s exercises, weights and reps the next time you train.")
                                .font(.subheadline).foregroundStyle(.secondary)
                            Button("Save as New Template") { saveTemplate = true }
                        }
                    } else if justFinished && !updateResolved,
                       let source = container.templates.first(where: { $0.template.id == workout.workout.templateId }),
                       source.updatingTargets(from: workout, now: workout.workout.updatedAt) != nil {
                        Section("Template targets") {
                            Text("Update “\(source.template.name)” with today’s weights and reps?")
                                .font(.headline)
                            Text("Only matching sets change. Skipped sets, extra sets and targets you edited stay as they are.")
                                .font(.subheadline).foregroundStyle(.secondary)
                            Button("Update Template") { updateTemplate() }
                            Button("Keep Current Targets") {
                                updateResolved = true
                                updateMessage = "Template unchanged."
                            }
                        }
                    } else if let updateMessage {
                        Text(updateMessage).foregroundStyle(.secondary)
                    }

                    Section {
                        if let gym = container.places.first(where: { $0.id == workout.workout.placeId }) {
                            LabeledContent("Gym", value: gym.name)
                        }
                        if let details = workout.workout.details {
                            if let notes = details.notes { Text(notes).textSelection(.enabled) }
                            if let meters = details.distanceMeters {
                                LabeledContent("Distance", value: Measurement(value: meters, unit: UnitLength.meters).formatted())
                            }
                            if let kcal = details.energyKcal {
                                LabeledContent("Energy", value: "\(kcal.formatted()) kcal")
                            }
                        }
                        if !workout.exercises.isEmpty && (!justFinished || workout.workout.templateId != nil) {
                            Button("Save as New Template", systemImage: "plus.rectangle.on.rectangle") { saveTemplate = true }
                        }
                        LabeledContent("Started", value: WorkoutFormat.timestamp(workout.workout.startedAt))
                        if let endedAt = workout.workout.endedAt {
                            LabeledContent("Finished", value: WorkoutFormat.timestamp(endedAt))
                        }
                    }
                    ForEach(workout.exercises, id: \.exercise.id) { section in
                        Section(container.name(for: section.exercise.exerciseId)) {
                            if let machine = container.machines.first(where: { $0.id == section.exercise.machineId }) {
                                LabeledContent("Machine", value: machine.name)
                            }
                            if section.sets.isEmpty {
                                Text("No sets")
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(section.sets) { set in
                                LabeledContent("Set \(set.position + 1)") {
                                    Text(WorkoutFormat.setLine(set))
                                        .font(.body.weight(.medium).monospacedDigit())
                                        .foregroundStyle(LiftStyle.ink)
                                }
                                .frame(minHeight: 44)
                            }
                        }
                    }
                }
                .liftForm()
            } else {
                ContentUnavailableView("Workout unavailable", systemImage: "dumbbell")
            }
        }
        .sheet(isPresented: $saveTemplate) { TemplateEditor(workout: workout) }
        .navigationTitle(justFinished ? "Workout Saved" : "Workout Details")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if workout != nil {
                ActionBar {
                    NavigationLink(value: WorkoutRoute.edit(workoutId)) {
                        Label("Edit Workout", systemImage: "pencil")
                            .foregroundStyle(LiftStyle.onTint)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                }
            }
        }
        .toolbar {
            if workout != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Delete Workout", systemImage: "trash", role: .destructive) {
                            confirmDelete = true
                        }
                    }
                }
            }
        }
        .confirmationDialog("Delete this workout?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Workout", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes it from history on this phone.")
        }
        .alert("Couldn’t save changes", isPresented: errorPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .onAppear { container.reloadLocal() }
    }

    private func summary(_ entry: WorkoutAggregate) -> some View {
        let date = Date(timeIntervalSince1970: Double(entry.workout.startedAt) / 1000)
        let sets = entry.exercises.reduce(0) { $0 + $1.sets.filter(\.isCompleted).count }
        let exercises = entry.exercises.count
        let title = entry.workout.details?.title ?? container.templates.first { $0.template.id == entry.workout.templateId }?.template.name
        let elapsed = Date(timeIntervalSince1970: Double(entry.workout.endedAt ?? entry.workout.startedAt) / 1000)
            .timeIntervalSince(date)
        return VStack(alignment: .leading, spacing: 5) {
            Text(date, format: .dateTime.weekday(.wide).month(.wide).day().year())
                .liftCaption().foregroundStyle(LiftStyle.muted)
            Text(title ?? "Quick Start")
                .font(.system(.largeTitle, design: .serif, weight: .medium))
            AdaptiveRow {
                Text(exercises == 1 ? "1 exercise" : "\(exercises) exercises")
                Text(sets == 1 ? "1 set" : "\(sets) sets")
                if elapsed > 0 { Label(WorkoutFormat.duration(elapsed), systemImage: "stopwatch") }
            }
            .font(.subheadline.weight(.medium))
        }
        .foregroundStyle(LiftStyle.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })
    }

    private func updateTemplate() {
        do {
            let updated = try container.updateTemplateTargets(workoutId: workoutId)
            updateResolved = true
            updateMessage = updated ? "Template updated." : "No matching targets to update."
        } catch {
            actionError = "Your workout is saved. The template couldn’t be updated. \(error.localizedDescription)"
        }
    }

    private func delete() {
        do {
            try container.deleteWorkout(workoutId: workoutId)
            onDeleted()
        } catch {
            actionError = error.localizedDescription
        }
    }
}
