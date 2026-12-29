import Foundation
import GRDB
import GrayedCore

public struct HealthEntry: Codable, Identifiable, Equatable, Sendable {
  public enum Decision: Codable, Equatable, Sendable {
    case automatic, separate, review, ignored
    case linked(String)
    case waiting
    case existing(String)
  }
  public let id: String
  public let kind, source, bundle: String
  public let start, end: Date
  public let duration: Double
  public let distance, energy: Double?
  public var autoLinked = false
  public var decision: Decision = .waiting
  // Keep an orphaned exact match available until the user resolves it or its identity returns.
  public var missingOriginal: Bool?
  public var reviewPartner: String?
  public var previousLiftID: String?
  public var replacedActivityID: String?
  public var automaticActivityMatch: Bool { decision == .automatic && replacedActivityID != nil }
  public var apple: Bool { bundle.hasPrefix("com.apple.") }
  public var strength: Bool { ["Traditional strength", "Functional strength"].contains(kind) }
  public var visible: Bool { decision == .automatic || decision == .separate }
  public init?(
    id: String, kind: String, source: String, bundle: String, syncID: String?,
    start: Date, end: Date, duration: Double, distance: Double?, energy: Double?
  ) {
    let ownApps = ["com.isaiahproctor.workout.local", "com.isaiahproctor.training"]
    guard !id.isEmpty, !ownApps.contains(where: { app in
      bundle == app || bundle.hasPrefix(app + ".") || syncID?.hasPrefix(app + ":session:") == true
    }),
      end > start, duration.isFinite, duration > 0
    else { return nil }
    self.id = id.lowercased()
    self.kind = kind
    self.source = source
    self.bundle = bundle
    self.start = start
    self.end = end
    self.duration = duration
    self.distance = distance
    self.energy = energy
  }

  public func overlaps(_ a: Date, _ b: Date) -> Bool {
    abs(start.timeIntervalSince(a)) <= 600
      || (b > a
        && min(b, end).timeIntervalSince(max(a, start)) >= min(
          b.timeIntervalSince(a), end.timeIntervalSince(start)) / 2)
  }

  private static func family(_ value: String) -> String {
    let key = value.lowercased().filter { $0.isLetter }
    switch key {
    case "traditionalstrength", "functionalstrength", "traditionalstrengthtraining",
      "functionalstrengthtraining", "strengthtraining":
      return "strength"
    case "highintensityintervaltraining": return "hiit"
    case "stairclimbing": return "stairs"
    case "cardiodance": return "dance"
    default: return key
    }
  }

  private static let knownTypes: Set<String> = [
    "running", "walking", "cycling", "swimming", "strength", "hiking", "hiit", "rowing", "yoga",
    "elliptical", "pilates", "dance", "stairs",
  ]

  public func sameActivity(as other: HealthEntry) -> Bool {
    Self.family(kind) == Self.family(other.kind)
  }

  private func sameActivity(as row: WorkoutAggregate) -> Bool {
    if let type = row.workout.details?.activityType, !type.isEmpty {
      return Self.family(type) == Self.family(kind)
    }
    if !row.exercises.isEmpty { return strength }
    if let title = row.workout.details?.title, Self.knownTypes.contains(Self.family(title)) {
      return Self.family(title) == Self.family(kind)
    }
    // A free-form title is not evidence of a different activity. Leave it for manual review.
    return row.workout.status == .active ? strength : !strength
  }

  public func matches(_ row: WorkoutAggregate) -> Bool {
    sameActivity(as: row) && overlaps(row.workout.healthStart, row.workout.healthEnd)
  }

  public func compatible(_ row: WorkoutAggregate) -> Bool {
    strength && sameActivity(as: row) && row.workout.status == .completed && !row.exercises.isEmpty
      && row.workout.details?.sessionKind != "health_summary"
      && row.workout.details?.externalId == nil
  }
}

extension Workout {
  public var healthStart: Date { Date(timeIntervalSince1970: Double(startedAt) / 1000) }
  public var healthEnd: Date { Date(timeIntervalSince1970: Double(endedAt ?? startedAt) / 1000) }
}

