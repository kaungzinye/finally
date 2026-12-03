import Foundation
import SwiftData

final class FinallyServerTaskProviderAdapter: TaskProviderAdapter {
    typealias WorkspaceState = UserSession
    typealias TaskState = TaskItem
    typealias LocalStore = ModelContext

    let providerIdentity: TaskProviderIdentity = .finallyServer
    let capabilities: Set<TaskProviderCapability> = [
        .createTasks,
        .readTasks,
        .updateTasks,
        .completeTasks,
        .deleteTasks,
        .projects,
    ]
    static let canonicalFieldSupport: [CanonicalTaskField: TaskProviderFieldSupport] = [
        .title: .lossless,
        .scheduledDay: .lossy(
            reason: "Finally Server carries scheduled days as timestamps, so a remotely edited scheduled day arrives timed."
        ),
        .deadline: .lossless,
        .state: .lossy(
            reason: "Finally Server records completion only, so In progress stays on this device."
        ),
        .project: .lossless,
        .labels: .unsupported(reason: "Finally Server does not expose labels."),
        .priority: .lossless,
        .subtasks: .unsupported(reason: "Finally Server does not expose parent relationships."),
        .recurrence: .unsupported(reason: "Finally Server does not expose recurrence."),
        .reminders: .lossless,
    ]
    let fieldSupport = canonicalFieldSupport

    private let api: FinallyServerAPIClient

    init(api: FinallyServerAPIClient) {
        self.api = api
    }

    func workspaceIdentity(for workspace: UserSession) -> ProviderWorkspaceIdentity {
        ProviderWorkspaceIdentity(provider: providerIdentity, externalID: workspace.workspaceId)
    }

    func taskIdentity(for task: TaskItem, in workspace: ProviderWorkspaceIdentity) -> ProviderTaskIdentity {
        ProviderTaskIdentity(workspace: workspace, externalID: task.externalTaskID)
    }

    func synchronize(
        _ intent: TaskProviderSyncIntent,
        workspace: UserSession?,
        store: ModelContext
    ) async throws {
        guard let workspace else { throw TaskProviderAdapterError.workspaceRequired }
        guard workspace.providerIdentity == .finallyServer else {
            throw FinallyServerClientError.invalidResponse
        }

        var awaitingDecision: [FinallyServerClientError] = []
        switch intent {
        case .push:
            awaitingDecision = try await pushChanges(workspace: workspace, store: store)
        case .launch, .incremental:
            awaitingDecision = try await pushChanges(workspace: workspace, store: store)
            try await pullWorkspace(workspace: workspace, store: store)
        case .full:
            try await pullWorkspace(workspace: workspace, store: store)
        }
        if let first = awaitingDecision.first { throw first }
    }

    /// Pushes every dirty task of the workspace. A task that holds a conflict or has left the
    /// server waits for the user's decision while the rest keep syncing. Returns those tasks' errors.
    private func pushChanges(workspace: UserSession, store: ModelContext) async throws -> [FinallyServerClientError] {
        let workspaceID = workspace.workspaceId
        let tasks = try store.fetch(FetchDescriptor<TaskItem>()).filter {
            $0.providerWorkspaceId == workspaceID && $0.isDirty
        }
        var awaitingDecision: [FinallyServerClientError] = []
        for task in tasks {
            do {
                try await push(task, workspace: workspace, store: store)
            } catch let error as FinallyServerClientError {
                switch error {
                case .conflict, .notFound: awaitingDecision.append(error)
                default: throw error
                }
            }
        }
        return awaitingDecision
    }

