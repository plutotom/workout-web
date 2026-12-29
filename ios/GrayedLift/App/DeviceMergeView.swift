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
    @State private var selected: Set<String> = []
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
                if proposal != next { selected = [] }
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
                LabeledContent("New workouts", value: "\(plan.workoutCount)")
                LabeledContent("Possible duplicates", value: "\(plan.matches.count)")
                if plan.templateCount > 0 {
                    DisclosureGroup("New templates (\(plan.templateCount))") {
                        ForEach(plan.templateNames, id: \.self) { Text($0) }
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

        if !plan.matches.isEmpty {
            Section {
                ForEach(plan.matches) { match in
                    Toggle(isOn: Binding(get: { selected.contains(match.id) }, set: { keep in
                        if keep { selected.insert(match.id) } else { selected.remove(match.id) }
                    })) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Keep both").font(.headline)
                            summary("Device", match.device, in: device)
                            summary("Account", match.account, in: account)
                        }
                    }
                }
            } header: {
                Text("Possible duplicates")
            } footer: {
                Text("These workouts overlap or start within five minutes. Leave a switch off to keep only the account copy in your account.")
            }
        }

        Section {
            if !plan.isEmpty {
                Button("Merge into Account") { apply(plan) }
                    .disabled(!plan.hasAdditions && selected.isEmpty)
            }
            Button(plan.isEmpty ? "Done" : "Keep Separate") { dismiss() }
        } footer: {
            Text("Merging copies these items, including workout and template notes, to your signed-in account for cloud sync. Originals stay on this device. You can return to this review in Settings.")
        }
    }

    private func summary(_ label: String, _ row: WorkoutAggregate, in library: AppContainer?) -> some View {
        let start = Date(timeIntervalSince1970: Double(row.workout.startedAt) / 1_000)
        let sets = row.exercises.flatMap(\.sets).filter(\.isCompleted).count
        let name = row.workout.details?.title
            ?? library?.templates.first(where: { $0.template.id == row.workout.templateId })?.template.name
            ?? row.exercises.first.map { library?.name(for: $0.exercise.exerciseId) ?? "Workout" } ?? "Quick Start"
        return Text("\(label) · \(start.formatted(date: .abbreviated, time: .shortened))\n\(name) · \(sets) sets")
            .font(.caption).foregroundStyle(.secondary)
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
