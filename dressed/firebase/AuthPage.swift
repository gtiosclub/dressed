import Inject
import SwiftUI

struct Authentication: View {
    @ObserveInjection private var injection
    @ObservedObject var session: SessionViewModel
    @State private var email = ""
    @State private var password = ""
    @State private var isCreatingAccount = false
    @State private var errorMessage = ""
    @State private var isLoading = false

    private enum Field { case email, password }
    @FocusState private var focus: Field?

    private var title: String { isCreatingAccount ? "Create Account" : "Sign In" }

    private var canSubmit: Bool { !isLoading && !email.isEmpty && !password.isEmpty }

    var body: some View {
        VStack(spacing: DSSpacing.lg) {
            Text(title)
                .font(.largeTitle.bold())
                .foregroundStyle(DSColor.textPrimary)
                .padding(.bottom, DSSpacing.sm)

            DSLabeledField(label: "Email", prompt: "you@example.com", text: $email)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .keyboardType(.emailAddress)
                .autocorrectionDisabled()
                .focused($focus, equals: .email)
                .submitLabel(.next)
                .onSubmit { focus = .password }
                .accessibilityIdentifier("auth.email")

            DSLabeledField(label: "Password", prompt: "Password", text: $password, isSecure: true)
                .textContentType(isCreatingAccount ? .newPassword : .password)
                .focused($focus, equals: .password)
                .submitLabel(.go)
                .onSubmit { if canSubmit { authenticate() } }
                .accessibilityIdentifier("auth.password")

            if !errorMessage.isEmpty {
                Text(errorMessage)
                    .foregroundStyle(DSColor.destructive)
                    .font(DSFont.body)
                    .multilineTextAlignment(.center)
            }

            Button {
                authenticate()
            } label: {
                Group {
                    if isLoading {
                        ProgressView().tint(.white)
                    } else {
                        Text(title)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.ds(.primary))
            .disabled(!canSubmit)
            .opacity(canSubmit || isLoading ? 1 : 0.4)

            Button {
                isCreatingAccount.toggle()
                errorMessage = ""
            } label: {
                Text(isCreatingAccount
                    ? "Already have an account? Sign In"
                    : "New to Dressed? Create Account")
            }
            .buttonStyle(.ds(.text))
        }
        .padding(DSSpacing.lg)
        .frame(maxHeight: .infinity)
        .background(DSColor.background.contentShape(Rectangle()).onTapGesture { focus = nil })
        .preferredColorScheme(.light)
        .animation(.snappy(duration: 0.25), value: errorMessage)
        .enableInjection()
    }

    private func authenticate() {
        errorMessage = ""
        isLoading = true
        focus = nil

        Task {
            do {
                if isCreatingAccount {
                    try await session.createAccount(email: email.trimmingCharacters(in: .whitespaces), password: password)
                } else {
                    try await session.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password)
                }
                password = ""
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }
}

#Preview {
    Authentication(session: SessionViewModel(service: PreviewSessionService(userId: nil)))
}
