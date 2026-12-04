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

#if os(macOS)
import AppKit
import SwiftUI

enum FocusCompletionSound: String, CaseIterable, Identifiable {
    case tink = "Tink"
    case glass = "Glass"
    case pop = "Pop"
    case ping = "Ping"

    var id: Self { self }
    var label: String {
        switch self {
        case .tink: return "轻响"
        case .glass: return "玻璃声"
        case .pop: return "气泡声"
        case .ping: return "清铃声"
        }
    }
}

enum FocusCompletionDuration: Int, CaseIterable, Identifiable {
    case oneMinute = 60
    case fiveMinutes = 300
    case halfHour = 1800
    case unlimited = 0

    var id: Self { self }
    var seconds: Int? { self == .unlimited ? nil : rawValue }
    var label: String {
        switch self {
        case .oneMinute: return "1 分钟"
        case .fiveMinutes: return "5 分钟"
        case .halfHour: return "30 分钟"
        case .unlimited: return "不限时"
        }
    }
}

struct FocusCompletionOptions {
    static let popupKey = "focusCompletionPopup"
    static let secondsKey = "focusCompletionSeconds"
    static let enabledSoundKey = "focusCompletionSoundEnabled"
    static let soundKey = "focusCompletionSound"
    let showsPopup: Bool
    let duration: FocusCompletionDuration
    let playsSound: Bool
    let sound: FocusCompletionSound

    init(defaults: UserDefaults) {
        showsPopup = defaults.object(forKey: Self.popupKey) as? Bool ?? true
        let storedSeconds = defaults.object(forKey: Self.secondsKey) as? Int
        duration = storedSeconds.flatMap(FocusCompletionDuration.init(rawValue:)) ?? .oneMinute
        playsSound = defaults.object(forKey: Self.enabledSoundKey) as? Bool ?? true
        sound = FocusCompletionSound(rawValue: defaults.string(forKey: Self.soundKey) ?? "") ?? .tink
    }
}

struct FocusCompletionActions {
    let nextFocus: String?
    var startBreak: (() -> Void)?
    let continueFocus: () -> Void
}

@MainActor
final class FocusCompletionReminder {
    static let quitNotificationID = "focus-completion-after-quit"
    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?
    private var playback: NSSound?

    func play(_ sound: FocusCompletionSound) {
        playback?.stop()
        let url = URL(filePath: "/System/Library/Sounds/\(sound.rawValue).aiff")
        playback = NSSound(named: NSSound.Name(sound.rawValue)) ?? NSSound(contentsOf: url, byReference: true)
        playback?.play()
    }

    func present(title: String, detail: String, options: FocusCompletionOptions,
                 actions: FocusCompletionActions? = nil) {
        if options.playsSound { play(options.sound) }
        guard options.showsPopup,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        else { return }

        dismiss()
        let width: CGFloat = 320
        let height: CGFloat = actions == nil ? 84 : 128
        let position = screen.visibleFrame
        let frame = NSRect(x: position.maxX - width - 16, y: position.maxY - height - 16, width: width, height: height)
        let banner = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        banner.title = title
        banner.isReleasedWhenClosed = false
        banner.level = .floating
        banner.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        banner.becomesKeyOnlyIfNeeded = true
        banner.hidesOnDeactivate = false
        banner.isOpaque = false
        banner.backgroundColor = .clear
        banner.hasShadow = true
        let theme = UserDefaults.standard.string(forKey: InTimeTheme.storageKey)
            .flatMap(InTimeTheme.init(rawValue:)) ?? .original
        banner.appearance = NSAppearance(named: theme == .original ? .aqua : .darkAqua)
        banner.contentView = FocusBannerHostingView(rootView: FocusCompletionBanner(
            title: title, detail: detail, theme: theme, actions: actions
        ) { [weak self, weak banner] in
            guard let self, let banner, self.panel === banner else { return }
            self.dismiss()
        })
        panel = banner
        banner.orderFrontRegardless()

        guard let seconds = options.duration.seconds else { return }
        dismissTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(seconds))
            } catch { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

private final class FocusBannerHostingView: NSHostingView<FocusCompletionBanner> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct FocusCompletionBanner: View {
    let title: String
    let detail: String
    let theme: InTimeTheme
    let actions: FocusCompletionActions?
    let dismiss: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14)
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Image(systemName: "timer")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(theme.palette?.alert ?? Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline).foregroundStyle(theme.palette?.text ?? .primary)
                    Text(detail).font(.subheadline).foregroundStyle(theme.palette?.muted ?? .secondary)
                    if let nextFocus = actions?.nextFocus {
                        Text(nextFocus)
                            .font(.caption).foregroundStyle(theme.palette?.muted ?? .secondary)
                            .lineLimit(1).help(nextFocus)
                    }
                }
                Spacer(minLength: 4)
                Button(action: dismiss) {
                    Image(systemName: "xmark").padding(5)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(theme.palette?.muted ?? .secondary)
                .accessibilityLabel("关闭计时结束提醒")
            }
            if let actions {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    if let startBreak = actions.startBreak {
                        Button("开始休息") {
                            dismiss()
                            startBreak()
                        }
                    }
                    Button("继续专注") {
                        dismiss()
                        actions.continueFocus()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 15)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if let palette = theme.palette {
                shape.fill(palette.surface)
            } else {
                shape.fill(.regularMaterial)
            }
        }
        .overlay {
            if let border = theme.palette?.border {
                shape.strokeBorder(border).allowsHitTesting(false)
            } else {
                shape.strokeBorder(.quaternary).allowsHitTesting(false)
            }
        }
    }
}
#endif
