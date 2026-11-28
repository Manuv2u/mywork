import Foundation
import SwiftUI

enum TaskStatus: String, CaseIterable, Identifiable, Codable {
    case backlog, planned, inProgress = "in_progress", blocked, completed, cancelled
    var id: String { rawValue }
    var label: String {
        switch self { case .backlog: "Backlog"; case .planned: "Planned"; case .inProgress: "In Progress"; case .blocked: "Blocked"; case .completed: "Completed"; case .cancelled: "Cancelled" }
    }
    var color: Color {
        switch self { case .backlog: .gray; case .planned: .blue; case .inProgress: .orange; case .blocked: .red; case .completed: .green; case .cancelled: .secondary }
    }
    var isOpen: Bool { self != .completed && self != .cancelled }
}

enum Priority: Int, CaseIterable, Identifiable {
    case urgent = 1, high = 2, medium = 3, low = 4
    var id: Int { rawValue }
    var label: String { switch self { case .urgent: "Urgent"; case .high: "High"; case .medium: "Medium"; case .low: "Low" } }
    var color: Color { switch self { case .urgent: .red; case .high: .orange; case .medium: .blue; case .low: .gray } }
}

enum EventKind: String, CaseIterable, Identifiable {
    case meeting, focus, personal, milestone, reminder
    var id: String { rawValue }
    var label: String { switch self { case .meeting: "Meeting"; case .focus: "Focus work"; case .personal: "Personal"; case .milestone: "Milestone"; case .reminder: "Reminder" } }
}

enum Recurrence: String, CaseIterable, Identifiable {
    case none, daily, weekdays, weekly, monthly
    var id: String { rawValue }
    var label: String { switch self { case .none: "Does not repeat"; case .daily: "Daily"; case .weekdays: "Every weekday"; case .weekly: "Weekly"; case .monthly: "Monthly" } }
}

enum GoalHorizon: String, CaseIterable, Identifiable {
    case daily, weekly, monthly, quarterly, longTerm = "long_term"
    var id: String { rawValue }
    var label: String { switch self { case .daily: "Daily"; case .weekly: "Weekly"; case .monthly: "Monthly"; case .quarterly: "Quarterly"; case .longTerm: "Long-term" } }
}

enum WorkStatus: String, CaseIterable, Identifiable {
    case notStarted = "not_started", active, onHold = "on_hold", completed, cancelled
    var id: String { rawValue }
    var label: String { switch self { case .notStarted: "Not started"; case .active: "Active"; case .onHold: "On hold"; case .completed: "Completed"; case .cancelled: "Cancelled" } }
    var color: Color { switch self { case .notStarted: .gray; case .active: .blue; case .onHold: .orange; case .completed: .green; case .cancelled: .secondary } }
}

func newID() -> String { UUID().uuidString.lowercased() }

struct WorkTask: Identifiable, Hashable {
    var id = newID()
    var title = ""
    var description = ""
    var projectID: String?
    var goalID: String?
    var priority: Priority = .medium
    var status: TaskStatus = .backlog
    var due: Date?
    var plannedDay: Date?
    var plannedStart: Date?
    var plannedEnd: Date?
    var estimateMin: Int?
    var actualMin: Int?
    var assignee = ""
    var notes = ""
    var source = "manual"
    var sourceRef: String?
    var created = Date()
    var completed: Date?
    var dependsOn: [String] = []

    static func == (a: WorkTask, b: WorkTask) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    init() {}
    init(row r: Row) {
        id = r.str("id") ?? newID(); title = r.str("title") ?? ""; description = r.str("description") ?? ""
        projectID = r.str("project_id"); goalID = r.str("goal_id"); priority = Priority(rawValue: r.int("priority") ?? 3) ?? .medium
        status = TaskStatus(rawValue: r.str("status") ?? "") ?? .backlog; due = r.date("due"); plannedDay = r.date("planned_day")
        plannedStart = r.date("planned_start"); plannedEnd = r.date("planned_end"); estimateMin = r.int("estimate_min"); actualMin = r.int("actual_min")
        assignee = r.str("assignee") ?? ""; notes = r.str("notes") ?? ""; source = r.str("source") ?? "manual"; sourceRef = r.str("source_ref")
        created = r.date("created") ?? Date(); completed = r.date("completed")
    }
    var values: [String: Any?] {
        ["id": id, "title": title, "description": description, "project_id": projectID, "goal_id": goalID, "priority": priority.rawValue,
         "status": status.rawValue, "due": due, "planned_day": plannedDay, "planned_start": plannedStart, "planned_end": plannedEnd,
         "estimate_min": estimateMin, "actual_min": actualMin, "assignee": assignee, "notes": notes, "source": source, "source_ref": sourceRef,
         "created": created, "completed": completed, "updated": Date()]
    }
}

