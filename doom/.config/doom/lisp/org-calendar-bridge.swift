// Local EventKit bridge. JSON on stdin/stdout; no Google credentials.
import Foundation
import EventKit

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func output(_ value: Any) {
    guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else {
        fail("Cannot encode calendar response")
    }
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
}

let store = EKEventStore()
let command = CommandLine.arguments.dropFirst().first ?? "status"

func setSchedule(_ event: EKEvent, start: Date, end: Date, allDay: Bool) {
    let timedZone = event.timeZone ?? TimeZone.current
    // EventKit changes isAllDay to false when a timezone is assigned afterwards.
    // It also treats an end date assigned while all-day as an inclusive day.
    // Set exclusive instants in timed mode, then convert once, with no timezone
    // assignment after the conversion. This works for new and existing events.
    event.isAllDay = false
    event.timeZone = allDay ? nil : timedZone
    event.startDate = start
    event.endDate = end
    event.isAllDay = allDay
}

if command == "self-test" {
    let start = Calendar.current.startOfDay(for: Date())
    let end = Calendar.current.date(byAdding: .day, value: 1, to: start)!
    let event = EKEvent(eventStore: store)
    for days in [1, 2, 1] {
        let boundary = Calendar.current.date(byAdding: .day, value: days, to: start)!
        setSchedule(event, start: start, end: boundary, allDay: true)
        guard event.isAllDay, event.timeZone == nil, event.startDate == start,
              abs(event.endDate.timeIntervalSince(boundary) + 1) < 0.01 else {
            fail("All-day setter regression: wrong flag, timezone or date boundary")
        }
    }
    setSchedule(event, start: start, end: start.addingTimeInterval(1800), allDay: false)
    guard !event.isAllDay, event.endDate.timeIntervalSince(start) == 1800 else {
        fail("All-day to timed conversion regression")
    }
    setSchedule(event, start: start, end: end, allDay: true)
    guard event.isAllDay, event.timeZone == nil,
          abs(event.endDate.timeIntervalSince(end) + 1) < 0.01 else { fail("Timed to all-day conversion regression") }
    output(["passed": true, "calendarWrites": 0])
    exit(0)
}

func projection(_ event: EKEvent) -> [String: Any] {
    ["title": event.title ?? "", "start": Int(event.startDate.timeIntervalSince1970),
     "end": Int(event.endDate.timeIntervalSince1970), "allDay": event.isAllDay]
}

func record(_ event: EKEvent) -> [String: Any] {
    var value = projection(event)
    value["id"] = event.eventIdentifier ?? ""
    value["externalID"] = event.calendarItemExternalIdentifier ?? ""
    value["recurring"] = event.hasRecurrenceRules
    value["attendees"] = event.hasAttendees
    value["url"] = event.url?.absoluteString ?? ""
    value["modified"] = event.lastModifiedDate?.timeIntervalSince1970 ?? 0
    value["timeZone"] = event.timeZone?.identifier ?? ""
    value["availability"] = event.availability.rawValue
    return value
}

func lookup(_ link: [String: Any], _ calendar: EKCalendar) throws -> EKEvent? {
    var matches: [EKEvent] = []
    if let id = link["id"] as? String, !id.isEmpty,
       let event = store.event(withIdentifier: id), event.calendar.calendarIdentifier == calendar.calendarIdentifier {
        matches.append(event)
    }
    if matches.isEmpty, let external = link["externalID"] as? String, !external.isEmpty {
        matches = store.calendarItems(withExternalIdentifier: external).compactMap { $0 as? EKEvent }
            .filter { $0.calendar.calendarIdentifier == calendar.calendarIdentifier }
    }
    guard matches.count <= 1 else { throw BridgeError.invalid("Ambiguous event identity") }
    return matches.first
}

enum BridgeError: Error { case invalid(String) }

