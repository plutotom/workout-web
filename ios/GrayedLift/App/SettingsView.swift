import AuthenticationServices
import ClerkKit
import GrayedCore
import GrayedStore
import UniformTypeIdentifiers
import SwiftUI

struct SettingsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var unit: WeightUnit = .lb
    @State private var barDrafts: [WeightUnit: String] = [:]
    @State private var barText = ""
    @State private var weeklyGoal = 3
    @State private var hasLoaded = false
    @State private var actionError: String?

    var body: some View {
        Form {
            NavigationLink {
                ExerciseLibraryView()
            } label: {
                Label("Exercises", systemImage: "dumbbell")
            }
            .frame(minHeight: 44)
            NavigationLink {
                HealthSettings(health: container.health)
            } label: {
                let state = container.health.state
                LabeledContent {
                    Text(state.connected ? (state.automatic ? "Automatic" : "Manual") : "Not connected")
                        .font(.subheadline)
                } label: {
                    Label("Apple Health", systemImage: "heart.fill")
                }
            }
            Section("Default unit") {
                Picker("Unit", selection: Binding(
                    get: { unit },
                    set: { next in
                        barDrafts[unit] = barText
                        unit = next
                        barText = barDrafts[next] ?? barText(for: next)
                    }
                )) {
                    Text("Pounds").tag(WeightUnit.lb)
                    Text("Kilograms").tag(WeightUnit.kg)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Section("Bar weight (\(unit.rawValue))") {
                TextField("Empty bar weight", text: $barText)
                    .keyboardType(.decimalPad)
                    .frame(minHeight: 44)
                Text("The plate calculator includes this bar weight. Logged sets keep their original units.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section("Workout goal") {
                Stepper("Workouts per week: \(weeklyGoal)", value: $weeklyGoal, in: 1...7)
                    .frame(minHeight: 44)
            }
            Section {
                NavigationLink {
                    PlacesView()
                } label: {
                    Label("Gyms and Machines", systemImage: "building.2")
                }
                .frame(minHeight: 44)
            }
            BackupImportSection(onRestore: load)
            if container.authService.configurationState == .configured {
                AccountSettingsSection()
            } else {
                Section("Account") {
                    Label("Saved on this device", systemImage: "iphone")
                    Text("Sign-in and sync are unavailable in this build.").foregroundStyle(.secondary)
                }
            }
        }
        .liftForm()
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            ActionBar { PrimaryAction("Save Settings", action: save) }
        }
        .alert("Couldn’t save settings", isPresented: errorPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .onAppear {
            guard !hasLoaded else { return }
            load()
            hasLoaded = true
        }
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })
    }

    private func load() {
        unit = container.settings.defaultUnit
        barText = barText(for: unit)
        weeklyGoal = min(max(container.settings.weeklyGoal, 1), 7)
    }

    private func barText(for unit: WeightUnit) -> String {
        if container.settings.barWeight.unit == unit {
            return WeightInput.text(for: container.settings.barWeight)
        }
        let standard = StandardPlates.config(for: unit).barHundredths
        return WeightInput.text(for: Weight(hundredths: standard, unit: unit))
    }

    private func save() {
        guard let hundredths = WeightInput.hundredths(from: barText) else {
            actionError = "Enter a bar weight."
            return
        }
        do {
            try container.savePreferences(
                unit: unit,
                barHundredths: hundredths,
                weeklyGoal: weeklyGoal
            )
            dismiss()
        } catch {
            actionError = error.localizedDescription
        }
    }
}

private struct AccountSettingsSection: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.showDeviceWorkouts) private var showDeviceWorkouts
    @Environment(Clerk.self) private var clerk
    @State private var signingOut = false
    @State private var signingIn = false
    @State private var confirmSignOut = false
    @State private var signOutError: String?

    var body: some View {
        Section("Account") {
            if let email = clerk.user?.primaryEmailAddress?.emailAddress {
                LabeledContent("Signed in", value: email)
            }
            if clerk.session != nil {
                if showDeviceWorkouts.wrappedValue {
                    Button("Show Account Workouts") { showDeviceWorkouts.wrappedValue = false }
                } else {
                    if container.syncing {
                        ProgressView("Syncing workouts…")
                    } else if container.transport != nil {
                        Text(container.syncMessage).font(.footnote).foregroundStyle(.secondary)
                        Button("Sync Now") { Task { await container.sync() } }
                    } else {
                        Text("Sync unavailable in this build.")
                    }
                    if container.transport != nil {
                        NavigationLink("Merge Device Workouts") { DeviceMergeView() }
                    }
                    Button("Show Device Workouts") { showDeviceWorkouts.wrappedValue = true }
                }
                Button("Sign Out", role: .destructive) {
                    confirmSignOut = true
                }
                .disabled(signingOut)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            } else {
                EmailAuthButton().disabled(signingIn)
                Button {
                    Task { await signIn() }
                } label: {
                    Label(signingIn ? "Signing in…" : "Sign in with Apple", systemImage: "apple.logo")
                }
                .disabled(signingIn || !clerk.isLoaded)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        }
        .confirmationDialog("Sign out?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) {
                Task { await signOut() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Workouts stay on this phone.")
        }
        .alert("Couldn’t update sign-in", isPresented: signOutErrorPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(signOutError ?? "")
        }
    }

    private var signOutErrorPresented: Binding<Bool> {
        Binding(get: { signOutError != nil }, set: { if !$0 { signOutError = nil } })
    }

    private func signIn() async {
        signingIn = true
        defer { signingIn = false }
        do {
            try await clerk.auth.signInWithApple()
            if clerk.session == nil {
                signOutError = "Apple sign-in finished without a session."
            }
        } catch let error as ASAuthorizationError where error.code == .canceled {
            return
        } catch {
            signOutError = error.localizedDescription
        }
    }

    private func signOut() async {
        signingOut = true
        defer { signingOut = false }
        do {
            try await clerk.auth.signOut()
        } catch {
            signOutError = error.localizedDescription
        }
    }
}

private struct BackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw DeviceBackup.ImportError.invalid }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct BackupImportSection: View {
    @Environment(AppContainer.self) private var current
    @State private var document: BackupDocument?
    @State private var exporting = false
    @State private var filename = ""
    @State private var saved = false
    @Environment(\.deviceLibrary) private var library
    @Environment(\.showDeviceWorkouts) private var showDeviceWorkouts
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    @State private var busy = false
    @State private var preview: DeviceBackup?
    @State private var result: DeviceBackup.Result?
    @State private var failure: String?
    let onRestore: () -> Void