struct Goal: Identifiable, Hashable {
    var id = newID()
    var title = ""
    var description = ""
    var category = ""
    var horizon: GoalHorizon = .monthly
    var start: Date? = Date()
    var target: Date?
    var priority: Priority = .medium
    var status: WorkStatus = .active
    var manualProgress: Double?
    var created = Date()
    init() {}
    init(row r: Row) {
        id = r.str("id") ?? newID(); title = r.str("title") ?? ""; description = r.str("description") ?? ""; category = r.str("category") ?? ""
        horizon = GoalHorizon(rawValue: r.str("horizon") ?? "") ?? .monthly; start = r.date("start"); target = r.date("target")
        priority = Priority(rawValue: r.int("priority") ?? 3) ?? .medium; status = WorkStatus(rawValue: r.str("status") ?? "") ?? .active
        manualProgress = r.dbl("manual_progress"); created = r.date("created") ?? Date()
    }
    var values: [String: Any?] {
        ["id": id, "title": title, "description": description, "category": category, "horizon": horizon.rawValue, "start": start, "target": target,
         "priority": priority.rawValue, "status": status.rawValue, "manual_progress": manualProgress, "created": created, "updated": Date()]
    }
}

struct Project: Identifiable, Hashable {
    var id = newID()
    var name = ""
    var description = ""
    var start: Date? = Date()
    var target: Date?
    var status: WorkStatus = .active
    var priority: Priority = .medium
    var owner = NSFullUserName()
    var goalID: String?
    var notes = ""
    var created = Date()
    init() {}
    init(row r: Row) {
        id = r.str("id") ?? newID(); name = r.str("name") ?? ""; description = r.str("description") ?? ""; start = r.date("start"); target = r.date("target")
        status = WorkStatus(rawValue: r.str("status") ?? "") ?? .active; priority = Priority(rawValue: r.int("priority") ?? 3) ?? .medium
        owner = r.str("owner") ?? ""; goalID = r.str("goal_id"); notes = r.str("notes") ?? ""; created = r.date("created") ?? Date()
    }
    var values: [String: Any?] {
        ["id": id, "name": name, "description": description, "start": start, "target": target, "status": status.rawValue, "priority": priority.rawValue,
         "owner": owner, "goal_id": goalID, "notes": notes, "created": created, "updated": Date()]
    }
}

struct Milestone: Identifiable, Hashable {
    var id = newID()
    var title = ""
    var due: Date?
    var done = false
    var projectID: String?
    var goalID: String?
    init() {}
    init(row r: Row) {
        id = r.str("id") ?? newID(); title = r.str("title") ?? ""; due = r.date("due"); done = r.bool("done")
        projectID = r.str("project_id"); goalID = r.str("goal_id")
    }
    var values: [String: Any?] { ["id": id, "title": title, "due": due, "done": done, "project_id": projectID, "goal_id": goalID, "created": Date()] }
}

struct CalEvent: Identifiable, Hashable {
    var id = newID()
    var kind: EventKind = .meeting
    var title = ""
    var notes = ""
    var location = ""
    var url = ""
    var start = Date()
    var end = Date().addingTimeInterval(1800)
    var allDay = false
    var recurrence: Recurrence = .none
    var recurrenceUntil: Date?
    var reminderMin: Int? = 10
    var priority: Priority = .medium
    var projectID: String?
    var goalID: String?
    var taskID: String?
    var attendees = ""
    var completed = false
    var source = "local"         // local | google | mac
    var calendarID = ""
    var externalID = ""
    var organizer = ""
    var status = "confirmed"
    var recurringInfo = ""
    var calendarName = ""
    var readOnly = false

    var isExternal: Bool { source != "local" }
    var durationMin: Double { end.timeIntervalSince(start) / 60 }

    init() {}
    init(row r: Row) {
        id = r.str("id") ?? newID(); kind = EventKind(rawValue: r.str("kind") ?? "") ?? .meeting; title = r.str("title") ?? ""; notes = r.str("notes") ?? ""
        location = r.str("location") ?? ""; url = r.str("url") ?? ""; start = r.date("start") ?? Date(); end = r.date("end_ts") ?? start
        allDay = r.bool("all_day"); recurrence = Recurrence(rawValue: r.str("recurrence") ?? "") ?? .none; recurrenceUntil = r.date("recurrence_until")
        reminderMin = r.int("reminder_min"); priority = Priority(rawValue: r.int("priority") ?? 3) ?? .medium; projectID = r.str("project_id")
        goalID = r.str("goal_id"); taskID = r.str("task_id"); attendees = r.str("attendees") ?? ""; completed = r.bool("completed")
        source = r.str("source") ?? "local"; calendarID = r.str("calendar_id") ?? ""; externalID = r.str("external_id") ?? ""
        organizer = r.str("organizer") ?? ""; status = r.str("status") ?? ""; recurringInfo = r.str("recurring_info") ?? ""
        calendarName = r.str("calendar_name") ?? ""; readOnly = r.bool("read_only")
    }
    var values: [String: Any?] {
        ["id": id, "kind": kind.rawValue, "title": title, "notes": notes, "location": location, "url": url, "start": start, "end_ts": end,
         "all_day": allDay, "recurrence": recurrence.rawValue, "recurrence_until": recurrenceUntil, "reminder_min": reminderMin,
         "priority": priority.rawValue, "project_id": projectID, "goal_id": goalID, "task_id": taskID, "attendees": attendees,
         "completed": completed, "source": source, "calendar_id": calendarID, "external_id": externalID, "organizer": organizer,
         "status": status, "recurring_info": recurringInfo, "calendar_name": calendarName, "read_only": readOnly, "created": Date(), "updated": Date()]
    }
}

