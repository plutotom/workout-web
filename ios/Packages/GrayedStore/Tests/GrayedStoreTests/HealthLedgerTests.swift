import Foundation
import GRDB
import GrayedCore
import Testing

@testable import GrayedStore

@Suite("Private Apple Health history")
struct HealthLedgerTests {
  let lift = SampleData.completedWorkout
  func sample(
    _ id: String = "hk", kind: String = "Traditional strength", bundle: String = "com.apple.health",
    syncID: String? = nil, duration: Double = 3600
  ) -> HealthEntry? {
    HealthEntry(
      id: id, kind: kind, source: "Watch", bundle: bundle, syncID: syncID,
      start: lift.workout.healthStart, end: lift.workout.healthStart.addingTimeInterval(duration),
      duration: duration, distance: nil, energy: nil)
  }
  var initial: HealthLedger {
    var ledger = HealthLedger()
    ledger.since = .distantPast
    return ledger
  }

  @Test func refusesOwnWorkoutsAndInvalidIntervals() {
    for app in ["com.isaiahproctor.workout.local", "com.isaiahproctor.training"] {
      #expect(sample(bundle: app) == nil)
      #expect(sample(bundle: app + ".watchkitapp") == nil)
      #expect(sample(syncID: app + ":session:abc") == nil)
    }
    #expect(sample(duration: 0) == nil)
    #expect(sample(duration: 0.5) != nil)
  }