    private func push(_ task: TaskItem, workspace: UserSession, store: ModelContext) async throws {
        if task.serverTaskMissing { throw FinallyServerClientError.notFound }
        if task.serverConflictJSON != nil {
            do {
                let current = try await api.readTask(id: task.externalTaskID)
                storeConflict(current, fields: task.serverConflictFields, task: task)
                try store.save()
                throw FinallyServerClientError.conflict(current: current, fields: task.serverConflictFields)
            } catch FinallyServerClientError.notFound {
                task.serverTaskMissing = true
                try store.save()
                throw FinallyServerClientError.notFound
            }
        }
        if task.isDeleted {
            if task.lastSyncedAt != nil {
                do { try await api.deleteTask(id: task.externalTaskID, revision: task.serverRevision) }
                catch FinallyServerClientError.notFound {
                    store.delete(task)
                    try store.save()
                    return
                }
                catch FinallyServerClientError.conflict(let current, let fields) {
                    storeConflict(current, fields: fields, task: task)
                    try store.save()
                    throw FinallyServerClientError.conflict(current: current, fields: fields)
                }
            }
            store.delete(task)
            try store.save()
            return
        }
        if task.project == nil && workspace.serverDefaultProjectID == nil {
            _ = try await syncProjects(workspace: workspace, store: store)
        }
        let defaultProjectID = workspace.serverDefaultProjectID
        let outgoingStatus = task.status
        let outgoing = task.serverMutation(defaultProjectID: defaultProjectID)
        var mutation = outgoing
        mutation.baseRevision = task.serverRevision
        if let baseline = task.acceptedServerMutation {
            mutation.changedFields = outgoing.differences(from: baseline)
        } else if task.lastSyncedAt != nil {
            throw FinallyServerClientError.invalidResponse
        }
        if mutation.changedFields?.isEmpty == true {
            task.isDirty = false
            try store.save()
            return
        }
        do {
            let remote: FinallyServerTask
            if task.lastSyncedAt == nil {
                guard let targetProjectID = task.serverProjectID(defaultProjectID: defaultProjectID) else {
                    throw FinallyServerClientError.invalidConfiguration
                }
                remote = try await api.createTask(projectID: targetProjectID, mutation: mutation)
                try task.replaceExternalTaskID(with: remote.id, in: store)
            } else {
                remote = try await api.updateTask(id: task.externalTaskID, mutation: mutation)
            }
            let editsDuringPush = task.serverMutation(defaultProjectID: defaultProjectID)
            let statusDuringPush = task.status
            let completedAtDuringPush = task.completedAt
            try apply(remote, to: task, workspace: workspace, store: store)
            let acknowledged = task.serverMutation(defaultProjectID: defaultProjectID)
            task.applyServerMutation(
                editsDuringPush,
                fields: editsDuringPush.differences(from: outgoing),
                defaultProjectID: defaultProjectID,
                in: store
            )
            if statusDuringPush != outgoingStatus { task.status = statusDuringPush }
            if task.status == .done, statusDuringPush == .done { task.completedAt = completedAtDuringPush }
            task.isDirty = !task.serverMutation(defaultProjectID: defaultProjectID).differences(from: acknowledged).isEmpty || task.isDeleted
            task.lastSyncedAt = Date()
            try store.save()
        } catch FinallyServerClientError.notFound {
            task.serverTaskMissing = true
            try store.save()
            throw FinallyServerClientError.notFound
        } catch FinallyServerClientError.conflict(let current, let fields) {
            storeConflict(current, fields: fields, task: task)
            try store.save()
            throw FinallyServerClientError.conflict(current: current, fields: fields)
        }
    }

    private func storeConflict(_ current: FinallyServerTask, fields: [String], task: TaskItem) {
        task.serverConflictJSON = current.mutation.json
        task.serverConflictFields = fields
        task.serverRevision = current.revision
    }

    private func syncProjects(workspace: UserSession, store: ModelContext) async throws -> [String: ProjectItem] {
        let workspaceID = workspace.workspaceId
        let remoteProjects = try await api.listProjects()
        workspace.serverDefaultProjectID = remoteProjects.first(where: \.isDefault)?.id
        let categoryProjects = remoteProjects.filter { !$0.isDefault }
        let localProjects = try store.fetch(FetchDescriptor<ProjectItem>()).filter {
            $0.providerWorkspaceId == workspaceID
        }
        var projectsByExternalID: [String: ProjectItem] = [:]
        for project in localProjects {
            projectsByExternalID[project.externalProjectID] = project
        }
        let remoteProjectIDs = Set(categoryProjects.map { String($0.id) })
        for remote in categoryProjects {
            let externalID = String(remote.id)
            if let existing = projectsByExternalID[externalID] {
                existing.title = remote.title
                existing.lastSyncedAt = Date()
            } else {
                let project = ProjectItem(externalProjectID: externalID, title: remote.title)
                project.providerWorkspaceId = workspaceID
                project.lastSyncedAt = Date()
                store.insert(project)
                projectsByExternalID[externalID] = project
            }
        }
        for project in localProjects where !remoteProjectIDs.contains(project.externalProjectID) {
            projectsByExternalID.removeValue(forKey: project.externalProjectID)
            store.delete(project)
        }
        return projectsByExternalID
    }

