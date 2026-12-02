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
                        .disabled(isWorking)
                } header: {
                    SectionLabel("Server")
                }

                Section {
                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("server-username")
                        .disabled(isWorking)
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .accessibilityIdentifier("server-password")
                        .focused($passwordIsFocused)
                        .submitLabel(.done)
                        .onSubmit { passwordIsFocused = false }
                        .disabled(isWorking)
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
                Button(action: connect) {
                    primaryLabel
                }
                .buttonStyle(.ink)
                .disabled(!canConnect || isWorking)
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

    private var canConnect: Bool {
        validatedURL != nil
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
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

    private func connect() {
        guard let url = validatedURL else { return }
        isWorking = true
        errorMessage = nil
        connectionTask?.cancel()
        connectionTask = Task {
            do {
                _ = try await accountService(for: url).connect(
                    name: "Finally Server",
                    baseURL: url,
                    username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                    password: password,
                    store: modelContext
                )
                guard !Task.isCancelled else { return }
                isWorking = false
                onConnected()
                dismiss()
            } catch is CancellationError {
                isWorking = false
            } catch {
                errorMessage = error.localizedDescription
                isWorking = false
            }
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