  @Test func delayedLiftSurvivesRestartAndUnlink() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    let watch = try #require(sample())
    var ledger = initial
    ledger.reconcile([watch], workouts: [])
    #expect(ledger.entries["hk"]?.decision == .waiting)
    try GrayedStore(database: .open(atPath: path.path)).saveHealth(ledger, owner: "A")
    let store = GrayedStore(database: try .open(atPath: path.path))
    var resumed = try store.health("A")
    #expect(try store.health("B").entries.isEmpty)
    resumed.reconcile([], workouts: [lift])
    #expect(resumed.linked(to: lift.workout.id)?.id == "hk")
    #expect(resumed.entries.values.filter(\.visible).isEmpty)
    resumed.entries["hk"]?.decision = .ignored
    resumed.entries["hk"]?.autoLinked = false
    resumed.reconcile([watch], workouts: [lift])
    #expect(resumed.entries["hk"]?.decision == .ignored)
    #expect(try store.fetchAllOutbox().isEmpty)
  }

  @Test func laterSourceAndAmbiguityRequireReview() throws {
    var ledger = initial
    let watch = try #require(sample())
    let other = try #require(sample("B", bundle: "com.apple.watch"))
    ledger.reconcile([watch], workouts: [lift])
    #expect(ledger.linked(to: lift.workout.id) != nil)
    ledger.reconcile([other], workouts: [lift])
    #expect(ledger.entries.values.allSatisfy { $0.decision == .review })
    ledger = initial
    ledger.reconcile([other], workouts: [lift])
    #expect(ledger.entries["b"]?.decision == .linked(lift.workout.id))
    ledger = initial
    ledger.reconcile([watch], workouts: [lift, lift])
    #expect(ledger.entries["hk"]?.decision == .review)
  }

  @Test func allActivitiesDeduplicateAndKeepChoices() throws {
    var ledger = initial
    let a = try #require(sample(kind: "Running"))
    let b = try #require(sample("B", kind: "Cycling", bundle: "com.apple.watch"))
    ledger.reconcile([a, b], workouts: [])
    #expect(ledger.entries.values.allSatisfy { $0.decision == .automatic })
    #expect(ledger.reviews.isEmpty)
    ledger.entries[a.id]?.decision = .separate
    ledger.entries[b.id]?.decision = .ignored
    ledger.reconcile([a, b, a], workouts: [lift])
    #expect(ledger.entries.values.filter(\.visible).count == 1)
    var legacy = lift
    var details = WorkoutDetails(
      title: nil, notes: nil, countsTowardGoals: nil, distanceMeters: nil, energyKcal: nil)
    details.externalId = "HK"
    legacy.workout.details = details
    ledger.reconcile([a], workouts: [legacy])
    #expect(ledger.entries[a.id]?.decision == .existing(lift.workout.id))
    #expect(!ledger.entries[a.id]!.visible)
  }

  @Test func failedCheckpointRollsBackAndBackupRequiresFreshConsent() throws {
    let store = GrayedStore(database: try .inMemory())
    var ledger = initial
    let a = try #require(sample(kind: "Walking"))
    ledger.connected = true
    ledger.anchor = Data([1])
    ledger.reconcile([a], workouts: [])
    ledger = try store.saveHealth(ledger, owner: "A")
    try store.database.writer.write { db in
      try db.execute(
        sql:
          "CREATE TRIGGER interrupt AFTER INSERT ON healthLedger BEGIN SELECT RAISE(ABORT,'interrupt'); END"
      )
    }
    var next = ledger
    next.anchor = Data([2])
    next.entries[a.id]?.decision = .ignored
    #expect(throws: DatabaseError.self) { try store.saveHealth(next, owner: "A") }
    #expect(try store.health("A") == ledger)
    let data = try DeviceBackup.export(from: store, ownerId: "A")
    let backup = try JSONDecoder().decode(DeviceBackup.self, from: data)
    let local = GrayedStore(database: try .inMemory())
    _ = try backup.restore(to: local)
    _ = try backup.restore(to: local)
    let restored = try local.health("local")
    #expect(restored.entries == ledger.entries)
    #expect(!restored.connected && restored.anchor == nil)
    #expect(try local.health("A").entries.isEmpty)
  }

  @Test func revokedAccessAndExcludedSourcesPreserveHistory() throws {
    var ledger = initial
    let a = try #require(sample(kind: "Running"))
    ledger.excluded.insert(a.bundle)
    ledger.reconcile([a], workouts: [])
    #expect(ledger.entries.isEmpty)
    ledger.excluded.removeAll()
    ledger.reconcile([a], workouts: [])
    ledger.reconcile([], workouts: [])
    #expect(ledger.entries[a.id]?.visible == true)
    let store = GrayedStore(database: try .inMemory())
    let prior = try store.saveHealth(ledger, owner: "A")
    var disconnected = prior
    disconnected.connected = false
    disconnected.entries[a.id]?.decision = .ignored
    try store.saveHealth(disconnected, owner: "A")
    #expect(throws: StoreError.self) { try store.saveHealth(prior, owner: "A") }
    #expect(try store.health("A").entries[a.id]?.decision == .ignored)
  }

  @Test func legacyBackupPreservesIdentity() throws {
    let root = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { url, _ in
      url.deletingLastPathComponent()
    }
    let data = try Data(
      contentsOf: root.appendingPathComponent(
        "src/lib/fixtures/import-compat/ios-backup-v1-original.json"))
    var file = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    var sessions = try #require(file["sessions"] as? [[String: Any]])
    sessions[0]["externalId"] = "hk"
    sessions[0]["externalProvider"] = "apple_health"
    sessions[0]["sessionKind"] = "tracked"
    sessions[0]["sourceName"] = "Watch"
    file["sessions"] = sessions
    let backup = try JSONDecoder().decode(
      DeviceBackup.self, from: JSONSerialization.data(withJSONObject: file))
    let store = GrayedStore(database: try .inMemory())
    _ = try backup.restore(to: store)
    let history = try store.completedWorkouts(ownerId: "local")
    let row = try #require(history.first)
    #expect(row.workout.details?.sourceName == "Watch")
    var ledger = initial
    let watch = try #require(sample())
    ledger.reconcile([watch], workouts: history)
    #expect(ledger.linked(to: row.workout.id)?.id == watch.id)
    ledger.entries[watch.id]?.decision = .ignored
    ledger.reconcile([watch], workouts: history)
    #expect(ledger.linked(to: row.workout.id) == nil)
  }
}

