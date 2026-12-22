import ClerkKit
import Foundation
import Observation

/// Only Clerk persists the pending challenge. Passwords and codes live in the sheet.
@MainActor @Observable
final class EmailAuthFlow {
    enum Step: String {
        case signIn = "Sign In"
        case create = "Create Account"
        case forgot = "Send Reset Code"
        case verify = "Verify Email"
        case resetCode = "Verify Reset Code"
        case secondFactor = "Verify Sign-In"
        case newPassword = "Set New Password"
        case complete = "Signed In"

        var needsCode: Bool { self == .verify || self == .resetCode || self == .secondFactor }
        var needsEmail: Bool { self == .signIn || self == .create || self == .forgot }
    }

    var step = Step.signIn
    var email = ""
    private var signUp: SignUp?
    private var signIn: SignIn?
    private var auth: Auth { Clerk.shared.auth }

    func resume() {
        if let attempt = auth.currentSignIn, let address = attempt.identifier {
            if attempt.status == .needsNewPassword {
                step = .newPassword
            } else if attempt.status == .needsFirstFactor,
                      attempt.firstFactorVerification?.strategy == .resetPasswordEmailCode {
                step = .resetCode
            } else if requiresEmailFactor(attempt) {
                step = .secondFactor
            }
            if step != .signIn {
                signIn = attempt
                email = address
                return
            }
        }
        if let attempt = auth.currentSignUp, attempt.status == .missingRequirements,
           attempt.passwordEnabled, attempt.abandonAt > Date(),
           attempt.unverifiedFields.contains(.emailAddress), let address = attempt.emailAddress {
            signUp = attempt
            email = address
            step = .verify
        }
    }

    func submit(password: String, code: String) async throws {
        email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        switch step {
        case .signIn:
            try await advance(auth.signInWithPassword(identifier: email, password: password))
        case .create:
            let attempt = try await auth.signUp(emailAddress: email, password: password)
            if attempt.status == .complete {
                try await finish(attempt.createdSessionId)
            } else {
                guard attempt.unverifiedFields.contains(.emailAddress) else { throw Failure.unsupported }
                signUp = attempt
                step = .verify
                try await resend()
            }
        case .forgot:
            let attempt = try await auth.signIn(email)
            signIn = try await attempt.sendResetPasswordEmailCode()
            step = .resetCode
        case .verify:
            guard let attempt = signUp else { throw Failure.expired }
            let result = try await attempt.verifyEmailCode(code)
            guard result.status == .complete else { throw Failure.unsupported }
            try await finish(result.createdSessionId)
        case .resetCode:
            try await advance(pendingSignIn().verifyCode(code))
        case .secondFactor:
            try await advance(pendingSignIn().verifyMfaCode(code, type: .emailCode))
        case .newPassword:
            try await advance(pendingSignIn().resetPassword(newPassword: password, signOutOfOtherSessions: false))
        case .complete:
            break
        }
    }

    func resend() async throws {
        switch step {
        case .verify:
            guard let attempt = signUp else { throw Failure.expired }
            signUp = try await attempt.sendEmailCode()
        case .resetCode:
            signIn = try await pendingSignIn().sendResetPasswordEmailCode()
        case .secondFactor:
            signIn = try await pendingSignIn().sendMfaEmailCode()
        default:
            throw Failure.expired
        }
    }

    private func pendingSignIn() throws -> SignIn {
        guard let attempt = signIn else { throw Failure.expired }
        return attempt
    }

    private func requiresEmailFactor(_ attempt: SignIn) -> Bool {
        (attempt.status == .needsClientTrust || attempt.status == .needsSecondFactor)
            && attempt.supportedSecondFactors?.contains { $0.strategy == .emailCode } == true
    }

    private func advance(_ attempt: SignIn) async throws {
        signIn = attempt
        if attempt.status == .complete {
            try await finish(attempt.createdSessionId)
        } else if attempt.status == .needsNewPassword {
            step = .newPassword
        } else if requiresEmailFactor(attempt) {
            step = .secondFactor
            try await resend()
        } else {
            throw Failure.unsupported
        }
    }

    private func finish(_ id: String?) async throws {
        guard let id else { throw Failure.expired }
        if Clerk.shared.session?.id != id { try await auth.setActive(sessionId: id) }
        step = .complete
    }

    private enum Failure: LocalizedError {
        case expired, unsupported
        var errorDescription: String? {
            switch self {
            case .expired: "This request expired. Start over to get a new code."
            case .unsupported: "This account requires another verification method. Try a different sign-in option."
            }
        }
    }
}
