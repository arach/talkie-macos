import Foundation

/// External transport for the existing automation store. Execution limitations
/// are explicit: storing a trigger does not make an unwired trigger operational.
@MainActor
struct WorkflowAutomationAPI {
    struct Trigger: Codable, Equatable {
        var kind: String
        var event: String?
        var interval: String?
        var hour: Int?
        var minute: Int?
        var weekday: Int?

        init(_ trigger: AutomationTrigger) {
            switch trigger {
            case .event(let value):
                kind = "event"
                event = value.rawValue
            case .schedule(let value):
                kind = "schedule"
                interval = value.interval.rawValue
                hour = value.time?.hour
                minute = value.time?.minute
                weekday = value.weekday
            }
        }

        func materialize() throws -> AutomationTrigger {
            switch kind {
            case "event":
                guard let event, let value = EventTrigger(rawValue: event),
                      interval == nil, hour == nil, minute == nil, weekday == nil else {
                    throw APIError(422, "Event trigger requires a supported event and no schedule fields.")
                }
                return .event(value)
            case "schedule":
                guard event == nil, let interval, let value = ScheduleInterval(rawValue: interval) else {
                    throw APIError(422, "Schedule trigger requires hourly, daily, or weekly interval.")
                }
                if let hour, !(0...23).contains(hour) { throw APIError(422, "Hour must be 0 through 23.") }
                if let minute, !(0...59).contains(minute) { throw APIError(422, "Minute must be 0 through 59.") }
                if (hour == nil) != (minute == nil) { throw APIError(422, "Hour and minute must be supplied together.") }
                if let weekday, !(1...7).contains(weekday) { throw APIError(422, "Weekday must be 1 through 7.") }
                if value == .weekly, weekday == nil { throw APIError(422, "Weekly schedules require a weekday.") }
                if value != .weekly, weekday != nil { throw APIError(422, "Weekday only applies to weekly schedules.") }
                let time: TimeOfDay?
                if let hour, let minute { time = TimeOfDay(hour: hour, minute: minute) } else { time = nil }
                return .schedule(ScheduleTrigger(interval: value, time: time, weekday: weekday))
            default:
                throw APIError(422, "Trigger kind must be event or schedule.")
            }
        }
    }

    struct Mutation: Decodable {
        var id: UUID?
        var name: String
        var workflowId: UUID
        var isEnabled: Bool?
        var trigger: Trigger
        var conditions: [AutomationCondition]?
        var expectedUpdatedAt: String?
    }

    struct Record: Encodable {
        let id: UUID
        let name: String
        let workflowId: UUID
        let isEnabled: Bool
        let trigger: Trigger
        let conditions: [AutomationCondition]?
        let createdAt: String
        let updatedAt: String

        init(_ automation: Automation) {
            id = automation.id
            name = automation.name
            workflowId = automation.workflowId
            isEnabled = automation.isEnabled
            trigger = Trigger(automation.trigger)
            conditions = automation.conditions
            createdAt = WorkflowAutomationAPI.timestamp(automation.createdAt)
            updatedAt = WorkflowAutomationAPI.timestamp(automation.updatedAt)
        }
    }

    struct Capabilities: Encodable {
        let persistence = ["list", "create", "update", "delete", "reload"]
        let events = EventTrigger.allCases.map(\.rawValue)
        let schedules = ScheduleInterval.allCases.map(\.rawValue)
        let eventDeliveryConnected = false
        let scheduledRecordingSelectionAvailable = false
        let conditionsEvaluated = false
        let executionNote = "Trigger definitions are editable. Event delivery is not connected in this host; scheduled execution has no recording selection; conditions are not evaluated. Enabled state alone does not guarantee automatic execution."
    }

    struct Response: Encodable {
        var ok = true
        var automations: [Record]?
        var automation: Record?
        var deletedID: UUID?
        var capabilities = Capabilities()
    }

    struct APIError: LocalizedError {
        let statusCode: Int
        let message: String
        init(_ statusCode: Int, _ message: String) {
            self.statusCode = statusCode
            self.message = message
        }
        var errorDescription: String? { message }
    }

