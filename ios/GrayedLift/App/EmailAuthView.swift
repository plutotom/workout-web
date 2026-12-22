import ClerkKit
import SwiftUI

struct EmailAuthButton: View {
    @State private var presented = false

    var body: some View {
        Button {
            presented = true
        } label: {
            Label("Continue with Email", systemImage: "envelope")
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .sheet(isPresented: $presented) { EmailAuthView() }
    }
}

private struct EmailAuthView: View {
    @Environment(Clerk.self) private var clerk
    @Environment(\.dismiss) private var dismiss
    @State private var flow = EmailAuthFlow()
    @State private var password = ""
    @State private var code = ""
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var resent = false
    @FocusState private var focus: Field?

    private enum Field { case email, password, code }

    private var canSubmit: Bool {
        if flow.step.needsEmail && flow.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if flow.step.needsCode { return !code.isEmpty }
        return flow.step == .forgot || !password.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                if !clerk.isLoaded {
                    Section {
                        Text("Connect to the internet to sign in. You can still log workouts offline.")
                        Button("Try Again") { Task { await prepare() } }
                    }
                } else if flow.step.needsEmail {
                    emailFields
                } else if flow.step.needsCode {
                    Section {
                        TextField("Verification code", text: $code)
                            .textContentType(.oneTimeCode)
                            .keyboardType(.numberPad)
                            .focused($focus, equals: .code)
                        Button("Resend Code") { run(resending: true) }
                    } header: {
                        Text("Enter the code sent to \(flow.email)")
                            .textCase(nil)
                    } footer: {
                        if resent { Text("New code sent. Use the latest email.") }
                    }
                } else if flow.step == .newPassword {
                    Section { passwordField } header: {
                        Text(flow.email).textCase(nil)
                    } footer: { passwordHint }
                }
                if clerk.isLoaded && flow.step != .signIn {
                    Button("Back to Sign In") { change(to: .signIn) }
                }
            }
            .liftForm()
            .scrollDismissesKeyboard(.interactively)
            .disabled(busy)
            .navigationTitle(flow.step.needsEmail ? "Email" : flow.step.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(busy)
                }
            }
            .safeAreaInset(edge: .bottom) {
                ActionBar {
                    if busy {
                        ProgressView("Please wait…").frame(minHeight: 44)
                    } else if clerk.isLoaded {
                        PrimaryAction(flow.step.rawValue) { run() }.disabled(!canSubmit)
                    }
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .task { await prepare() }
        .alert("Couldn’t continue", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "") }
    }

    @ViewBuilder private var emailFields: some View {
        @Bindable var flow = flow
        Section {
            TextField("Email address", text: $flow.email)
                .keyboardType(.emailAddress)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: .email)
                .submitLabel(flow.step == .forgot ? .send : .next)
                .onSubmit {
                    if flow.step == .forgot { run() } else { focus = .password }
                }
            if flow.step != .forgot { passwordField }
        } header: {
            Text(flow.step == .forgot ? "Reset password" : flow.step.rawValue)
        } footer: {
            if flow.step == .create {
                Text("Choose a password with at least 15 characters. If you used WorkOS, use the same email address.")
            }
            if flow.step == .forgot { Text("We’ll email you a code to set a new password.") }
        }
        if flow.step == .signIn {
            Button("Forgot password?") { change(to: .forgot) }
            Section {
                Button("Create Account") { change(to: .create) }
            } footer: {
                Text("Used WorkOS before? Create an account with the same email and a new password. Your old password won’t transfer.")
            }
        }
    }

    private var passwordHint: some View {
        Text("Use at least 15 characters. A password manager can suggest a strong password.")
    }

    private var passwordField: some View {
        SecureField(flow.step == .signIn ? "Password" : "New password", text: $password)
            .textContentType(flow.step == .signIn ? .password : .newPassword)
            .focused($focus, equals: .password)
            .submitLabel(.go)
            .onSubmit { run() }
    }

    private func change(to step: EmailAuthFlow.Step) {
        flow.step = step
        password = ""
        code = ""
        resent = false
        focus = nil
    }

    private func prepare() async {
        busy = true
        defer { busy = false }
        do {
            if !clerk.isLoaded {
                _ = try await clerk.refreshEnvironment()
                _ = try await clerk.refreshClient()
            }
            if clerk.session != nil { dismiss() } else { flow.resume() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func run(resending: Bool = false) {
        guard clerk.isLoaded, !busy, resending || canSubmit else { return }
        busy = true
        resent = false
        focus = nil
        Task {
            defer { busy = false }
            do {
                if resending {
                    try await flow.resend()
                    code = ""
                    resent = true
                } else {
                    try await flow.submit(password: password, code: code)
                    password = ""
                    code = ""
                }
                if flow.step == .complete { dismiss() }
                if flow.step.needsCode { focus = .code }
                if flow.step == .newPassword { focus = .password }
            } catch {
                if flow.step.needsCode { password = "" }
                if (error as? ClerkAPIError)?.code == "form_identifier_exists" {
                    errorMessage = "This email already has an account. Go back to sign in or choose Forgot password."
                } else {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
