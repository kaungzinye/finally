import SwiftUI
import SwiftData

struct FinallyServerConnectView: View {
    var onConnected: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @FocusState private var passwordIsFocused: Bool
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var authenticatedAccount: FinallyServerAuthenticatedAccount?
    @State private var selectedProject: FinallyServerProject?
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var connectionTask: Task<Void, Never>?

    var body: some View {
        Form {
            Group {
                Section {
                    TextField("https://tasks.example.com", text: $address)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .accessibilityIdentifier("server-address")
                        .disabled(isWorking || authenticatedAccount != nil)
                } header: {
                    SectionLabel("Server")
                }

                // An account that edits more than one server project chooses which one this
                // workspace holds. An account with one connects to it straight away.
                if let account = authenticatedAccount {
                    Section {
                        ForEach(account.projects) { project in
                            CheckRow(isSelected: selectedProject == project, action: { selectedProject = project }) {
                                Text(project.title)
                            }
                            .disabled(isWorking)
                        }
                    } header: {
                        SectionLabel("Server project")
                    }
                    .accessibilityIdentifier("server-workspace-picker")
                }

                Section {
                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("server-username")
                        .disabled(isWorking || authenticatedAccount != nil)
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .accessibilityIdentifier("server-password")
                        .focused($passwordIsFocused)
                        .submitLabel(.done)
                        .onSubmit { passwordIsFocused = false }
                        .disabled(isWorking || authenticatedAccount != nil)

                    if authenticatedAccount != nil {
                        Button("Use a different account") {
                            authenticatedAccount = nil
                            selectedProject = nil
                            password = ""
                            errorMessage = nil
                        }
                        .foregroundStyle(Palette.ink)
                        .disabled(isWorking)
                    }
                } header: {
                    SectionLabel("Account")
                }
            }
            .cardRow()

            if let errorMessage {
                Section {
                    Callout(message: errorMessage)
                        .accessibilityIdentifier("finally-server-connection-error")
                        .paperRow()
                }
            }

            Section {
                Button(action: primaryAction) {
                    primaryLabel
                }
                .buttonStyle(.ink)
                .disabled(!canContinue || isWorking)
                .accessibilityIdentifier("server-connect-action")
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } footer: {
                SectionNote("Finally keeps the server's sign-in token in your Keychain. Your password is only used to sign in.")
                    .padding(.top, 8)
            }
        }
        .paperList()
        .navigationTitle("Connect a server")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            connectionTask?.cancel()
            isWorking = false
        }
    }

    @ViewBuilder
    private var primaryLabel: some View {
        if isWorking {
            HStack {
                ProgressView()
                    .tint(Palette.onInk)
                Text("Connecting…")
            }
        } else {
            Text("Connect")
        }
    }

    private var canContinue: Bool {
        if authenticatedAccount == nil {
            return validatedURL != nil
                && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !password.isEmpty
        }
        return selectedProject != nil
    }

    private var validatedURL: URL? {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else {
            return nil
        }
        return url
    }

    private func primaryAction() {
        if authenticatedAccount == nil {
            authenticate()
        } else {
            saveConnection()
        }
    }

    private func authenticate() {
        guard let url = validatedURL else { return }
        isWorking = true
        errorMessage = nil
        connectionTask?.cancel()
        connectionTask = Task {
            do {
                let account = try await accountService(for: url).authenticate(
                    baseURL: url,
                    username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                    password: password
                )
                guard !Task.isCancelled else { return }
                guard !account.projects.isEmpty else {
                    errorMessage = "This account has no server projects you can edit."
                    isWorking = false
                    return
                }
                authenticatedAccount = account
                if account.projects.count == 1 {
                    selectedProject = account.projects[0]
                    saveConnection()
                } else {
                    isWorking = false
                }
            } catch is CancellationError {
                isWorking = false
            } catch {
                errorMessage = error.localizedDescription
                isWorking = false
            }
        }
    }

    private func saveConnection() {
        guard let url = validatedURL,
              let account = authenticatedAccount,
              let selectedProject else { return }
        isWorking = true
        errorMessage = nil
        do {
            _ = try accountService(for: url).connect(
                name: "Finally Server",
                baseURL: url,
                project: selectedProject,
                account: account,
                store: modelContext
            )
            isWorking = false
            onConnected()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            isWorking = false
        }
    }

    private func accountService(for url: URL) -> FinallyServerAccountService {
        FinallyServerAccountService(
            api: URLSessionFinallyServerAPIClient(baseURL: url),
            authenticatedAPI: { token in
                URLSessionFinallyServerAPIClient(baseURL: url, token: token)
            }
        )
    }
}
