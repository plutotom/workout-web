import GrayedCore
import GrayedStore
import SwiftUI
import UserNotifications

extension WorkoutAggregate {
  var activity: Bool {
    workout.details?.sessionKind == "health_summary"
      || (exercises.isEmpty
        && (workout.details?.distanceMeters != nil || workout.details?.energyKcal != nil))
      || (exercises.isEmpty && workout.details?.activityType != nil)
  }
}

enum HistoryItem: Identifiable {
  case workout(WorkoutAggregate)
  case health(HealthEntry)
  var id: String {
    switch self {
    case .workout(let w): "w" + w.workout.id
    case .health(let e): "h" + e.id
    }
  }
  var date: Date {
    switch self {
    case .workout(let w): w.workout.healthStart
    case .health(let e): e.start
    }
  }
  static func feed(_ workouts: [WorkoutAggregate], _ state: HealthLedger, _ filter: String)
    -> [Self]
  {
    let hidden = state.hiddenActivityIDs
    let lifts = workouts.filter {
      !($0.exercises.isEmpty && hidden.contains($0.workout.id))
        && (filter == "All" || ($0.activity == (filter == "Activities")))
    }
    .map(Self.workout)
    let activities = state.entries.values.filter {
      $0.visible && (filter == "All" || ($0.strength == (filter == "Strength")))
    }.map(Self.health)
    return (lifts + activities).sorted { $0.date > $1.date }
  }
}

struct HealthSettings: View {
  let health: HealthImport
  @State private var confirmDisconnect = false
  @State private var notificationsDenied = false
  @Environment(\.scenePhase) private var phase
  private var state: HealthLedger { health.state }
  private var library: String {
    health.app?.ownerId == AppContainer.localOwnerId ? "Device Workouts" : "Account Workouts"
  }
  private var kinds: [String] { HealthImport.kinds.values.sorted() }

  var body: some View {
    Form {
      Section {
        overview
        if let preview = health.preview, !state.connected {
          previewRows(preview)
        }
      } footer: {
        if !state.connected && health.preview == nil {
          Text("Preview requests read access to Apple Health. You choose what to import next.")
        }
      }

      if state.connected {
        Section {
          Toggle(isOn: Binding(get: { state.automatic }, set: setAutomatic)) {
            Label("Automatic import", systemImage: "arrow.triangle.2.circlepath")
              .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
              .contentShape(Rectangle())
              .onTapGesture { setAutomatic(!state.automatic) }
          }
          if state.automatic {
            Toggle(
              isOn: Binding(get: { state.notify && !notificationsDenied }, set: setNotifications)
            ) {
              Label("Import notifications", systemImage: "bell")
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { setNotifications(!state.notify || notificationsDenied) }
            }
          }
        } footer: {
          if !state.automatic {
            Text(
              "Browse to pick individual workouts. Sync Now imports all matches using the filters below."
            )
          } else if notificationsDenied {
            Text(
              "Notifications are off in iOS. Allow them in Settings → Notifications → Tiny Plates.")
          } else {
            Text(
              "Tiny Plates checks for matching workouts automatically. Notifications only cover recent imports."
            )
          }
        }
      }

      Section {
        NavigationLink {
          dates
        } label: {
          LabeledContent {
            Text(state.since.formatted(date: .abbreviated, time: .omitted))
          } label: {
            Label("Import from", systemImage: "calendar")
          }
        }
        NavigationLink {
          activities
        } label: {
          LabeledContent {
            Text("\(state.types.count) selected")
          } label: {
            Label("Activities", systemImage: "figure.run")
          }
        }

      } header: {
        Text("Import filters")
      } footer: {
        Text("Only Apple recordings are imported. Previously saved workouts stay in History.")
      }
      Section {
        NavigationLink {
          privacy
        } label: {
          Label("Access & privacy", systemImage: "hand.raised")
        }
      }
      if state.connected {
        Section {
          Button("Disconnect Apple Health", role: .destructive) { confirmDisconnect = true }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
      }
    }
    .liftForm()
    .navigationTitle("Apple Health")
    .navigationBarTitleDisplayMode(.inline)
    .alert(
      "Disconnect Apple Health?", isPresented: $confirmDisconnect
    ) {
      Button("Disconnect", role: .destructive) { health.disconnect() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        "Imports stop for \(library). Saved workouts stay in Tiny Plates. Apple Health permissions are unchanged."
      )
    }
    .task(id: phase) {
      if phase == .active {
        notificationsDenied =
          await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
          == .denied
      }
    }
  }

  private var overview: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        Image(systemName: "heart.fill").font(.title2)
          .foregroundStyle(state.connected ? LiftStyle.complete : LiftStyle.muted)
          .frame(width: 46, height: 46)
          .background(LiftStyle.field, in: RoundedRectangle(cornerRadius: 14))
        VStack(alignment: .leading, spacing: 3) {
          Text(
            state.connected
              ? (state.automatic ? "Connected · Automatic" : "Connected · Manual")
              : (health.preview == nil ? "Not connected" : "Choose an import mode")
          )
          .font(.headline).foregroundStyle(state.connected ? LiftStyle.complete : LiftStyle.ink)
          Text(library).font(.subheadline).foregroundStyle(.secondary)
        }
      }
      if state.connected {
        LabeledContent(
          "Last sync",
          value: state.lastSync?.formatted(date: .abbreviated, time: .shortened) ?? "Never"
        )
        .font(.subheadline)
      }
      if health.busy {
        HStack {
          ProgressView()
          Text("Checking Apple Health…")
        }
      } else if !health.status.isEmpty {
        Label(health.status, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
      }
      if state.connected {
        primary("Sync Now", symbol: "arrow.clockwise") { Task { await health.fetch(reset: true) } }
        NavigationLink {
          browser
        } label: {
          Label("Browse Workouts", systemImage: "list.bullet").font(.headline)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .disabled(health.busy)
      } else if health.preview == nil {
        primary("Request Access & Preview", symbol: "heart.text.square") {
          Task { await health.fetch(previewing: true) }
        }
      }
    }
    .padding(.vertical, 6)
  }