func exchange(_ request: [String: Any]) throws -> [String: Any] {
    guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
        throw BridgeError.invalid("Calendar permission unavailable")
    }
    if request["operation"] as? String == "catalog" {
        return ["calendars": store.calendars(for: .event).map { calendar in
            ["id": calendar.calendarIdentifier, "title": calendar.title,
             "source": calendar.source.title, "sourceID": calendar.source.sourceIdentifier] as [String: Any]
        }]
    }
    if request["operation"] as? String == "readOnlySnapshot" {
        guard let id = request["calendar"] as? String, let source = request["source"] as? String,
              let calendar = store.calendar(withIdentifier: id), calendar.title == "Wise",
              calendar.source.sourceIdentifier == source,
              let start = request["start"] as? Double, let end = request["end"] as? Double,
              start < end, end - start < 366 * 86400 else {
            throw BridgeError.invalid("Selected Wise calendar or read-only window is unavailable")
        }
        // Only reads. Recurring meetings remain expanded occurrences, not editable series.
        let events = store.events(matching: store.predicateForEvents(
            withStart: Date(timeIntervalSince1970: start), end: Date(timeIntervalSince1970: end), calendars: [calendar]))
        return ["events": events.filter { $0.status != .canceled }.map(record)]
    }
    guard let id = request["calendar"] as? String,
          let source = request["source"] as? String,
          let calendar = store.calendar(withIdentifier: id),
          calendar.source.sourceIdentifier == source,
          calendar.title == "Org Tasks", calendar.allowsContentModifications else {
        throw BridgeError.invalid("Selected writable Org Tasks calendar is unavailable; no changes made")
    }
    if request["operation"] as? String == "snapshot" {
        guard let start = request["start"] as? Double, let end = request["end"] as? Double,
              start < end, end - start < 366 * 86400 else { throw BridgeError.invalid("Invalid scan window") }
        // Predicate results can contain stale occurrence objects after Google sync.
        // Resolve single events by ID before comparing or importing their fields.
        var events = store.events(matching: store.predicateForEvents(
            withStart: Date(timeIntervalSince1970: start), end: Date(timeIntervalSince1970: end), calendars: [calendar]))
            .compactMap { event -> EKEvent? in
                if event.hasRecurrenceRules { return event }
                guard let identifier = event.eventIdentifier,
                      let current = store.event(withIdentifier: identifier),
                      current.calendar.calendarIdentifier == calendar.calendarIdentifier else { return nil }
                return current
            }
        for link in request["links"] as? [[String: Any]] ?? [] {
            if let event = try lookup(link, calendar) {
                events.removeAll { $0.eventIdentifier == event.eventIdentifier }
                events.append(event)
            }
        }
        return ["events": events.map(record)]
    }
    guard request["operation"] as? String == "apply",
          let operations = request["operations"] as? [[String: Any]], operations.count <= 100 else {
        throw BridgeError.invalid("Invalid operation batch (maximum 100)")
    }
    var results: [[String: Any]] = []
    for operation in operations {
        let localID = operation["localID"] as? String ?? ""
        do {
            guard UUID(uuidString: localID) != nil else { throw BridgeError.invalid("Invalid Org task ID") }
            let kind = operation["kind"] as? String ?? ""
            let desired = operation["value"] as? [String: Any]
            let existing: EKEvent?
            if kind == "create" {
                guard let desired = desired, let start = desired["start"] as? Double,
                      let end = desired["end"] as? Double else { throw BridgeError.invalid("Missing event times") }
                let candidates = store.events(matching: store.predicateForEvents(
                    withStart: Date(timeIntervalSince1970: start - 86400),
                    end: Date(timeIntervalSince1970: end + 86400), calendars: [calendar]))
                    .filter { $0.url?.absoluteString == "org-task://\(localID)" }
                guard candidates.count <= 1 else { throw BridgeError.invalid("Duplicate Org task marker") }
                 if let already = candidates.first {
                    var canonical = projection(already)
                    if already.isAllDay {
                        canonical["end"] = Int((already.endDate.timeIntervalSince1970 / 60).rounded() * 60)
                    }
                    guard NSDictionary(dictionary: canonical).isEqual(to: desired) else {
                        throw BridgeError.invalid("An earlier create succeeded but the event now differs; review it")
                    }
                    results.append(["localID": localID, "event": record(already)])
                    continue
                }
                existing = nil
            } else {
                guard ["update", "delete"].contains(kind),
                      let expected = operation["expected"] as? [String: Any],
                      let event = try lookup(operation, calendar), !event.hasRecurrenceRules, !event.hasAttendees,
                      NSDictionary(dictionary: projection(event)).isEqual(to: expected),
                      let modified = operation["modified"] as? Double,
                      abs((event.lastModifiedDate?.timeIntervalSince1970 ?? 0) - modified) < 0.001 else {
                    throw BridgeError.invalid("Event changed or disappeared since the snapshot; no write made")
                }
                existing = event
            }
            if kind == "delete", let event = existing {
                try store.remove(event, span: .thisEvent, commit: true)
                results.append(["localID": localID, "deleted": true])
                continue
            }
            guard let value = desired, let title = value["title"] as? String, !title.isEmpty,
                  let start = value["start"] as? Double, let end = value["end"] as? Double,
                  let allDay = value["allDay"] as? Bool, start < end, end - start < 366 * 86400 else {
                throw BridgeError.invalid("Invalid task title or time range")
            }
            let event = existing ?? EKEvent(eventStore: store)
            let wasAllDay = existing?.isAllDay
            event.calendar = calendar
            event.title = title
            setSchedule(event, start: Date(timeIntervalSince1970: start), end: Date(timeIntervalSince1970: end), allDay: allDay)
            if existing == nil {
                event.url = URL(string: "org-task://\(localID)")
            }
            if wasAllDay == nil || wasAllDay != allDay { event.availability = allDay ? .free : .busy }
            try store.save(event, span: .thisEvent, commit: true)
            results.append(["localID": localID, "event": record(event)])
        } catch {
            // Earlier successes are acknowledged individually, even if a later write fails.
            results.append(["localID": localID, "error": String(describing: error)])
        }
    }
    return ["results": results]
}

