import CryptoKit
import Foundation
import GrayedCore
import GrayedStore
import Observation

enum AppCommandError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        "The local database is not open."
    }
}

@MainActor
@Observable
final class AppContainer {
    /// Stable owner for local reads, writes, and outbox rows. Logging does not wait on Clerk.
    static let localOwnerId = "local"
    let ownerId: String
    let health = HealthImport()
    private(set) var syncing = false
    private(set) var readyForDeviceMerge = false
    private(set) var syncMessage = "Saved on this device."
    private(set) var showSyncNotice = false
    private(set) var customExercises: [Exercise] = []
    private var syncRequested = false
    private var scheduledSync: Task<Void, Never>?

    let config: AppConfig
    let authService: ClerkAuthService
    let database: DatabaseManager?
    let store: GrayedStore?
    let transport: URLSessionSyncTransport?
    private(set) var startupError: String?
    private(set) var workoutCount: Int = 0
    // Incomplete text (including a trailing decimal) survives navigation within this session.
    var activeSetDrafts: [String: SetDraft] = [:]
    private(set) var activeWorkout: WorkoutAggregate?
    private(set) var history: [WorkoutAggregate] = []
    private(set) var places: [Place] = []
    private(set) var machines: [Machine] = []
    private(set) var legacyMachineLifts: [String: Set<String>] = [:]
    private var templateNames: [String: String] = [:]

    func templateName(for id: String?) -> String? {
        id.flatMap { templateNames[$0] }
    }

    private(set) var templates: [TemplateAggregate] = []
    private(set) var settings: UserSettings

    init(config: AppConfig = .load(), service: ClerkAuthService? = nil, account: String? = nil) {
        let ownerId = account ?? Self.localOwnerId
        self.ownerId = ownerId
        self.config = config
        let auth = service ?? ClerkAuthService(config: config)
        self.authService = auth
        self.settings = UserSettings(ownerId: ownerId, createdAt: 0, updatedAt: 0)

        do {
            var dbURL = try DatabaseManager.defaultDatabaseURL()
            // Guest data stays in the original file. Session changes never
            // relabel its rows or enqueue them against a different account.
            if let account {
                let scope = [config.clerkPublishableKey ?? "", config.convexSiteURL?.absoluteString ?? "", account]
                    .joined(separator: "|")
                let hash = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
                dbURL = dbURL.deletingLastPathComponent().appendingPathComponent("account-\(hash).sqlite")
            }
            let dbManager = try DatabaseManager.open(atPath: dbURL.path)
            let localStore = GrayedStore(database: dbManager)
            self.database = dbManager
            self.store = localStore

            if let account, let baseURL = config.convexSiteURL {
                self.transport = URLSessionSyncTransport(
                    baseURL: baseURL, tokenProvider: ClerkAuthService.AccountToken(accountId: account)
                )
            } else {
                self.transport = nil
            }
            reloadLocal(schedule: false)
        } catch {
            self.database = nil
            self.store = nil
            self.transport = nil
            self.startupError = error.localizedDescription
        }
    }

    func name(for exerciseId: String) -> String {
        customExercises.first { $0.id == exerciseId }?.name ?? WorkoutFormat.name(for: exerciseId)
    }

