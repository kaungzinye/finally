import SwiftData
import XCTest
@testable import Finally

@MainActor
final class FinallyServerConnectionIntegrationTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.handler = nil
        super.tearDown()
    }

    func testConnectingServerStoresCredentialForOnlyItsWorkspaceAndSelectsIt() async throws {
        let api = MockFinallyServerAPIClient()
        let credentials = InMemoryCredentialStore()
        let context = try makeInMemoryContext()
        let notion = UserSession(workspaceId: "notion-workspace", workspaceName: "Shared", providerIdentity: .notion)
        context.insert(notion)

        let accounts = FinallyServerAccountService(api: api, credentials: credentials)
        let server = try await accounts.connect(
            name: "Personal Server",
            baseURL: URL(string: "https://tasks.example.com")!,
            username: "kaung",
            password: "secret",
            store: context
        )

        XCTAssertEqual(server.providerIdentity, .finallyServer)
        XCTAssertEqual(server.serverBaseURL, "https://tasks.example.com")
        XCTAssertEqual(server.serverDefaultProjectID, 1)
        XCTAssertEqual(credentials.token(workspaceID: server.workspaceId), "server-token")
        XCTAssertNil(credentials.token(workspaceID: notion.workspaceId))
        XCTAssertTrue(server.isSelected)
        XCTAssertFalse(notion.isSelected)
        let storedProjects = try context.fetch(FetchDescriptor<ProjectItem>())
        XCTAssertEqual(storedProjects.map(\.title), ["Personal"])
        XCTAssertEqual(storedProjects.map(\.providerWorkspaceId), [server.workspaceId])
    }

    func testCredentialFailurePreservesTheSelectedProviderWorkspace() async throws {
        let api = MockFinallyServerAPIClient()
        let credentials = InMemoryCredentialStore()
        credentials.saveError = FinallyServerClientError.unauthorized
        let context = try makeInMemoryContext()
        let notion = UserSession(workspaceId: "notion-workspace", workspaceName: "Shared", providerIdentity: .notion)
        notion.isSelected = true
        context.insert(notion)
        try context.save()
        let service = FinallyServerAccountService(api: api, credentials: credentials)

        do {
            _ = try await service.connect(
                name: "Server",
                baseURL: URL(string: "https://tasks.example.com")!,
                username: "demo",
                password: "demo",
                store: context
            )
            XCTFail("Expected credential save failure")
        } catch FinallyServerClientError.unauthorized {}

        XCTAssertTrue(notion.isSelected)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<UserSession>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ProjectItem>()), 0)
        XCTAssertTrue(credentials.credentials.isEmpty)
    }

    func testRemovingServerAccountPreservesNotionWorkspaceAndCredential() async throws {
        let api = MockFinallyServerAPIClient()
        let credentials = InMemoryCredentialStore()
        let context = try makeInMemoryContext()
        let notion = UserSession(workspaceId: "notion-workspace", workspaceName: "Shared", providerIdentity: .notion)
        context.insert(notion)
        try credentials.saveToken("notion-token", workspaceID: notion.workspaceId)
        let accounts = FinallyServerAccountService(api: api, credentials: credentials)
        let server = try await accounts.connect(
            name: "Personal Server",
            baseURL: URL(string: "https://tasks.example.com")!,
            username: "kaung",
            password: "secret",
            store: context
        )
        let notionTask = TaskItem(externalTaskID: "notion-task", title: "Shared task")
        notionTask.providerWorkspaceId = notion.workspaceId
        context.insert(notionTask)
        let serverTask = TaskItem(externalTaskID: "1", title: "Private task")
        serverTask.providerWorkspaceId = server.workspaceId
        let notionProject = ProjectItem(externalProjectID: "notion-project", title: "Shared project")
        notionProject.providerWorkspaceId = notion.workspaceId
        let serverProject = ProjectItem(externalProjectID: "server-project", title: "Private project")
        serverProject.providerWorkspaceId = server.workspaceId
        context.insert(serverTask)
        context.insert(notionProject)
        context.insert(serverProject)
        context.insert(DailyFocus(day: Date(), storageWorkspaceID: server.workspaceId))
        context.insert(DailyFocus(day: Date(), storageWorkspaceID: notion.workspaceId))
        try context.save()

        try accounts.remove(server, store: context)

        let sessions = try context.fetch(FetchDescriptor<UserSession>())
        XCTAssertEqual(sessions.map(\.workspaceId), [notion.workspaceId])
        XCTAssertEqual(credentials.token(workspaceID: notion.workspaceId), "notion-token")
        XCTAssertNil(credentials.token(workspaceID: server.workspaceId))
        XCTAssertEqual(try context.fetch(FetchDescriptor<TaskItem>()).map(\.title), ["Shared task"])
        XCTAssertEqual(try context.fetch(FetchDescriptor<ProjectItem>()).map(\.title), ["Shared project"])
        XCTAssertEqual(try context.fetch(FetchDescriptor<DailyFocus>()).map(\.storageWorkspaceID), [notion.workspaceId])
    }

    func testFailedConnectionDoesNotPersistAccountOrCredential() async throws {
        let api = MockFinallyServerAPIClient()
        api.error = FinallyServerClientError.unauthorized
        let credentials = InMemoryCredentialStore()
        let context = try makeInMemoryContext()
        let accounts = FinallyServerAccountService(api: api, credentials: credentials)

        do {
            _ = try await accounts.connect(
                baseURL: URL(string: "https://tasks.example.com")!,
                username: "kaung",
                password: "wrong",
                store: context
            )
            XCTFail("Expected authentication failure")
        } catch FinallyServerClientError.unauthorized {
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<UserSession>()), 0)
            XCTAssertTrue(credentials.credentials.isEmpty)
        }
    }

    func testInsecureServerAddressIsRejectedBeforeCredentialsAreSent() async throws {
        let api = MockFinallyServerAPIClient()
        let context = try makeInMemoryContext()
        let accounts = FinallyServerAccountService(api: api, credentials: InMemoryCredentialStore())

        do {
            _ = try await accounts.connect(
                baseURL: URL(string: "http://tasks.example.com")!,
                username: "kaung",
                password: "secret",
                store: context
            )
            XCTFail("Expected insecure transport rejection")
        } catch FinallyServerClientError.invalidConfiguration {
            XCTAssertEqual(api.loginRequests, 0)
        }
    }

    func testSwitchingWorkspaceKeepsProviderTasksSeparate() throws {
        let context = try makeInMemoryContext()
        let notion = UserSession(workspaceId: "notion-workspace", workspaceName: "Shared", providerIdentity: .notion)
        notion.isSelected = false
        let server = makeServerWorkspace()
        server.isSelected = true
        context.insert(notion)
        context.insert(server)
        let notionTask = TaskItem(externalTaskID: "1", title: "Notion task")
        notionTask.providerWorkspaceId = notion.workspaceId
        let serverTask = TaskItem(externalTaskID: "1", title: "Server task")
        serverTask.providerWorkspaceId = server.workspaceId
        let notionProject = ProjectItem(externalProjectID: "notion-project", title: "Shared project")
        notionProject.providerWorkspaceId = notion.workspaceId
        let serverProject = ProjectItem(externalProjectID: "server-project", title: "Private project")
        serverProject.providerWorkspaceId = server.workspaceId
        context.insert(notionTask)
        context.insert(serverTask)
        context.insert(notionProject)
        context.insert(serverProject)
        try context.save()

        XCTAssertEqual([notionTask, serverTask].scoped(to: server).map(\.title), ["Server task"])
        XCTAssertEqual([notionProject, serverProject].scoped(to: server).map(\.title), ["Private project"])

        notion.isSelected = true
        server.isSelected = false
        try context.save()
        XCTAssertEqual([notionTask, serverTask].scoped(to: notion).map(\.title), ["Notion task"])
        XCTAssertEqual([notionProject, serverProject].scoped(to: notion).map(\.title), ["Shared project"])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<TaskItem>()), 2)
    }

    func testWidgetSnapshotUsesSelectedWorkspaceAcrossProviders() throws {
        let notion = UserSession(workspaceId: "notion-workspace", workspaceName: "Shared", providerIdentity: .notion)
        let server = makeServerWorkspace()
        server.isSelected = true
        notion.isSelected = false
        let notionTask = TaskItem(externalTaskID: "same-id", title: "Notion task")
        notionTask.providerWorkspaceId = notion.workspaceId
        notionTask.scheduledDay = Date()
        let serverTask = TaskItem(externalTaskID: "same-id", title: "Server task")
        serverTask.providerWorkspaceId = server.workspaceId
        serverTask.scheduledDay = Date()

        let snapshot = WidgetSnapshot(tasks: [notionTask, serverTask], focus: nil, workspace: server)

        XCTAssertEqual(snapshot.tasks.map(\.title), ["Server task"])
        XCTAssertEqual(snapshot.tasks.map(\.id), ["server-workspace:same-id"])
    }

    func testWidgetSnapshotRetainsTasksForUnavailableProvider() {
        let unavailable = UserSession(
            workspaceId: "offline-workspace",
            workspaceName: "Offline",
            providerIdentity: TaskProviderIdentity(rawValue: "temporarily-unavailable")
        )
        let task = TaskItem(externalTaskID: "task-1", title: "Available offline")
        task.providerWorkspaceId = unavailable.workspaceId
        task.scheduledDay = Date()

        let snapshot = WidgetSnapshot(tasks: [task], focus: nil, workspace: unavailable)

        XCTAssertEqual(snapshot.tasks.map(\.title), ["Available offline"])
    }

    func testProviderConfigurationsShareOneCanonicalSessionPayloadWithoutLeakingFields() {
        let notion = UserSession(
            workspaceId: "notion-workspace",
            workspaceName: "Shared",
            providerIdentity: .notion
        )
        notion.tasksDatabaseId = "tasks-db"
        notion.projectsDatabaseId = "projects-db"

        XCTAssertNotNil(notion.providerConfigurationData)
        XCTAssertEqual(notion.notionConfiguration.tasksDatabaseID, "tasks-db")
        XCTAssertNil(notion.serverBaseURL)

        let server = UserSession(
            workspaceId: "server-workspace",
            workspaceName: "Personal",
            providerIdentity: .finallyServer
        )
        server.serverBaseURL = "https://tasks.example.com"
        server.serverDefaultProjectID = 1

        XCTAssertNotNil(server.providerConfigurationData)
        XCTAssertEqual(server.finallyServerConfiguration.defaultProjectID, 1)
        XCTAssertTrue(server.tasksDatabaseId.isEmpty)
    }

    func testWorkspaceScopeRequiresCanonicalProviderWorkspaceIdentity() {
        let notion = UserSession(
            workspaceId: "notion-workspace",
            workspaceName: "Shared",
            providerIdentity: .notion
        )
        let unassigned = TaskItem(externalTaskID: "task-1", title: "Unassigned")
        let assigned = TaskItem(externalTaskID: "task-2", title: "Assigned")
        assigned.providerWorkspaceId = notion.workspaceId

        XCTAssertFalse(unassigned.belongs(to: notion))
        XCTAssertTrue(assigned.belongs(to: notion))
    }

    func testFinallyServerAdapterRoundTripsEditCompleteReopenAndDelete() async throws {
        let api = MockFinallyServerAPIClient()
        let context = try makeInMemoryContext()
        let workspace = makeServerWorkspace()
        context.insert(workspace)
        let task = TaskItem(externalTaskID: UUID().uuidString, title: "Plan tomorrow")
        task.providerWorkspaceId = workspace.workspaceId
        task.scheduledDay = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_780_000_000))
        task.deadline = Date(timeIntervalSince1970: 1_780_086_400)
        task.priority = .urgent
        task.isDirty = true
        context.insert(task)
        let adapter = FinallyServerTaskProviderAdapter(api: api)

        try await adapter.synchronize(.push, workspace: workspace, store: context)
        XCTAssertEqual(task.externalTaskID, "1")
        XCTAssertFalse(task.isDirty)
        XCTAssertEqual(api.tasks["1"]?.title, "Plan tomorrow")
        XCTAssertEqual(api.tasks["1"]?.scheduledDay, task.scheduledDay)
        XCTAssertEqual(api.tasks["1"]?.deadline, task.deadline)
        XCTAssertEqual(api.tasks["1"]?.priority, .urgent)

        task.title = "Plan focused tomorrow"
        task.isDirty = true
        try await adapter.synchronize(.push, workspace: workspace, store: context)
        XCTAssertEqual(api.tasks["1"]?.title, "Plan focused tomorrow")

        task.complete()
        try await adapter.synchronize(.push, workspace: workspace, store: context)
        XCTAssertTrue(api.tasks["1"]?.isCompleted == true)
        XCTAssertFalse(task.isDirty)

        task.status = .notStarted
        task.isDirty = true
        try await adapter.synchronize(.push, workspace: workspace, store: context)
        XCTAssertFalse(api.tasks["1"]?.isCompleted == true)

        api.tasks["1"] = FinallyServerTask(id: "1", projectID: 1, title: "Remote title", isCompleted: false)
        try await adapter.synchronize(.incremental, workspace: workspace, store: context)
        XCTAssertEqual(task.title, "Remote title")
        XCTAssertNil(task.project)

        task.isDeleted = true
        task.isDirty = true
        try await adapter.synchronize(.push, workspace: workspace, store: context)
        XCTAssertNil(api.tasks["1"])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<TaskItem>()), 0)
    }

    func testFinallyServerPushCompletesTaskFinishedBeforeFirstSync() async throws {
        let api = MockFinallyServerAPIClient()
        let context = try makeInMemoryContext()
        let workspace = makeServerWorkspace()
        let task = TaskItem(externalTaskID: UUID().uuidString, title: "Already finished")
        task.providerWorkspaceId = workspace.workspaceId
        task.status = .done
        task.isDirty = true
        context.insert(workspace)
        context.insert(task)

        try await FinallyServerTaskProviderAdapter(api: api)
            .synchronize(.push, workspace: workspace, store: context)

        XCTAssertEqual(task.externalTaskID, "1")
        XCTAssertEqual(api.taskOperations, [])
        XCTAssertTrue(api.tasks["1"]?.isCompleted == true)
        XCTAssertEqual(task.status, .done)
        XCTAssertFalse(task.isDirty)
    }

    func testFinallyServerLaunchDiscoversRemoteTasksAcrossProjectsAndInbox() async throws {
        let api = MockFinallyServerAPIClient()
        api.tasks["77"] = FinallyServerTask(
            id: "77",
            projectID: 42,
            title: "Found on server",
            isCompleted: false
        )
        api.tasks["78"] = FinallyServerTask(
            id: "78",
            projectID: 1,
            title: "In server Inbox",
            isCompleted: false
        )
        let context = try makeInMemoryContext()
        let workspace = makeServerWorkspace()
        context.insert(workspace)

        try await FinallyServerTaskProviderAdapter(api: api)
            .synchronize(.launch, workspace: workspace, store: context)

        let tasks = try context.fetch(FetchDescriptor<TaskItem>())
            .sorted { $0.externalTaskID < $1.externalTaskID }
        XCTAssertEqual(tasks.count, 2)
        XCTAssertEqual(tasks[0].externalTaskID, "77")
        XCTAssertEqual(tasks[0].providerWorkspaceId, workspace.workspaceId)
        XCTAssertEqual(tasks[0].title, "Found on server")
        XCTAssertEqual(tasks[0].project?.externalProjectID, "42")
        XCTAssertFalse(tasks[0].isDirty)
        XCTAssertNotNil(tasks[0].lastSyncedAt)
        XCTAssertEqual(tasks[1].externalTaskID, "78")
        XCTAssertNil(tasks[1].project)
    }

    func testFinallyServerDiscoveryPreservesDirtyTaskAndOtherWorkspaceIdentity() async throws {
        let api = MockFinallyServerAPIClient()
        api.tasks["1"] = FinallyServerTask(
            id: "1",
            projectID: 42,
            title: "Remote title",
            isCompleted: false
        )
        let context = try makeInMemoryContext()
        let workspace = makeServerWorkspace()
        let dirtyTask = TaskItem(externalTaskID: "1", title: "Phone edit")
        dirtyTask.providerWorkspaceId = workspace.workspaceId
        dirtyTask.lastSyncedAt = Date()
        dirtyTask.isDirty = true
        let notionTask = TaskItem(externalTaskID: "1", title: "Notion copy")
        notionTask.providerWorkspaceId = "notion-workspace"
        context.insert(workspace)
        context.insert(dirtyTask)
        context.insert(notionTask)

        try await FinallyServerTaskProviderAdapter(api: api)
            .synchronize(.full, workspace: workspace, store: context)

        XCTAssertEqual(dirtyTask.title, "Phone edit")
        XCTAssertTrue(dirtyTask.isDirty)
        XCTAssertEqual(notionTask.title, "Notion copy")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<TaskItem>()), 2)
    }

    func testFinallyServerDiscoveryRemovesCleanTaskDeletedRemotely() async throws {
        let api = MockFinallyServerAPIClient()
        let context = try makeInMemoryContext()
        let workspace = makeServerWorkspace()
        let staleTask = TaskItem(externalTaskID: "404", title: "Deleted remotely")
        staleTask.providerWorkspaceId = workspace.workspaceId
        staleTask.lastSyncedAt = Date()
        context.insert(workspace)
        context.insert(staleTask)

        try await FinallyServerTaskProviderAdapter(api: api)
            .synchronize(.full, workspace: workspace, store: context)

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<TaskItem>()), 0)
    }

    func testFinallyServerDiscoveryReportsDuplicateLocalTaskIdentity() async throws {
        let api = MockFinallyServerAPIClient()
        let context = try makeInMemoryContext()
        let workspace = makeServerWorkspace()
        let first = TaskItem(externalTaskID: "1", title: "First copy")
        first.providerWorkspaceId = workspace.workspaceId
        let second = TaskItem(externalTaskID: "1", title: "Second copy")
        second.providerWorkspaceId = workspace.workspaceId
        context.insert(workspace)
        context.insert(first)
        context.insert(second)

        do {
            try await FinallyServerTaskProviderAdapter(api: api)
                .synchronize(.full, workspace: workspace, store: context)
            XCTFail("Expected duplicate identity failure")
        } catch let FinallyServerClientError.duplicateLocalTaskIdentity(taskID) {
            XCTAssertEqual(taskID, "1")
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<TaskItem>()), 2)
        }
    }

    func testFinallyServerFailureKeepsLocalEditRecoverable() async throws {
        let api = MockFinallyServerAPIClient()
        let context = try makeInMemoryContext()
        let workspace = makeServerWorkspace()
        context.insert(workspace)
        let task = TaskItem(externalTaskID: "1", title: "Edit survives")
        task.providerWorkspaceId = workspace.workspaceId
        task.lastSyncedAt = Date()
        task.serverSnapshotJSON = FinallyServerTaskMutation(title: "Old title").json
        task.isDirty = true
        context.insert(task)
        api.error = FinallyServerClientError.serverUnavailable
        let adapter = FinallyServerTaskProviderAdapter(api: api)

        do {
            try await adapter.synchronize(.push, workspace: workspace, store: context)
            XCTFail("Expected server unavailability")
        } catch FinallyServerClientError.serverUnavailable {
            XCTAssertTrue(task.isDirty)
            XCTAssertEqual(task.title, "Edit survives")
        }
    }

    func testDirtyCompletedTaskPushesEditedTitleBeforeCompletion() async throws {
        let api = MockFinallyServerAPIClient()
        api.tasks["1"] = FinallyServerTask(id: "1", projectID: 1, title: "Old title", isCompleted: false)
        let context = try makeInMemoryContext()
        let workspace = makeServerWorkspace()
        let task = TaskItem(externalTaskID: "1", title: "Edited title")
        task.providerWorkspaceId = workspace.workspaceId
        task.lastSyncedAt = Date()
        task.serverSnapshotJSON = FinallyServerTaskMutation(title: "Old title", projectID: 1).json
        task.status = .done
        task.isDirty = true
        context.insert(workspace)
        context.insert(task)

        try await FinallyServerTaskProviderAdapter(api: api)
            .synchronize(.push, workspace: workspace, store: context)

        XCTAssertEqual(api.taskOperations, ["update"])
        XCTAssertEqual(api.tasks["1"]?.title, "Edited title")
        XCTAssertTrue(api.tasks["1"]?.isCompleted == true)
        XCTAssertEqual(task.title, "Edited title")
        XCTAssertEqual(task.status, .done)
        XCTAssertFalse(task.isDirty)
    }

    func testDirtyCompletedTaskKeepsLocalStateWhenEditFails() async throws {
        let api = MockFinallyServerAPIClient()
        api.tasks["1"] = FinallyServerTask(id: "1", projectID: 1, title: "Old title", isCompleted: false)
        api.updateError = FinallyServerClientError.serverUnavailable
        let (context, workspace, task) = try makeDirtyCompletedTask()

        do {
            try await FinallyServerTaskProviderAdapter(api: api)
                .synchronize(.push, workspace: workspace, store: context)
            XCTFail("Expected edit failure")
        } catch FinallyServerClientError.serverUnavailable {
            XCTAssertEqual(api.taskOperations, ["update"])
            XCTAssertEqual(task.title, "Edited title")
            XCTAssertEqual(task.status, .done)
            XCTAssertTrue(task.isDirty)
        }
    }

    func testURLClientUsesVersionedAuthenticatedLifecycleContract() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        var requests: [URLRequest] = []
        MockURLProtocol.handler = { request in
            requests.append(request)
            let path = try XCTUnwrap(request.url?.path)
            let body: String
            let status: Int
            switch (request.httpMethod, path) {
            case ("POST", "/api/v2/finally/login"):
                body = #"{"token":"jwt-token"}"#
                status = 200
            case ("GET", "/api/v2/finally/projects"):
                body = #"[{"id":1,"title":"Inbox","is_default":true},{"id":42,"title":"Personal","is_default":false}]"#
                status = 200
            case ("POST", "/api/v2/finally/projects/42/tasks"):
                body = #"{"id":1,"project_id":42,"title":"Plan tomorrow","revision":0,"deadline_has_time":false,"reminder_rules":[],"done":false}"#
                status = 201
            case ("GET", "/api/v2/finally/tasks/1"):
                body = #"{"id":1,"project_id":42,"title":"Plan tomorrow","revision":0,"deadline_has_time":false,"reminder_rules":[],"done":false}"#
                status = 200
            case ("PUT", "/api/v2/finally/tasks/1"):
                body = #"{"id":1,"project_id":42,"title":"Plan focused tomorrow","revision":0,"deadline_has_time":false,"reminder_rules":[],"done":false}"#
                status = 200
            case ("POST", "/api/v2/finally/tasks/1/complete"):
                body = #"{"id":1,"project_id":42,"title":"Plan focused tomorrow","revision":0,"deadline_has_time":false,"reminder_rules":[],"done":true}"#
                status = 200
            case ("DELETE", "/api/v2/finally/tasks/1"):
                body = ""
                status = 204
            case ("PUT", "/api/v2/finally/daily-focus/2026-09-06"):
                body = #"{"day":"2026-09-06","picks":[],"confirmed":true,"focus_limit":3}"#
                status = 200
            case ("GET", "/api/v2/finally/daily-focus/2026-09-06"):
                body = #"{"day":"2026-09-06","picks":[],"confirmed":true,"focus_limit":3}"#
                status = 200
            default:
                throw URLError(.unsupportedURL)
            }
            return (
                HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                Data(body.utf8)
            )
        }

        let baseURL = URL(string: "https://tasks.example.com")!
        let loginClient = URLSessionFinallyServerAPIClient(baseURL: baseURL, session: session)
        let token = try await loginClient.login(username: "kaung", password: "secret")
        let client = URLSessionFinallyServerAPIClient(baseURL: baseURL, token: token, session: session)
        let projects = try await client.listProjects()
        let created = try await client.createTask(projectID: 42, title: "Plan tomorrow")
        _ = try await client.readTask(id: created.id)
        _ = try await client.updateTask(id: created.id, title: "Plan focused tomorrow", isCompleted: false, revision: created.revision)
        _ = try await client.completeTask(id: created.id, revision: created.revision)
        try await client.deleteTask(id: created.id, revision: created.revision)
        _ = try await client.writeDailyFocus(
            day: "2026-09-06",
            mutation: FinallyServerDailyFocusMutation(picks: [], isConfirmed: true, focusLimit: 3)
        )
        let focus = try await client.readDailyFocus(day: "2026-09-06")

        XCTAssertEqual(token, "jwt-token")
        XCTAssertEqual(projects, [
            FinallyServerProject(id: 1, title: "Inbox", isDefault: true),
            FinallyServerProject(id: 42, title: "Personal", isDefault: false),
        ])
        XCTAssertEqual(focus?.day, "2026-09-06")
        XCTAssertEqual(requests.map { $0.url?.path }, [
            "/api/v2/finally/login",
            "/api/v2/finally/projects",
            "/api/v2/finally/projects/42/tasks",
            "/api/v2/finally/tasks/1",
            "/api/v2/finally/tasks/1",
            "/api/v2/finally/tasks/1/complete",
            "/api/v2/finally/tasks/1",
            "/api/v2/finally/daily-focus/2026-09-06",
            "/api/v2/finally/daily-focus/2026-09-06",
        ])
        XCTAssertNil(requests[0].value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(requests.dropFirst().allSatisfy {
            $0.value(forHTTPHeaderField: "Authorization") == "Bearer jwt-token"
        })
    }

    func testURLClientListsEveryTaskPage() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        var requestedPages: [String?] = []
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/v2/finally/tasks")
            let page = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "page" })?.value
            requestedPages.append(page)
            let body: String
            if page == "1" {
                body = #"{"items":[{"id":1,"project_id":1,"title":"First","revision":0,"deadline_has_time":false,"reminder_rules":[],"done":false}],"total":2,"page":1,"per_page":1,"total_pages":2}"#
            } else {
                body = #"{"items":[{"id":2,"project_id":42,"title":"Second","revision":0,"deadline_has_time":false,"reminder_rules":[],"done":true}],"total":2,"page":2,"per_page":1,"total_pages":2}"#
            }
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data(body.utf8)
            )
        }
        let client = URLSessionFinallyServerAPIClient(
            baseURL: URL(string: "https://tasks.example.com")!,
            token: "jwt-token",
            session: session
        )

        let tasks = try await client.listTasks()

        XCTAssertEqual(requestedPages, ["1", "2"])
        XCTAssertEqual(tasks.map(\.id), ["1", "2"])
        XCTAssertEqual(tasks.map(\.projectID), [1, 42])
        XCTAssertEqual(tasks.map(\.title), ["First", "Second"])
    }

    func testURLClientCarriesTheScheduledDayAsTheServerStartDate() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        var sentBody: [String: Any] = [:]
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/v2/finally/projects/42/tasks")
            sentBody = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Self.bodyData(of: request)) as? [String: Any]
            )
            let body = #"{"id":7,"project_id":42,"title":"Plan the week","revision":1,"deadline_has_time":false,"reminder_rules":[],"done":false,"start_date":"2026-06-10T00:00:00Z"}"#
            return (
                HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!,
                Data(body.utf8)
            )
        }
        let client = URLSessionFinallyServerAPIClient(
            baseURL: URL(string: "https://tasks.example.com")!,
            token: "jwt-token",
            session: session
        )

        let created = try await client.createTask(
            projectID: 42,
            mutation: FinallyServerTaskMutation(
                title: "Plan the week",
                scheduledDay: Date(timeIntervalSince1970: 1_781_049_600)
            )
        )

        XCTAssertEqual(sentBody["start_date"] as? String, "2026-06-10T00:00:00.000Z")
        XCTAssertEqual(created.scheduledDay, Date(timeIntervalSince1970: 1_781_049_600))
    }

    func testURLClientCarriesReminderRulesInTheContractShape() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let morningID = try XCTUnwrap(UUID(uuidString: "0D6C1F7A-4B6E-4E8B-9C55-2F3A1B7D9E01"))
        let daysID = try XCTUnwrap(UUID(uuidString: "6E2B9D41-8A3C-4F27-B1D0-7C5E4A2F8B12"))
        let exactID = try XCTUnwrap(UUID(uuidString: "A9F04C3B-2D1E-4B6A-8E7F-5C0D9B1A3E23"))
        var sentRules: [NSDictionary] = []
        MockURLProtocol.handler = { request in
            let sent = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Self.bodyData(of: request)) as? [String: Any]
            )
            sentRules = try XCTUnwrap(sent["reminder_rules"] as? [NSDictionary])
            let body = """
            {"id":8,"project_id":42,"title":"File taxes","revision":1,"done":false,
             "due_date":"2026-10-23T17:00:00Z","deadline_has_time":true,
             "reminder_rules":[
               {"id":"\(morningID.uuidString)","kind":"deadline","offset":"morningOf"},
               {"id":"\(daysID.uuidString)","kind":"deadline","offset":"daysBefore","value":2},
               {"id":"\(exactID.uuidString)","kind":"exact","at":"2026-10-20T15:00:00.000Z"}
             ]}
            """
            return (
                HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!,
                Data(body.utf8)
            )
        }
        let client = URLSessionFinallyServerAPIClient(
            baseURL: URL(string: "https://tasks.example.com")!,
            token: "jwt-token",
            session: session
        )
        let exactInstant = try XCTUnwrap(FinallyServerTimestamp.date(from: "2026-10-20T15:00:00.000Z"))
        let rules: [TaskReminder] = [
            .deadline(DeadlineReminder(id: morningID, offset: .morningOf)),
            .deadline(DeadlineReminder(id: daysID, offset: .daysBefore(2))),
            .exact(ExactReminder(id: exactID, at: exactInstant)),
        ]

        let created = try await client.createTask(
            projectID: 42,
            mutation: FinallyServerTaskMutation(
                title: "File taxes",
                deadline: FinallyServerTimestamp.date(from: "2026-10-23T17:00:00Z"),
                deadlineHasTime: true,
                reminders: rules
            )
        )

        XCTAssertEqual(sentRules, [
            ["id": morningID.uuidString, "kind": "deadline", "offset": "morningOf"],
            ["id": daysID.uuidString, "kind": "deadline", "offset": "daysBefore", "value": 2],
            ["id": exactID.uuidString, "kind": "exact", "at": "2026-10-20T15:00:00.000Z"],
        ])
        XCTAssertEqual(created.reminders, rules)
    }

    private static func bodyData(of request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    func testLoginForbiddenResponseReportsInvalidCredentialsWithRetryGuidance() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/v2/finally/login")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!,
                Data()
            )
        }
        let client = URLSessionFinallyServerAPIClient(
            baseURL: URL(string: "https://tasks.example.com")!,
            session: session
        )

        do {
            _ = try await client.login(username: "kaung", password: "wrong")
            XCTFail("Expected invalid credentials")
        } catch FinallyServerClientError.invalidCredentials {
            XCTAssertEqual(
                FinallyServerClientError.invalidCredentials.localizedDescription,
                "Check your username and password, then try again."
            )
        }
    }

    func testAuthenticatedProjectForbiddenResponseKeepsPermissionGuidance() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/v2/finally/projects")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!,
                Data()
            )
        }
        let client = URLSessionFinallyServerAPIClient(
            baseURL: URL(string: "https://tasks.example.com")!,
            token: "jwt-token",
            session: session
        )

        do {
            _ = try await client.listProjects()
            XCTFail("Expected project permission failure")
        } catch FinallyServerClientError.forbidden {
            XCTAssertEqual(
                FinallyServerClientError.forbidden.localizedDescription,
                "This account does not have permission to edit this on Finally Server."
            )
        }
    }

    private func makeServerWorkspace() -> UserSession {
        let workspace = UserSession(
            workspaceId: "server-workspace",
            workspaceName: "Personal Server",
            providerIdentity: .finallyServer
        )
        workspace.serverBaseURL = "https://tasks.example.com"
        workspace.serverDefaultProjectID = 1
        return workspace
    }

    private func makeDirtyCompletedTask() throws -> (ModelContext, UserSession, TaskItem) {
        let context = try makeInMemoryContext()
        let workspace = makeServerWorkspace()
        let task = TaskItem(externalTaskID: "1", title: "Edited title")
        task.providerWorkspaceId = workspace.workspaceId
        task.lastSyncedAt = Date()
        task.serverSnapshotJSON = FinallyServerTaskMutation(title: "Old title", projectID: 1).json
        task.status = .done
        task.isDirty = true
        context.insert(workspace)
        context.insert(task)
        return (context, workspace, task)
    }

    private func makeInMemoryContext() throws -> ModelContext {
        let schema = Schema([TaskItem.self, ProjectItem.self, UserSession.self, DailyFocus.self])
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        return ModelContext(container)
    }
}