/// Private device state. Never participates in aggregate sync or account promotion.
public struct HealthLedger: Codable, Equatable, Sendable {
  public var revision: UUID?
  public var entries: [String: HealthEntry] = [:]
  public var connected = false
  public var automatic = false
  public var notify = false
  public var since = Calendar.current.date(byAdding: .day, value: -90, to: Date()) ?? Date()
  public var types: Set<String> = ["Running", "Walking", "Cycling", "Swimming"]
  public var excluded: Set<String> = []
  public var lastSync: Date?
  public var anchor: Data?
  public init() {}

  public func linked(to id: String) -> HealthEntry? {
    entries.values.first { $0.decision == .linked(id) || $0.decision == .existing(id) }
  }

  public func relinkOptions(for row: WorkoutAggregate) -> [HealthEntry] {
    guard row.workout.status == .completed, !row.exercises.isEmpty,
      linked(to: row.workout.id) == nil
    else { return [] }
    return entries.values.filter { entry in
      guard entry.apple, entry.strength, entry.decision == .ignored else { return false }
      if let external = row.workout.details?.externalId { return external.lowercased() == entry.id }
      guard entry.compatible(row) else { return false }
      if let id = entry.previousLiftID { return id == row.workout.id }
      // Older versions recorded only the ignored decision.
      return entry.matches(row)
    }.sorted { $0.start > $1.start }
  }

  public mutating func relink(_ id: String, to row: WorkoutAggregate) -> Bool {
    guard relinkOptions(for: row).contains(where: { $0.id == id }) else { return false }
    return resolve(
      id,
      as: row.workout.details?.externalId == nil
        ? .linked(row.workout.id) : .existing(row.workout.id))
  }

  public func canReplace(_ row: WorkoutAggregate, with entry: HealthEntry) -> Bool {
    guard row.exercises.isEmpty, row.workout.status == .completed, entry.apple, !entry.strength,
      let details = row.workout.details,
      details.activityType != nil || details.sessionKind == "health_summary"
        || details.distanceMeters != nil || details.energyKcal != nil,
      entry.matches(row) || entry.replacedActivityID == row.workout.id
    else { return false }
    return !entries.values.contains {
      $0.visible && $0.id != entry.id && $0.replacedActivityID == row.workout.id
    }
  }

  private static func hasConflictingHealthID(_ details: WorkoutDetails, _ item: HealthEntry) -> Bool
  {
    guard let raw = details.externalId?.trimmingCharacters(in: .whitespacesAndNewlines),
      !raw.isEmpty, raw.lowercased() != item.id
    else { return false }
    return details.externalProvider == "apple_health"
      || (details.externalProvider == nil && UUID(uuidString: raw) != nil)
  }

  // Compare elapsed intervals, not active duration. The Watch can pause during a run.
  private func historicalMatch(_ row: WorkoutAggregate, _ item: HealthEntry) -> Bool {
    guard canReplace(row, with: item), let details = row.workout.details,
      // Some legacy exports retained the activity name only in the title.
      // An explicit type always takes precedence, even when the title matches.
      // Exact IDs are handled first. A different Health UUID is stronger evidence
      // than matching times. Opaque non-Health legacy IDs cannot be compared.
      !Self.hasConflictingHealthID(details, item),
      let kind = details.activityType ?? details.title, item.kind != "Other",
      kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == item.kind.lowercased(),
      abs(item.start.timeIntervalSince(row.workout.healthStart)) <= 60,
      abs(item.end.timeIntervalSince(row.workout.healthEnd)) <= 60,
      min(item.end, row.workout.healthEnd).timeIntervalSince(
        max(item.start, row.workout.healthStart))
        >= 0.9
        * max(
          item.end.timeIntervalSince(item.start),
          row.workout.healthEnd.timeIntervalSince(row.workout.healthStart)),
      linked(to: row.workout.id) == nil
    else { return false }

    // Require independent evidence and never hide a measurement missing from the Watch.
    var confirmed = false
    for (old, watch, rounding) in [
      (details.distanceMeters, item.distance, 5.0),
      (details.energyKcal, item.energy, 1.0),
    ] {
      guard let old, old > 0 else { continue }
      guard let watch, watch > 0, abs(old - watch) <= max(rounding, old * 0.01) else {
        return false
      }
      confirmed = true
    }
    return confirmed
  }

  public var hiddenActivityIDs: Set<String> {
    Set(entries.values.compactMap { $0.visible ? $0.replacedActivityID : nil })
  }