    static func list(workflowId: UUID? = nil) async -> Response {
        await AutomationService.shared.reload()
        let records = AutomationService.shared.automations
            .filter { workflowId == nil || $0.workflowId == workflowId }
            .map(Record.init)
        return Response(automations: records)
    }

    static func reload() async -> Response {
        await AutomationService.shared.reload()
        await AutomationScheduler.shared.refreshSchedules()
        return Response(automations: AutomationService.shared.automations.map(Record.init))
    }

    static func create(_ mutation: Mutation) async throws -> Response {
        await AutomationService.shared.reload()
        let id = mutation.id ?? UUID()
        guard AutomationService.shared.automation(byID: id) == nil else {
            throw APIError(409, "An automation with this ID already exists.")
        }
        let automation = try await materialize(mutation, id: id, existing: nil)
        await AutomationService.shared.reload()
        guard AutomationService.shared.automation(byID: id) == nil else {
            throw APIError(409, "An automation with this ID already exists.")
        }
        try await AutomationService.shared.create(automation)
        guard let saved = AutomationService.shared.automation(byID: id) else {
            throw APIError(500, "Automation saved but could not be read back.")
        }
        return Response(automation: Record(saved))
    }

    static func update(id: UUID, mutation: Mutation) async throws -> Response {
        await AutomationService.shared.reload()
        guard let existing = AutomationService.shared.automation(byID: id) else {
            throw APIError(404, "Automation not found.")
        }
        guard mutation.id == nil || mutation.id == id else {
            throw APIError(422, "Body ID must match the requested automation ID.")
        }
        try checkRevision(mutation.expectedUpdatedAt, existing: existing)
        let automation = try await materialize(mutation, id: id, existing: existing)
        await AutomationService.shared.reload()
        guard let current = AutomationService.shared.automation(byID: id) else {
            throw APIError(404, "Automation was deleted before the update completed.")
        }
        guard current.updatedAt == existing.updatedAt else {
            throw APIError(409, "Automation changed while validating the update. Reload before saving.")
        }
        try await AutomationService.shared.update(automation)
        guard let saved = AutomationService.shared.automation(byID: id) else {
            throw APIError(500, "Automation saved but could not be read back.")
        }
        return Response(automation: Record(saved))
    }

    static func delete(id: UUID, expectedUpdatedAt: String? = nil) async throws -> Response {
        await AutomationService.shared.reload()
        guard let existing = AutomationService.shared.automation(byID: id) else {
            throw APIError(404, "Automation not found.")
        }
        try checkRevision(expectedUpdatedAt, existing: existing)
        try await AutomationService.shared.delete(existing)
        return Response(deletedID: id)
    }

    private static func materialize(_ mutation: Mutation, id: UUID, existing: Automation?) async throws -> Automation {
        let name = mutation.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 200 else {
            throw APIError(422, "Name must contain 1 through 200 characters.")
        }
        await WorkflowService.shared.reloadFromDisk()
        guard WorkflowService.shared.workflow(byID: mutation.workflowId) != nil else {
            throw APIError(422, "Referenced workflow does not exist.")
        }
        let conditions = mutation.conditions ?? existing?.conditions
        // Preserve existing trigger configurations exactly when only metadata
        // changes, including older schedules that omit currently required fields.
        let trigger: AutomationTrigger
        if let existing, mutation.trigger == Trigger(existing.trigger) {
            trigger = existing.trigger
        } else {
            trigger = try mutation.trigger.materialize()
        }
        return Automation(
            id: id,
            name: name,
            isEnabled: mutation.isEnabled ?? existing?.isEnabled ?? false,
            trigger: trigger,
            workflowId: mutation.workflowId,
            conditions: conditions,
            createdAt: existing?.createdAt ?? Date(),
            updatedAt: Date()
        )
    }

    private static func checkRevision(_ expected: String?, existing: Automation) throws {
        guard let expected else { return }
        guard expected == timestamp(existing.updatedAt) else {
            throw APIError(409, "Automation changed since it was read. Reload before saving.")
        }
    }

    nonisolated private static func timestamp(_ date: Date) -> String {
        date.ISO8601Format(.init(includingFractionalSeconds: true))
    }
}
