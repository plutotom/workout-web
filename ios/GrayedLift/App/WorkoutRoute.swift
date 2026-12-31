import GrayedCore
import SwiftUI

enum WorkoutRoute: Hashable {
    case active(String)
    case detail(String, justFinished: Bool = false)
    case edit(String)
    case settings
}

enum SetField: Hashable {
    case weight
    case reps
}

enum WorkoutFormat {
    static let catalog = BuiltInExerciseCatalog.shared

    static func timestamp(_ millis: Int64) -> String {
        Date(timeIntervalSince1970: Double(millis) / 1000)
            .formatted(date: .abbreviated, time: .shortened)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if seconds > 0 && minutes == 0 { return "<1 min" }
        if minutes < 60 { return "\(minutes) min" }
        let remainder = minutes % 60
        return remainder == 0 ? "\(minutes / 60) hr" : "\(minutes / 60)h \(remainder)m"
    }

    static func name(for exerciseId: String) -> String {
        catalog.displayName(for: exerciseId)
    }

    static func loadType(for exerciseId: String) -> LoadType {
        catalog.exercise(id: exerciseId)?.loadType ?? .weighted
    }

    static func usesBar(for exerciseId: String) -> Bool {
        catalog.exercise(id: exerciseId)?.usesBar ?? false
    }

    static func weightLabel(for loadType: LoadType) -> String {
        switch loadType {
        case .assisted: "Assistance"
        case .bodyweight: "Added weight"
        case .weighted: "Weight"
        }
    }

    static func setLine(_ set: WorkoutSet) -> String {
        if set.durationSeconds != nil && set.weight.hundredths == 0 { return set.measurementText }
        return "\(set.weight.formattedWithUnit) × \(set.measurementText)"
    }
}

/// Give the label the full hit area, including above the keyboard.
struct PrimaryAction: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).font(.headline).foregroundStyle(LiftStyle.onTint).frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.glassProminent)
    }
}

struct ActionBar<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)
    }
}

struct AdaptiveRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    @ViewBuilder let content: () -> Content

    var body: some View {
        let layout = size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        layout { content() }
    }
}

/// Keep the current set intact until the user agrees to switch exercises.
struct DraftSwitch {
    var pending: (() -> Void)?

    mutating func request(hasDraft: Bool, action: @escaping () -> Void) {
        if hasDraft { pending = action } else { action() }
    }
}

extension View {
    func confirmDraftSwitch(_ request: Binding<DraftSwitch>) -> some View {
        confirmationDialog("Discard the numbers in this unlogged set?", isPresented: Binding(
            get: { request.wrappedValue.pending != nil },
            set: { if !$0 { request.wrappedValue.pending = nil } }
        ), titleVisibility: .visible, presenting: request.wrappedValue.pending) { action in
            Button("Discard Draft", role: .destructive) { action() }
            Button("Keep Editing", role: .cancel) {}
        }
    }
}

struct TrackingMenu: View {
    let mode: TrackingMode
    let select: @MainActor (TrackingMode) -> Void

    var body: some View {
        Menu("Track by") {
            Picker("Track by", selection: Binding(get: { mode }, set: select)) {
                Text("Reps").tag(TrackingMode.reps)
                Text("Time").tag(TrackingMode.time)
            }
            .pickerStyle(.inline)
        }
    }
}
