import ClerkKit
import GrayedCore
import GrayedStore
import SwiftUI

/// Offer once per account, after sign-in and the complete legacy import.
struct DeviceMergePrompt: ViewModifier {
    @Environment(AppContainer.self) private var account
    @Environment(\.deviceLibrary) private var device
    @State private var present = false
    let atHome: Bool

    func body(content: Content) -> some View {
        content
            .task(id: atHome && account.readyForDeviceMerge && account.activeWorkout == nil) {
                guard atHome, account.readyForDeviceMerge, account.activeWorkout == nil,
                      let device, let local = device.store, let destination = account.store,
                      !device.history.isEmpty || !device.templates.isEmpty || !device.places.isEmpty
                        || !device.customExercises.isEmpty || !device.machines.isEmpty else { return }
                let owner = account.ownerId
                let key = "offeredDeviceMerge.\(owner)"
                guard !UserDefaults.standard.bool(forKey: key) else { return }
                let available = await Task.detached {
                    try? DeviceMerge.preview(device: local, account: destination, accountId: owner).isEmpty == false
                }.value
                guard !Task.isCancelled, available == true,
                      account.authService.signedInAccountId == owner else { return }
                UserDefaults.standard.set(true, forKey: key)
                present = true
            }
            .sheet(isPresented: $present) { NavigationStack { DeviceMergeView() } }
    }
}

struct DeviceMergeView: View {
    @Environment(AppContainer.self) private var account
    @Environment(\.deviceLibrary) private var device
    @Environment(\.dismiss) private var dismiss
    @Environment(Clerk.self) private var clerk
    @State private var proposal: DeviceMerge?
    @State private var decisions: [String: CopyChoice] = [:]
    @State private var undo: (id: String, previous: CopyChoice?)?
    @State private var confirming = false
    private var selected: Set<String> { Set(decisions.filter { $0.value == .both }.keys) }
    @State private var error: String?
    @State private var merged = false