extension HealthLedgerTests {
  @Test func reassessHistoricalReviewsSilently() throws {
    var ledger = initial
    var third = try #require(sample("strava", bundle: "com.strava"))
    third.decision = .review
    ledger.entries[third.id] = third
    var watch = try #require(
      HealthEntry(
        id: "watch", kind: "Traditional strength", source: "Watch", bundle: "com.apple.health",
        syncID: nil, start: lift.workout.healthStart.addingTimeInterval(-120),
        end: lift.workout.healthEnd.addingTimeInterval(360), duration: 4080, distance: nil,
        energy: nil))
    watch.decision = .review
    ledger.entries[watch.id] = watch
    ledger.reconcile([third], workouts: [lift])
    #expect(ledger.entries[third.id] == nil)
    #expect(ledger.linked(to: lift.workout.id)?.id == watch.id)
    third.decision = .separate
    ledger.entries[third.id] = third
    ledger.reconcile([], workouts: [lift])
    #expect(ledger.entries[third.id]?.visible == true)
    #expect(ledger.resolve(watch.id, as: .ignored) == true)
    ledger.reconcile([watch], workouts: [lift])
    #expect(ledger.entries[watch.id]?.decision == .ignored)
  }

  @Test func pairedReviewCanBeRevisedAfterRestart() throws {
    var ledger = initial
    let a = try #require(sample("a", kind: "Running"))
    let b = try #require(sample("b", kind: "Running"))
    ledger.reconcile([a, b], workouts: [])
    #expect(ledger.reviews.count == 1)
    #expect(ledger.resolve("a", as: .separate, partner: "b", keepPartner: false) == true)
    ledger = try JSONDecoder().decode(HealthLedger.self, from: JSONEncoder().encode(ledger))
    ledger.reconcile([a, b], workouts: [])
    #expect(ledger.reviews.isEmpty)
    #expect(ledger.entries.values.filter(\.visible).count == 1)
    #expect(ledger.resolve("a", as: .separate, partner: "b") == true)
    #expect(ledger.entries.values.filter(\.visible).count == 2)
  }
}

extension HealthLedgerTests {
  @Test func insufficientOverlapOrLongCooldownRequiresReview() throws {
    for offset in [850.0, 1000.0] {
      let watch = try #require(
        HealthEntry(
          id: "late", kind: "Traditional strength", source: "Watch", bundle: "com.apple.health",
          syncID: nil, start: lift.workout.healthStart.addingTimeInterval(offset),
          end: lift.workout.healthEnd.addingTimeInterval(offset), duration: 3600, distance: nil,
          energy: nil))
      var ledger = initial
      ledger.reconcile([watch], workouts: [lift])
      #expect(ledger.reviews.count == 1)
    }
  }

  @Test func oldThirdPartyConflictReleasesAppleRun() throws {
    var ledger = initial
    var apple = try #require(sample(kind: "Running"))
    var other = try #require(sample("strava", kind: "Running", bundle: "com.strava"))
    apple.decision = .review
    other.decision = .review
    ledger.entries = [apple.id: apple, other.id: other]
    ledger.reconcile([], workouts: [])
    #expect(ledger.reviews.isEmpty)
    #expect(ledger.entries[apple.id]?.visible == true)
    #expect(ledger.entries[other.id] == nil)
  }
}

extension HealthLedgerTests {
  @Test func restoreUnlinkedLiftFromNewAndOldDecisions() throws {
    var ledger = initial
    let watch = try #require(sample())
    ledger.reconcile([watch], workouts: [lift])
    #expect(ledger.resolve(watch.id, as: .ignored) == true)
    #expect(ledger.entries[watch.id]?.previousLiftID == lift.workout.id)
    for previous in [lift.workout.id, nil] {
      ledger.entries[watch.id]?.previousLiftID = previous
      ledger = try JSONDecoder().decode(HealthLedger.self, from: JSONEncoder().encode(ledger))
      #expect(ledger.relinkOptions(for: lift).map(\.id) == [watch.id])
      #expect(ledger.relink(watch.id, to: lift) == true)
      ledger.reconcile([watch], workouts: [lift])
      #expect(ledger.linked(to: lift.workout.id)?.id == watch.id)
      #expect(ledger.relinkOptions(for: lift).isEmpty)
      #expect(ledger.resolve(watch.id, as: .ignored) == true)
    }
  }

