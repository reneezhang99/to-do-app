import Foundation
import Observation

/// Fetches today's events from the signed-in Google account's primary
/// calendar. Read-only (`calendar.readonly` scope) — this app never writes
/// to Google Calendar.
@MainActor
@Observable
final class GoogleCalendarService {
    static let shared = GoogleCalendarService()

    private(set) var todaysEvents: [CalendarEvent] = []
    private(set) var isLoading = false
    private(set) var lastError: Error?

    private let auth = GoogleAuthService.shared
    /// Bumped per refresh so an older, slower response can never land after
    /// a newer one and overwrite fresh events with stale ones (the timer,
    /// hover, and task triggers routinely overlap).
    @ObservationIgnored private var refreshGeneration = 0

    enum CalendarError: Error {
        case http(Int)
    }

    func refreshToday() async {
        guard auth.isConnected else {
            todaysEvents = []
            lastError = nil
            return
        }
        refreshGeneration += 1
        let generation = refreshGeneration
        isLoading = true
        defer {
            // Only the newest refresh owns the loading flag.
            if generation == refreshGeneration { isLoading = false }
        }
        do {
            let events = try await fetchWithRetry()
            guard generation == refreshGeneration else { return }
            todaysEvents = events
            lastError = nil
        } catch {
            guard generation == refreshGeneration else { return }
            lastError = error
        }
    }

    /// One retry on 401: the access token can be revoked mid-lifetime, in
    /// which case a fresh one from the refresh token usually fixes it —
    /// without this the agenda stayed on "Couldn't load" until relaunch.
    private func fetchWithRetry() async throws -> [CalendarEvent] {
        let token = try await auth.validAccessToken()
        do {
            return try await Self.fetchEvents(accessToken: token, day: Date())
        } catch CalendarError.http(401) {
            auth.invalidateAccessToken()
            let freshToken = try await auth.validAccessToken()
            return try await Self.fetchEvents(accessToken: freshToken, day: Date())
        }
    }

    private static func fetchEvents(accessToken: String, day: Date) async throws -> [CalendarEvent] {
        let cal = Calendar.current
        let startOfDay = cal.startOfDay(for: day)
        let endOfDay = cal.date(byAdding: .day, value: 1, to: startOfDay)!
        let iso = ISO8601DateFormatter()

        var components = URLComponents(string: "https://www.googleapis.com/calendar/v3/calendars/primary/events")!
        components.queryItems = [
            URLQueryItem(name: "timeMin", value: iso.string(from: startOfDay)),
            URLQueryItem(name: "timeMax", value: iso.string(from: endOfDay)),
            URLQueryItem(name: "singleEvents", value: "true"),
            URLQueryItem(name: "orderBy", value: "startTime"),
        ]

        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            NSLog("Tood: calendar fetch failed (HTTP %d): %@", status,
                  String(data: data.prefix(500), encoding: .utf8) ?? "")
            throw CalendarError.http(status)
        }

        let list = try JSONDecoder().decode(EventsResponse.self, from: data)
        return list.items.compactMap { item in
            let title = item.summary ?? "(No title)"

            let link = item.htmlLink.flatMap(URL.init(string:))

            if let dateOnly = item.start.date, let endDateOnly = item.end.date,
               let start = Self.dateOnlyFormatter.date(from: dateOnly),
               let end = Self.dateOnlyFormatter.date(from: endDateOnly) {
                return CalendarEvent(id: item.id, title: title, start: start, end: end, isAllDay: true, htmlLink: link)
            }

            guard let startString = item.start.dateTime, let endString = item.end.dateTime,
                  let start = iso.date(from: startString) ?? Self.isoWithFraction.date(from: startString),
                  let end = iso.date(from: endString) ?? Self.isoWithFraction.date(from: endString)
            else { return nil }
            return CalendarEvent(id: item.id, title: title, start: start, end: end, isAllDay: false, htmlLink: link)
        }
    }

    private static let dateOnlyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone.current
        return f
    }()

    private static let isoWithFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

private struct EventsResponse: Decodable {
    let items: [EventItem]
}

private struct EventItem: Decodable {
    let id: String
    let summary: String?
    let start: EventDateTime
    let end: EventDateTime
    let htmlLink: String?
}

private struct EventDateTime: Decodable {
    let date: String?
    let dateTime: String?
}