  private func primary(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Label(title, systemImage: symbol).font(.headline).frame(maxWidth: .infinity, minHeight: 36)
    }
    .buttonStyle(.borderedProminent)
    .disabled(health.busy)
  }

  private func previewRows(_ preview: HealthLedger) -> some View {
    let added = preview.entries.values.filter { state.entries[$0.id] == nil }
    let linked = added.filter { if case .linked = $0.decision { true } else { false } }.count
    let visible = added.filter(\.visible).count
    let review = added.filter { $0.decision == .review }.count
    return VStack(alignment: .leading, spacing: 10) {
      Text("Import preview").font(.headline)
      LabeledContent("New workouts", value: String(visible))
      LabeledContent("Linked to lifts", value: String(linked))
      LabeledContent("Needs review", value: String(review))
      LabeledContent(
        "Skipped or already saved",
        value: String(max(0, health.browse.count - visible - review - linked)))
      primary("Enable Auto-Import", symbol: "checkmark") { health.accept() }
      Button {
        health.accept(manualOnly: true)
      } label: {
        Text("Connect for Manual Import").frame(maxWidth: .infinity, minHeight: 36)
      }.buttonStyle(.bordered)
      Text("Manual mode connects without importing this preview.").font(.footnote).foregroundStyle(
        .secondary)
    }.padding(.vertical, 6)
  }

  private var browser: some View {
    List {
      if health.busy {
        ProgressView("Reading workouts…")
      } else if health.browse.isEmpty {
        ContentUnavailableView(
          "No workouts to show", systemImage: "heart", description: Text(health.status))
      } else {
        ForEach(health.browse) { HealthLink(entry: $0, health: health) }
      }
    }.liftForm().navigationTitle("Browse Workouts").reviewBanner(health)
      .task { await health.fetch(browsing: true) }
  }

  private var dates: some View {
    Form {
      Section {
        DatePicker(
          "Start date", selection: Binding(get: { state.since }, set: setDate),
          in: ...Date(), displayedComponents: .date
        )
        .datePickerStyle(.graphical)
      } footer: {
        Text("Changing this date keeps previously imported workouts.")
      }
      Section {
        Button("Use Last 90 Days") { setDate(HealthLedger().since) }.buttonStyle(.bordered)
        Button("Start Today") { setDate(Date()) }.buttonStyle(.bordered)
      }
    }.liftForm().navigationTitle("Import From")
  }

  private func setDate(_ date: Date) {
    health.change {
      $0.since = Calendar.current.startOfDay(for: date)
      $0.anchor = nil
    }
  }

  private var activities: some View {
    Form {
      Section {
        Toggle(
          "All activities",
          isOn: Binding(
            get: { state.types.isSuperset(of: kinds) },
            set: { on in
              health.change {
                $0.types = on ? Set(kinds) : []
                $0.anchor = nil
              }
            }))
      } footer: {
        Text("Strength recordings can still match lifts when standalone strength imports are off.")
      }
      Section {
        ForEach(kinds, id: \.self) { kind in
          Toggle(
            kind,
            isOn: Binding(
              get: { state.types.contains(kind) },
              set: { on in
                health.change {
                  if on { $0.types.insert(kind) } else { $0.types.remove(kind) }
                  $0.anchor = nil
                }
              }))
        }
      }
    }.liftForm().navigationTitle("Activities")
  }

  private var privacy: some View {
    Form {
      Section("Read only") {
        Text(
          "Tiny Plates never writes to Apple Health. Workout summaries stay on this device and are included in your JSON backups."
        )
      }
      if state.excluded.contains(where: { $0.hasPrefix("com.apple.") }) {
        Section("Previous preferences") {
          Text("Some Apple workouts are blocked by an earlier preference.")
          Button("Restore Apple imports") {
            health.change { ledger in
              ledger.excluded = ledger.excluded.filter { !$0.hasPrefix("com.apple.") }
              ledger.anchor = nil
            }
            Task { await health.fetch(reset: true) }
          }
        }
      }
      Section("Check permissions") {
        Text(
          "Open Health → Profile → Apps → Tiny Plates. iOS may limit what this app can see, even while connected. Missing results never erase saved history."
        )
      }
    }.liftForm().navigationTitle("Access & Privacy")
  }

  private func setAutomatic(_ enabled: Bool) {
    health.change {
      $0.automatic = enabled
      $0.anchor = nil
    }
    health.stop()
    health.start()
    if enabled { Task { await health.fetch() } }
  }

  private func setNotifications(_ enabled: Bool) {
    Task {
      let allowed =
        enabled
        ? (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert]))
          == true : false
      notificationsDenied = enabled && !allowed
      health.change { $0.notify = allowed && $0.connected }
    }
  }
}