  @Test func keepWatchRunOnlySurvivesRestartAndCanBeReversed() throws {
    var ledger = initial
    var run = lift
    run.exercises = []
    run.workout.details = WorkoutDetails(
      title: "running", notes: nil, countsTowardGoals: nil, distanceMeters: 5000, energyKcal: nil)
    run.workout.details?.activityType = "running"
    let watch = try #require(
      HealthEntry(
        id: "run", kind: "Running", source: "Watch", bundle: "com.apple.health", syncID: nil,
        start: run.workout.healthStart, end: run.workout.healthEnd, duration: 1860, distance: 5000,
        energy: 359))
    ledger.reconcile([watch], workouts: [run])
    #expect(ledger.entries[watch.id]?.automaticActivityMatch == true)
    #expect(ledger.resolve(watch.id, as: .separate, replacing: lift) == false)
    #expect(ledger.resolve(watch.id, as: .separate, replacing: run) == true)
    let store = GrayedStore(database: try .inMemory())
    try store.saveHealth(ledger, owner: "A")
    ledger = try store.health("A")
    ledger.reconcile([watch], workouts: [run])
    #expect(ledger.hiddenActivityIDs == [run.workout.id])
    #expect(ledger.entries.values.filter(\.visible).map(\.energy) == [359])
    #expect(ledger.resolve(watch.id, as: .separate) == true)
    #expect(ledger.hiddenActivityIDs.isEmpty)
    #expect(ledger.entries[watch.id]?.visible == true)
    #expect(ledger.resolve(watch.id, as: .ignored) == true)
    #expect(ledger.hiddenActivityIDs.isEmpty)
    #expect(ledger.entries[watch.id]?.visible == false)
    #expect(try store.fetchAllOutbox().isEmpty)
  }
}

extension HealthLedgerTests {
  private var historicalRun: WorkoutAggregate {
    var run = lift
    run.exercises = []
    run.workout.endedAt = run.workout.startedAt + 33 * 60000
    run.workout.details = WorkoutDetails(
      title: "running", notes: "Preserve me", countsTowardGoals: nil, distanceMeters: nil,
      energyKcal: 359)
    run.workout.details?.activityType = "running"
    run.workout.details?.sessionKind = "health_summary"
    return run
  }

  private func watchRun(id: String = "run", offset: Double = 0) throws -> HealthEntry {
    let run = historicalRun
    return try #require(
      HealthEntry(
        id: id, kind: "Running", source: "Watch", bundle: "com.apple.health", syncID: nil,
        start: run.workout.healthStart.addingTimeInterval(offset),
        end: run.workout.healthEnd.addingTimeInterval(offset), duration: 1860, distance: 5000,
        energy: 359))
  }

  @Test func reassessesPendingRunWithoutEditingOriginalOrRepeatingReview() throws {
    var ledger = initial
    var watch = try watchRun()
    watch.decision = .review
    ledger.entries[watch.id] = watch
    let run = historicalRun
    let store = GrayedStore(database: try .inMemory())
    try store.saveWorkoutAggregate(run, accountId: run.workout.ownerId)
    try store.saveHealth(ledger, owner: run.workout.ownerId)
    ledger = try store.health(run.workout.ownerId)
    let rows = try store.completedWorkouts(ownerId: run.workout.ownerId)
    ledger.reconcile([], workouts: rows)
    #expect(ledger.reviews.isEmpty)
    #expect(ledger.hiddenActivityIDs == [run.workout.id])
    #expect(ledger.entries[watch.id]?.automaticActivityMatch == true)
    let saved = try store.saveHealth(ledger, owner: run.workout.ownerId)
    ledger = try store.health(run.workout.ownerId)
    ledger.reconcile([watch], workouts: rows)
    #expect(ledger == saved)
    #expect(try store.completedWorkouts(ownerId: run.workout.ownerId) == rows)
    for decision in [HealthEntry.Decision.separate, .ignored] {
      #expect(ledger.resolve(watch.id, as: decision) == true)
      ledger.reconcile([watch], workouts: rows)
      #expect(ledger.hiddenActivityIDs.isEmpty)
      #expect(ledger.entries[watch.id]?.decision == decision)
    }
  }

  @Test func historicalActivityNeedsUniqueTimeTypeAndIndependentEvidence() throws {
    let watch = try watchRun()
    var ledger = initial
    for variant in 0...5 {
      var run = historicalRun
      switch variant {
      case 0: run.workout.details?.activityType = "cycling"
      case 1: run.workout.details?.energyKcal = nil
      case 2: run.workout.details?.distanceMeters = 4800
      case 3: run.workout.details?.energyKcal = 401
      case 4: run.workout.endedAt! += 61000
      default: run.exercises = lift.exercises
      }
      ledger.reconcile([watch], workouts: [run])
      if variant == 0 {
        #expect(ledger.entries[watch.id]?.decision == .automatic)
        #expect(ledger.reviews.isEmpty)
      } else {
        #expect(ledger.reviews.count == 1)
      }
      #expect(ledger.hiddenActivityIDs.isEmpty)
    }
    ledger.reconcile([], workouts: [historicalRun, historicalRun])
    #expect(ledger.reviews.count == 1)
    ledger.reconcile([], workouts: [historicalRun])
    #expect(ledger.hiddenActivityIDs.count == 1)
    ledger.reconcile([try watchRun(id: "second")], workouts: [historicalRun])
    #expect(ledger.hiddenActivityIDs.isEmpty)
    #expect(ledger.entries.values.allSatisfy { $0.decision == .review })
  }
}

