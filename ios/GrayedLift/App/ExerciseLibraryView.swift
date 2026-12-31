import Charts
import GrayedCore
import SwiftUI

struct ExerciseLibraryView: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        MovementList(library: ExerciseLibrary(ownerId: container.ownerId, custom: container.customExercises,
                                             workouts: container.history))
    }
}

private struct MovementList: View {
    let library: ExerciseLibrary
    @State private var query = ""
    @State private var loggedOnly = false

    var body: some View {
        let groups = library.movements(query: query, loggedOnly: loggedOnly)
        List {
            Picker("Exercises", selection: $loggedOnly) {
                Text("All").tag(false)
                Text("Logged").tag(true)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            if groups.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("No logged exercises", systemImage: "dumbbell",
                                           description: Text("Finish a workout to see your progress here."))
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
            ForEach(groups) { group in
                if group.variations.count == 1, let exercise = group.variations.first {
                    variant(exercise)
                } else {
                    NavigationLink {
                        List(group.variations) { variant($0) }
                            .liftForm()
                            .navigationTitle(group.id)
                    } label: {
                        LabeledContent(group.id, value: "\(group.variations.count) variations")
                            .frame(minHeight: 44)
                    }
                }
            }
        }
        .liftForm()
        .navigationTitle("Exercises")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search movements or equipment")
        .scrollDismissesKeyboard(.interactively)
    }

    private func variant(_ exercise: CatalogExercise) -> some View {
        let sessions = library.sessions[exercise.id] ?? []
        return NavigationLink {
            ExerciseProgressView(exercise: exercise, sessions: sessions)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(exercise.name)
                HStack {
                    if library.archivedIDs.contains(exercise.id) { Text("Archived") }
                    if let last = sessions.last {
                        Text("Last logged \(last.date.formatted(date: .abbreviated, time: .omitted))")
                    } else {
                        Text(exercise.muscleGroup.capitalized)
                    }
                }
                .font(.caption).foregroundStyle(LiftStyle.muted)
            }
            .frame(minHeight: 44)
        }
    }
}

private extension ProgressMetric {
    var title: String {
        switch self {
        case .heaviest: "Heaviest set"
        case .estimatedMax: "Estimated 1RM"
        case .volume: "Session volume"
        case .mostReps: "Most reps in a set"
        case .leastAssistance: "Least assistance"
        case .addedWeight: "Most added weight"
        }
    }

    func label(_ value: Double, unit: WeightUnit) -> String {
        let number = value.formatted(.number.precision(.fractionLength(0...2)))
        return self == .mostReps ? number : "\(number) \(unit.rawValue)"
    }
}

private struct ExerciseProgressView: View {
    @Environment(AppContainer.self) private var container
    let exercise: CatalogExercise
    let sessions: [ExerciseLibrary.Session]
    @State private var selection: ProgressMetric?

    private func setDescription(_ set: WorkoutSet) -> String {
        switch exercise.loadType {
        case .weighted: WorkoutFormat.setLine(set)
        case .assisted: "\(set.weight.formattedWithUnit) assistance × \(set.measurementText)"
        case .bodyweight:
            set.weight.hundredths == 0 ? "Bodyweight × \(set.measurementText)" : "+\(WorkoutFormat.setLine(set))"
        }
    }

    var body: some View {
        let unit = container.settings.defaultUnit
        let metrics = ProgressMetric.available(for: exercise.loadType)
        let series = Dictionary(uniqueKeysWithValues: metrics.map { ($0, $0.series(sessions, unit: unit)) })
        let visible = metrics.filter { series[$0]?.isEmpty == false }
        List {
            Section {
                Text(exercise.name).font(.title2.bold())
                LabeledContent("Muscle group", value: exercise.muscleGroup.capitalized)
                if let equipment = exercise.equipment {
                    LabeledContent("Equipment", value: equipment)
                }
            }
            if let first = visible.first {
                let metric = selection.flatMap { visible.contains($0) ? $0 : nil } ?? first
                Section {
                    Picker("Metric", selection: Binding(get: { metric }, set: { selection = $0 })) {
                        ForEach(visible, id: \.self) { Text($0.title).tag($0) }
                    }
                    if let points = series[metric], let latest = points.last {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(metric.label(latest.value, unit: unit)).font(.title.bold()).monospacedDigit()
                            Text(latest.date, style: .date).font(.subheadline).foregroundStyle(LiftStyle.muted)
                            Chart(points) { point in
                                if points.count > 1 {
                                    LineMark(x: .value("Date", point.date), y: .value(metric.title, point.value))
                                        .accessibilityHidden(true)
                                }
                                PointMark(x: .value("Date", point.date), y: .value(metric.title, point.value))
                                    .accessibilityValue(metric.label(point.value, unit: unit))
                            }
                            .foregroundStyle(LiftStyle.accent)
                            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
                            .frame(height: 180)
                        }
                        .padding(.vertical, 8)
                    }
                } header: { Text("Progress") } footer: {
                    if metric == .estimatedMax { Text("Estimated using the Epley formula.") }
                    if metric == .volume { Text("Weight × reps, summed across completed sets.") }
                }
                Section("Personal records") {
                    ForEach(visible, id: \.self) { item in
                        if let best = item.record(in: series[item] ?? []) {
                            LabeledContent {
                                Text(item.label(best.value, unit: unit)).monospacedDigit()
                            } label: {
                                Text(item.title)
                                Text(best.date, style: .date)
                            }
                        }
                    }
                }
                Section("History") {
                    ForEach(sessions.reversed()) { session in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(session.date.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                            ForEach(session.sets) { set in
                                Text(setDescription(set)).monospacedDigit()
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
            } else {
                ContentUnavailableView("No history yet", systemImage: "chart.xyaxis.line",
                                       description: Text("Complete a set of this variation and finish the workout to see your records."))
            }
        }
        .liftForm()
        .navigationTitle("Exercise Progress")
        .navigationBarTitleDisplayMode(.inline)
    }
}