    var body: some View {
        Section {
            if busy {
                ProgressView("Processing backup…")
            } else {
                if let library {
                    Button("Export Device Workouts", systemImage: "square.and.arrow.up") {
                        export(library, label: "Device")
                    }
                    .frame(minHeight: 44)
                }
                if current.ownerId != AppContainer.localOwnerId {
                    Button("Export Account Workouts", systemImage: "square.and.arrow.up") {
                        export(current, label: "Account")
                    }
                    .frame(minHeight: 44)
                }
                Button("Import Backup", systemImage: "square.and.arrow.down") { choosing = true }
                    .frame(minHeight: 44)
                #if targetEnvironment(simulator) && DEBUG
                if let file = stagedBackup, FileManager.default.fileExists(atPath: file.path) {
                    Button("Review Backup from Mac") { read(file) }
                }
                #endif
            }
        } header: {
            Text("Backups")
        } footer: {
            Text("Each file contains one library’s saved workouts, templates, equipment, settings and saved Apple Health summaries and decisions. Log any unfinished entries first. Keep the unencrypted JSON file private. Backups from either app restore to Device Workouts only.")
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: filename) { outcome in
            document = nil
            switch outcome {
            case .success: saved = true
            case .failure(let error): failure = error.localizedDescription
            }
        }
        .onChange(of: exporting) { _, visible in if !visible { document = nil } }
        .alert("Backup Saved", isPresented: $saved) {
            Button("OK", role: .cancel) {}
        } message: { Text(filename) }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.json]) { selection in
            switch selection {
            case .success(let url): read(url)
            case .failure(let error): failure = error.localizedDescription
            }
        }
        .alert("Import to Device Workouts?", isPresented: showing($preview), presenting: preview) { backup in
            Button("Import") { restore(backup) }
            Button("Cancel", role: .cancel) {}
        } message: { backup in
            Text("Templates: \(backup.templateCount)\nCompleted workouts: \(backup.workoutCount)\n\(backup.hasActiveWorkout ? "Includes a workout in progress." : "Unfinished or abandoned workouts skipped: " + String(backup.skippedCount))\n\nExisting records stay unchanged.")
        }
        .alert("Import Complete", isPresented: showing($result), presenting: result) { _ in
            Button("View Device Workouts") {
                showDeviceWorkouts.wrappedValue = true
                dismiss()
            }
        } message: { imported in
            Text("Templates added: \(imported.templates)\nWorkouts added: \(imported.workouts)\n\nExisting records were skipped.\(imported.skippedActive ? " Finish the current workout and import again to restore the in-progress workout." : "")")
        }
        .alert("Backup Failed", isPresented: showing($failure)) {
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    #if targetEnvironment(simulator) && DEBUG
    private var stagedBackup: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("workout-backup.json")
    }
    #endif

    private func showing<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func export(_ source: AppContainer, label: String) {
        guard let store = source.store else {
            failure = "This library is unavailable."
            return
        }
        let owner = source.ownerId
        busy = true
        Task {
            defer { busy = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try DeviceBackup.export(from: store, ownerId: owner)
                }.value
                guard !Task.isCancelled else { return }
                let stamp = Date.now.ISO8601Format().replacingOccurrences(of: ":", with: "-")
                filename = "Tiny Plates \(label) \(stamp).json"
                document = BackupDocument(data: data)
                exporting = true
            } catch { failure = error.localizedDescription }
        }
    }

    private func read(_ file: URL) {
        busy = true
        Task {
            defer { busy = false }
            do {
                preview = try await Task.detached(priority: .userInitiated) {
                    let access = file.startAccessingSecurityScopedResource()
                    defer { if access { file.stopAccessingSecurityScopedResource() } }
                    return try DeviceBackup.read(file)
                }.value
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func restore(_ backup: DeviceBackup) {
        guard let library, library.ownerId == AppContainer.localOwnerId, let store = library.store else {
            failure = "Device storage is unavailable."
            return
        }
        busy = true
        Task {
            defer { busy = false }
            do {
                let imported = try await Task.detached(priority: .userInitiated) {
                    try backup.restore(to: store)
                }.value
                library.reloadLocal(schedule: false)
                onRestore()
                result = imported
            } catch {
                failure = "The backup couldn’t be restored. No records were changed."
            }
        }
    }
}