extension HealthLedgerTests {
  @Test func legacyTitleOnlyActivitiesResolveOnlyWithMatchingEvidence() throws {
    for kind in ["Cycling", "Running", "Walking"] {
      var old = historicalRun
      old.workout.details?.activityType = nil
      old.workout.details?.sessionKind = nil
      old.workout.details?.title = kind.lowercased()
      old.workout.details?.distanceMeters = 5000
      var watch = try #require(
        HealthEntry(
          id: "watch", kind: kind, source: "Watch", bundle: "com.apple.health", syncID: nil,
          start: old.workout.healthStart, end: old.workout.healthEnd, duration: 1860,
          distance: 5000, energy: 359))
      watch.decision = .review
      var ledger = initial
      ledger.entries[watch.id] = watch
      ledger.reconcile([], workouts: [old])
      #expect(ledger.reviews.isEmpty)
      #expect(ledger.hiddenActivityIDs == [old.workout.id])
      #expect(ledger.entries[watch.id]?.automaticActivityMatch == true)
      for variant in 0...4 {
        var different = old
        switch variant {
        case 0: different.workout.details?.title = nil
        case 1: different.workout.details?.title = "Morning " + kind
        case 2: different.workout.details?.activityType = "swimming"
        case 3: different.workout.details?.distanceMeters = 6000
        default: different.workout.details?.energyKcal = 420
        }
        ledger.reconcile([], workouts: [different])
        if variant == 2 {
          #expect(ledger.entries[watch.id]?.decision == .automatic)
          #expect(ledger.reviews.isEmpty)
        } else {
          #expect(ledger.reviews.count == 1)
        }
        #expect(ledger.hiddenActivityIDs.isEmpty)
      }
      #expect(ledger.resolve(watch.id, as: .separate) == true)
      ledger.reconcile([], workouts: [old])
      #expect(ledger.hiddenActivityIDs.isEmpty)
      #expect(ledger.entries[watch.id]?.decision == .separate)
    }
  }
}

extension HealthLedgerTests {
  private func restarted(_ ledger: HealthLedger) throws -> HealthLedger {
    try JSONDecoder().decode(HealthLedger.self, from: JSONEncoder().encode(ledger))
  }

  @Test func automaticStrengthRechecksEditsButManualLinkSurvives() throws {
    let watch = try #require(sample())
    var ledger = initial
    ledger.reconcile([watch], workouts: [lift])
    #expect(ledger.entries[watch.id]?.autoLinked == true)
    var edited = lift
    edited.workout.endedAt = edited.workout.startedAt + 600000
    ledger = try restarted(ledger)
    ledger.reconcile([], workouts: [edited])
    #expect(ledger.reviews.map(\.id) == [watch.id])
    #expect(ledger.resolve(watch.id, as: .linked(lift.workout.id)) == true)
    ledger.reconcile([], workouts: [edited])
    #expect(ledger.linked(to: edited.workout.id)?.id == watch.id)
  }

  @Test func editingSecondRecordingDoesNotDetachFirst() throws {
    var ledger = initial
    let a = try #require(sample("a"))
    let b = try #require(sample("b"))
    ledger.reconcile([a, b], workouts: [lift])
    #expect(ledger.resolve("a", as: .linked(lift.workout.id), partner: "b") == true)
    ledger = try restarted(ledger)
    #expect(ledger.resolve("b", as: .separate, partner: "a") == true)
    ledger.reconcile([], workouts: [lift])
    #expect(ledger.linked(to: lift.workout.id)?.id == "a")
    #expect(ledger.entries.values.filter(\.visible).map(\.id) == ["b"])
    #expect(ledger.resolve("b", as: .ignored, partner: "a") == true)
    #expect(ledger.resolve("a", as: .linked(lift.workout.id), partner: "b") == true)
    #expect(ledger.entries["b"]?.decision == .ignored)
    #expect(ledger.linked(to: lift.workout.id)?.id == "a")
  }