if command == "exchange", CommandLine.arguments.count == 4 {
    let responseURL = URL(fileURLWithPath: CommandLine.arguments[3])
    let response: [String: Any]
    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
        guard let request = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BridgeError.invalid("Invalid request")
        }
        response = try exchange(request)
    } catch { response = ["error": String(describing: error)] }
    do {
        try JSONSerialization.data(withJSONObject: response, options: [.sortedKeys]).write(to: responseURL, options: .atomic)
    } catch { fail("Could not write response") }
    exit(0)
}
if command == "authorize" {
    store.requestFullAccessToEvents { granted, error in
        if !granted { fail("Calendar access denied. Allow full access in System Settings > Privacy & Security > Calendars.") }
        output(["authorized": granted])
        exit(0)
    }
    RunLoop.main.run()
    exit(0)
}
let authorized = EKEventStore.authorizationStatus(for: .event) == .fullAccess
if command == "status" {
    output(["authorized": authorized, "status": EKEventStore.authorizationStatus(for: .event).rawValue])
    exit(0)
}
guard authorized else { fail("Calendar access not granted; run the bridge's authorize command first") }
if command == "calendars" {
    output(store.calendars(for: .event).map { calendar in
        ["id": calendar.calendarIdentifier, "title": calendar.title,
         "source": calendar.source.title, "sourceID": calendar.source.sourceIdentifier,
         "writable": calendar.allowsContentModifications] as [String: Any]
    })
    exit(0)
}
guard command == "snapshot", CommandLine.arguments.count == 5,
      let startSeconds = Double(CommandLine.arguments[3]),
      let endSeconds = Double(CommandLine.arguments[4]), startSeconds < endSeconds,
      let calendar = store.calendar(withIdentifier: CommandLine.arguments[2]) else {
    fail("Usage: bridge status|authorize|calendars|snapshot CALENDAR_ID START_SECONDS END_SECONDS")
}
let predicate = store.predicateForEvents(withStart: Date(timeIntervalSince1970: startSeconds),
                                        end: Date(timeIntervalSince1970: endSeconds), calendars: [calendar])
output(store.events(matching: predicate).map { event in
    ["id": event.eventIdentifier ?? "", "externalID": event.calendarItemExternalIdentifier ?? "",
     "title": event.title ?? "", "start": event.startDate.timeIntervalSince1970,
     "end": event.endDate.timeIntervalSince1970, "allDay": event.isAllDay,
     "recurring": event.hasRecurrenceRules, "url": event.url?.absoluteString ?? "",
     "modified": event.lastModifiedDate?.timeIntervalSince1970 ?? 0] as [String: Any]
})