struct JournalEntry: Identifiable, Hashable {
    var id = newID()
    var day = ""              // yyyy-MM-dd in the configured timezone
    var accomplishments = ""
    var inProgress = ""
    var blockers = ""
    var decisions = ""
    var notes = ""
    var tomorrow = ""
    var updated: Date?
    init(day: String) { self.day = day }
    init(row r: Row) {
        id = r.str("id") ?? newID(); day = r.str("day") ?? ""; accomplishments = r.str("accomplishments") ?? ""; inProgress = r.str("in_progress") ?? ""
        blockers = r.str("blockers") ?? ""; decisions = r.str("decisions") ?? ""; notes = r.str("notes") ?? ""; tomorrow = r.str("tomorrow") ?? ""
        updated = r.date("updated")
    }
    var values: [String: Any?] {
        ["id": id, "day": day, "accomplishments": accomplishments, "in_progress": inProgress, "blockers": blockers, "decisions": decisions,
         "notes": notes, "tomorrow": tomorrow, "created": Date(), "updated": Date()]
    }
    var isEmpty: Bool { [accomplishments, inProgress, blockers, decisions, notes, tomorrow].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
}

struct CalendarConnection: Identifiable, Hashable {
    var id: String
    var provider: String        // mac | google | microsoft
    var account: String
    var calendarIDs: [String]
    var enabled = true
    var lastSync: Date?
    var lastError: String?
    init(id: String, provider: String, account: String, calendarIDs: [String]) { self.id = id; self.provider = provider; self.account = account; self.calendarIDs = calendarIDs }
    init(row r: Row) {
        id = r.str("id") ?? ""; provider = r.str("provider") ?? ""; account = r.str("account") ?? ""
        calendarIDs = (r.str("calendar_ids") ?? "").split(separator: "\n").map(String.init); enabled = r.bool("enabled")
        lastSync = r.date("last_sync"); lastError = r.str("last_error")
    }
    var values: [String: Any?] {
        ["id": id, "provider": provider, "account": account, "calendar_ids": calendarIDs.joined(separator: "\n"), "enabled": enabled,
         "last_sync": lastSync, "last_error": lastError, "created": Date()]
    }
}

/// A displayable calendar item (event occurrence, planned work session, deadline, milestone).
struct CalItem: Identifiable, Hashable {
    enum Kind: String { case meeting, external, focus, personal, work, deadline, milestone, reminder }
    let id: String
    let kind: Kind
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let eventID: String?
    let taskID: String?
    let milestoneID: String?
    let completed: Bool
    let subtitle: String
    var color: Color {
        switch kind {
        case .meeting: .blue; case .external: .indigo; case .focus: .green; case .work: .teal; case .personal: .orange
        case .deadline: .red; case .milestone: .purple; case .reminder: .gray
        }
    }
    var label: String {
        switch kind {
        case .meeting: "Meeting"; case .external: "Team meeting"; case .focus: "Focus"; case .work: "Planned work"; case .personal: "Personal"
        case .deadline: "Deadline"; case .milestone: "Milestone"; case .reminder: "Reminder"
        }
    }
    var isBusy: Bool { !allDay && [.meeting, .external, .personal].contains(kind) }
    var isMeeting: Bool { kind == .meeting || kind == .external }
    var minutes: Double { end.timeIntervalSince(start) / 60 }
}

struct WorkSettings: Equatable {
    var timeZoneID = "Asia/Kolkata"
    var workStartMin = 9 * 60 + 30
    var workEndMin = 18 * 60 + 30
    var workDays: Set<Int> = [2, 3, 4, 5, 6]   // Calendar weekday: 1 = Sunday
    var breakStartMin = 13 * 60
    var breakEndMin = 14 * 60
    var remindMeetings = true
    var meetingLeadMin = 10
    var remindDeadlines = true
    var remindPlanning = true
    var remindReview = true
    var remindMilestones = true
    var appLock = true
    var appearance = "system"   // system | light | dark
    var timeZone: TimeZone { TimeZone(identifier: timeZoneID) ?? .current }
}
