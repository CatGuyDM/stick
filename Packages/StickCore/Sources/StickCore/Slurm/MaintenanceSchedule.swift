import Foundation

/// When a maintenance day is near enough to mention.
public enum MaintenanceNotice: Hashable, Sendable {
    /// Today is the maintenance day.
    case today
    /// Tomorrow is the maintenance day.
    case tomorrow
}

/// A cluster's monthly maintenance day, such as the first Tuesday of each month, when its
/// jobs can't run.
public struct MaintenanceSchedule: Hashable, Sendable {
    /// The cluster's name, for the notice.
    public let clusterName: String
    /// The day of the week, numbered as `Calendar` numbers them: 1 for Sunday to 7 for Saturday.
    public let weekday: Int
    /// Which of the month's days with that weekday: 1 for the first.
    public let ordinal: Int
    /// The cluster's time zone, where its days begin and end.
    public let timeZone: TimeZone

    public init(clusterName: String, weekday: Int, ordinal: Int, timeZone: TimeZone) {
        self.clusterName = clusterName
        self.weekday = weekday
        self.ordinal = ordinal
        self.timeZone = timeZone
    }

    /// Explorer at Northeastern: routine maintenance takes the first Tuesday of each month.
    public static let explorer = MaintenanceSchedule(
        clusterName: "Explorer",
        weekday: 3,
        ordinal: 1,
        timeZone: TimeZone(identifier: "America/New_York") ?? .current
    )

    /// The schedule Stick knows for a login host, or `nil` for a cluster whose schedule
    /// it doesn't know.
    public static func known(forHost host: String) -> MaintenanceSchedule? {
        let name = HostKeyStore.normalized(host)
        if name == "explorer.northeastern.edu" || name.hasSuffix(".explorer.northeastern.edu") {
            return .explorer
        }
        return nil
    }

    /// Whether `date` falls on a maintenance day, in the cluster's time zone.
    public func isMaintenanceDay(_ date: Date) -> Bool {
        let parts = calendar.dateComponents([.weekday, .day], from: date)
        guard let day = parts.day, parts.weekday == weekday else { return false }
        return (day - 1) / 7 == ordinal - 1
    }

    /// Whether to mention maintenance at `date`: on the day itself, and on the day before.
    public func notice(at date: Date) -> MaintenanceNotice? {
        if isMaintenanceDay(date) {
            return .today
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: date), isMaintenanceDay(tomorrow) {
            return .tomorrow
        }
        return nil
    }

    /// One or two sentences for the notice.
    public func message(for notice: MaintenanceNotice) -> String {
        switch notice {
        case .today:
            "Today is \(clusterName)’s monthly maintenance day, so jobs can’t run until it’s over."
        case .tomorrow:
            "Tomorrow is \(clusterName)’s monthly maintenance day. Jobs whose time limit runs into it may wait until it’s over."
        }
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}