extension HealthEntry {
  fileprivate var symbol: String {
    switch kind {
    case "Walking": "figure.walk"
    case "Running": "figure.run"
    case "Cycling": "bicycle"
    case "Swimming": "figure.pool.swim"
    case "Hiking": "figure.hiking"
    default: strength ? "dumbbell.fill" : "heart.fill"
    }
  }
  fileprivate var timeRange: String {
    start.formatted(date: .omitted, time: .shortened) + " – "
      + end.formatted(date: .omitted, time: .shortened)
  }
}

extension HealthEntry.Decision {
  fileprivate var title: String {
    switch self {
    case .linked: "Linked to lift"
    case .existing: "Already in history"
    case .review: "Needs review"
    case .ignored: "Hidden from History"
    case .automatic: "Imported"
    case .separate: "Saved separately"
    case .waiting: "Not imported"
    }
  }
}

struct HealthLink: View {
  let entry: HealthEntry
  let health: HealthImport
  var inHistory = false
  var review = false
  var body: some View {
    NavigationLink {
      if review || entry.decision == .review {
        ReviewEditor(entry: health.state.entries[entry.id] ?? entry, health: health)
      } else {
        List { HealthMetrics(entry: entry, health: health) }
          .liftForm().navigationTitle("Workout Details").navigationBarTitleDisplayMode(.inline)
          .reviewBanner(health)
      }
    } label: {
      HStack(spacing: 12) {
        LiftIcon(symbol: entry.symbol)
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            Text(entry.kind).font(.headline)
            if let energy = entry.energy {
              Text(energy.formatted(.number.precision(.fractionLength(0))) + " kcal")
                .font(.subheadline).foregroundStyle(.secondary)
            }
          }
          Text("\(WorkoutFormat.duration(entry.duration)) · \(entry.source)")
            .font(.subheadline).foregroundStyle(LiftStyle.muted)
          Text(entry.start.formatted()).font(.caption).foregroundStyle(LiftStyle.muted)
          let decision = health.state.entries[entry.id]?.decision ?? .waiting
          let saved = health.state.entries[entry.id]
          Text(
            saved?.automaticActivityMatch == true
              ? "Matched automatically · Apple Watch"
              : saved?.replacedActivityID != nil
                ? "Apple Watch only" : entry.autoLinked ? "Matched automatically" : decision.title
          ).font(.caption.bold())
            .foregroundStyle(decision == .review ? LiftStyle.accent : LiftStyle.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
        if inHistory {
          Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
        }
      }
      .foregroundStyle(LiftStyle.ink)
      .multilineTextAlignment(.leading)
      .padding(.vertical, 8)
      .contentShape(Rectangle())
    }
  }
}