  @Test func missingOrReidentifiedExactMatchRemainsRecoverable() throws {
    let watch = try watchRun()
    var row = historicalRun
    row.workout.details?.externalId = watch.id
    var ledger = initial
    ledger.reconcile([watch], workouts: [row])
    #expect(ledger.entries[watch.id]?.decision == .existing(row.workout.id))
    var changed = row
    changed.workout.details?.externalId = "different"
    for rows in [[], [changed]] {
      var local = try restarted(ledger)
      local.reconcile([], workouts: rows)
      local = try restarted(local)
      local.reconcile([], workouts: rows)
      #expect(local.reviews.map(\.id) == [watch.id])
      #expect(local.resolve(watch.id, as: .ignored) == true)
      local.reconcile([], workouts: [row])
      #expect(local.entries[watch.id]?.decision == .ignored)
    }
  }

  @Test func differentHealthUUIDPreventsAutomaticReplacement() throws {
    let watch = try watchRun(id: UUID().uuidString)
    var row = historicalRun
    row.workout.details?.activityType = nil
    row.workout.details?.externalId = UUID().uuidString
    var ledger = initial
    ledger.reconcile([watch], workouts: [row])
    #expect(ledger.reviews.count == 1)
    #expect(ledger.hiddenActivityIDs.isEmpty)
  }

  @Test func adjacentLegacyWalkAndRunReevaluateIndependently() throws {
    var run = historicalRun
    run.workout.details?.activityType = nil
    var walk = run
    walk.workout.id = "walk"
    walk.workout.endedAt = run.workout.startedAt
    walk.workout.startedAt -= 60000
    walk.workout.details?.title = "walking"
    walk.workout.details?.energyKcal = 3
    var a = try watchRun()
    var b = try #require(
      HealthEntry(
        id: "b", kind: "Walking", source: "Watch", bundle: "com.apple.health", syncID: nil,
        start: walk.workout.healthStart, end: walk.workout.healthEnd, duration: 60, distance: 45,
        energy: 3))
    a.decision = .review
    b.decision = .review
    var ledger = initial
    ledger.entries = [a.id: a, b.id: b]
    #expect(ledger.partner(for: a) == nil)
    #expect(!a.matches(walk))
    #expect(!b.matches(run))
    ledger = try restarted(ledger)
    ledger.reconcile([], workouts: [walk, run])
    #expect(ledger.reviews.isEmpty)
    #expect(ledger.hiddenActivityIDs == [walk.workout.id, run.workout.id])
    #expect(ledger.entries.values.filter(\.visible).count == 2)
  }
}

extension HealthLedgerTests {
  @Test func removedAutomaticLiftStaysInReviewUntilItReturns() throws {
    var ledger = initial
    let watch = try #require(sample())
    ledger.types.insert(watch.kind)
    ledger.reconcile([watch], workouts: [lift])
    #expect(ledger.entries[watch.id]?.autoLinked == true)
    ledger.reconcile([], workouts: [])
    ledger = try restarted(ledger)
    ledger.reconcile([watch], workouts: [])
    #expect(ledger.reviews.map(\.id) == [watch.id])
    ledger.reconcile([], workouts: [lift])
    #expect(ledger.linked(to: lift.workout.id)?.id == watch.id)
  }

  @Test func opaqueLegacyIDIsNotAnAppleUUID() throws {
    var ledger = initial
    let watch = try watchRun()
    var row = historicalRun
    row.workout.details?.externalId = "legacy-row-123"
    ledger.reconcile([watch], workouts: [row])
    #expect(ledger.hiddenActivityIDs == [row.workout.id])
    row.workout.details?.externalProvider = "apple_health"
    ledger.reconcile([], workouts: [row])
    #expect(ledger.hiddenActivityIDs.isEmpty)
    #expect(ledger.reviews.map(\.id) == [watch.id])
  }
}
