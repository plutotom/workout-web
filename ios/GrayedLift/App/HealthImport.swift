import Foundation
import GrayedCore
import GrayedStore
@preconcurrency import HealthKit
import Observation
import UserNotifications

@MainActor @Observable
final class HealthImport {
  static let kinds: [HKWorkoutActivityType: String] = [
    .running: "Running", .walking: "Walking", .cycling: "Cycling", .swimming: "Swimming",
    .hiking: "Hiking", .traditionalStrengthTraining: "Traditional strength",
    .functionalStrengthTraining: "Functional strength", .highIntensityIntervalTraining: "HIIT",
    .rowing: "Rowing", .yoga: "Yoga", .elliptical: "Elliptical", .pilates: "Pilates",
    .cardioDance: "Dance", .stairClimbing: "Stairs", .other: "Other",
  ]
  static let distances: [HKQuantityTypeIdentifier] = [
    .distanceWalkingRunning, .distanceCycling, .distanceSwimming, .distanceRowing,
  ]
  static let readTypes: Set<HKObjectType> = Set(
    (distances + [.activeEnergyBurned, .heartRate, .swimmingStrokeCount]).map {
      HKQuantityType($0) as HKObjectType
    } + [HKObjectType.workoutType(), HKSeriesType.workoutRoute()])
  let kit = HKHealthStore()
  var state = HealthLedger()
  var status = ""
  struct Receipt {
    let id = UUID()
    let owner: String
    let message: String
    let before, after: [String: HealthEntry]
  }
  var receipt: Receipt?
  private var awaitingLift = Set<String>()

