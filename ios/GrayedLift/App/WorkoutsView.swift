import AuthenticationServices
import ClerkKit
import GrayedCore
import GrayedStore
import SwiftUI

struct WorkoutsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.scenePhase) private var phase
    @AppStorage("dismissedWorkoutRecovery") private var dismissedRecovery = ""
    @State private var filter = "All"
    @State private var path = NavigationPath()
    private enum Page: Hashable { case today, templates, history }
    @State private var tab: Page = .today
    // Present the selected snapshot atomically, even on the first edit.
    private enum Editor: Identifiable {
        case new
        case edit(TemplateAggregate)

        var id: String {
            switch self {
            case .new: "new"
            case .edit(let item): "edit-\(item.template.id)"
            }
        }
    }

    @State private var templateSearch = ""
    @State private var deletingTemplate: Template?
    @State private var editor: Editor?
    @State private var requestedTemplate: String?
    @State private var confirmReplace = false
    @State private var actionError: String?

    var body: some View {
        NavigationStack(path: $path) {
            Group { homeContent }
                .navigationTitle("Tiny Plates")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Label("Tiny Plates", systemImage: "dumbbell.fill")
                            .labelStyle(.titleAndIcon)
                            .font(.headline.bold())
                            .foregroundStyle(LiftStyle.ink)
                    }
                    if container.authService.configurationState == .configured {
                        ToolbarItem(placement: .topBarLeading) { AppleSignInButton() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Settings", systemImage: "gearshape") { path.append(WorkoutRoute.settings) }
                            .disabled(container.startupError != nil)
                    }
                }
                .navigationDestination(for: WorkoutRoute.self) { route in
                    switch route {
                    case let .active(id):
                        ActiveWorkoutView(workoutId: id) { finishedId in
                            if !path.isEmpty { path.removeLast() }
                            path.append(WorkoutRoute.detail(finishedId, justFinished: true))
                        } onLeft: {
                            if !path.isEmpty { path.removeLast() }
                        }
                    case let .detail(id, justFinished):
                        WorkoutDetailView(workoutId: id, justFinished: justFinished) {
                            path = NavigationPath()
                        } onResumed: {
                            path = NavigationPath([WorkoutRoute.active(id)])
                        }
                    case let .edit(id):
                        EditWorkoutView(workoutId: id)
                    case .settings:
                        SettingsView()
                    }
                }
                .confirmationDialog(
                    "A workout is already in progress",
                    isPresented: $confirmReplace,
                    titleVisibility: .visible
                ) {
                    Button("Resume Workout") { resume() }
                    Button("Discard and start new", role: .destructive) { discardAndStart() }
                    Button("Cancel", role: .cancel) {}
                }
                .alert("Couldn’t update the workout", isPresented: errorPresented) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(actionError ?? "")
                }
                .onAppear { container.reloadLocal(schedule: false) }
        }
        .modifier(DeviceMergePrompt(atHome: path.isEmpty && editor == nil))
        .onAppear { container.health.start() }
        .onDisappear { container.health.stop() }
        .task(id: phase) { if phase == .active { container.health.start(); await container.health.fetch() } }
    }

    @ViewBuilder
    private var homeContent: some View {
        if let error = container.startupError {
            ContentUnavailableView("Local Store Error", systemImage: "exclamationmark.triangle",
                                   description: Text(error))
        } else {
            TabView(selection: $tab) {
                Tab("Train", systemImage: "dumbbell", value: Page.today) {
                    TimelineView(.everyMinute) { context in
                        today(context.date)
                    }
                }
                Tab("Templates", systemImage: "square.stack", value: Page.templates) {
                    templates
                }
                Tab("History", systemImage: "clock.arrow.circlepath", value: Page.history) {
                    history
                }
            }
            .sheet(item: $editor) { selection in
                switch selection {
                case .new: TemplateEditor()
                case .edit(let item): TemplateEditor(initial: item)
                }
            }
        }
    }

    private func today(_ date: Date) -> some View {
        let dashboard = WorkoutDashboard(ownerId: container.ownerId, templates: container.templates,
            workouts: container.history.filter { !$0.activity } + [container.activeWorkout].compactMap { $0 }, now: date)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(date, format: .dateTime.weekday(.wide).month(.wide).day())
                        .liftCaption().foregroundStyle(LiftStyle.muted)
                    LiftHeading("Train")
                }
                if let active = container.activeWorkout {
                    resumePanel(active)
                } else {
                    Button {
                        requestedTemplate = nil
                        startFresh()
                    } label: {
                        Label("Quick Start", systemImage: "plus")
                            .foregroundStyle(LiftStyle.onTint)
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                    recoveryCard
                }
                VStack(spacing: 8) {
                    sectionHeading("From a template", page: .templates)
                    if dashboard.recent.isEmpty {
                        if container.templates.isEmpty {
                            newTemplateButton
                        } else {
                            Button { tab = .templates } label: {
                                LiftRow(symbol: "square.stack", title: "Choose a Template",
                                        subtitle: "Start a saved routine", accessory: "chevron.right")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    ForEach(dashboard.recent, id: \.template.id) { item in
                        templateButton(item)
                    }
                }
                Divider()
                WeeklyProgress(dashboard: dashboard, goal: min(7, max(1, container.settings.weeklyGoal)))
                if let workout = container.history.first(where: { !$0.activity }) {
                    VStack(spacing: 8) {
                        sectionHeading("Last workout", page: .history)
                        historyLink(workout)
                    }
                }
                statusBanner
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .background(LiftStyle.canvas)
    }

    @ViewBuilder
    private var recoveryCard: some View {
        let now = GrayedStore.nowMilliseconds()
        if let row = container.history.filter({ $0.canResume(at: now) }).max(by: {
            ($0.workout.endedAt ?? 0) < ($1.workout.endedAt ?? 0)
        }), let end = row.workout.endedAt {
            let key = "\(row.workout.ownerId):\(row.workout.id):\(end)"
            if dismissedRecovery != key {
                BeforeDeadline(row.resumeDeadline) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.workout.details?.title ?? container.templateName(for: row.workout.templateId) ?? "Quick Start").font(.headline)
                                let minutes = (now - end) / 60_000
                                Text(minutes == 0 ? "Finished just now" : "Finished \(minutes) min ago")
                                    .font(.subheadline).foregroundStyle(LiftStyle.muted)
                            }
                            Spacer()
                            Button { dismissedRecovery = key } label: {
                                Image(systemName: "xmark").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Dismiss workout recovery")
                        }
                        PrimaryAction("Resume Workout") { reopen(row.workout.id) }
                    }
                    .padding(16)
                    .liftCard()
                }
            }
        }
    }

    private func reopen(_ id: String) {
        do {
            try container.resumeWorkout(workoutId: id)
            path.append(WorkoutRoute.active(id))
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func resumePanel(_ active: WorkoutAggregate) -> some View {
        let start = Date(timeIntervalSince1970: Double(active.workout.startedAt) / 1000)
        let title = active.workout.details?.title ?? container.templateName(for: active.workout.templateId)
        let next = active.exercises.first { $0.sets.contains { !$0.isCompleted } }
        let logged = active.exercises.reduce(0) { $0 + $1.sets.filter(\.isCompleted).count }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("In progress", systemImage: "stopwatch").font(.subheadline.weight(.semibold))
                Spacer()
                Text(start, style: .timer).monospacedDigit().fixedSize()
            }
            .foregroundStyle(LiftStyle.accent)
            Text(title ?? "Quick Start").font(.title2.bold())
            Text(logged == 1 ? "1 set logged" : "\(logged) sets logged")
                .font(.subheadline).foregroundStyle(LiftStyle.muted)
            if let next {
                Text("Next up · \(container.name(for: next.exercise.exerciseId))")
                    .font(.subheadline.weight(.medium))
            }
            AdaptiveRow {
                PrimaryAction("Resume", action: resume)
                Button {
                    requestedTemplate = nil
                    confirmReplace = true
                } label: {
                    Text("New Workout").frame(minHeight: 44)
                }
            }
        }
        .padding(16)
        .liftCard()
    }

    private func sectionHeading(_ title: String, page: Page) -> some View {
        HStack {
            Text(title).font(.title3.bold()).foregroundStyle(LiftStyle.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if page == .history || !container.templates.isEmpty {
                Button("See All") { tab = page }
                    .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    .accessibilityLabel("See all \(page == .history ? "workouts" : "templates")")
            }
        }
    }

    private var templates: some View {
        let query = templateSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = container.templates.filter { item in
            query.isEmpty || item.template.name.localizedStandardContains(query)
                || item.exercises.contains { row in
                    row.deletedAt == nil && container.name(for: row.exerciseId).localizedStandardContains(query)
                }
        }
        return List {
            VStack(alignment: .leading, spacing: 12) {
                LiftHeading("Templates")
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(LiftStyle.muted)
                    TextField("Search templates or exercises", text: $templateSearch)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                    if !templateSearch.isEmpty {
                        Button { templateSearch = "" } label: {
                            Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.leading, 14)
                .frame(minHeight: 46)
                .liftCard()
                newTemplateButton
            }
            .listRowInsets(EdgeInsets(top: 18, leading: 18, bottom: 6, trailing: 18))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            if matches.isEmpty && !query.isEmpty {
                ContentUnavailableView.search(text: query)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            ForEach(matches, id: \.template.id) { item in
                HStack(spacing: 4) {
                    templateButton(item, inLibrary: true)
                    Button { editor = .edit(item) } label: {
                        Image(systemName: "pencil").frame(width: 44, height: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Edit \(item.template.name)")
                }
                .padding(.trailing, 8)
                .liftCard()
                .listRowInsets(EdgeInsets(top: 6, leading: 18, bottom: 6, trailing: 18))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    // A destructive swipe removes the row before confirmation.
                    Button("Delete", systemImage: "trash") {
                        deletingTemplate = item.template
                    }
                    .tint(.red)
                }
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.interactively)
        .liftForm()
        .modifier(TemplateDeletion(selection: $deletingTemplate))
    }

    private var newTemplateButton: some View {
        Button { editor = .new } label: {
            LiftRow(symbol: "square.stack", title: "New Template",
                    subtitle: "Plan exercises and sets", accessory: "plus.circle")
        }
        .buttonStyle(.plain)
    }

    private func templateButton(_ item: TemplateAggregate, inLibrary: Bool = false) -> some View {
        Button { startTemplate(item.template.id) } label: {
            let sets = item.exercises.reduce(0) { $0 + $1.setCount }
            let lifts = item.exercises.count
            LiftRow(symbol: "dumbbell.fill", title: item.template.name,
                    subtitle: "\(lifts == 1 ? "1 exercise" : "\(lifts) exercises") · \(sets == 1 ? "1 set" : "\(sets) sets")",
                    accessory: "play.circle.fill", bordered: !inLibrary)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Starts this workout")
    }

    private var history: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                LiftHeading("History")
                Picker("Filter", selection: $filter) {
                    ForEach(["All","Strength","Activities"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented)
                let pending = container.health.state.reviews
                if !pending.isEmpty || !container.health.state.resolved.isEmpty {
                    NavigationLink {
                        ReviewList(health: container.health)
                    } label: {
                        HStack {
                            if pending.isEmpty { Label("Workout reviews", systemImage: "checkmark.circle") } else { Label("Needs Review (\(pending.count))", systemImage: "exclamationmark.circle") }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.bold())
                        }
                        .font(.headline).foregroundStyle(LiftStyle.accent).padding(14)
                        .background(LiftStyle.accentWash, in: RoundedRectangle(cornerRadius: 14))
                    }.buttonStyle(.plain)
                }
                let feed = HistoryItem.feed(container.history, container.health.state, filter)
                if feed.isEmpty {
                    ContentUnavailableView("No workouts yet", systemImage: "dumbbell",
                        description: Text("Finished workouts will appear here."))
                }
                ForEach(feed) { item in
                    switch item {
                    case .workout(let row):
                        HStack {
                            historyLink(row)
                            if container.activeWorkout == nil, row.canResume(at: GrayedStore.nowMilliseconds()) {
                                BeforeDeadline(row.resumeDeadline) {
                                    Menu {
                                        Button("Resume Workout", systemImage: "arrow.uturn.backward") {
                                            reopen(row.workout.id)
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis").frame(width: 44, height: 44)
                                    }
                                    .accessibilityLabel("Workout options")
                                }
                            }
                        }
                    case .health(let entry): HealthLink(entry: entry, health: container.health, inHistory: true).buttonStyle(.plain)
                    }
                }
            }
            .padding(18)
        }
        .background(LiftStyle.canvas)
    }

    private func historyLink(_ workout: WorkoutAggregate) -> some View {
        NavigationLink(value: WorkoutRoute.detail(workout.workout.id)) {
            let date = Date(timeIntervalSince1970: Double(workout.workout.startedAt) / 1000)
            let title = workout.workout.details?.title ?? container.templateName(for: workout.workout.templateId)
            HStack(spacing: 14) {
                VStack(spacing: 0) {
                    Text(date, format: .dateTime.month(.abbreviated))
                        .font(.caption.bold()).textCase(.uppercase).foregroundStyle(LiftStyle.accent)
                    Text(date, format: .dateTime.day()).font(.title2.weight(.medium))
                }
                .frame(minWidth: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title ?? "Quick Start").font(.headline)
                    Text(summary(workout)).font(.subheadline).foregroundStyle(LiftStyle.muted).lineLimit(2)
                    Text(date, format: .dateTime.weekday(.wide).hour().minute()).font(.caption).foregroundStyle(LiftStyle.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }
            .foregroundStyle(LiftStyle.ink)
            .multilineTextAlignment(.leading)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var statusBanner: some View {
        if container.authService.configurationState == .unconfigured {
            banner(
                icon: "icloud.slash",
                text: "Saved on this device. Sync is unavailable."
            )
        } else if container.authService.signedInAccountId != nil {
            if container.ownerId == AppContainer.localOwnerId {
                banner(icon: "iphone", text: "Device workouts only. Switch back to your account in Settings.")
            } else if container.syncing {
                ProgressView("Syncing workouts…")
            } else if container.showSyncNotice || container.transport == nil {
                banner(icon: "icloud", text: container.transport == nil ? "Sync unavailable in this build." : container.syncMessage)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                EmailAuthButton()
                Text("You can keep logging offline without an account.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func banner(icon: String, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 4)
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )
    }

    private func summary(_ workout: WorkoutAggregate) -> String {
        let names = workout.exercises.map { container.name(for: $0.exercise.exerciseId) }
        let sets = workout.exercises.reduce(0) { $0 + $1.sets.filter(\.isCompleted).count }
        if names.isEmpty {
            if let notes = workout.workout.details?.notes { return notes }
            if let end = workout.workout.endedAt, end > workout.workout.startedAt {
                return WorkoutFormat.duration(Double(end - workout.workout.startedAt) / 1000)
            }
            return "No exercises"
        }
        return "\(names.joined(separator: ", ")) · \(sets == 1 ? "1 set" : "\(sets) sets")"
    }

    private func startTemplate(_ id: String) {
        requestedTemplate = id
        if container.activeWorkout != nil {
            confirmReplace = true
        } else {
            startFresh()
        }
    }

    private func startFresh() {
        do {
            let workout = try container.startWorkout(templateId: requestedTemplate)
            path.append(WorkoutRoute.active(workout.workout.id))
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func resume() {
        guard let id = container.activeWorkout?.workout.id else { return }
        path.append(WorkoutRoute.active(id))
    }

    private func discardAndStart() {
        do {
            let workout = try container.replaceActiveWorkout(templateId: requestedTemplate)
            path.append(WorkoutRoute.active(workout.workout.id))
        } catch {
            actionError = error.localizedDescription
        }
    }
}

private struct AppleSignInButton: View {
    @Environment(Clerk.self) private var clerk
    @State private var signingIn = false
    @State private var showSignInError = false

    var body: some View {
        if clerk.isLoaded && clerk.session == nil {
            Button {
                signingIn = true
                Task { await signIn() }
            } label: {
                Label("Sign in with Apple", systemImage: "apple.logo")
            }
            .disabled(signingIn)
            .alert("Couldn’t sign in", isPresented: $showSignInError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Try signing in with Apple again.")
            }
        }
    }

    private func signIn() async {
        defer { signingIn = false }
        do {
            try await clerk.auth.signInWithApple()
            showSignInError = clerk.session == nil
        } catch let error as ASAuthorizationError where error.code == .canceled {
            return
        } catch {
            showSignInError = true
        }
    }
}

private struct LiftRow: View {
    let symbol: String
    let title: String
    let subtitle: String
    let accessory: String
    var bordered = true
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let row = HStack(spacing: 12) {
            if !size.isAccessibilitySize { LiftIcon(symbol: symbol) }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(LiftStyle.ink)
                Text(subtitle).font(.subheadline).foregroundStyle(LiftStyle.muted)
                    .lineLimit(size.isAccessibilitySize ? nil : 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: accessory)
                .font(accessory == "chevron.right" ? .subheadline.bold() : .title2)
                .foregroundStyle(LiftStyle.accent)
                .accessibilityHidden(true)
        }
        .multilineTextAlignment(.leading)
        .padding(13)
        .contentShape(Rectangle())
        if bordered { row.liftCard() } else { row }
    }
}

private struct WeeklyProgress: View {
    let dashboard: WorkoutDashboard
    let goal: Int
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let count = dashboard.weeklyCount
        let layout = size >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        VStack(alignment: .leading, spacing: 12) {
            Text("This week").font(.headline)
            layout {
                metric("Workouts", value: "\(count) / \(goal)")
                metric("Sets", value: String(dashboard.weeklySets))
                metric("Time", value: WorkoutFormat.duration(dashboard.weeklyDuration))
            }
            HStack(spacing: 5) {
                ForEach(0..<goal, id: \.self) { index in
                    Capsule().fill(index < count ? LiftStyle.accent : LiftStyle.edge)
                        .frame(height: 5)
                }
            }
            .accessibilityHidden(true)
        }
        .foregroundStyle(LiftStyle.ink)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("This week, \(count) of \(goal) workouts, \(dashboard.weeklySets) sets, \(WorkoutFormat.duration(dashboard.weeklyDuration))")
    }

    private func metric(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title3.weight(.semibold).monospacedDigit())
                .contentTransition(.numericText())
            Text(label).font(.subheadline).foregroundStyle(LiftStyle.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
