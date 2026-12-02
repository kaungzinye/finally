import Foundation
import SwiftData

extension FinallyServerTask {
    var mutation: FinallyServerTaskMutation {
        FinallyServerTaskMutation(
            title: title,
            isCompleted: isCompleted,
            scheduledDay: scheduledDay.map { Calendar.current.startOfDay(for: $0) },
            deadline: deadline,
            priority: priority,
            deadlineHasTime: deadlineHasTime,
            reminders: reminders,
            projectID: projectID
        )
    }
}

extension FinallyServerTaskMutation {
    var json: String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(_ json: String?) -> Self? {
        guard let data = json?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func differences(from other: Self) -> Set<String> {
        var fields: Set<String> = []
        if title != other.title { fields.insert("title") }
        if isCompleted != other.isCompleted { fields.insert("done") }
        if !sameInstant(scheduledDay, other.scheduledDay) { fields.insert("start_date") }
        if !sameInstant(deadline, other.deadline) || deadlineHasTime != other.deadlineHasTime {
            fields.formUnion(["due_date", "deadline_has_time"])
        }
        if reminders != other.reminders { fields.insert("reminder_rules") }
        if priority != other.priority { fields.insert("priority") }
        if let projectID, projectID != other.projectID { fields.insert("project_id") }
        return fields
    }

    private func sameInstant(_ left: Date?, _ right: Date?) -> Bool {
        switch (left, right) {
        case (nil, nil): true
        case let (left?, right?): abs(left.timeIntervalSince(right)) < 1
        default: false
        }
    }
}

extension TaskItem {
    func serverProjectID(defaultProjectID: Int64?) -> Int64? {
        if let externalProjectID = project?.externalProjectID,
           let id = Int64(externalProjectID) {
            return id
        }
        return defaultProjectID
    }

    func serverMutation(defaultProjectID: Int64?) -> FinallyServerTaskMutation {
        FinallyServerTaskMutation(
            title: title,
            isCompleted: status == .done,
            scheduledDay: scheduledDay,
            deadline: deadline,
            priority: priority,
            deadlineHasTime: deadlineHasTime,
            reminders: taskReminders,
            projectID: serverProjectID(defaultProjectID: defaultProjectID)
        )
    }

    var acceptedServerMutation: FinallyServerTaskMutation? { .decode(serverSnapshotJSON) }
    var conflictingServerMutation: FinallyServerTaskMutation? { .decode(serverConflictJSON) }

    func applyServerMutation(
        _ mutation: FinallyServerTaskMutation,
        fields: Set<String>,
        defaultProjectID: Int64? = nil,
        in store: ModelContext? = nil
    ) {
        if fields.contains("title") { title = mutation.title }
        if fields.contains("done") { status = mutation.isCompleted ? .done : .notStarted }
        if fields.contains("start_date") { scheduledDay = mutation.scheduledDay }
        if fields.contains("due_date") { deadline = mutation.deadline }
        if fields.contains("deadline_has_time") { deadlineHasTime = mutation.deadlineHasTime }
        if fields.contains("reminder_rules") { taskReminders = mutation.reminders }
        if fields.contains("priority") { priority = mutation.priority }
        if fields.contains("project_id") {
            if let projectID = mutation.projectID, projectID == defaultProjectID {
                project = nil
            } else if let projectID = mutation.projectID,
                      let store,
                      let workspaceID = providerWorkspaceId {
                let remoteProjectID = String(projectID)
                let descriptor = FetchDescriptor<ProjectItem>(predicate: #Predicate<ProjectItem> { project in
                    project.externalProjectID == remoteProjectID && project.providerWorkspaceId == workspaceID
                })
                project = try? store.fetch(descriptor).first
            }
        }
    }

    func saveMissingServerTaskAsDraft(in store: ModelContext) throws {
        try replaceExternalTaskID(with: UUID().uuidString, in: store)
        lastSyncedAt = nil
        serverRevision = 0
        serverSnapshotJSON = nil
        serverConflictJSON = nil
        serverConflictFields = []
        serverTaskMissing = false
        isDeleted = false
        isDirty = true
    }

    func resolveServerConflict(
        keepingPhoneEdits: Bool,
        defaultProjectID: Int64? = nil,
        in store: ModelContext? = nil
    ) {
        guard let current = conflictingServerMutation else { return }
        let localStatus = status
        let localCompletedAt = completedAt
        let local = serverMutation(defaultProjectID: defaultProjectID)
        let fields = local.differences(from: acceptedServerMutation ?? current)
        applyServerMutation(
            current,
            fields: ["title", "done", "start_date", "due_date", "priority", "deadline_has_time", "reminder_rules", "project_id"],
            defaultProjectID: defaultProjectID,
            in: store
        )
        if keepingPhoneEdits {
            applyServerMutation(local, fields: fields, defaultProjectID: defaultProjectID, in: store)
            if status != .done && localStatus == .inProgress { status = .inProgress }
            if status == .done && localStatus == .done { completedAt = localCompletedAt }
        }
        else { isDeleted = false }
        serverSnapshotJSON = current.json
        serverConflictJSON = nil
        serverConflictFields = []
        isDirty = keepingPhoneEdits && (!serverMutation(defaultProjectID: defaultProjectID).differences(from: current).isEmpty || isDeleted)
    }
}