struct HealthMetrics: View {
  let entry: HealthEntry
  let health: HealthImport

  @State private var confirmRemove = false
  private var current: HealthEntry? { health.state.entries[entry.id] }
  private var decision: HealthEntry.Decision { current?.decision ?? .waiting }
  private var excluded: Bool { health.state.excluded.contains(entry.bundle) }
  private var editableLink: Bool {
    if case .linked = decision { return true }
    return false
  }
  private var linked: Bool {
    switch decision {
    case .linked: true
    case .existing(let id): health.rows.contains { $0.workout.id == id && !$0.activity }
    default: false
    }
  }
  private var statusColor: Color {
    switch decision {
    case .review: LiftStyle.accent
    case .waiting, .ignored: LiftStyle.muted
    default: LiftStyle.complete
    }
  }

  var body: some View {
    Section {
      VStack(alignment: .leading, spacing: 12) {
        Label(
          current?.replacedActivityID == nil ? decision.title : "Apple Watch only",
          systemImage: decision == .review
            ? "exclamationmark.circle"
            : decision == .ignored || decision == .waiting
              ? "minus.circle" : "checkmark.circle.fill"
        )
        .font(.subheadline.bold()).foregroundStyle(statusColor)
        HStack(spacing: 12) {
          LiftIcon(symbol: entry.symbol)
          VStack(alignment: .leading, spacing: 3) {
            Text(entry.kind).font(.title2.weight(.semibold))
            Text(
              entry.start.formatted(date: .abbreviated, time: .omitted) + " · " + entry.timeRange
            )
            .font(.subheadline).foregroundStyle(LiftStyle.muted)
          }
        }
        Label(entry.source, systemImage: "heart.fill")
          .font(.subheadline).foregroundStyle(LiftStyle.muted)
        Divider()
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: 124), spacing: 8)], alignment: .leading, spacing: 16
        ) {
          metric("Duration", WorkoutFormat.duration(entry.duration))
          if let kcal = entry.energy {
            metric("Energy", "\(kcal.formatted(.number.precision(.fractionLength(0)))) kcal")
          }
          if let meters = entry.distance, meters > 0 {
            let miles = health.app?.settings.defaultUnit == .lb
            let unit = miles ? "mi" : "km"
            let d = meters / (miles ? 1609.344 : 1000)
            metric("Distance", "\(d.formatted(.number.precision(.fractionLength(2)))) \(unit)")
            if let seconds = Int(exactly: (entry.duration / d).rounded()) {
              metric(
                "Avg. pace", String(format: "%ld:%02ld / %@", seconds / 60, seconds % 60, unit))
            }
            metric(
              "Avg. speed",
              "\((3600*d/entry.duration).formatted(.number.precision(.fractionLength(1)))) \(unit)/h"
            )
          }
        }
      }.padding(.vertical, 8)
    } header: {
      Text("Apple Health")
    }

    if decision == .review || (decision == .ignored && entry.apple) {
      Section {
        NavigationLink("Review workout") { ReviewEditor(entry: current ?? entry, health: health) }
      }
    } else if entry.apple && current?.reviewPartner == nil && health.state.connected && !excluded
      && decision == .waiting
    {
      Section {
        PrimaryAction("Import Workout") {
          health.change { state in
            state.entries[entry.id] = nil
            state.reconcile([entry], workouts: health.rows, manual: true)
          }
        }
      } footer: {
        Text("Possible duplicates go to Needs Review.")
      }
    }
    if health.state.connected {
      HealthSamples(entry: entry, health: health)
    }
    if linked || current?.visible == true {
      Section {
        Button(role: .destructive) {
          confirmRemove = true
        } label: {
          Label(
            linked ? "Unlink from Lift" : "Hide from History",
            systemImage: linked ? "link" : "minus.circle"
          )
          .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.bordered)
        .alert(
          linked ? "Unlink this recording?" : "Hide this workout from History?",
          isPresented: $confirmRemove
        ) {
          Button(linked ? "Unlink Recording" : "Hide Workout", role: .destructive) {
            hideRecording()
          }
          Button("Cancel", role: .cancel) {}
        } message: {
          Text(
            "Only this recording is affected. Tiny Plates will skip it on future imports. The original stays in Apple Health."
          )
        }
      } header: {
        Text("This workout")
      } footer: {
        Text(
          linked
            ? "Your logged exercises and sets will stay intact."
            : "The original stays in Apple Health.")
      }
    }
    if entry.apple && decision != .ignored
      && (current?.reviewPartner != nil || current?.automaticActivityMatch == true
        || decision == .separate || editableLink)
    {
      Section {
        NavigationLink("Change decision") { ReviewEditor(entry: current ?? entry, health: health) }
      }
    }
  }

  private func metric(_ label: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      Text(value).font(.title3.weight(.semibold)).monospacedDigit()
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func hideRecording() {
    var next = health.state
    if entry.apple {
      guard next.resolve(entry.id, as: .ignored) else { return }
    } else {
      next.entries[entry.id]?.decision = .ignored
    }
    _ = health.saveReview(
      next, ids: [entry.id], message: linked ? "Recording unlinked" : "Recording hidden")
  }

}