  public func partner(for entry: HealthEntry) -> HealthEntry? {
    if let id = entry.reviewPartner, let other = entries[id], other.reviewPartner == entry.id,
      entry.sameActivity(as: other)
    {
      return other
    }
    guard entry.decision == .review else { return nil }
    func candidates(_ item: HealthEntry) -> [HealthEntry] {
      entries.values.filter {
        $0.apple && $0.id != item.id && $0.reviewPartner == nil
          && ($0.decision == .review || $0.decision == .automatic)
          && item.sameActivity(as: $0) && item.overlaps($0.start, $0.end)
      }
    }
    let others = candidates(entry)
    guard others.count == 1, let other = others.first, candidates(other).count == 1 else {
      return nil
    }
    return other
  }

  public var reviews: [HealthEntry] {
    entries.values.filter { entry in
      guard entry.apple, entry.decision == .review else { return false }
      if let other = partner(for: entry), other.decision == .review {
        return entry.id < other.id
      }
      return true
    }.sorted { $0.start > $1.start }
  }

  public mutating func resolve(
    _ id: String, as decision: HealthEntry.Decision,
    partner otherID: String? = nil, keepPartner: Bool = true,
    replacing activity: WorkoutAggregate? = nil
  ) -> Bool {
    guard var entry = entries[id], entry.apple else { return false }
    if let activity {
      guard decision == .separate, otherID == nil, canReplace(activity, with: entry) else {
        return false
      }
    }
    if case .linked(let lift) = decision, let taken = linked(to: lift), taken.id != id {
      return false
    }
    if let otherID {
      guard var other = partner(for: entry), other.id == otherID else { return false }
      other.reviewPartner = id
      // Keeping a recording also keeps its link and any existing replacement choice.
      switch other.decision {
      case .existing, .linked:
        guard keepPartner else { return false }
      default:
        // Linking A does not implicitly restore a previously hidden B.
        if case .linked = decision, other.decision == .ignored { break }
        other.decision = keepPartner ? .separate : .ignored
        other.autoLinked = false
        other.missingOriginal = nil
        if !keepPartner { other.replacedActivityID = nil }
      }
      entries[otherID] = other
      entry.reviewPartner = otherID
    }
    if decision == .ignored {
      switch entry.decision {
      case .linked(let id), .existing(let id): entry.previousLiftID = id
      default: break
      }
    } else {
      entry.previousLiftID = nil
    }
    entry.replacedActivityID = activity?.workout.id
    entry.missingOriginal = nil
    entry.decision = decision
    entry.autoLinked = false
    entries[id] = entry
    return true
  }

