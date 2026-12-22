import ClerkKit
import Network
import SwiftUI

@main
struct GrayedLiftApp: App {
    @State private var guest = AppContainer()
    @State private var account: AppContainer?
    @AppStorage("showDeviceWorkouts") private var showGuest = false
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            rootView
                .environment(\.deviceLibrary, guest)
                .tint(LiftStyle.tint)
                .onChange(of: guest.authService.signedInAccountId, initial: true) { _, id in
                    account = id.map { AppContainer(config: guest.config, service: guest.authService, account: $0) }
                }
        }
    }

    @ViewBuilder
    private var rootView: some View {
        let container = showGuest ? guest : (account ?? guest)
        if guest.authService.configurationState == .configured {
            WorkoutsView()
                .environment(container)
                .environment(Clerk.shared)
                .environment(\.showDeviceWorkouts, $showGuest)
                .task(id: phase) {
                    guard phase == .active, container.transport != nil else { return }
                    let monitor = NWPathMonitor()
                    let (changes, events) = AsyncStream.makeStream(of: Bool.self, bufferingPolicy: .bufferingNewest(2))
                    monitor.pathUpdateHandler = { events.yield($0.status == .satisfied) }
                    monitor.start(queue: DispatchQueue(label: "GrayedLift.connectivity"))
                    defer { monitor.cancel() }
                    await container.sync()
                    var online = true
                    for await connected in changes {
                        if connected && !online { await container.sync() }
                        online = connected
                    }
                }
                .id(container.ownerId)
        } else {
            WorkoutsView().environment(guest)
        }
    }
}

extension EnvironmentValues {
    @Entry var deviceLibrary: AppContainer? = nil
    @Entry var showDeviceWorkouts: Binding<Bool> = .constant(false)
}
