import Foundation
import SwiftData

protocol FinallyServerCredentialStore: AnyObject {
    func saveToken(_ token: String, workspaceID: String) throws
    func token(workspaceID: String) -> String?
    func deleteToken(workspaceID: String)
}

final class KeychainFinallyServerCredentialStore: FinallyServerCredentialStore {
    private let service = "com.kaungzinye.finally.server"

    func saveToken(_ token: String, workspaceID: String) throws {
        try KeychainHelper.save(token, service: service, account: workspaceID)
    }

    func token(workspaceID: String) -> String? {
        KeychainHelper.read(service: service, account: workspaceID)
    }

    func deleteToken(workspaceID: String) {
        KeychainHelper.delete(service: service, account: workspaceID)
    }
}

@MainActor
final class FinallyServerAccountService {
    private let api: FinallyServerAPIClient
    private let authenticatedAPI: (String) -> FinallyServerAPIClient
    private let credentials: FinallyServerCredentialStore

    init(api: FinallyServerAPIClient, credentials: FinallyServerCredentialStore = KeychainFinallyServerCredentialStore()) {
        self.api = api
        authenticatedAPI = { _ in api }
        self.credentials = credentials
    }

    init(
        api: FinallyServerAPIClient,
        authenticatedAPI: @escaping (String) -> FinallyServerAPIClient,
        credentials: FinallyServerCredentialStore = KeychainFinallyServerCredentialStore()
    ) {
        self.api = api
        self.authenticatedAPI = authenticatedAPI
        self.credentials = credentials
    }

    func connect(
        name: String = "Finally Server",
        baseURL: URL,
        username: String,
        password: String,
        store: ModelContext
    ) async throws -> UserSession {
        guard baseURL.scheme?.lowercased() == "https",
              baseURL.host != nil,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FinallyServerClientError.invalidConfiguration
        }
        let token = try await api.login(username: username, password: password)
        let projects = try await authenticatedAPI(token).listProjects()
        try Task.checkCancellation()

        let workspace = UserSession(
            workspaceId: UUID().uuidString,
            workspaceName: name,
            providerIdentity: .finallyServer
        )
        workspace.serverBaseURL = baseURL.absoluteString
        workspace.serverDefaultProjectID = projects.first(where: \.isDefault)?.id

        let sessions = try store.fetch(FetchDescriptor<UserSession>())
        try credentials.saveToken(token, workspaceID: workspace.workspaceId)
        sessions.forEach { $0.isSelected = false }
        workspace.isSelected = true
        store.insert(workspace)
        for project in projects where !project.isDefault {
            let localProject = ProjectItem(
                externalProjectID: String(project.id),
                title: project.title
            )
            localProject.providerWorkspaceId = workspace.workspaceId
            store.insert(localProject)
        }
        try store.save()
        return workspace
    }

    func remove(_ workspace: UserSession, store: ModelContext) throws {
        try Self.remove(workspace, store: store, credentials: credentials)
    }

    static func remove(
        _ workspace: UserSession,
        store: ModelContext,
        credentials: FinallyServerCredentialStore = KeychainFinallyServerCredentialStore()
    ) throws {
        let workspaceID = workspace.workspaceId
        let tasks = try store.fetch(FetchDescriptor<TaskItem>()).filter {
            $0.providerWorkspaceId == workspaceID
        }
        tasks.forEach(store.delete)
        let focuses = try store.fetch(FetchDescriptor<DailyFocus>()).filter {
            $0.storageWorkspaceID == workspaceID
        }
        focuses.forEach(store.delete)
        let projects = try store.fetch(FetchDescriptor<ProjectItem>()).filter {
            $0.providerWorkspaceId == workspaceID
        }
        projects.forEach(store.delete)
        store.delete(workspace)
        let remaining = try store.fetch(FetchDescriptor<UserSession>())
        if !remaining.contains(where: \.isSelected) {
            remaining.first?.isSelected = true
        }
        try store.save()
        credentials.deleteToken(workspaceID: workspaceID)
    }
}