  func saveReview(_ next: HealthLedger, ids: Set<String>, message: String) -> Bool {
    guard let owner = app?.ownerId, valid else { return false }
    let before = state.entries.filter { ids.contains($0.key) }
    guard commit(next) else { return false }
    let result = Receipt(
      owner: owner, message: message, before: before,
      after: state.entries.filter { ids.contains($0.key) })
    receipt = result
    Task {
      try? await Task.sleep(for: .seconds(7))
      if receipt?.id == result.id { receipt = nil }
    }
    return true
  }
  func undoReview() {
    guard let receipt, receipt.owner == app?.ownerId, valid else { return }
    var next = state
    guard receipt.after.allSatisfy({ next.entries[$0.key] == $0.value }) else {
      self.receipt = nil
      return
    }
    for (id, entry) in receipt.before {
      if case .linked(let lift) = entry.decision, let other = next.linked(to: lift), other.id != id
      {
        return
      }
      next.entries[id] = entry
    }
    if commit(next) { self.receipt = nil }
  }
  func title(_ row: WorkoutAggregate) -> String {
    row.workout.details?.title ?? app?.templates.first { $0.template.id == row.workout.templateId }?
      .template.name ?? "Quick Start"
  }
  private func notify(_ entry: HealthEntry) {
    guard !entry.automaticActivityMatch, state.notify, state.automatic,
      Date().timeIntervalSince(entry.end) <= 7200
    else { return }
    let content = UNMutableNotificationContent()
    if case .linked(let id) = entry.decision, let lift = rows.first(where: { $0.workout.id == id })
    {
      content.title = "Workout matched"
      content.body = "Apple Watch data added to " + title(lift)
    } else if entry.visible {
      content.title = "Workout imported"
      content.body = entry.kind + " · " + WorkoutFormat.duration(entry.duration)
    } else {
      return
    }
    if let energy = entry.energy {
      content.body += " · " + energy.formatted(.number.precision(.fractionLength(0))) + " kcal"
    }
    content.threadIdentifier = "health-import"
    UNUserNotificationCenter.current().add(
      .init(identifier: "health-import-" + entry.id, content: content, trigger: nil),
      withCompletionHandler: nil)
  }
  var browse: [HealthEntry] = []
  var preview: HealthLedger?
  var busy = false
  private var observer: HKObserverQuery?
  private var generation = UUID()
  weak var app: AppContainer?
  private var active = false
  private var retryPending = false
  private var valid: Bool {
    guard active, let app else { return false }
    return app.ownerId == AppContainer.localOwnerId
      || app.authService.signedInAccountId == app.ownerId
  }
  var rows: [WorkoutAggregate] {
    guard let app else { return [] }
    return app.history + [app.activeWorkout].compactMap { $0 }
  }
  func reload(_ app: AppContainer) {
    self.app = app
    do {
      guard var saved = try app.store?.health(app.ownerId) else { return }
      if saved.revision == nil && state.revision == nil { return }
      if state != saved { preview = nil }
      state = saved
      if saved.connected {
        saved.reconcile([], workouts: rows)
        if saved != state, commit(saved) {
          for id in Array(awaitingLift) {
            if let item = saved.entries[id], item.autoLinked {
              awaitingLift.remove(id)
              notify(item)
            }
          }
        }
      }
    } catch { status = "Couldn’t open Health history." }
  }
  @discardableResult func commit(_ next: HealthLedger) -> Bool {
    guard let app, let store = app.store else { return false }
    do {
      state = try store.saveHealth(next, owner: app.ownerId)
      return true
    } catch {
      status = "Changes couldn’t be saved. Retry sync."
      return false
    }
  }
  func change(_ edit: (inout HealthLedger) -> Void) {
    var next = state
    edit(&next)
    if commit(next) { preview = nil }
  }
  func stop() {
    receipt = nil
    awaitingLift.removeAll()
    active = false
    if observer != nil { kit.disableBackgroundDelivery(for: .workoutType()) { _, _ in } }
    generation = UUID()
    if let observer { kit.stop(observer) }
    observer = nil
    browse = []
    preview = nil
    retryPending = false
    busy = false
  }
  func start() {
    active = true
    guard valid, state.connected, state.automatic, observer == nil,
      HKHealthStore.isHealthDataAvailable()
    else { return }
    let query = HKObserverQuery(sampleType: .workoutType(), predicate: nil) {
      [weak self] _, done, _ in
      // HealthKit transfers this one-shot completion to the observer callback.
      nonisolated(unsafe) let finish = done
      Task { @MainActor in
        await self?.fetch()
        finish()
      }
    }
    observer = query
    kit.execute(query)
    kit.enableBackgroundDelivery(for: .workoutType(), frequency: .immediate) { _, _ in }
  }
  func disconnect() {
    change {
      $0.connected = false
      $0.automatic = false
      $0.anchor = nil
      $0.notify = false
    }
    stop()
    active = true
    status = ""
  }
  func accept(manualOnly: Bool = false) {
    guard valid, var next = preview else { return }
    if manualOnly { next = state }
    next.connected = true
    next.automatic = !manualOnly
    if !manualOnly { next.lastSync = Date() }
    next.reconcile([], workouts: rows)
    guard commit(next) else { return }
    preview = nil
    start()
  }
  func fetch(previewing: Bool = false, browsing: Bool = false, reset: Bool = false) async {
    if busy {
      retryPending = true
      return
    }
    guard valid, previewing || state.connected && (browsing || state.automatic || reset) else {
      return
    }
    guard HKHealthStore.isHealthDataAvailable() else {
      status = "Apple Health unavailable."
      return
    }
    let token = generation
    busy = true
    defer {
      if token == generation {
        busy = false
        if retryPending {
          retryPending = false
          Task { await fetch() }
        }
      }
    }
    do {
      if previewing || browsing || reset {
        try await kit.requestAuthorization(toShare: [], read: Self.readTypes)
      }
      guard valid, token == generation else { return }
      let since = state.since
      let revision = state.revision
      let predicate = HKQuery.predicateForSamples(
        withStart: browsing ? nil : since, end: nil, options: .strictStartDate)
      let data = previewing || browsing || reset ? nil : state.anchor
      let anchor = data.flatMap {
        try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: $0)
      }
      let descriptor = HKAnchoredObjectQueryDescriptor(
        predicates: [.workout(predicate)], anchor: anchor)
      let result = try await descriptor.result(for: kit)
      guard valid, token == generation, revision == state.revision, since == state.since,
        !Task.isCancelled
      else { return }
      let items = result.addedSamples.compactMap { sample -> HealthEntry? in
        let source = sample.sourceRevision.source
        guard source.bundleIdentifier.hasPrefix("com.apple."), sample.endDate <= Date() else {
          return nil
        }
        return HealthEntry(
          id: sample.uuid.uuidString, kind: Self.kinds[sample.workoutActivityType] ?? "Other",
          source: source.name, bundle: source.bundleIdentifier,
          syncID: sample.metadata?[HKMetadataKeySyncIdentifier] as? String,
          start: sample.startDate, end: sample.endDate, duration: sample.duration,
          distance: Self.distances.compactMap {
            sample.statistics(for: HKQuantityType($0))?.sumQuantity()?.doubleValue(for: .meter())
          }.max(),
          energy: sample.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?
            .doubleValue(for: .kilocalorie()))
      }
      status =
        items.isEmpty
        ? "No new readable workouts. Access may be limited." : "Read \(items.count) workouts."
      if browsing || previewing { browse = items.sorted { $0.start > $1.start } }
      if browsing { return }
      var next = state
      for deletion in result.deletedObjects {
        let id = deletion.uuid.uuidString.lowercased()
        if next.entries[id]?.decision == .waiting {
          next.entries[id] = nil
        } else if next.entries[id] != nil {
          status = "Some originals are unavailable. Saved summaries retained."
        }
      }
      next.reconcile(items, workouts: rows)
      next.anchor = try NSKeyedArchiver.archivedData(
        withRootObject: result.newAnchor, requiringSecureCoding: true)
      if previewing {
        preview = next
        return
      }
      let fresh = items.filter {
        state.entries[$0.id] == nil && Date().timeIntervalSince($0.end) <= 7200
      }
      next.lastSync = Date()
      guard commit(next), next.notify, anchor != nil else { return }
      for item in fresh {
        guard let entry = next.entries[item.id] else { continue }
        if entry.strength && (entry.decision == .waiting || entry.decision == .review) {
          awaitingLift.insert(item.id)
        } else {
          notify(entry)
        }
      }
    } catch {
      guard valid, token == generation else { return }
      status = "Couldn’t read Health. Unlock your phone and retry Sync Now."
      if !previewing && !browsing { change { $0.anchor = nil } }
    }
  }
}
