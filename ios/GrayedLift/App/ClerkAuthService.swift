import ClerkKit
import Foundation
import GrayedStore

enum AuthConfigurationState: Sendable, Equatable {
    case configured
    case unconfigured
}

/// Bridges ClerkKit to `GrayedStore.BearerTokenProvider`.
/// When `CLERK_PUBLISHABLE_KEY` is absent in `Secrets.xcconfig`, stays cleanly stubbed
/// so local GRDB storage remains fully usable offline.
final class ClerkAuthService: Sendable {
    let configurationState: AuthConfigurationState

    @MainActor
    init(config: AppConfig) {
        if let publishableKey = config.clerkPublishableKey {
            Clerk.configure(publishableKey: publishableKey)
            self.configurationState = .configured
        } else {
            self.configurationState = .unconfigured
        }
    }

    struct AccountToken: BearerTokenProvider {
        let accountId: String

        @MainActor
        func bearerToken() async throws -> String? {
            guard let session = Clerk.shared.session, session.user?.id == accountId else { return nil }
            // Convex needs the audience and verified-email claims from its JWT template.
            let token = try await session.getToken(.init(template: "convex"))
            guard Clerk.shared.session?.id == session.id else { return nil }
            return token
        }
    }

    @MainActor
    var signedInAccountId: String? {
        guard configurationState == .configured else { return nil }
        return Clerk.shared.user?.id
    }
}
