import Foundation
import UserNotifications

struct FocusCheckpoint {
    static let interval: TimeInterval = 25 * 60
    static let identifierPrefix = "focus-checkpoint-"

    let number: Int
    let due: Date
    let identifier: String

    static func upcoming(start: Date, after now: Date, count: Int) -> [Self] {
        let elapsed = max(0, now.timeIntervalSince(start))
        let next = Int(elapsed / interval) + 1
        let session = start.timeIntervalSinceReferenceDate.bitPattern
        return (next..<(next + count)).map { number in
            Self(number: number, due: start.addingTimeInterval(Double(number) * interval),
                 identifier: "\(identifierPrefix)\(session)-\(number)")
        }
    }
}

@MainActor
final class FocusReminderScheduler {
    private let notifications = UNUserNotificationCenter.current()
    #if os(iOS)
    private let windowSize = 48
    #else
    private let windowSize = 8
    #endif
    private var start: Date?
    private var deadline: Date?
    private var rest = false
    private var refreshAt = Date.distantPast
    private var knownIDs: Set<String> = []
    private var revision = 0
    private var refreshing = false

    func update(start newStart: Date?, deadline newDeadline: Date? = nil, rest newRest: Bool = false) {
        if start != newStart || deadline != newDeadline || rest != newRest {
            start = newStart
            deadline = newDeadline
            rest = newRest
            revision += 1
            refreshAt = .distantPast
            notifications.removePendingNotificationRequests(withIdentifiers: Array(knownIDs))
            knownIDs.removeAll()
        }

        guard !refreshing, Date.now >= refreshAt else { return }
        refreshing = true
        Task { await reconcile() }
    }

    private func reconcile() async {
        let currentRevision = revision
        defer {
            refreshing = false
            if currentRevision != revision { update(start: start, deadline: deadline, rest: rest) }
        }

        let requests = await notifications.pendingNotificationRequests()
        guard currentRevision == revision else { return }

        let checkpoints: [FocusCheckpoint]
        if let deadline, deadline > .now {
            checkpoints = [FocusCheckpoint(number: 0, due: deadline,
                identifier: FocusCheckpoint.identifierPrefix + "phase-\(deadline.timeIntervalSinceReferenceDate.bitPattern)")]
        } else {
            checkpoints = start.map { FocusCheckpoint.upcoming(start: $0, after: .now, count: windowSize) } ?? []
        }
        let desiredIDs = Set(checkpoints.map(\.identifier))
        let existingIDs = Set(requests.map(\.identifier).filter { $0.hasPrefix(FocusCheckpoint.identifierPrefix) })
        notifications.removePendingNotificationRequests(withIdentifiers: Array(existingIDs.subtracting(desiredIDs)))
        knownIDs = existingIDs.intersection(desiredIDs)

        for checkpoint in checkpoints where !knownIDs.contains(checkpoint.identifier) {
            let remaining = checkpoint.due.timeIntervalSinceNow
            guard remaining > 0 else { continue }

            let content = UNMutableNotificationContent()
            if checkpoint.number == 0 {
                content.title = rest ? "休息结束" : "本轮专注结束"
                content.body = rest ? "准备好后可以开始下一轮。" : "本轮工作已记录，可以开始休息。"
            } else {
                content.title = "已计时 \(checkpoint.number * 25) 分钟"
                content.body = "计时仍在继续。可以继续手头的事，也可以停下来休息一下。"
            }
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, remaining), repeats: false)
            let request = UNNotificationRequest(identifier: checkpoint.identifier, content: content, trigger: trigger)

            do {
                try await notifications.add(request)
                guard currentRevision == revision else {
                    notifications.removePendingNotificationRequests(withIdentifiers: [checkpoint.identifier])
                    return
                }
                knownIDs.insert(checkpoint.identifier)
            } catch {
                if currentRevision == revision {
                    refreshAt = .now.addingTimeInterval(30)
                }
                return
            }
        }

        // Refill while the next three system notifications are still pending.
        refreshAt = checkpoints.dropLast(3).last?.due ?? .distantFuture
    }
}

final class ForegroundNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