extension HealthLedger {
  var resolved: [HealthEntry] {
    entries.values.filter { item in
      guard item.apple else { return false }
      if item.automaticActivityMatch { return true }
      if item.reviewPartner != nil, let other = partner(for: item) {
        if case .review = item.decision { return false }
        if case .review = other.decision { return false }
        if case .existing = item.decision { return false }
        if case .existing = other.decision { return true }
        return item.id < other.id
      }
      switch item.decision {
      case .linked, .ignored, .separate: return true
      default: return false
      }
    }.sorted { $0.start > $1.start }
  }
}

extension View {
  func reviewBanner(_ health: HealthImport) -> some View {
    safeAreaInset(edge: .bottom) {
      if let receipt = health.receipt, receipt.owner == health.app?.ownerId {
        HStack {
          Label(receipt.message, systemImage: "checkmark").font(.subheadline.bold())
          Spacer()
          Button("Undo") { health.undoReview() }.font(.headline).frame(minHeight: 44)
        }.padding(.horizontal).padding(.vertical, 5).foregroundStyle(.white)
          .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 16)).padding()
      }
    }
  }
}

struct ReviewList: View {
  let health: HealthImport
  var body: some View {
    List {
      let pending = health.state.reviews
      if pending.isEmpty {
        Label("All caught up", systemImage: "checkmark.circle").foregroundStyle(.green)
      } else {
        Section("Needs review (\(pending.count))") {
          ForEach(pending) { item in HealthLink(entry: item, health: health, review: true) }
        }
      }
      if !health.state.resolved.isEmpty {
        Section {
          ForEach(health.state.resolved) { item in
            HealthLink(entry: item, health: health, review: true)
          }
        } header: {
          Text("Resolved")
        } footer: {
          Text("Tap a workout to change your decision.")
        }
      }
    }.liftForm().navigationTitle("Workout reviews").reviewBanner(health)
  }
}