    var body: some View {
        Form {
            if merged {
                Section {
                    Label("Saved in Account Workouts", systemImage: "checkmark.circle.fill")
                    Text("Your originals are still in Device Workouts. Check sync status in Settings.")
                    Button("Done") { dismiss() }
                }
            } else if device?.store == nil || account.store == nil {
                Text("Couldn’t open both libraries. Reopen the app and try again.")
            } else if !account.readyForDeviceMerge {
                if account.syncing {
                    ProgressView("Checking account history…")
                } else {
                    Text("Sync your account before comparing libraries.")
                    Text(account.syncMessage).foregroundStyle(.secondary)
                    Button("Sync Now") { Task { await account.sync() } }
                }
            } else if let proposal {
                review(proposal)
            } else if error == nil {
                ProgressView("Comparing workouts…")
            }
        }
        .liftForm()
        .safeAreaInset(edge: .bottom) {
            if let undo, !merged, account.readyForDeviceMerge {
                HStack {
                    Text("Review saved").font(.subheadline)
                    Spacer()
                    Button("Undo") {
                        decisions[undo.id] = undo.previous
                        self.undo = nil
                    }.frame(minHeight: 44)
                }.padding(.horizontal).background(.regularMaterial)
            }
        }
        .navigationTitle("Merge Device Workouts")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: account.readyForDeviceMerge) {
            guard !merged, account.readyForDeviceMerge, let local = device?.store,
                  let destination = account.store else { return }
            let owner = account.ownerId
            do {
                let next = try await Task.detached {
                    try DeviceMerge.preview(device: local, account: destination, accountId: owner)
                }.value
                guard !Task.isCancelled else { return }
                if proposal != next { decisions = [:]; undo = nil; confirming = false }
                proposal = next
            } catch {
                self.error = "Couldn’t compare the libraries. Try again from Settings."
            }
        }
        .alert("Couldn’t merge workouts", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil; dismiss() } }
        )) { Button("OK", role: .cancel) {} } message: { Text(error ?? "") }
    }

    @ViewBuilder
    private func review(_ plan: DeviceMerge) -> some View {
        Section {
            if let email = clerk.user?.primaryEmailAddress?.emailAddress {
                LabeledContent("Account", value: email)
            }
            LabeledContent("Account workouts", value: "\(plan.accountWorkoutCount)")
            if plan.isEmpty {
                Text("Nothing new to merge.")
            } else {
                if plan.workoutCount > 0 {
                    DisclosureGroup("New workouts (\(plan.workoutCount))") {
                        ForEach(plan.workouts.sorted { $0.workout.startedAt > $1.workout.startedAt }, id: \.workout.id) { row in
                            MergeRecording(row: row, library: device, source: "From this iPhone", color: .blue)
                        }
                    }
                }
                LabeledContent("Possible duplicates", value: "\(plan.matches.count)")
                if plan.templateCount > 0 {
                    DisclosureGroup("New templates (\(plan.templateCount))") {
                        ForEach(plan.templates, id: \.template.id) { item in
                            VStack(alignment: .leading) {
                                Text(item.template.name)
                                Text(item.exercises.isEmpty ? "No exercises" : item.exercises.map {
                                    device?.name(for: $0.exerciseId) ?? $0.exerciseId
                                }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                LabeledContent("Custom exercises", value: "\(plan.exerciseCount)")
                LabeledContent("Gyms and machines", value: "\(plan.placeCount + plan.machineCount)")
            }
            if plan.skippedWorkouts > 0 {
                LabeledContent("Workouts skipped", value: "\(plan.skippedWorkouts)")
            }
        } footer: {
            Text("Existing IDs are skipped. Active workouts, Apple Health data, external activities and settings stay on this device.")
        }

        let pending = plan.matches.filter { decisions[$0.id] == nil }
        let resolved = plan.matches.filter { decisions[$0.id] != nil }
        if !pending.isEmpty {
            Section {
                ForEach(pending) { match in reviewLink(match) }
            } header: {
                Text("Needs review (\(pending.count))")
            } footer: {
                Text("These workouts overlap or start within five minutes. Unreviewed pairs stay separate on your phone and in your account.")
            }
        }
        if !resolved.isEmpty {
            Section {
                ForEach(resolved) { match in reviewLink(match) }
            } header: {
                Text("Reviewed (\(resolved.count))")
            } footer: {
                Text("Tap a pair to change your choice before copying.")
            }
        }
        let additions = plan.workoutCount + selected.count
        Section {
            LabeledContent("Workouts to copy", value: "\(additions)")
            LabeledContent("Account workouts after copy", value: "\(plan.accountWorkoutCount + additions)")
            if plan.hasAdditions || !selected.isEmpty {
                Button("Copy to Account") { confirming = true }
                    .alert("Copy to Account Workouts?", isPresented: $confirming) {
                        Button("Copy to Account") { apply(plan) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Add \(additions) workouts, \(plan.templateCount) templates, \(plan.exerciseCount) custom exercises and \(plan.placeCount + plan.machineCount) gyms or machines. \(plan.matches.count - selected.count) possible duplicates won’t be copied. Nothing will be deleted or overwritten.")
                    }
            }
            Button(plan.isEmpty ? "Done" : "Keep Separate") { dismiss() }
        } header: {
            Text("Account preview")
        } footer: {
            Text("Copies include notes and sync to your account. Originals stay in Device Workouts. No sets are combined or deleted.")
        }
    }

    private func reviewLink(_ match: DeviceMerge.Match) -> some View {
        NavigationLink {
            PairReview(match: match, initial: decisions[match.id]) { choice in
                undo = (match.id, decisions[match.id])
                decisions[match.id] = choice
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(match.device.workout.healthStart.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                Text(mergeTitle(match.device, device) + " · " + mergeTitle(match.account, account))
                    .font(.subheadline).foregroundStyle(.secondary)
                Text(decisions[match.id]?.rawValue ?? "Compare workouts").font(.caption.bold()).foregroundStyle(.teal)
            }
        }
    }

    private func apply(_ plan: DeviceMerge) {
        guard !merged, account.readyForDeviceMerge, let local = device?.store, let destination = account.store,
              account.authService.signedInAccountId == account.ownerId else { return }
        do {
            try plan.apply(device: local, account: destination, accountId: account.ownerId, includeMatches: selected)
            merged = true
            account.reloadLocal()
        } catch {
            self.error = "Nothing was copied. Reopen this review from Settings to compare the latest data."
        }
    }
}

private enum CopyChoice: String, CaseIterable {
    case account = "Keep account workout only"
    case both = "Save as two workouts"

    var explanation: String {
        switch self {
        case .account: "Leave the device workout on this iPhone. Nothing is added to your account."
        case .both: "Copy the device workout to your account as a separate entry. Both count toward progress."
        }
    }
}

@MainActor
private func mergeTitle(_ row: WorkoutAggregate, _ library: AppContainer?) -> String {
    let title = row.workout.details?.title?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let title, !title.isEmpty, title != "traditionalStrengthTraining" { return title }
    return library?.templates.first { $0.template.id == row.workout.templateId }?.template.name
        ?? (title == "traditionalStrengthTraining" ? "Strength Training" : "Quick Start")
}

private struct MergeRecording: View {
    let row: WorkoutAggregate
    let library: AppContainer?
    let source: String
    let color: Color
    var interval: ClosedRange<Date>?

    var body: some View {
        let start = row.workout.healthStart
        let end = row.workout.healthEnd
        let sets = row.exercises.flatMap(\.sets).filter(\.isCompleted).count
        VStack(alignment: .leading, spacing: 5) {
            Text(source).font(.caption.bold()).foregroundStyle(color)
            Text(mergeTitle(row, library)).font(.headline)
            Text("\(start.formatted(date: .abbreviated, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))")
                .font(.subheadline).foregroundStyle(.secondary)
            if let interval {
                GeometryReader { geo in
                    let scale = geo.size.width / max(1, interval.upperBound.timeIntervalSince(interval.lowerBound))
                    Capsule().fill(color.opacity(0.12)).overlay(alignment: .leading) {
                        Capsule().fill(color).frame(width: max(1, end.timeIntervalSince(start) * scale))
                            .offset(x: start.timeIntervalSince(interval.lowerBound) * scale)
                    }
                }.frame(height: 5).accessibilityHidden(true)
            }
            DisclosureGroup("\(row.exercises.count) exercises · \(sets) logged sets") {
                ForEach(row.exercises, id: \.exercise.id) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(library?.name(for: item.exercise.exerciseId) ?? item.exercise.exerciseId).bold()
                        ForEach(item.sets.filter(\.isCompleted)) { set in
                            Text("\(set.weight.value.formatted()) \(set.weight.unit.rawValue) × \(set.measurementText)")
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
                }
                if let notes = row.workout.details?.notes, !notes.isEmpty { Text(notes) }
            }.font(.subheadline)
        }.padding(.vertical, 4)
    }
}

private struct PairReview: View {
    @Environment(AppContainer.self) private var account
    @Environment(\.deviceLibrary) private var device
    @Environment(\.dismiss) private var dismiss
    let match: DeviceMerge.Match
    let initial: CopyChoice?
    let save: (CopyChoice) -> Void
    @State private var selection: CopyChoice?
    private var choice: CopyChoice { selection ?? initial ?? .account }

    var body: some View {
        let start = min(match.device.workout.healthStart, match.account.workout.healthStart)
        let end = max(start, match.device.workout.healthEnd, match.account.workout.healthEnd)
        List {
            Section("Compare recordings") {
                MergeRecording(row: match.device, library: device, source: "On this iPhone", color: .blue, interval: start...end)
                MergeRecording(row: match.account, library: account, source: "Already in your account", color: .teal, interval: start...end)
            }
            Section("What should appear in your account?") {
                ForEach(CopyChoice.allCases, id: \.self) { option in
                    Button {
                        selection = option
                    } label: {
                        HStack {
                            Image(systemName: choice == option ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(choice == option ? Color.teal : .secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(option.rawValue).font(.body.weight(.medium))
                                Text(option.explanation).font(.caption).foregroundStyle(.secondary)
                            }
                        }.foregroundStyle(LiftStyle.ink).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.accessibilityAddTraits(choice == option ? .isSelected : [])
                }
            }
            Section(choice == .both ? "Account preview · 2 workouts" : "Account preview · 1 workout") {
                Label(mergeTitle(match.account, account), systemImage: "checkmark.circle")
                if choice == .both { Label(mergeTitle(match.device, device), systemImage: "plus.circle") }
            }
        }.liftForm().navigationTitle("Same workout?").navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                VStack {
                    PrimaryAction("Save Choice") { save(choice); dismiss() }
                    Text("Nothing is deleted. You can undo before copying.").font(.caption).foregroundStyle(.secondary)
                }.padding().background(.regularMaterial)
            }
    }
}