    private func pullWorkspace(workspace: UserSession, store: ModelContext) async throws {
        let workspaceID = workspace.workspaceId
        let localTasks = try store.fetch(FetchDescriptor<TaskItem>()).filter {
            $0.providerWorkspaceId == workspaceID
        }
        var tasksByExternalID: [String: TaskItem] = [:]
        for task in localTasks {
            guard tasksByExternalID.updateValue(task, forKey: task.externalTaskID) == nil else {
                throw FinallyServerClientError.duplicateLocalTaskIdentity(task.externalTaskID)
            }
        }
        let projectsByExternalID = try await syncProjects(workspace: workspace, store: store)
        let remoteTasks = try await api.listTasks()
        let remoteTaskIDs = Set(remoteTasks.map(\.id))
        for remote in remoteTasks {
            let task: TaskItem
            if let existing = tasksByExternalID[remote.id] {
                guard !existing.isDirty, !existing.isDeleted else { continue }
                task = existing
            } else {
                task = TaskItem(externalTaskID: remote.id, title: remote.title)
                task.providerWorkspaceId = workspaceID
                store.insert(task)
            }
            try apply(
                remote,
                to: task,
                workspace: workspace,
                store: store,
                projectsByExternalID: projectsByExternalID
            )
            task.lastSyncedAt = Date()
        }
        for task in localTasks where
            task.lastSyncedAt != nil &&
            !task.isDirty &&
            !task.isDeleted &&
            !remoteTaskIDs.contains(task.externalTaskID) {
            store.delete(task)
        }
        try store.save()
    }

    private func apply(
        _ remote: FinallyServerTask,
        to task: TaskItem,
        workspace: UserSession,
        store: ModelContext,
        projectsByExternalID: [String: ProjectItem]? = nil
    ) throws {
        task.title = remote.title
        task.status = canonicalStatus(remoteIsCompleted: remote.isCompleted, local: task.status)
        // A scheduled day is date-only, so the server's timestamp reads as its calendar day.
        task.scheduledDay = remote.scheduledDay.map { Calendar.current.startOfDay(for: $0) }
        task.deadline = remote.deadline
        task.deadlineHasTime = remote.deadlineHasTime
        task.taskReminders = remote.reminders
        task.priority = remote.priority
        task.project = try resolveProject(
            for: remote.projectID,
            workspace: workspace,
            store: store,
            projectsByExternalID: projectsByExternalID
        )
        task.serverRevision = remote.revision
        task.serverSnapshotJSON = task.serverMutation(defaultProjectID: workspace.serverDefaultProjectID).json
        task.serverConflictJSON = nil
        task.serverConflictFields = []
    }

    private func resolveProject(
        for remoteProjectID: Int64,
        workspace: UserSession,
        store: ModelContext,
        projectsByExternalID: [String: ProjectItem]?
    ) throws -> ProjectItem? {
        if remoteProjectID == workspace.serverDefaultProjectID {
            return nil
        }
        let externalID = String(remoteProjectID)
        if let projectsByExternalID {
            return projectsByExternalID[externalID]
        }
        let workspaceID = workspace.workspaceId
        let descriptor = FetchDescriptor<ProjectItem>(predicate: #Predicate<ProjectItem> { project in
            project.externalProjectID == externalID && project.providerWorkspaceId == workspaceID
        })
        return try store.fetch(descriptor).first
    }

    /// Finally Server records completion only. A task the user marked In progress stays In
    /// progress while the server reports it unfinished.
    private func canonicalStatus(remoteIsCompleted: Bool, local: TaskStatus) -> TaskStatus {
        guard !remoteIsCompleted else { return .done }
        return local == .done ? .notStarted : local
    }

}