private struct ReviewEditor: View {
  let entry: HealthEntry
  let health: HealthImport
  @Environment(\.dismiss) private var dismiss
  @State private var selection: Choice?
  @State private var failed = false
  private enum Choice: Hashable {
    case combine(String)
    case both, skip, only, watchOnly
  }
  private var matches: [WorkoutAggregate] {
    health.rows.filter { row in
      guard row.workout.status == .completed else { return false }
      if entry.decision == .linked(row.workout.id) || entry.replacedActivityID == row.workout.id
        || partner?.decision == .linked(row.workout.id)
        || partner?.decision == .existing(row.workout.id)
      {
        return true
      }
      if health.state.hiddenActivityIDs.contains(row.workout.id) { return false }
      return entry.matches(row)
    }
  }
  private var partner: HealthEntry? { health.state.partner(for: entry) }
  private var partnerLinked: Bool {
    switch partner?.decision {
    case .linked, .existing: true
    default: false
    }
  }
  private var candidates: [WorkoutAggregate] {
    matches.filter { row in
      let linked = health.state.linked(to: row.workout.id)
      return entry.compatible(row) && (linked == nil || linked?.id == entry.id)
    }
  }
  private var replaceable: WorkoutAggregate? {
    guard partner == nil, matches.count == 1, let row = matches.first,
      health.state.canReplace(row, with: entry)
    else { return nil }
    return row
  }
  private var options: [Choice] {
    var result = candidates.map { Choice.combine($0.workout.id) }
    if replaceable != nil { result.append(.watchOnly) }
    if partner != nil && !partnerLinked { result.append(.only) }
    return result + [.both, .skip]
  }
  private var choice: Choice {
    if let selection, options.contains(selection) { return selection }
    if entry.decision == .ignored { return .skip }
    if case .linked(let id) = entry.decision, options.contains(.combine(id)) { return .combine(id) }
    if partner?.decision == .ignored { return .only }
    if entry.replacedActivityID != nil && replaceable != nil { return .watchOnly }
    if entry.decision == .separate { return .both }
    if candidates.count == 1, matches.count == 1, partner == nil, let one = candidates.first {
      return .combine(one.workout.id)
    }
    return .both
  }
  private func label(_ option: Choice) -> String {
    switch option {
    case .watchOnly: return "Keep Apple Watch only"
    case .combine(let id):
      if matches.count == 1 && partner == nil { return "Combine into one workout" }
      if let row = candidates.first(where: { $0.workout.id == id }) {
        return "Link to " + health.title(row) + " · " + time(row.workout.healthStart)
      }
      return "Combine"
    case .both:
      if partnerLinked { return "Keep B linked and add A separately" }
      if matches.isEmpty && partner == nil { return "Add to History" }
      return matches.count + (partner == nil ? 0 : 1) == 1
        ? "Save as two workouts" : "Keep all workouts"
    case .skip:
      if partnerLinked { return "Keep B linked and hide A" }
      if replaceable != nil { return "Keep original activity only" }
      if partner != nil && !matches.isEmpty { return "Hide A and keep B with existing workouts" }
      if let partner { return "Keep B · " + description(partner) + " only" }
      if matches.count == 1 && !candidates.isEmpty { return "Keep my lift only" }
      return "Hide this recording"
    case .only where !matches.isEmpty: return "Hide B and keep A with existing workouts"
    case .only: return "Keep A · " + description(entry) + " only"
    }
  }
  private func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
  private func description(_ item: HealthEntry) -> String {
    item.kind + " · " + time(item.start) + " · " + WorkoutFormat.duration(item.duration)
  }
  private func stats(_ item: HealthEntry) -> String {
    var parts = [WorkoutFormat.duration(item.duration)]
    if let distance = item.distance {
      parts.append(
        Measurement(value: distance, unit: UnitLength.meters).formatted(
          .measurement(width: .abbreviated, usage: .road)))
    }
    if let energy = item.energy {
      parts.append(energy.formatted(.number.precision(.fractionLength(0))) + " kcal")
    }
    return parts.joined(separator: " · ")
  }
  private func recording(
    _ name: String, _ title: String, _ detail: String, _ start: Date, _ end: Date, _ color: Color,
    bar: Bool = true
  ) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      if !name.isEmpty { Text(name).font(.caption.bold()).foregroundStyle(color) }
      Text(title).font(.headline)
      Text(time(start) + " – " + time(end) + " · " + detail).font(.subheadline).foregroundStyle(
        .secondary)
      if bar {
        let first = min(
          entry.start, partner?.start ?? entry.start,
          matches.map { $0.workout.healthStart }.min() ?? entry.start)
        let last = max(
          entry.end, partner?.end ?? entry.end,
          matches.map { $0.workout.healthEnd }.max() ?? entry.end)
        GeometryReader { geo in
          let scale = geo.size.width / max(1, last.timeIntervalSince(first))
          Capsule().fill(color.opacity(0.12)).overlay(alignment: .leading) {
            Capsule().fill(color).frame(width: max(1, end.timeIntervalSince(start) * scale)).offset(
              x: start.timeIntervalSince(first) * scale)
          }
        }.frame(height: 5).accessibilityHidden(true)
      }
    }.padding(.vertical, 4)
  }
  private func lift(_ row: WorkoutAggregate, projected: HealthLedger? = nil) -> some View {
    let preview = projected != nil
    let linked = projected?.linked(to: row.workout.id)
    var detail = row.activity ? "Activity" : "\(row.exercises.count) exercises"
    if row.activity {
      if let energy = row.workout.details?.energyKcal {
        detail += " · " + energy.formatted(.number.precision(.fractionLength(0))) + " kcal"
      } else {
        detail += " · No calories recorded"
      }
    }
    let status =
      entry.replacedActivityID == row.workout.id ? "Hidden original" : "Already in History"
    return recording(
      preview ? "" : status, health.title(row),
      detail + (linked.map { " · Watch · " + stats($0) } ?? ""), row.workout.healthStart,
      row.workout.healthEnd, .teal, bar: !preview)
  }
  private func sample(_ item: HealthEntry, preview: Bool) -> some View {
    let status =
      item.visible
      ? "Already in History"
      : item.decision == .ignored ? "Hidden" : item.decision == .review ? "Incoming" : "Linked"
    let marker = partner == nil ? "" : (item.id == entry.id ? "A · " : "B · ")
    return recording(
      preview ? "" : status + " · " + item.source, marker + item.kind, stats(item), item.start,
      item.end, item.id == entry.id ? .blue : .teal, bar: !preview)
  }
  private var preview: some View {
    let next = proposal?.ledger ?? health.state
    let workouts = matches.filter { !next.hiddenActivityIDs.contains($0.workout.id) }
    let samples = [entry, partner].compactMap { $0 }.compactMap { next.entries[$0.id] }.filter(
      \.visible)
    let count = workouts.count + samples.count
    return Section("History preview · \(count) \(count == 1 ? "workout" : "workouts")") {
      ForEach(workouts, id: \.workout.id) { lift($0, projected: next) }
      ForEach(samples) { sample($0, preview: true) }
      if choice == .watchOnly {
        Text("The original stays saved. Change this decision anytime.").font(.footnote)
      }
      if choice == .skip || choice == .only {
        Text(
          (partner == nil ? "" : choice == .only ? "B · " : "A · ")
            + description(choice == .only ? partner ?? entry : entry)
            + " will be hidden in Tiny Plates."
        ).font(.footnote)
      }
    }
  }
  var body: some View {
    List {
      Section {
        if entry.autoLinked || entry.automaticActivityMatch {
          Label("Matched automatically", systemImage: "checkmark.circle").foregroundStyle(.green)
        }
        if entry.missingOriginal == true {
          Label(
            "The original workout is no longer linked. Your Apple Health summary is still saved.",
            systemImage: "info.circle")
        }
        ForEach(matches, id: \.workout.id) { lift($0) }
        sample(entry, preview: false)
        if let partner { sample(partner, preview: false) }
      } header: {
        Text(entry.start.formatted(date: .complete, time: .omitted))
      }
      Section("What should appear in History?") {
        ForEach(options, id: \.self) { option in
          Button {
            withAnimation { selection = option }
          } label: {
            HStack {
              Image(systemName: choice == option ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(choice == option ? Color.teal : .secondary)
              VStack(alignment: .leading) {
                Text(label(option)).font(.body.weight(.medium))
                if option == .watchOnly {
                  Text(stats(entry) + " · Hide the original in Tiny Plates.").font(.caption)
                    .foregroundStyle(.secondary)
                }
                if case .combine = option {
                  Text("Keep your sets and add Watch stats.").font(.caption).foregroundStyle(
                    .secondary)
                }
              }
            }.foregroundStyle(LiftStyle.ink).frame(
              maxWidth: .infinity, minHeight: 36, alignment: .leading
            ).contentShape(Rectangle())
          }.accessibilityAddTraits(choice == option ? .isSelected : [])
        }
      }
      preview
    }.liftForm().navigationTitle(partner == nil ? "Same workout?" : "Compare recordings")
      .navigationBarTitleDisplayMode(.inline)
      .safeAreaInset(edge: .bottom) {
        VStack {
          PrimaryAction(label(choice)) { save() }
          Text("You can undo this. Apple Health stays unchanged.").font(.caption).foregroundStyle(
            .secondary)
        }.padding().background(.regularMaterial)
      }
      .alert("Couldn’t save this review", isPresented: $failed) {
        Button("OK", role: .cancel) {}
      } message: {
        Text("Return to the list and try again. No change was saved.")
      }
  }
  private var proposal: (ledger: HealthLedger, ids: Set<String>, message: String)? {
    var next = health.state
    guard next.entries[entry.id] == entry else { return nil }
    let decision: HealthEntry.Decision
    let message: String
    switch choice {
    case .watchOnly:
      decision = .separate
      message = "Watch recording kept"
    case .combine(let id):
      decision = .linked(id)
      message = "Watch data linked to lift"
    case .both:
      decision = .separate
      message = "History updated"
    case .only:
      decision = .separate
      message = "One recording kept"
    case .skip:
      decision = .ignored
      message = "Recording hidden"
    }
    let other = partner?.id
    guard
      next.resolve(
        entry.id, as: decision, partner: other, keepPartner: choice != .only,
        replacing: choice == .watchOnly ? replaceable : nil)
    else { return nil }
    return (next, Set([entry.id, other].compactMap { $0 }), message)
  }
  private func save() {
    guard let proposal,
      health.saveReview(proposal.ledger, ids: proposal.ids, message: proposal.message)
    else {
      failed = true
      return
    }
    dismiss()
  }
}

struct RelinkRecordings: View {
  let workout: WorkoutAggregate
  let health: HealthImport
  @State private var failed = false

  var body: some View {
    let options = health.state.relinkOptions(for: workout)
    if !options.isEmpty {
      Section("Apple Health") {
        ForEach(options) { item in
          VStack(alignment: .leading, spacing: 6) {
            Text(item.kind).font(.headline)
            Text(item.source).font(.subheadline)
            Text(
              item.start.formatted() + " · " + WorkoutFormat.duration(item.duration)
                + (item.energy.map {
                  " · \($0.formatted(.number.precision(.fractionLength(0)))) kcal"
                } ?? "")
            )
            .font(.caption).foregroundStyle(.secondary)
            Button("Relink to this workout", systemImage: "link") {
              var next = health.state
              guard next.relink(item.id, to: workout),
                health.saveReview(next, ids: [item.id], message: "Recording linked")
              else {
                failed = true
                return
              }
            }.buttonStyle(.bordered)
          }
        }
      }.alert("Couldn’t relink recording", isPresented: $failed) {
        Button("OK", role: .cancel) {}
      }
    }
  }
}