  public mutating func reconcile(
    _ incoming: [HealthEntry], workouts: [WorkoutAggregate], manual: Bool = false
  ) {
    // Retire only unresolved third-party imports. Keep previously saved summaries.
    for (id, item) in entries
    where !item.apple && (item.decision == .review || item.decision == .waiting) {
      entries[id] = nil
    }
    for entry in incoming
    where entry.apple && entries[entry.id] == nil && !excluded.contains(entry.bundle) {
      guard
        manual
          || (entry.start >= since
            && (types.contains(entry.kind) || entry.strength
              || workouts.contains { $0.workout.details?.externalId?.lowercased() == entry.id }))
      else { continue }
      entries[entry.id] = entry
    }
    // Split older cross-type review pairs without changing individual decisions.
    for (id, entry) in entries {
      if let partner = entry.reviewPartner, let other = entries[partner],
        !entry.sameActivity(as: other)
      {
        entries[id]?.reviewPartner = nil
      }
    }
    // Sliding intervals bound comparisons to nearby sessions, even after years of history.
    let originals = entries.values.sorted { $0.start < $1.start }
    var nearby = [HealthEntry]()
    var conflicts = Set<String>()
    for entry in originals
    where entry.apple && entry.decision != .ignored && !excluded.contains(entry.bundle) {
      nearby.removeAll { $0.end < entry.start && entry.start.timeIntervalSince($0.start) > 600 }
      for prior in nearby
      where entry.sameActivity(as: prior) && entry.overlaps(prior.start, prior.end) {
        conflicts.insert(entry.id)
        conflicts.insert(prior.id)
      }
      nearby.append(entry)
    }
    let known = Dictionary(
      workouts.compactMap { row in
        row.workout.details?.externalId.map { ($0.lowercased(), row.workout.id) }
      }, uniquingKeysWith: { first, _ in first })
    for entry in originals {
      if !entry.apple || entry.decision == .ignored { continue }
      if let old = known[entry.id] {
        entries[entry.id]?.missingOriginal = nil
        entries[entry.id]?.replacedActivityID = nil
        entries[entry.id]?.autoLinked = false
        entries[entry.id]?.decision = .existing(old)
        continue
      }
      if case .existing = entry.decision {
        entries[entry.id]?.decision = .review
        entries[entry.id]?.missingOriginal = true
        continue
      }
      if entry.missingOriginal == true || excluded.contains(entry.bundle) { continue }
      guard
        entry.autoLinked || entry.decision == .automatic || entry.decision == .waiting
          || entry.decision == .review
      else { continue }
      let matches = workouts.filter { entry.matches($0) }
      let conflict = conflicts.contains(entry.id)
      let eligible =
        types.contains(entry.kind) || (manual && incoming.contains { $0.id == entry.id })
      if entry.decision == .waiting && !eligible && !matches.contains(where: entry.compatible) {
        continue
      }
      // A resumed workout has no end yet. Validate again as soon as it finishes.
      if entry.autoLinked, case .linked(let id) = entry.decision,
        workouts.contains(where: { $0.workout.id == id && $0.workout.status == .active })
      {
        continue
      }
      // Recheck automatic decisions on each sync. An additional recording or
      // corrected metrics can turn a previously clear match into a review.
      if entry.automaticActivityMatch { entries[entry.id]?.replacedActivityID = nil }
      if matches.count == 1, let row = matches.first, !conflict,
        historicalMatch(row, entry)
      {
        entries[entry.id]?.decision = .automatic
        entries[entry.id]?.replacedActivityID = row.workout.id
      } else if matches.count == 1, let row = matches.first,
        entry.compatible(row), !conflict,
        linked(to: row.workout.id).map({ $0.id == entry.id }) ?? true,
        !entry.autoLinked || entry.decision == .linked(row.workout.id),
        abs(entry.start.timeIntervalSince(row.workout.healthStart)) <= 900,
        abs(entry.end.timeIntervalSince(row.workout.healthEnd)) <= 900,
        min(entry.end, row.workout.healthEnd).timeIntervalSince(
          max(entry.start, row.workout.healthStart))
          >= 0.8
          * min(
            entry.end.timeIntervalSince(entry.start),
            row.workout.healthEnd.timeIntervalSince(row.workout.healthStart)),
        min(entry.duration, row.workout.healthEnd.timeIntervalSince(row.workout.healthStart)) >= 0.8
          * max(entry.duration, row.workout.healthEnd.timeIntervalSince(row.workout.healthStart))
      {
        entries[entry.id]?.autoLinked = true
        entries[entry.id]?.decision = .linked(row.workout.id)
      } else if entry.autoLinked || !matches.isEmpty
        || (conflict && (entry.decision != .automatic || entry.automaticActivityMatch))
      {
        entries[entry.id]?.autoLinked = false
        entries[entry.id]?.decision = .review
      } else if (entry.decision == .waiting || (entry.decision == .review && !entry.strength))
        && eligible
      {
        entries[entry.id]?.decision = .automatic
      }
    }
  }

  static func load(_ db: Database, _ owner: String) throws -> Self {
    guard
      let data = try Data.fetchOne(
        db, sql: "SELECT payload FROM healthLedger WHERE owner=?", arguments: [owner])
    else { return Self() }
    return try JSONDecoder().decode(Self.self, from: data)
  }
  func save(_ db: Database, _ owner: String) throws {
    try db.execute(
      sql: "INSERT OR REPLACE INTO healthLedger VALUES (?,?)",
      arguments: [owner, try JSONEncoder().encode(self)])
  }
}

extension GrayedStore {
  public func health(_ owner: String) throws -> HealthLedger {
    try database.reader.read { try HealthLedger.load($0, owner) }
  }
  @discardableResult public func saveHealth(_ ledger: HealthLedger, owner: String) throws
    -> HealthLedger
  {
    try database.writer.write { db in
      // Reject an in-flight query if a backup restore changed the ledger.
      guard try HealthLedger.load(db, owner).revision == ledger.revision else {
        throw StoreError.invalidAggregate("Health history changed")
      }
      var updated = ledger
      updated.revision = UUID()
      try updated.save(db, owner)
      return updated
    }
  }
}