    private func scheduleSync() {
        guard transport != nil else { return }
        scheduledSync?.cancel()
        scheduledSync = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.scheduledSync = nil
            await self?.sync()
        }
    }

    func sync() async {
        guard let transport, let store, authService.signedInAccountId == ownerId else { return }
        guard !syncing else { syncRequested = true; return }
        syncing = true
        readyForDeviceMerge = false
        showSyncNotice = true
        defer {
            syncing = false
            reloadLocal(schedule: false)
            if syncRequested { syncRequested = false; scheduleSync() }
        }
        do {
            var status = try await transport.importPage()
            while status == .more {
                try Task.checkCancellation()
                status = try await transport.importPage()
            }
            if status == .needsReview {
                syncMessage = "We couldn’t safely match your old account. Your changes are saved on this device."
                return
            }
            let engine = SyncEngine(store: store, transport: transport)
            let result = try await engine.sync(accountId: ownerId)
            if result.pull.pagesFetched == 50 { syncRequested = true }
            // Never compare with a partial library during legacy import or a failed pull.
            readyForDeviceMerge = !syncRequested && authService.signedInAccountId == ownerId
            showSyncNotice = status == .noMatch
            syncMessage = status == .noMatch
                ? "Synced. No previous account found for this email."
                : "Synced at " + Date().formatted(date: .omitted, time: .shortened)
        } catch SyncTransportError.pendingChanges {
            syncRequested = true
        } catch SyncTransportError.unauthorized {
            syncMessage = "Sync paused. Check that your email is verified and sign in again."
        } catch {
            syncMessage = "Couldn’t sync. Your changes are saved on this device. Try again when connected."
        }
    }

    func reloadLocal(schedule: Bool = true) {
        guard let store else { return }
        if schedule { scheduleSync() }
        customExercises = (try? store.customExercises(ownerId: ownerId)) ?? []
        places = (try? store.fetchPlaces(ownerId: ownerId)) ?? []
        machines = (try? store.fetchMachines(ownerId: ownerId)) ?? []
        legacyMachineLifts = (try? store.legacyMachineLifts(ownerId: ownerId)) ?? [:]
        // Keep titles available for sessions whose source template has been deleted.
        let allTemplates = (try? store.fetchTemplates(ownerId: ownerId, includeDeleted: true)) ?? []
        templateNames = Dictionary(uniqueKeysWithValues: allTemplates.map { ($0.template.id, $0.template.name) })
        templates = allTemplates.filter { $0.template.deletedAt == nil }
        let previous = activeWorkout
        activeWorkout = try? store.fetchActiveWorkout(ownerId: ownerId)
        if !activeSetDrafts.isEmpty {
            // A pull can change the mode while a numeric draft is on screen.
            for row in activeWorkout?.exercises ?? [] {
                if let old = previous?.exercises.first(where: { $0.exercise.id == row.exercise.id }),
                   old.exercise.mode != row.exercise.mode {
                    for set in row.sets { activeSetDrafts[set.id]?.reps = "" }
                }
            }
            let pending = Set(activeWorkout?.exercises.flatMap { $0.sets.filter { !$0.isCompleted }.map(\.id) } ?? [])
            activeSetDrafts = activeSetDrafts.filter { pending.contains($0.key) }
        }
        history = (try? store.completedWorkouts(ownerId: ownerId)) ?? []
        health.reload(self)
        if let saved = try? store.fetchSettings(ownerId: ownerId) {
            settings = saved
        }
        workoutCount = history.count + (activeWorkout == nil ? 0 : 1)
    }

    func workout(id: String) -> WorkoutAggregate? {
        if activeWorkout?.workout.id == id { return activeWorkout }
        if let match = history.first(where: { $0.workout.id == id }) { return match }
        return try? store?.fetchOwnedWorkout(id: id, ownerId: ownerId)
    }

    func calculatorBar(for unit: WeightUnit) -> (hundredths: Int64, label: String) {
        if settings.barWeight.unit == unit {
            return (settings.barWeight.hundredths, "Saved \(settings.barWeight.formattedWithUnit) bar")
        }
        let standard = StandardPlates.config(for: unit).barHundredths
        let weight = Weight(hundredths: standard, unit: unit)
        return (standard, "Standard \(weight.formattedWithUnit) bar")
    }

    @discardableResult
    func startWorkout(templateId: String? = nil) throws -> WorkoutAggregate {
        let workout = try requireStore().activeOrNewWorkout(
            ownerId: ownerId,
            accountId: ownerId,
            templateId: templateId
        )
        reloadLocal()
        return workout
    }

    @discardableResult
    func replaceActiveWorkout(templateId: String? = nil) throws -> WorkoutAggregate {
        let workout = try requireStore().replaceActiveWorkout(
            ownerId: ownerId,
            accountId: ownerId,
            templateId: templateId
        )
        reloadLocal()
        return workout
    }

    func move(_ exercise: WorkoutExercise, to position: Int) throws -> WorkoutAggregate {
        let result = try requireStore().moveExercise(exercise.id, in: exercise.workoutId, to: position,
                                                     ownerId: ownerId, accountId: ownerId)
        reloadLocal()
        return result
    }

    func replace(_ exercise: WorkoutExercise, with id: String) throws -> WorkoutAggregate {
        let pending = activeWorkout?.exercises.first { $0.exercise.id == exercise.id }?.sets.filter { !$0.isCompleted } ?? []
        let result = try requireStore().replaceExercise(exercise.id, in: exercise.workoutId, with: id,
            unit: settings.defaultUnit, ownerId: ownerId, accountId: ownerId)
        for (old, new) in zip(pending, result.exercises[exercise.position].sets) {
            activeSetDrafts[new.id] = activeSetDrafts[old.id]
            if exercise.mode != result.exercises[exercise.position].exercise.mode {
                activeSetDrafts[new.id]?.reps = ""
            }
        }
        reloadLocal()
        return result
    }

    @discardableResult
    func addExercise(workoutId: String, exerciseId: String) throws -> WorkoutAggregate {
        let workout = try requireStore().addExercise(
            workoutId: workoutId,
            ownerId: ownerId,
            exerciseId: exerciseId,
            initialSetUnit: settings.defaultUnit,
            accountId: ownerId
        )
        reloadLocal()
        return workout
    }

    @discardableResult
    func addPendingSet(workoutId: String, workoutExerciseId: String) throws -> WorkoutAggregate {
        let workout = try requireStore().addPendingSet(
            workoutId: workoutId, ownerId: ownerId, workoutExerciseId: workoutExerciseId,
            unit: settings.defaultUnit, accountId: ownerId
        )
        reloadLocal()
        return workout
    }

    @discardableResult
    func applyPlates(workoutId: String, setId: String, weight: Weight, plates: StoredPlateComposition) throws -> WorkoutAggregate {
        let result = try requireStore().applyPlates(workoutId: workoutId, ownerId: ownerId, setId: setId,
                                                    weight: weight, plates: plates, accountId: ownerId)
        reloadLocal()
        return result
    }

    @discardableResult
    func logSet(workoutId: String, workoutExerciseId: String, setId: String, weight: Weight, reps: Int?, durationSeconds: Int?,
                plates: StoredPlateComposition?) throws -> WorkoutAggregate {
        let workout = try requireStore().logSet(
            workoutId: workoutId,
            ownerId: ownerId,
            workoutExerciseId: workoutExerciseId,
            setId: setId,
            weight: weight,
            reps: reps, durationSeconds: durationSeconds,
            plates: plates,
            accountId: ownerId
        )
        reloadLocal()
        return workout
    }

    @discardableResult
    func removeSet(workoutId: String, setId: String) throws -> WorkoutAggregate {
        let workout = try requireStore().removeSet(
            workoutId: workoutId,
            ownerId: ownerId,
            setId: setId,
            accountId: ownerId
        )
        reloadLocal()
        return workout
    }

    @discardableResult
    func removeExercise(workoutId: String, workoutExerciseId: String) throws -> WorkoutAggregate {
        let workout = try requireStore().removeExercise(
            workoutId: workoutId,
            ownerId: ownerId,
            workoutExerciseId: workoutExerciseId,
            accountId: ownerId
        )
        reloadLocal()
        return workout
    }

    @discardableResult
    func finishWorkout(workoutId: String) throws -> WorkoutAggregate {
        let workout = try requireStore().finishWorkout(
            workoutId: workoutId,
            ownerId: ownerId,
            accountId: ownerId
        )
        reloadLocal()
        return workout
    }

    func resumeWorkout(workoutId: String) throws {
        _ = try requireStore().resumeWorkout(workoutId: workoutId, ownerId: ownerId, accountId: ownerId)
        reloadLocal()
    }

    func discardWorkout(workoutId: String) throws {
        try requireStore().discardWorkout(
            workoutId: workoutId,
            ownerId: ownerId,
            accountId: ownerId
        )
        reloadLocal()
    }

    @discardableResult
    func saveFinishedWorkout(_ edited: WorkoutAggregate) throws -> WorkoutAggregate {
        let workout = try requireStore().saveFinishedWorkout(
            edited,
            ownerId: ownerId,
            accountId: ownerId
        )
        reloadLocal()
        return workout
    }

    func deleteWorkout(workoutId: String) throws {
        try requireStore().deleteWorkout(
            workoutId: workoutId,
            ownerId: ownerId,
            accountId: ownerId
        )
        reloadLocal()
    }

    func savePreferences(unit: WeightUnit, barHundredths: Int64, weeklyGoal: Int) throws {
        let store = try requireStore()
        let now = GrayedStore.nowMilliseconds()
        var next = settings
        if next.createdAt == 0 { next.createdAt = now }
        next.ownerId = ownerId
        next.weeklyGoal = weeklyGoal
        next.defaultUnit = unit
        next.barWeight = Weight(hundredths: barHundredths, unit: unit)
        next.updatedAt = now
        try store.saveSettings(next, accountId: ownerId)
        reloadLocal()
    }

    func savePlace(id: String?, name: String, isDefault: Bool) throws {
        let now = GrayedStore.nowMilliseconds()
        let old = places.first { $0.id == id }
        let place = Place(id: id ?? UUID().uuidString, ownerId: ownerId, name: name,
                          isDefault: isDefault, createdAt: old?.createdAt ?? now, updatedAt: now)
        try requireStore().savePlace(place, accountId: ownerId)
        reloadLocal()
    }

    func saveMachine(id: String?, placeId: String, name: String) throws {
        let now = GrayedStore.nowMilliseconds()
        let old = machines.first { $0.id == id }
        let machine = Machine(id: id ?? UUID().uuidString, ownerId: ownerId, placeId: placeId,
                              exerciseId: old?.exerciseId, name: name, createdAt: old?.createdAt ?? now, updatedAt: now)
        try requireStore().saveMachine(machine, accountId: ownerId)
        reloadLocal()
    }

    func addAndSelectMachine(for exercise: WorkoutExercise, placeId: String,
                             name: String, existingId: String? = nil) throws -> WorkoutAggregate {
        let workout = try requireStore().addAndSelectMachine(
            workoutId: exercise.workoutId, workoutExerciseId: exercise.id, placeId: placeId,
            name: name, existingId: existingId, ownerId: ownerId
        )
        reloadLocal()
        return workout
    }

    func saveMachinePreference(for exercise: WorkoutExercise) throws {
        try requireStore().saveMachinePreference(workoutId: exercise.workoutId, workoutExerciseId: exercise.id,
                                                  ownerId: ownerId)
        reloadLocal()
    }

    func machines(for lift: String, at gym: String) -> [Machine] {
        machines.filter {
            $0.isAvailable(for: lift, owner: ownerId, gym: gym,
                           previousLifts: legacyMachineLifts[$0.id] ?? [])
        }
    }

    func updateTemplateTargets(workoutId: String) throws -> Bool {
        let updated = try requireStore().updateTemplateTargets(workoutId: workoutId, ownerId: ownerId)
        reloadLocal()
        return updated
    }

    func changeTracking(_ mode: TrackingMode, exercise: WorkoutExercise) throws -> WorkoutAggregate {
        let result = try requireStore().changeTracking(mode, exerciseId: exercise.id,
                                                      workoutId: exercise.workoutId, ownerId: ownerId)
        reloadLocal()
        return result
    }

    func deleteTemplate(_ template: Template) throws {
        guard template.ownerId == ownerId else { throw WorkoutCommandError.wrongOwner }
        try requireStore().deleteTemplate(id: template.id, ownerId: ownerId)
        reloadLocal()
    }

    func saveTemplate(_ template: TemplateAggregate, trackingChanges: [String: TrackingMode] = [:]) throws {
        try requireStore().saveTemplateAggregate(template, accountId: ownerId, trackingChanges: trackingChanges)
        reloadLocal()
    }

    func switchPlace(workoutId: String, placeId: String?) throws -> WorkoutAggregate {
        let result = try requireStore().switchPlace(workoutId: workoutId, placeId: placeId, ownerId: ownerId)
        scheduleSync()
        activeWorkout = result
        return result
    }

    func selectMachine(workoutId: String, exerciseId: String, machineId: String?) throws -> WorkoutAggregate {
        let result = try requireStore().selectMachine(workoutId: workoutId, workoutExerciseId: exerciseId,
                                                      machineId: machineId, ownerId: ownerId)
        scheduleSync()
        activeWorkout = result
        return result
    }

    func updateNote(workoutId: String, exerciseId: String, note: String) throws {
        try requireStore().updateStickyNote(workoutId: workoutId, workoutExerciseId: exerciseId,
                                           note: note, ownerId: ownerId)
        reloadLocal()
    }

    private func requireStore() throws -> GrayedStore {
        guard let store else { throw AppCommandError.unavailable }
        return store
    }
}
