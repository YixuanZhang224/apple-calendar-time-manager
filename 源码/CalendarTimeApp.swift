import AppKit
import Charts
import Combine
import EventKit
import SwiftUI
import UserNotifications

private let cancelFocusMessage = "将丢弃本次计时及其中的心得，并停止这次计时的提醒。"

private enum InTimeBrand {
    static let english = "To every thing there is a season."
    static let chinese = "凡事皆有其时。"
}

enum InTimeTheme: String, CaseIterable, Identifiable {
    case original = "system"
    case deepSea, nightBlue, moss, chestnut

    static let storageKey = "inTimeAppearance"
    var id: Self { self }

    var title: String {
        switch self {
        case .original: return "默认（浅色）"
        case .deepSea: return "深海青"
        case .nightBlue: return "夜航蓝"
        case .moss: return "苔墨绿"
        case .chestnut: return "栗墨金"
        }
    }

    struct Palette {
        let background: Color
        let surface: Color
        let border: Color
        let accent: Color
        let text: Color
        let muted: Color
        let alert: Color

        init(background: UInt32, surface: UInt32, border: UInt32, accent: UInt32,
             text: UInt32, muted: UInt32, alert: UInt32) {
            self.background = Color(rgb: background)
            self.surface = Color(rgb: surface)
            self.border = Color(rgb: border)
            self.accent = Color(rgb: accent)
            self.text = Color(rgb: text)
            self.muted = Color(rgb: muted)
            self.alert = Color(rgb: alert)
        }
    }

    var palette: Palette? {
        switch self {
        case .original: return nil
        case .deepSea:
            return Palette(background: 0x102825, surface: 0x193831, border: 0x33544d,
                           accent: 0x74e2cd, text: 0xeaf4f0, muted: 0xb9d0c8, alert: 0xf18383)
        case .nightBlue:
            return Palette(background: 0x142331, surface: 0x1c3344, border: 0x365063,
                           accent: 0x8ed5f3, text: 0xecf3f8, muted: 0xb9cdd9, alert: 0xf18f9b)
        case .moss:
            return Palette(background: 0x202b22, surface: 0x2b3b2e, border: 0x425647,
                           accent: 0xb9dca4, text: 0xeef4e8, muted: 0xbecdba, alert: 0xec8b80)
        case .chestnut:
            return Palette(background: 0x2c2320, surface: 0x3e2f2a, border: 0x5d4539,
                           accent: 0xf1c38e, text: 0xfff0e1, muted: 0xdac6b8, alert: 0xf08d89)
        }
    }

    var windowColor: Color { palette?.background ?? Color(nsColor: .windowBackgroundColor) }
    var surfaceColor: Color { palette?.surface ?? Color(nsColor: .controlBackgroundColor) }
}

private extension Color {
    init(rgb: UInt32) {
        self.init(red: Double(rgb >> 16) / 255,
                  green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }
}

private struct InTimeThemeKey: EnvironmentKey {
    static let defaultValue = InTimeTheme.original
}

extension EnvironmentValues {
    var inTimeTheme: InTimeTheme {
        get { self[InTimeThemeKey.self] }
        set { self[InTimeThemeKey.self] = newValue }
    }
}

@main
struct CalendarTimeApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: CalendarTimeDelegate

    var body: some Scene {
        Window("InTime", id: "main") {
            CalendarTimeWindow(appDelegate: appDelegate)
                .environment(\.timeZone, localCalendar.timeZone)
        }
        .defaultSize(width: 920, height: 710)
        .windowToolbarStyle(.unifiedCompact)
        .handlesExternalEvents(matching: [CalendarTimeDelegate.windowURL.absoluteString])
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 InTime") {
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.alignment = .center
                    let credits = NSAttributedString(
                        string: [InTimeBrand.english, InTimeBrand.chinese].joined(separator: "\n"),
                        attributes: [.paragraphStyle: paragraph]
                    )
                    NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
                }
            }
        }
    }
}

private struct CalendarTimeWindow: View {
    let appDelegate: CalendarTimeDelegate
    @Environment(\.openWindow) private var openWindow
    @AppStorage(InTimeTheme.storageKey) private var theme = InTimeTheme.original

    var body: some View {
        if #available(macOS 15, *) {
            content.toolbar(removing: .title)
        } else {
            content.background(HiddenWindowTitle())
        }
    }

    private var content: some View {
        MainView(manager: appDelegate.manager, theme: $theme)
            .toolbar {
                let brand = ToolbarItem(placement: .navigation) {
                    InTimeWindowBrand(theme: theme)
                }
                if #available(macOS 26, *) {
                    brand.sharedBackgroundVisibility(.hidden)
                } else {
                    brand
                }
            }
            .environment(\.inTimeTheme, theme)
            .preferredColorScheme(theme == .original ? .light : .dark)
            .accentColor(theme.palette?.accent)
            .tint(theme.palette?.accent)
            .handlesExternalEvents(preferring: [CalendarTimeDelegate.windowURL.absoluteString],
                                   allowing: [CalendarTimeDelegate.windowURL.absoluteString])
            .onAppear {
                appDelegate.manager.setWindowOpen(true)
                let show = openWindow
                appDelegate.showMainWindow = { show(id: "main") }
            }
            .onDisappear { appDelegate.manager.setWindowOpen(false) }
            .onOpenURL { url in
                if url == CalendarTimeDelegate.windowURL { NSApp.activate(ignoringOtherApps: true) }
            }
    }
}

private struct HiddenWindowTitle: NSViewRepresentable {
    func makeNSView(context: Context) -> TitleAttachment { TitleAttachment() }
    func updateNSView(_ view: TitleAttachment, context: Context) {}

    final class TitleAttachment: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.titleVisibility = .hidden
        }
    }
}

@MainActor
private final class CalendarTimeDelegate: NSObject, NSApplicationDelegate {
    static let windowURL = URL(string: "org.calendartime.open://main")!
    let manager = TimeManager()
    var showMainWindow: (() -> Void)?
    private var timerMenu: TimerStatusMenu?

    func applicationDidFinishLaunching(_ notification: Notification) {
        timerMenu = TimerStatusMenu(manager: manager) { [weak self] in self?.openMainWindow() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        manager.saveFocusReflection()
        guard let request = manager.focusEndFallbackRequest() else { return .terminateNow }
        Task {
            await manager.scheduleFocusEndFallback(request)
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func openMainWindow() {
        if let showMainWindow {
            showMainWindow()
            NSApp.activate(ignoringOtherApps: true)
        } else {
            NSWorkspace.shared.open([Self.windowURL], withApplicationAt: Bundle.main.bundleURL,
                                    configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

@MainActor
private final class TimerStatusMenu: NSObject {
    private let manager: TimeManager
    private let openMainWindow: () -> Void
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let idleImage = NSImage(systemSymbolName: "timer", accessibilityDescription: "InTime")
    private var statusObservation: AnyCancellable?
    private var pendingSingleClick: DispatchWorkItem?

    init(manager: TimeManager, openMainWindow: @escaping () -> Void) {
        self.manager = manager
        self.openMainWindow = openMainWindow
        super.init()
        let button = item.button
        button?.target = self
        button?.action = #selector(statusPressed(_:))
        button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button?.toolTip = "单击打开计时菜单，双击打开 InTime"
        idleImage?.isTemplate = true
        statusObservation = manager.timerDisplay.menuBarTitle.sink { [weak self] title in
            self?.updateTitle(title)
        }
    }

    private func updateTitle(_ title: String) {
        guard let button = item.button else { return }
        button.title = title
        button.image = title.isEmpty ? idleImage : nil
        button.imagePosition = title.isEmpty ? .imageOnly : .noImage
        button.setAccessibilityLabel(title.isEmpty ? "InTime" : title)
    }

    @objc private func statusPressed(_ sender: NSStatusBarButton) {
        pendingSingleClick?.cancel()
        pendingSingleClick = nil
        guard let event = NSApp.currentEvent, event.type == .leftMouseUp else {
            showMenu(from: sender)
            return
        }
        if event.clickCount == 2 {
            openMainWindow()
            return
        }
        guard event.clickCount == 1 else { return }
        let work = DispatchWorkItem { [weak self, weak sender] in
            guard let self, let sender else { return }
            self.pendingSingleClick = nil
            self.showMenu(from: sender)
        }
        pendingSingleClick = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }

    private func showMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let active = manager.active {
            let title = NSMenuItem(title: active.title, action: nil, keyEquivalent: "")
            title.isEnabled = false
            menu.addItem(title)
            menu.addItem(action(active.timer.runningSince == nil ? "继续计时" : "暂停计时", #selector(togglePause)))
            let finish = action("结束并记录", #selector(finishTimer), key: "\r")
            finish.keyEquivalentModifierMask = []
            menu.addItem(finish)
            menu.addItem(action("取消计时…", #selector(cancelTimer)))
        } else if let rest = manager.focusBreak {
            if let clock = rest.clock {
                menu.addItem(action(clock.runningSince == nil ? "继续休息" : "暂停休息", #selector(togglePause)))
            } else {
                menu.addItem(action("开始 \(rest.minutes) 分钟休息", #selector(beginBreak)))
            }
            menu.addItem(action("跳过休息", #selector(skipBreak)))
        } else {
            let countUp = NSMenuItem(title: "开始正计时", action: nil, keyEquivalent: "")
            let categories = NSMenu()
            categories.autoenablesItems = false
            for category in manager.categories {
                let start = action(manager.categoryName(category), #selector(startCategory(_:)))
                start.representedObject = category.rawValue
                categories.addItem(start)
            }
            countUp.submenu = categories
            menu.addItem(countUp)
            menu.addItem(action("开始番茄倒计时", #selector(startPomodoro)))
        }
        menu.addItem(.separator())
        menu.addItem(action("打开 InTime", #selector(openWindow)))
        menu.addItem(action("退出", #selector(quit), key: "q"))
        button.highlight(true)
        defer { button.highlight(false) }
        menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: button.bounds.minY), in: button)
    }

    private func action(_ title: String, _ selector: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func togglePause() { manager.togglePause() }
    @objc private func finishTimer() { manager.finish() }
    @objc private func cancelTimer() {
        guard let active = manager.active else { return }
        let alert = NSAlert()
        alert.messageText = "取消本次计时？"
        alert.informativeText = cancelFocusMessage
        alert.addButton(withTitle: "保留计时")
        alert.addButton(withTitle: "取消计时").hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn {
            manager.cancelFocus(startedAt: active.start)
        }
    }
    @objc private func beginBreak() { manager.startBreak() }
    @objc private func skipBreak() { manager.skipBreak() }
    @objc private func startPomodoro() {
        manager.start(manager.selectedCategory, preset: manager.selectedPreset ?? .standard)
    }
    @objc private func startCategory(_ item: NSMenuItem) {
        guard let key = item.representedObject as? String, let category = ActivityCategory(rawValue: key) else { return }
        manager.start(category)
    }
    @objc private func openWindow() { openMainWindow() }
    @objc private func quit() { NSApp.terminate(nil) }
}

private enum Screen: String, CaseIterable, Identifiable {
    case today = "今日"
    case planning = "规划"
    case review = "复盘"
    case settings = "设置"

    var id: Self { self }
}

// A stable AppKit control avoids accumulating SwiftUI picker projections
// when unrelated model changes cause a parent view to refresh on macOS 26.
struct FixedSegments<Value: Equatable>: NSViewRepresentable {
    let label: String
    let values: [Value]
    let titles: [String]
    @Binding var selection: Value

    init(_ label: String, selection: Binding<Value>, values: [Value], title: (Value) -> String) {
        self.label = label
        self.values = values
        self.titles = values.map(title)
        _selection = selection
    }

    final class Coordinator: NSObject {
        var selection: Binding<Value>
        var values: [Value]
        init(_ selection: Binding<Value>, values: [Value]) {
            self.selection = selection
            self.values = values
        }

        @MainActor @objc func selectScreen(_ sender: NSSegmentedControl) {
            let index = sender.selectedSegment
            guard values.indices.contains(index), selection.wrappedValue != values[index] else { return }
            selection.wrappedValue = values[index]
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($selection, values: values) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: titles, trackingMode: .selectOne,
                                         target: context.coordinator,
                                         action: #selector(Coordinator.selectScreen(_:)))
        control.segmentDistribution = .fillEqually
        control.setAccessibilityLabel(label)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        context.coordinator.values = values
        control.isEnabled = context.environment.isEnabled
        let size: NSControl.ControlSize = context.environment.controlSize == .small ? .small : .regular
        if control.controlSize != size { control.controlSize = size }
        if control.segmentCount != titles.count { control.segmentCount = titles.count }
        for (index, title) in titles.enumerated() where control.label(forSegment: index) != title {
            control.setLabel(title, forSegment: index)
        }
        let index = values.firstIndex(of: selection) ?? -1
        if control.selectedSegment != index { control.selectedSegment = index }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        let ideal = nsView.intrinsicContentSize
        return CGSize(width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ideal.width, height: ideal.height)
    }
}

private typealias ScreenSelector = FixedSegments<Screen>

enum ScheduledDeletion {
    case reminder(ReminderEntry)
    case plan(WorkPlan)
    case event(EKEvent)
    case record(Activity)

    var title: String {
        switch self {
        case .reminder: return "删除待办事项？"
        case .plan: return "删除计划时段？"
        case .event: return "删除日历日程？"
        case .record: return "删除执行记录？"
        }
    }

    var message: String {
        switch self {
        case .reminder(let entry):
            return "「\(entry.title)」会从苹果提醒事项的「\(entry.item.calendar.title)」列表中移除。"
        case .plan(let plan):
            return "从规划中删除「\(plan.title)」的 \(calendarDate(plan.start, format: "M 月 d 日 HH:mm")) 时段。"
        case .event(let event):
            let name = event.title ?? "日程"
            let calendar = event.calendar?.title ?? "苹果日历"
            let occurrence = calendarDate(event.startDate, format: event.isAllDay ? "M 月 d 日" : "M 月 d 日 HH:mm")
            return "从「\(calendar)」中删除 \(occurrence) 的「\(name)」这一次日程。"
        case .record(let record):
            let time = calendarDate(record.start, format: "M 月 d 日 HH:mm")
            return "删除 \(time) 的「\(record.title)」及其中的执行心得。对应的日历同步记录会一并移除，复盘也会更新。"
        }
    }
}

private struct MainView: View {
    @ObservedObject var manager: TimeManager
    @Binding var theme: InTimeTheme
    @State private var screen = Screen.today
    @State private var addingRecord = false
    @State private var addingReminder = false
    @State private var pendingDeletion: ScheduledDeletion?
    @AppStorage("todayReminderScope") private var reminderScope = ReminderScope.todayAndUndated
    @AppStorage("visibleReminderList") private var reminderList = ""
    @AppStorage("visibleReminderLabel") private var reminderLabels = ""
    @State private var title = ""
    @State private var editingRecord: Activity?
    @State private var editingReflection: UUID?
    @State private var editingPlan: WorkPlan?
    @State private var planDay = Date.now
    @AppStorage("planningPeriod") private var planningPeriod = PlanningView.initialPeriod
    @State private var planningQueuePage: PlanningQueuePage?
    @State private var planningQueueOverride: Bool?
    @State private var showingCategoryManager = false
    @Environment(\.controlActiveState) private var controlState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if screen == .planning {
                PlanningView(manager: manager, date: $planDay, period: $planningPeriod, queuePage: $planningQueuePage,
                             queueOverride: $planningQueueOverride, delete: { pendingDeletion = $0 },
                             editRecord: { editingRecord = $0 }) {
                    editingPlan = $0
                }
            } else if screen == .review {
                ReviewView(manager: manager, edit: { editingRecord = $0 },
                           editPlan: { editingPlan = $0 },
                           delete: { pendingDeletion = .record($0) })
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        Group {
                            switch screen {
                            case .today: today
                            case .planning, .review: EmptyView()
                            case .settings: SettingsView(manager: manager, theme: $theme)
                            }
                        }
                        .frame(maxWidth: 1050)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 16)
                    }
                    .onChange(of: editingReflection) { _, value in
                        if let value { proxy.scrollTo(value, anchor: .center) }
                    }
                }
            }
            Divider()
            footer
        }
        .frame(minWidth: 720, minHeight: 570)
        .background(theme.windowColor)
        .onChange(of: controlState) { _, state in
            if state == .key { manager.windowBecameKey() }
        }
        .alert("InTime", isPresented: Binding(
            get: { manager.problem != nil }, set: { if !$0 { manager.problem = nil } }
        )) {
            Button("好") { manager.problem = nil }
        } message: {
            Text(manager.problem ?? "")
        }
        .alert(pendingDeletion?.title ?? "删除？", isPresented: Binding(
            get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { item in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                switch item {
                case .reminder(let entry): manager.deleteReminder(entry)
                case .plan(let plan): _ = manager.deletePlan(plan)
                case .event(let event): manager.deleteEvent(event)
                case .record(let record): manager.deleteRecord(record.id)
                }
            }
        } message: { item in
            Text(item.message)
        }
        .sheet(isPresented: $addingRecord) { PastRecordForm(manager: manager) }
        .sheet(isPresented: $addingReminder) { ReminderForm(manager: manager) }
        .sheet(item: $editingRecord) { PastRecordForm(manager: manager, record: $0) }
        .sheet(item: $editingPlan) { PlanForm(manager: manager, plan: $0) }
        .sheet(isPresented: $showingCategoryManager) {
            CategoryManagerView(manager: manager)
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            Text(calendarDate(.now, format: "M 月 d 日 EEEE"))
                .foregroundStyle(.secondary)
                .font(.callout)
            Spacer()
            ScreenSelector("视图", selection: $screen, values: Screen.allCases) { $0.rawValue }
                .frame(width: 252)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                if !manager.status.isEmpty {
                    Text(manager.status)
                        .lineLimit(1)
                        .help(manager.status)
                }
                if manager.pendingCount > 0 {
                    Button("\(manager.pendingCount) 条待同步") { screen = .settings }
                        .buttonStyle(.borderless)
                        .fixedSize()
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Text(InTimeBrand.english)
                Text(InTimeBrand.chinese)
            }
            .fixedSize()
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
                .frame(minWidth: 0, maxWidth: .infinity)
        }
        .font(.footnote)
        .foregroundStyle(theme.palette?.muted ?? .secondary)
        .padding(.horizontal, 30)
        .padding(.vertical, 9)
    }

    private var today: some View {
        let today = Date.now
        let items = manager.cyclePlanItems(for: .day, date: today)
        let durations = items.isEmpty ? [:] : ReviewSummary(period: .day, date: today, records: manager.log.records)
            .cycleDurations(with: manager.plans)
        return VStack(alignment: .leading, spacing: 18) {
            timerCard
            CyclePlanCard(manager: manager, cycle: .day, date: today, items: items, actuals: durations) {
                planDay = today
                planningPeriod = .day
                planningQueuePage = nil
                planningQueueOverride = true
                screen = .planning
            }
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 18) {
                    planCard
                    if manager.remindersAccess == .fullAccess { remindersCard }
                }
                .frame(maxWidth: .infinity)
                activityCard.frame(maxWidth: .infinity)
            }
        }
    }

    private var timerCard: some View {
        FocusCard(manager: manager, title: $title) {
            showingCategoryManager = true
        } addRecord: {
            addingRecord = true
        } writeReflection: { record in
            editingReflection = record.id
        }
    }

    private var canStart: Bool { manager.active == nil && manager.focusBreak == nil }

    private var planCard: some View {
        let day = ReviewPeriod.day.interval(at: planDay)
        let plans = manager.plans.filter { $0.start < day.end && $0.end > day.start }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("计划时段").font(.headline)
                Spacer()
                Button("打开时间安排", systemImage: "calendar") {
                    screen = .planning
                }
            }
            HStack(spacing: 8) {
                planDayButton(-1, icon: "chevron.left", label: "前一天")
                PlanningDatePicker(label: "计划日期", selection: $planDay)
                planDayButton(1, icon: "chevron.right", label: "后一天")
                Button("今天") { planDay = .now }.buttonStyle(.borderless)
            }
            ForEach(plans) { plan in
                HStack(spacing: 9) {
                    Text("\(calendarDate(plan.start, format: "HH:mm"))–\(calendarDate(plan.end, format: "HH:mm"))")
                        .monospacedDigit().foregroundStyle(.secondary)
                    Button { manager.startPlan(plan) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(plan.title)
                                if let notes = plan.notes {
                                    Text(notes).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "play.circle.fill").foregroundStyle(Color.accentColor)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!canStart)
                    .accessibilityLabel("开始计时 \(plan.title)").help("开始计时并关联此计划")
                    Button { editingPlan = plan } label: { Image(systemName: "pencil") }
                        .accessibilityLabel("编辑计划 \(plan.title)").buttonStyle(.borderless)
                    ScheduleDeleteButton(label: "删除计划 \(plan.title)") { pendingDeletion = .plan(plan) }
                }
            }
            if plans.isEmpty {
                Text("这一天还没有计划时段。").foregroundStyle(.secondary)
            }
            if manager.hasCalendarAccess {
                Divider()
                HStack {
                    Text("苹果日历").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("打开日历", systemImage: "arrow.up.right") { openSystemApp("Calendar") }
                        .buttonStyle(.borderless)
                }
                if manager.plannedEvents.isEmpty {
                    Text("今天没有日历日程。").foregroundStyle(.secondary)
                } else {
                    ForEach(Array(manager.plannedEvents.enumerated()), id: \.offset) { _, event in
                        HStack(alignment: .top, spacing: 9) {
                            Text(event.isAllDay ? "全天" : calendarDate(event.startDate, format: "HH:mm"))
                                .monospacedDigit().foregroundStyle(.secondary).frame(width: 46, alignment: .leading)
                            Text(event.title ?? "日程")
                            Spacer()
                            Button {
                                manager.start(manager.selectedCategory, title: event.title ?? "日程", preset: manager.selectedPreset)
                            } label: { Image(systemName: "play.circle.fill") }
                            .accessibilityLabel("开始计时 \(event.title ?? "日程")")
                            .buttonStyle(.borderless).disabled(!canStart)
                            if event.calendar?.allowsContentModifications == true {
                                ScheduleDeleteButton(label: "删除日程 \(event.title ?? "日程")") {
                                    pendingDeletion = .event(event)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(16)
        .cardBackground()
    }

    private func planDayButton(_ direction: Int, icon: String, label: String) -> some View {
        Button {
            if let date = localCalendar.date(byAdding: .day, value: direction, to: planDay) {
                planDay = date
            }
        } label: {
            Image(systemName: icon).frame(width: 18, height: 20)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
        .help(label)
    }

    private var remindersCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("今日安排与提醒").font(.headline)
                Spacer()
                Button("添加待办", systemImage: "plus") { addingReminder = true }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("打开提醒事项", systemImage: "arrow.up.right") { openSystemApp("Reminders") }
                    .buttonStyle(.borderless)
            }
            Group {
                HStack {
                    ReminderFilterButton(manager: manager, scope: $reminderScope, list: $reminderList, storedLabels: $reminderLabels)
                    Text(reminderScope.rawValue).font(.caption).foregroundStyle(.secondary)
                }
                let items = manager.filteredReminders(scope: reminderScope, list: reminderList, labels: ReminderLabels.selection(from: reminderLabels))
                let range = ReviewPeriod.day.interval(at: .now)
                let groups = ReminderGroups(items, in: range)
                let dated = ReminderOccurrence.byDay(items, in: range)[range.start, default: []]
                let previews = dated.filter(\.isPreview)
                if items.isEmpty && previews.isEmpty {
                    Text("当前筛选下没有未完成的提醒。").foregroundStyle(.secondary)
                }
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !previews.isEmpty {
                        Text("今日重复预览").font(.subheadline.weight(.medium))
                        ForEach(previews) { occurrence in
                            Label("\(occurrence.time)  \(occurrence.title)", systemImage: "repeat")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    todayReminderGroup("今日到期", entries: groups.dated)
                    todayReminderGroup("逾期待办", entries: groups.overdue)
                    todayReminderGroup("无提醒待办", entries: groups.undated)
                    todayReminderGroup("其他日期", entries: groups.otherDates)
                }
            }
        }
        .padding(16)
        .cardBackground()
    }

    @ViewBuilder
    private func todayReminderGroup(_ title: String, entries: [ReminderEntry]) -> some View {
        if !entries.isEmpty {
            Text(title).font(.subheadline.weight(.medium))
            ForEach(entries) { entry in
                let linked = manager.planLinking(entry, on: .now)
                HStack {
                    Button { manager.complete(entry.item) } label: { Image(systemName: "circle") }
                        .buttonStyle(.borderless).disabled(!entry.item.calendar.allowsContentModifications)
                        .accessibilityLabel("完成 \(entry.title)")
                    VStack(alignment: .leading, spacing: 3) {
                        Button(entry.title) { startReminder(entry) }
                            .buttonStyle(.plain).disabled(!canStart)
                        Text(linked.map { "今日计划 · \(calendarDate($0.start, format: "HH:mm"))" }
                             ?? "\(entry.item.calendar.title) · \(entry.dateLabel)")
                            .font(.caption).foregroundStyle(.secondary)
                        if let notes = entry.item.notes, !notes.isEmpty {
                            Text(notes).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    Button {
                        if let linked { editingPlan = linked }
                        else {
                            let slot = PlanningDay(at: .now).reminderSlot(due: entry.due)
                            editingPlan = WorkPlan(title: entry.title, category: manager.selectedCategory,
                                                   start: slot.start, end: slot.end, reminderLink: entry.planLink)
                        }
                    } label: {
                        Image(systemName: linked == nil ? "calendar.badge.plus" : "link")
                    }
                    .buttonStyle(.borderless)
                    .help(linked == nil ? "加入今日规划" : "打开关联计划")
                    .accessibilityLabel("\(linked == nil ? "加入今日规划" : "打开关联计划") \(entry.title)")
                    Button { startReminder(entry) } label: { Image(systemName: "play.circle.fill") }
                        .accessibilityLabel("开始计时 \(entry.title)")
                        .buttonStyle(.borderless).disabled(!canStart)
                    if entry.item.calendar.allowsContentModifications {
                        ScheduleDeleteButton(label: "删除待办 \(entry.title)") { pendingDeletion = .reminder(entry) }
                    }
                }
            }
        }
    }

    private func startReminder(_ entry: ReminderEntry) {
        if let plan = manager.planLinking(entry, on: .now) {
            manager.startPlan(plan)
        } else {
            manager.start(manager.selectedCategory, title: entry.title, preset: manager.selectedPreset)
        }
    }

    private var activityCard: some View {
        let summary = ReviewSummary(period: .day, date: .now, records: manager.log.records)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("实际时间轴").font(.headline)
                Spacer()
                if !summary.records.isEmpty {
                    Text(durationText(summary.total)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if summary.records.isEmpty {
                Text("开始并结束一次计时，活动就会出现在这里。")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(summary.records) { record in
                    ActivityRow(manager: manager, record: record, interval: summary.interval,
                                editingReflection: $editingReflection, edit: { editingRecord = record },
                                delete: { pendingDeletion = .record(record) })
                        .id(record.id)
                }
            }
        }
        .padding(16)
        .cardBackground()
    }
}

private struct CategoryManagerView: View {
    @ObservedObject var manager: TimeManager
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedCategory: ActivityCategory?
    @State private var newName = ""
    @State private var editing: ActivityCategory?
    @State private var editedName = ""
    @State private var error: String?
    @State private var deleting: ActivityCategory?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("管理分类").font(.title3.weight(.semibold))
            Text("停用暂时收起分类。删除在用的分类时，可以把内容转到另一个分类。")
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(manager.allCategories) { category in
                        categoryRow(category)
                        Divider()
                    }
                }
            }
            .frame(height: 300)
            HStack {
                TextField("新分类名称", text: $newName).textFieldStyle(.roundedBorder)
                    .onSubmit(addCategory)
                Button("添加分类", action: addCategory)
                    .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 510)
        .sheet(item: $deleting) { category in
            CategoryDeletionView(manager: manager, category: category)
        }
    }

    private func categoryRow(_ category: ActivityCategory) -> some View {
        let name = manager.categoryName(category)
        let active = manager.isCategoryActive(category)
        return HStack(spacing: 8) {
            CategoryDot(category: category)
            if editing == category {
                TextField("分类名称", text: $editedName)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedCategory, equals: category)
                    .onSubmit { saveName(for: category) }
                Button("取消") {
                    editing = nil
                    error = nil
                }
                Button("保存") { saveName(for: category) }
            } else {
                Text(name).lineLimit(1).help(name)
                if !active {
                    Text("已停用").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("复盘分组", selection: Binding(
                    get: { manager.reviewGroup(for: category) },
                    set: { group in
                        error = nil
                        if !manager.setReviewGroup(group, for: category) { showError() }
                    }
                )) {
                    ForEach(ReviewCategoryGroup.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .frame(width: 102)
                .accessibilityLabel("复盘分组 \(name)")
                .help("调整 \(name) 的复盘分组")
                Button("改名") {
                    error = nil
                    editedName = name
                    editing = category
                }
                .accessibilityLabel("改名 \(name)")
                Button(active ? "停用" : "恢复") {
                    error = nil
                    if !manager.setCategoryActive(category, active: !active) { showError() }
                }
                .accessibilityLabel("\(active ? "停用" : "恢复") \(name)")
                ScheduleDeleteButton(label: "删除分类 \(name)") {
                    let choices = manager.categoryDeletionChoices(for: category)
                    if choices.isEmpty {
                        error = "请先添加或恢复另一个分类，至少保留一个启用的分类。"
                    } else {
                        error = nil
                        deleting = category
                    }
                }
            }
        }
        .padding(.vertical, 7)
        .onChange(of: editing) { _, current in
            if current == category { focusedCategory = category }
        }
    }

    private func addCategory() {
        guard !newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        error = nil
        if manager.addCategory(newName) != nil {
            newName = ""
        } else {
            showError()
        }
    }

    private func saveName(for category: ActivityCategory) {
        error = nil
        if manager.renameCategory(category, to: editedName) {
            editing = nil
        } else {
            showError()
        }
    }

    private func showError() {
        error = manager.problem
        manager.problem = nil
    }
}

private struct CategoryDeletionView: View {
    @ObservedObject var manager: TimeManager
    @Environment(\.dismiss) private var dismiss
    let category: ActivityCategory
    @State private var replacement: ActivityCategory?
    @State private var error: String?

    init(manager: TimeManager, category: ActivityCategory) {
        self.manager = manager
        self.category = category
        let choices = manager.categoryDeletionChoices(for: category)
        let group = manager.reviewGroup(for: category)
        _replacement = State(initialValue: choices.first { manager.reviewGroup(for: $0) == group } ?? choices.first)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("删除「\(manager.categoryName(category))」？").font(.headline)
            if manager.categoryIsInUse(category) {
                Text("现有记录、计划和进行中的计时会转到所选分类。")
                    .foregroundStyle(.secondary)
                LabeledContent("转到分类") {
                    CategoryPicker(manager: manager, choices: manager.categoryDeletionChoices(for: category),
                                   selection: replacement, label: "转到分类") { replacement = $0 }
                }
            } else {
                Text("这个分类会从管理列表和分类选项中移除。")
                    .foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("删除", role: .destructive) {
                    guard let replacement else { return }
                    if manager.deleteCategory(category, movingTo: replacement) {
                        dismiss()
                    } else {
                        error = manager.problem ?? "无法删除该分类。"
                        manager.problem = nil
                    }
                }
                .disabled(replacement == nil)
            }
        }
        .padding(20)
        .frame(width: 370)
    }
}

private struct InTimeWindowBrand: View {
    let theme: InTimeTheme

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 25, height: 25)
                .accessibilityHidden(true)
            Text("InTime")
                .font(.headline)
                .foregroundStyle(theme.palette?.accent ?? .primary)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

struct TaskTitleField: View {
    var label = "工作内容"
    @Binding var title: String
    let history: [String]
    var focusOnAppear = false
    let submit: () -> Void
    @FocusState private var focused: Bool
    @State private var cursor: Int?
    @State private var selectedTitle: String?

    var body: some View {
        let suggestions = focused && title != selectedTitle ? TaskTitle.suggestions(for: title, titles: history) : []
        VStack(alignment: .leading, spacing: 3) {
            TextField(label, text: $title)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onKeyPress(.downArrow) {
                    guard !suggestions.isEmpty else { return .ignored }
                    cursor = min((cursor ?? -1) + 1, suggestions.count - 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    guard let cursor else { return .ignored }
                    self.cursor = cursor > 0 ? cursor - 1 : nil
                    return .handled
                }
                .onKeyPress(.escape) {
                    guard !suggestions.isEmpty else { return .ignored }
                    selectedTitle = title
                    cursor = nil
                    return .handled
                }
                .onKeyPress(.return) {
                    guard let cursor, suggestions.indices.contains(cursor) else { return .ignored }
                    apply(suggestions[cursor])
                    return .handled
                }
                .onSubmit {
                    if let cursor, suggestions.indices.contains(cursor) {
                        apply(suggestions[cursor])
                    } else {
                        submit()
                    }
                }
                .onChange(of: title) { _, value in
                    cursor = nil
                    if selectedTitle != value { selectedTitle = nil }
                }
                .onChange(of: focused) { _, value in
                    if !value { cursor = nil }
                }
                .onAppear {
                    selectedTitle = title
                    if focusOnAppear { focused = true }
                }
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(suggestions.enumerated()), id: \.element) { index, suggestion in
                        Button { apply(suggestion) } label: {
                            Label(suggestion, systemImage: "clock.arrow.circlepath")
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(cursor == index ? Color.accentColor.opacity(0.14) : Color.clear,
                                            in: .rect(cornerRadius: 4))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .accessibilityLabel("使用历史名称 \(suggestion)")
                        .help(suggestion)
                    }
                }
                .font(.callout)
                .padding(3)
                .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 6))
            }
        }
    }

    private func apply(_ suggestion: String) {
        selectedTitle = suggestion
        title = suggestion
        cursor = nil
    }
}

struct CategoryPicker: View {
    @ObservedObject var manager: TimeManager
    let choices: [ActivityCategory]
    var selection: ActivityCategory?
    var label = "分类"
    var allowsCreation = false
    var presentation: Binding<Bool>?
    let select: (ActivityCategory) -> Void
    @State private var showingChoices = false
    private var isPresented: Binding<Bool> { presentation ?? $showingChoices }

    var body: some View {
        let name = selection.map(manager.categoryName) ?? "选择分类"
        Button {
            isPresented.wrappedValue.toggle()
        } label: {
            HStack(spacing: 6) {
                if let selection { CategoryDot(category: selection) }
                Text(name).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .font(.callout)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(name)
        .help("搜索并选择分类 · \(name)")
        .popover(isPresented: isPresented, arrowEdge: .bottom) {
            CategorySearchField(manager: manager, choices: choices, selection: selection,
                                allowsCreation: allowsCreation) { category in
                select(category)
                isPresented.wrappedValue = false
            }
            .padding(8)
            .frame(width: 220)
        }
    }
}

private struct CategorySearchField: View {
    @ObservedObject var manager: TimeManager
    let choices: [ActivityCategory]
    var selection: ActivityCategory?
    var action = "选择"
    var allowsCreation = false
    let select: (ActivityCategory) -> Void

    private enum Field { case search, newName }

    @ScaledMetric(relativeTo: .callout) private var rowHeight = 24.0
    @FocusState private var focused: Field?
    @State private var creating = false
    @State private var newName = ""
    @State private var creationError: String?
    @State private var query = ""
    @State private var highlighted: Int?

    var body: some View {
        if creating {
            creationForm
        } else {
            search
        }
    }

    private var search: some View {
        let isBlank = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let suggestions = CategorySearch.suggestions(for: query, in: choices, name: manager.categoryName)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("搜索分类", text: $query)
                    .labelsHidden().textFieldStyle(.plain).focused($focused, equals: .search)
                    .onKeyPress(.downArrow) {
                        guard !suggestions.isEmpty else { return .ignored }
                        highlighted = min((highlighted ?? -1) + 1, suggestions.count - 1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        guard let highlighted else { return .ignored }
                        self.highlighted = highlighted > 0 ? highlighted - 1 : nil
                        return .handled
                    }
                    .onKeyPress(.return) {
                        guard let category = submittedCategory(suggestions, isBlank: isBlank) else { return .ignored }
                        pick(category)
                        return .handled
                    }
                    .onSubmit {
                        if let category = submittedCategory(suggestions, isBlank: isBlank) { pick(category) }
                    }
                    .submitScope()
                    .onChange(of: query) { _, _ in highlighted = nil }
                if !isBlank {
                    Button { query = ""; focused = .search } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("清除搜索")
                }
            }
            .font(.callout)
            .padding(6)
            .background(.quaternary.opacity(0.65), in: .rect(cornerRadius: 5))
            if !suggestions.isEmpty {
                results(suggestions, isBlank: isBlank)
            } else if !isBlank {
                Text("没有匹配的分类").font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 4)
            }
            if allowsCreation {
                Divider()
                Button {
                    newName = query.trimmingCharacters(in: .whitespacesAndNewlines)
                    creationError = nil
                    creating = true
                } label: {
                    Label("新建分类…", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                        .frame(height: rowHeight)
                        .contentShape(Rectangle())
                }
                .font(.callout)
                .buttonStyle(.plain)
            }
        }
        .onAppear { focused = .search }
    }

    private func results(_ suggestions: [ActivityCategory], isBlank: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(suggestions.enumerated()), id: \.element) { index, category in
                        Button { pick(category) } label: {
                            HStack(spacing: 6) {
                                CategoryDot(category: category)
                                Text(manager.categoryName(category)).lineLimit(1)
                                if !manager.isCategoryActive(category) {
                                    Text("已停用").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                if category == selection {
                                    Image(systemName: "checkmark").font(.caption2.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .accessibilityHidden(true)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                            .frame(height: rowHeight)
                            .background((highlighted ?? (isBlank ? nil : 0)) == index
                                            ? Color.accentColor.opacity(0.14) : Color.clear,
                                        in: .rect(cornerRadius: 4))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .accessibilityLabel("\(action)分类 \(manager.categoryName(category))")
                        .id(category)
                    }
                }
            }
            .scrollIndicators(suggestions.count > 6 ? .visible : .hidden)
            .frame(height: rowHeight * CGFloat(min(suggestions.count, 6)))
            .onChange(of: highlighted) { _, index in
                if let index, suggestions.indices.contains(index) {
                    proxy.scrollTo(suggestions[index])
                }
            }
            .onChange(of: suggestions) { _, updated in
                if let first = updated.first { proxy.scrollTo(first, anchor: .top) }
            }
        }
        .font(.callout)
    }

    private var creationForm: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("新建分类").font(.callout.weight(.semibold))
            TextField("分类名称", text: $newName)
                .textFieldStyle(.roundedBorder)
                .focused($focused, equals: .newName)
                .onKeyPress(.return) {
                    saveNewCategory()
                    return .handled
                }
                .onSubmit(saveNewCategory)
                .submitScope()
                .onChange(of: newName) { _, _ in creationError = nil }
            if let creationError {
                Text(creationError).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("返回") { creating = false }
                Button("创建", action: saveNewCategory)
                    .buttonStyle(.borderedProminent)
                    .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear { focused = .newName }
    }

    private func saveNewCategory() {
        guard !newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let category = manager.addCategory(newName, selectForTimer: false) {
            pick(category)
        } else {
            creationError = manager.problem ?? "无法保存分类。"
            manager.problem = nil
        }
    }

    private func submittedCategory(_ suggestions: [ActivityCategory], isBlank: Bool) -> ActivityCategory? {
        let index = highlighted ?? 0
        guard (!isBlank || highlighted != nil), suggestions.indices.contains(index) else { return nil }
        return suggestions[index]
    }

    private func pick(_ category: ActivityCategory) {
        select(category)
        query = ""
        highlighted = nil
    }
}

private struct FocusCard: View {
    @ObservedObject var manager: TimeManager
    @Binding var title: String
    let manageCategories: () -> Void
    let addRecord: () -> Void
    let writeReflection: (Activity) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.inTimeTheme) private var theme
    @State private var cancellingStart: Date?
    @State private var writingReflectionFor: Date?

    private var idle: Bool { manager.active == nil && manager.focusBreak == nil }
    private var isRest: Bool { manager.focusBreak != nil }
    private var clock: FocusClock? { manager.active?.timer ?? manager.focusBreak?.clock }
    private var target: TimeInterval? {
        manager.focusBreak?.target ?? (idle ? manager.selectedFocusTiming?.target : manager.active?.focusTiming?.target)
    }
    private var paused: Bool { clock != nil && clock?.runningSince == nil }
    private var paper: Color { theme.palette?.surface ?? tone(light: 0xf9f7ef, dark: 0x17231f) }
    private var ink: Color { theme.palette?.text ?? tone(light: 0x172c26, dark: 0xf2f5ef) }
    private var muted: Color { theme.palette?.muted ?? tone(light: 0x4c6258, dark: 0xb3c5ba) }
    private var border: Color { theme.palette?.border ?? tone(light: 0xdddcd2, dark: 0x3a4b43) }
    private var actionColor: Color { theme.palette?.accent ?? tone(light: 0x244f41, dark: 0xa8d7bf) }
    private var actionText: Color { theme.palette?.background ?? tone(light: 0xfffdf5, dark: 0x12271d) }
    private var accent: Color {
        if isRest { return theme.palette?.alert ?? tone(light: 0x9a693a, dark: 0xd1a875) }
        return theme.palette?.accent ?? tone(light: 0x3e7961, dark: 0x8ec9a9)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 36) {
            dial
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Text("专注计时").font(.title2.weight(.semibold))
                    Spacer()
                    if target != nil, !isRest {
                        Text("第 \(manager.roundNumber) / 4 轮").font(.caption.weight(.medium))
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(theme.palette?.background ?? tone(light: 0xeeeee4, dark: 0x24362e), in: Capsule())
                    }
                    Button("管理分类", systemImage: "slider.horizontal.3", action: manageCategories)
                        .buttonStyle(.borderless)
                    Button("补记", systemImage: "plus", action: addRecord).buttonStyle(.borderless)
                }
                if idle {
                    FixedSegments("计时模式", selection: Binding(
                        get: { manager.selectedPreset != nil },
                        set: { manager.selectedPreset = $0 ? .standard : nil }
                    ), values: [true, false]) { $0 ? "番茄倒计时" : "正计时" }
                    HStack(alignment: .top, spacing: 8) {
                        TaskTitleField(title: $title, history: manager.taskTitleHistory, submit: begin)
                        CategoryPicker(manager: manager, choices: manager.categories,
                                       selection: manager.selectedCategory) { manager.selectedCategory = $0 }
                            .frame(maxWidth: 155)
                    }
                    if let preset = manager.selectedPreset {
                        HStack {
                            Text("专注时长（分钟）")
                            FixedSegments("专注时长（分钟）", selection: Binding(
                                get: { preset }, set: { manager.selectedPreset = $0 }
                            ), values: FocusPreset.allCases) { $0.label }
                        }
                        if preset == .custom {
                            HStack(spacing: 10) {
                                TimerDurationField(label: "专注", unit: "分钟", range: FocusTiming.focusRange,
                                                   value: $manager.customFocusMinutes)
                                TimerDurationField(label: "休息", unit: "分钟", range: FocusTiming.breakRange,
                                                   value: $manager.customBreakMinutes)
                            }
                        } else {
                            Text("休息 \(preset.timing.breakMinutes) 分钟").font(.caption).foregroundStyle(muted)
                        }
                    }
                } else if let active = manager.active {
                    HStack(spacing: 8) {
                        CategoryDot(category: active.category)
                        Text(active.title).font(.title3.weight(.medium)).lineLimit(2)
                    }
                    Text(manager.categoryName(active.category)).foregroundStyle(muted)
                    if let linked = manager.linkedPlanTitle(planID: active.planID, cycleItemID: active.cycleItemID) {
                        Label("已关联「\(linked)」", systemImage: "link")
                            .font(.caption).foregroundStyle(muted).lineLimit(1)
                    }
                } else {
                    Text("休息 \(manager.focusBreak?.minutes ?? 0) 分钟").font(.title3.weight(.medium))
                }
                HStack {
                    if idle {
                        primary(manager.selectedPreset == nil ? "开始计时" : "开始专注", icon: "play.fill") { begin() }
                    } else if isRest, clock == nil {
                        primary("开始休息", icon: "play.fill") { manager.startBreak() }
                    } else {
                        primary(paused ? "继续" : "暂停", icon: paused ? "play.fill" : "pause.fill") {
                            manager.togglePause()
                        }
                    }
                    if isRest {
                        Button("跳过休息") { manager.skipBreak() }
                    } else if let active = manager.active {
                        Button("结束并记录") { manager.finish() }
                        if writingReflectionFor != active.start {
                            Button("执行心得", systemImage: "square.and.pencil") {
                                writingReflectionFor = active.start
                            }
                            .buttonStyle(.borderless)
                        }
                        Button("取消计时") { cancellingStart = active.start }
                            .buttonStyle(.borderless)
                    }
                    if manager.active == nil, let id = manager.latestFinishedID,
                       let record = manager.log.records.first(where: { $0.id == id }), record.reflection == nil {
                        Button("写执行心得", systemImage: "square.and.pencil") { writeReflection(record) }
                            .help(record.title)
                    }
                }
                if let active = manager.active, writingReflectionFor == active.start {
                    FocusReflectionEditor(manager: manager, startedAt: active.start) {
                        writingReflectionFor = nil
                    }
                    .id(active.start)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 24).padding(.vertical, 20)
        .foregroundStyle(ink)
        .background(paper, in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(border).allowsHitTesting(false) }
        .alert("取消本次计时？", isPresented: Binding(
            get: { cancellingStart != nil }, set: { if !$0 { cancellingStart = nil } }
        ), presenting: cancellingStart) { start in
            Button("保留计时", role: .cancel) {}
            Button("取消计时", role: .destructive) { manager.cancelFocus(startedAt: start) }
        } message: { _ in
            Text(cancelFocusMessage)
        }
    }

    private var dial: some View {
        FocusDial(display: manager.timerDisplay, clock: clock, target: target,
                  idle: idle, paused: paused, isRest: isRest, accent: accent, muted: muted,
                  track: theme.palette?.border ?? tone(light: 0xdce7da, dark: 0x344b40))
    }

    private func primary(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.callout.weight(.semibold))
                .padding(.horizontal, 16).padding(.vertical, 8)
                .foregroundStyle(actionText)
                .background(actionColor, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain)
    }

    private func tone(light: UInt32, dark: UInt32) -> Color {
        Color(rgb: scheme == .dark ? dark : light)
    }

    private func begin() {
        manager.start(manager.selectedCategory, title: title, preset: manager.selectedPreset)
        if manager.active != nil { title = "" }
    }
}

private struct FocusDial: View {
    @ObservedObject var display: TimerDisplay
    let clock: FocusClock?
    let target: TimeInterval?
    let idle: Bool
    let paused: Bool
    let isRest: Bool
    let accent: Color
    let muted: Color
    let track: Color

    var body: some View {
        let elapsed = clock?.elapsed(at: display.now) ?? 0
        let remaining = target.map { max(0, $0 - elapsed) }
        let progress = target.map { max(0, min(1, 1 - elapsed / $0)) }
            ?? (elapsed.truncatingRemainder(dividingBy: 1500) / 1500)
        let phase = idle ? (target == nil ? "准备计时" : "准备专注")
            : (paused ? "已暂停" : (isRest ? (clock == nil ? "专注完成" : "休息中") : "专注中"))
        return ZStack {
            Circle().stroke(track, lineWidth: 7)
            Circle().trim(from: 0, to: progress).stroke(accent, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 6) {
                Text(phase).font(.caption.weight(.semibold)).foregroundStyle(accent)
                Text(focusTimeText(remaining ?? elapsed, countdown: remaining != nil))
                    .font(.system(size: 39, weight: .semibold, design: .monospaced))
                    .minimumScaleFactor(0.65).lineLimit(1).padding(.horizontal, 15)
                Text(isRest ? "休息倒计时" : (target == nil ? "累计工作时间" : "专注倒计时"))
                    .font(.caption).foregroundStyle(muted)
            }
        }
        .frame(width: 172, height: 172)
        .accessibilityElement(children: .combine)
    }
}

private struct FocusReflectionEditor: View {
    let manager: TimeManager
    let startedAt: Date
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("执行心得").font(.caption.weight(.semibold))
                Spacer()
                Button("完成") {
                    if manager.saveFocusReflection() { close() }
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("完成执行心得")
            }
            NoteTextArea(initialText: manager.focusReflectionText, label: "执行心得内容") { text in
                manager.updateFocusReflectionDraft(text, startedAt: startedAt)
            }
            .frame(height: 90)
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary).allowsHitTesting(false) }
        }
    }
}

private struct NoteTextArea: NSViewRepresentable {
    let initialText: String
    let label: String
    var focusesOnAppear = true
    let onChange: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onChange: onChange)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.font = .systemFont(ofSize: NSFont.systemFontSize)
        textView.textColor = .textColor
        textView.insertionPointColor = .textColor
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.string = initialText
        textView.setAccessibilityLabel(label)
        textView.delegate = context.coordinator
        if focusesOnAppear {
            DispatchQueue.main.async { [weak textView] in
                guard let textView, let window = textView.window else { return }
                window.makeFirstResponder(textView)
                textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
            }
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        // Keep native text and selection stable when the surrounding view refreshes.
        context.coordinator.onChange = onChange
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var onChange: (String) -> Void

        init(onChange: @escaping (String) -> Void) {
            self.onChange = onChange
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView, !textView.hasMarkedText() else { return }
            onChange(textView.string)
        }
    }
}

private struct ActivityRow: View {
    @ObservedObject var manager: TimeManager
    let record: Activity
    let interval: DateInterval
    @Binding var editingReflection: UUID?
    var creditedDuration: TimeInterval? = nil
    var showsUnplanned = false
    let edit: () -> Void
    let delete: () -> Void
    var inCategoryDetail = false
    var collapsesReflection = false
    var openLinkedPlan: (() -> Void)?
    @State private var draft = ""
    @State private var showingReflection = false
    @State private var showingPlanLink = false
    @FocusState private var reflectionFocused: Bool

    private var isEditing: Bool { editingReflection == record.id }

    var body: some View {
        let startDate = max(record.start, interval.start)
        let endDate = min(record.end, interval.end)
        let start = calendarDate(startDate, format: "HH:mm")
        let endFormat = inCategoryDetail && !localCalendar.isDate(startDate, inSameDayAs: endDate) ? "M/d HH:mm" : "HH:mm"
        let end = calendarDate(endDate, format: endFormat)
        let linked = manager.linkedPlanTitle(planID: record.planID, cycleItemID: record.cycleItemID)
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                CategoryDot(category: record.category)
                Text("\(start)–\(end)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.title)
                    Text((inCategoryDetail ? "实际" : manager.categoryName(record.category)) + (showsUnplanned ? " · 未关联计划" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(durationText(creditedDuration ?? record.duration(in: interval)))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if let openLinkedPlan {
                    Button(action: openLinkedPlan) { Image(systemName: "calendar") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("查看关联规划 \(record.title)")
                        .help("查看关联规划")
                }
                Button {
                    showingPlanLink = true
                } label: {
                    Image(systemName: linked == nil ? "link.badge.plus" : "link")
                }
                .buttonStyle(.borderless)
                .help(linked.map { "已关联到「\($0)」" } ?? "关联计划")
                .accessibilityLabel("\(linked == nil ? "关联计划" : "更改关联计划") \(record.title)")
                Button(action: edit) { Image(systemName: "pencil") }
                    .buttonStyle(.borderless).accessibilityLabel("编辑记录 \(record.title)")
                ScheduleDeleteButton(label: "删除执行记录 \(record.title)", delete: delete)
            }
            Group {
                if isEditing { reflectionEditor }
                else if let reflection = record.reflection {
                    if collapsesReflection {
                        DisclosureGroup("执行心得", isExpanded: $showingReflection) {
                            reflectionCard(reflection)
                        }
                        .font(.callout)
                    } else {
                        reflectionCard(reflection)
                    }
                }
                else {
                    Button("写心得", systemImage: "square.and.pencil") { editingReflection = record.id }
                        .font(.caption).buttonStyle(.borderless)
                        .accessibilityLabel("写心得 \(record.title)")
                }
            }
            .padding(.leading, 16)
        }
        .sheet(isPresented: $showingPlanLink) {
            ActivityPlanLinkForm(manager: manager, record: record)
        }
        .onChange(of: isEditing, initial: true) { _, editing in
            if editing { draft = record.reflection ?? "" }
        }
    }

    private var reflectionEditor: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("执行心得").font(.caption.weight(.semibold))
            TextEditor(text: $draft)
                .font(.callout).frame(height: 85)
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary).allowsHitTesting(false) }
                .focused($reflectionFocused)
                .accessibilityLabel("执行心得 \(record.title)")
                .onAppear { reflectionFocused = true }
            HStack {
                Spacer()
                Button("取消") { editingReflection = nil }
                Button("保存心得") {
                    if manager.saveReflection(draft, for: record.id) { editingReflection = nil }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func reflectionCard(_ note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if !collapsesReflection { Text("执行心得").font(.caption.weight(.semibold)) }
                Spacer()
                Button { editingReflection = record.id } label: { Image(systemName: "pencil") }
                    .buttonStyle(.borderless).accessibilityLabel("编辑心得 \(record.title)")
            }
            Text(note).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.42), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct CategoryDot: View {
    let category: ActivityCategory

    var body: some View {
        Circle().fill(Color(nsColor: colorForCategory(category))).frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}

private struct ActivityPlanLinkForm: View {
    @ObservedObject var manager: TimeManager
    @Environment(\.dismiss) private var dismiss
    let record: Activity
    @State private var query = ""
    @State private var selection: UUID?
    @State private var error: String?

    init(manager: TimeManager, record: Activity) {
        self.manager = manager
        self.record = record
        _selection = State(initialValue: record.planID)
    }

    private var currentPlanID: UUID? {
        manager.log.records.first(where: { $0.id == record.id })?.planID
    }

    private var hasLink: Bool {
        guard let record = manager.log.records.first(where: { $0.id == record.id }) else { return false }
        return record.planID != nil || record.cycleItemID != nil
    }

    private var candidates: [WorkPlan] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return manager.plans.filter { plan in
            search.isEmpty || plan.title.localizedStandardContains(search) ||
                manager.categoryName(plan.category).localizedStandardContains(search)
        }.sorted { first, second in
            let firstMatch = first.title.localizedCaseInsensitiveCompare(record.title) == .orderedSame
            let secondMatch = second.title.localizedCaseInsensitiveCompare(record.title) == .orderedSame
            if firstMatch != secondMatch { return firstMatch }
            let firstDistance = distance(to: first)
            let secondDistance = distance(to: second)
            if firstDistance != secondDistance { return firstDistance < secondDistance }
            return first.start > second.start
        }
    }

    var body: some View {
        let plans = candidates
        VStack(alignment: .leading, spacing: 12) {
            Text("关联计划").font(.title3.weight(.semibold))
            Text(record.title).font(.headline)
            Text("\(calendarDate(record.start, format: "yyyy-MM-dd HH:mm")) · \(durationText(record.elapsed))")
                .foregroundStyle(.secondary)
            TextField("搜索计划名称或分类", text: $query).textFieldStyle(.roundedBorder)
            if plans.isEmpty {
                Text(manager.plans.isEmpty ? "还没有已保存的计划。" : "没有符合搜索条件的计划。")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 210, alignment: .center)
            } else {
                List(plans, selection: $selection) { plan in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(plan.title).font(.callout.weight(.medium))
                            if plan.id == currentPlanID {
                                Text("已关联").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text("\(calendarDate(plan.start, format: "yyyy-MM-dd HH:mm")) · \(manager.categoryName(plan.category))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                    .tag(plan.id)
                }
                .frame(height: 245)
                .accessibilityLabel("可关联的计划")
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack {
                if hasLink {
                    Button("解除关联") { save(nil) }
                }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(hasLink ? "更改关联" : "关联") {
                    if let selection { save(selection) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(selection == currentPlanID || !plans.contains(where: { $0.id == selection }))
            }
        }
        .padding(20)
        .frame(width: 490)
    }

    private func distance(to plan: WorkPlan) -> TimeInterval {
        max(plan.start.timeIntervalSince(record.end), record.start.timeIntervalSince(plan.end), 0)
    }

    private func save(_ planID: UUID?) {
        if manager.setRecordPlan(record.id, planID: planID) {
            dismiss()
        } else {
            error = manager.problem
            manager.problem = nil
        }
    }
}

private struct ReviewView: View {
    private enum Section: String, Identifiable {
        case overview = "概览"
        case distribution = "按类别分布"
        case trend = "每日分类趋势"
        case plan = "同期计划"
        case summary = "总结"
        case comparison = "计划与实际"
        case timeline = "时间轴"

        var id: Self { self }
    }

    private enum CategoryScope: String, CaseIterable, Identifiable {
        case all = "全部"
        case work = "工作"
        case rest = "休息"
        case custom = "自定义"

        var id: Self { self }
    }

    @ObservedObject var manager: TimeManager
    let edit: (Activity) -> Void
    let editPlan: (WorkPlan) -> Void
    let delete: (Activity) -> Void
    @AppStorage("reviewCategorySelection") private var categorySelection = Data()
    @AppStorage("reviewCategoryScope") private var storedCategoryScope = ""
    @State private var period = ReviewPeriod.day
    @State private var date = Date.now
    @AppStorage("reviewOnlyWithNotes") private var notesOnly = false
    @State private var trendSelection: TrendSelection?
    @State private var categoryDetail: CategoryReviewSelection?
    @State private var showingCategories = false
    @State private var editingReflection: UUID?
    @State private var hoveredSection: Section?
    @State private var highlightedRecord: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var customCategories: Set<ActivityCategory>? {
        guard !categorySelection.isEmpty,
              let selection = try? JSONDecoder().decode([ActivityCategory].self, from: categorySelection) else { return nil }
        return Set(selection.map { manager.currentCategory($0) })
    }

    private var categoryScope: CategoryScope {
        CategoryScope(rawValue: storedCategoryScope) ?? (customCategories == nil ? .all : .custom)
    }

    private var includedCategories: Set<ActivityCategory>? {
        switch categoryScope {
        case .all: return nil
        case .work: return manager.reviewCategories(in: .work)
        case .rest: return manager.reviewCategories(in: .rest)
        case .custom: return customCategories
        }
    }

    private var filter: ReviewFilter { ReviewFilter(categories: includedCategories, notesOnly: notesOnly) }

    var body: some View {
        let records = manager.log.records
        let summary = ReviewSummary(period: period, date: date, records: records, filter: filter)
        let detail = trendSelection.map {
            ReviewSummary(period: .day, date: $0.date, records: records, filter: detailFilter)
        } ?? summary
        let plans = detail.comparisons(with: manager.plans)
        let unplanned = detail.unplannedRecords(in: manager.plans)
        let singleDay = period == .day || trendSelection != nil
        let cycle = PlanCycle(period)
        let cycleItems = manager.cyclePlanItems(for: cycle, date: date)
            .filter { includedCategories?.contains($0.category) ?? true }
        let categoryItems = reviewItems(summary, for: period)
        let hasDistribution = !categoryItems.entries.isEmpty
        let hasTrend = period != .day
        let hasCycle = !cycleItems.isEmpty
        let hasComparison = !plans.isEmpty || !unplanned.isEmpty
        let hasTimeline = categoryDetail != nil || !detail.records.isEmpty
        let sections: [Section?] = [.overview, hasDistribution ? .distribution : nil, hasTrend ? .trend : nil,
                                    hasCycle ? .plan : nil, .summary, hasComparison ? .comparison : nil,
                                    hasTimeline ? .timeline : nil]

        ScrollViewReader { proxy in
            HStack(alignment: .top, spacing: 0) {
                reviewNavigation(sections.compactMap { $0 }) { jump(to: $0, with: proxy) }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 14) {
                            toolbar
                            categoryFilter
                        }
                        .id(Section.overview)
                        if hasDistribution {
                            distribution(categoryItems) { category in
                                trendSelection = nil
                                showCategory(category, day: nil, proxy: proxy)
                            }
                            .id(Section.distribution)
                        }
                        if hasTrend {
                            trend(summary) { selection in
                                trendSelection = selection
                                if let selection, let category = selection.category {
                                    showCategory(category, day: selection.date, proxy: proxy)
                                } else {
                                    categoryDetail = nil
                                }
                            }
                            .id(Section.trend)
                        }
                        if hasCycle {
                            CyclePlanCard(manager: manager, cycle: cycle, date: date, items: cycleItems,
                                          actuals: summary.cycleDurations(with: manager.plans))
                                .id(Section.plan)
                        }
                        PeriodSummaryCard(manager: manager, period: period, date: date)
                            .id(Section.summary)
                        if hasComparison {
                            planComparison(plans, unplanned: unplanned, detail: detail, singleDay: singleDay) { record in
                                if categoryDetail == nil, detail.records.contains(where: { $0.id == record.id }) {
                                    highlightedRecord = record.id
                                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                                        proxy.scrollTo(record.id, anchor: .center)
                                    }
                                } else {
                                    edit(record)
                                }
                            }
                            .id(Section.comparison)
                        }
                        if let categoryDetail {
                            let items = categoryDetail.day == nil ? categoryItems :
                                reviewItems(ReviewSummary(period: .day, date: categoryDetail.day ?? date,
                                                          records: records, filter: filter), for: .day)
                            CategoryReviewCard(manager: manager, context: items, category: categoryDetail.category,
                                               period: categoryDetail.day == nil ? period : .day,
                                               notesOnly: notesOnly, edit: edit, editPlan: editPlan, delete: delete,
                                               back: {
                                                   self.categoryDetail = nil
                                                   trendSelection = nil
                                                   jump(to: .distribution, with: proxy)
                                               }, wholePeriod: categoryDetail.day == nil ? nil : {
                                                   trendSelection = nil
                                                   showCategory(categoryDetail.category, day: nil, proxy: proxy)
                                               })
                                .id(Section.timeline)
                        } else if hasTimeline {
                            timeline(detail, unplanned: Set(unplanned.map(\.id)), singleDay: singleDay)
                                .id(Section.timeline)
                        } else {
                            Text(emptyMessage).font(.headline).padding(18).cardBackground()
                        }
                    }
                    .frame(maxWidth: 1050)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                }
                .onChange(of: categoryDetail) { _, selection in
                    if selection != nil { jump(to: .timeline, with: proxy) }
                }
            }
        }
        .onChange(of: period) { _, _ in clearDetail() }
        .onChange(of: date) { _, _ in clearDetail() }
        .onChange(of: includedCategories) { _, allowed in
            if let categoryDetail, allowed?.contains(categoryDetail.category) == false { clearDetail() }
        }
        .onChange(of: categoryScope) { _, _ in
            if let selection = trendSelection {
                trendSelection = TrendSelection(date: selection.date, category: nil)
            }
        }
        .onChange(of: summary.categories.map(\.category)) { _, categories in
            if let selection = trendSelection, let category = selection.category,
               !categories.contains(category) {
                trendSelection = TrendSelection(date: selection.date, category: nil)
            }
        }
    }

    private func reviewItems(_ summary: ReviewSummary, for period: ReviewPeriod) -> ReviewCategoryItems {
        ReviewCategoryItems(summary: summary, period: period, plans: manager.plans,
                            cyclePlans: manager.log.cyclePlans ?? [:], filter: filter)
    }

    private func showCategory(_ category: ActivityCategory, day: Date?, proxy: ScrollViewProxy) {
        let selection = CategoryReviewSelection(category: category, day: day)
        if categoryDetail == selection { jump(to: .timeline, with: proxy) }
        else { categoryDetail = selection }
    }

    private func clearDetail() {
        categoryDetail = nil
        trendSelection = nil
    }

    private func jump(to section: Section, with proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
            proxy.scrollTo(section, anchor: .top)
        }
    }

    private func reviewNavigation(_ sections: [Section], jump: @escaping (Section) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(sections) { section in
                Button {
                    jump(section)
                } label: {
                    Text(navigationTitle(section))
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(hoveredSection == section ? Color.accentColor.opacity(0.11) : .clear,
                                    in: .rect(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("跳转到该章节")
                .onHover { hoveredSection = $0 ? section : nil }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 12)
        .frame(width: 131, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("复盘章节")
    }

    private func navigationTitle(_ section: Section) -> String {
        switch section {
        case .plan: return PlanCycle(period).title
        case .summary: return period.summaryTitle
        case .timeline: return categoryDetail == nil ? section.rawValue : "分类明细"
        default: return section.rawValue
        }
    }

    private var detailFilter: ReviewFilter {
        let categories = includedCategories
        if let category = trendSelection?.category, categories?.contains(category) ?? true {
            return ReviewFilter(categories: [category], notesOnly: notesOnly)
        }
        return ReviewFilter(categories: categories, notesOnly: notesOnly)
    }

    private var emptyMessage: String {
        if includedCategories?.isEmpty == true, categoryScope == .work || categoryScope == .rest {
            return "「\(categoryScope.rawValue)」还没有分类，可在「今日 → 管理分类」里设置。"
        }
        return "当前范围内没有符合条件的计时记录"
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                periodControls
                Spacer(minLength: 6)
                exportControls
            }
            VStack(alignment: .leading, spacing: 10) {
                periodControls
                exportControls
            }
        }
    }

    private var periodControls: some View {
        HStack(spacing: 12) {
            FixedSegments("复盘周期", selection: $period, values: ReviewPeriod.allCases) { $0.rawValue }
                .frame(width: 132)
            Button { move(-1) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("上一周期")
            Text(period.label(at: date)).monospacedDigit().font(.headline)
            Button { move(1) } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("下一周期")
                .disabled(period.interval(at: date).end > Date.now)
            Button("本期") {
                date = .now
                trendSelection = nil
            }
        }
        .fixedSize()
    }

    private var exportControls: some View {
        HStack {
            if filter.isActive || trendSelection != nil {
                Button("导出当前视图", systemImage: "square.and.arrow.up") {
                    manager.exportSelection(trendSelection == nil ? period : .day,
                                            date: trendSelection?.date ?? date, filter: detailFilter)
                }
                .buttonStyle(.borderedProminent)
                Menu {
                    Button("导出完整复盘") { manager.export(period, date: date, open: true) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuIndicator(.hidden)
                .accessibilityLabel("更多导出选项")
            } else {
                Button("生成并打开复盘", systemImage: "square.and.pencil") {
                    manager.export(period, date: date, open: true)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .fixedSize()
    }

    private var categoryFilter: some View {
        HStack(spacing: 12) {
            FixedSegments("复盘分类范围", selection: Binding(
                get: { categoryScope }, set: { storedCategoryScope = $0.rawValue }
            ), values: CategoryScope.allCases) { $0.rawValue }
                .frame(width: 242)
            if categoryScope == .custom {
                customCategoryPicker
            }
            Toggle("仅看有心得", isOn: $notesOnly)
                .toggleStyle(.checkbox)
                .fixedSize()
            if let included = includedCategories, !included.isEmpty {
                let names = included.map(manager.categoryName).sorted().joined(separator: "、")
                Text(names)
                    .font(.caption).lineLimit(1).foregroundStyle(.secondary)
                    .help(names)
            }
            Spacer(minLength: 0)
        }
    }

    private var customCategoryPicker: some View {
        Button(customCategories.map { "已选 \($0.count) 个分类" } ?? "选择分类",
               systemImage: "line.3.horizontal.decrease.circle") { showingCategories.toggle() }
            .accessibilityLabel("筛选复盘分类")
            .accessibilityValue(customCategories.map { "已选 \($0.count) 个分类" } ?? "全部分类")
            .popover(isPresented: $showingCategories, arrowEdge: .bottom) {
                let selected = customCategories ?? []
                VStack(alignment: .leading, spacing: 11) {
                    HStack {
                        Text("筛选分类").font(.headline)
                        Spacer()
                        Button("全部") { categorySelection = Data() }.buttonStyle(.borderless)
                        Button("清空") { storeCategories([]) }.buttonStyle(.borderless)
                    }
                    if customCategories == nil {
                        Text("当前显示全部分类").font(.caption).foregroundStyle(.secondary)
                    } else if !selected.isEmpty {
                        selectedCategoryChips(selected)
                    }
                    CategorySearchField(manager: manager, choices: manager.allCategories.filter { !selected.contains($0) },
                                        action: "添加") { category in
                        storeCategories(selected.union([category]))
                    }
                    HStack {
                        Spacer()
                        Button("完成") { showingCategories = false }
                    }
                }
                .padding(15).frame(width: 330)
            }
    }

    private func selectedCategoryChips(_ selection: Set<ActivityCategory>) -> some View {
        let ordered = manager.allCategories.filter { selection.contains($0) }
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
        return ScrollView {
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(ordered) { category in
                    let name = manager.categoryName(category)
                    Button { storeCategories(selection.subtracting([category])) } label: {
                        HStack(spacing: 5) {
                            CategoryDot(category: category)
                            Text(name).lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "xmark").font(.caption2)
                        }
                        .font(.caption)
                        .padding(.horizontal, 6).frame(height: 23)
                        .background(.quaternary, in: Capsule())
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("移除分类 \(name)").help("移除 \(name)")
                }
            }
        }
        .frame(height: CGFloat(min(3, (ordered.count + 2) / 3)) * 27)
    }

    private func storeCategories(_ categories: Set<ActivityCategory>) {
        if categories == Set(manager.allCategories) {
            categorySelection = Data()
        } else if let encoded = try? JSONEncoder().encode(categories.sorted { $0.rawValue < $1.rawValue }) {
            categorySelection = encoded
        }
    }

    private func planComparison(_ plans: [ReviewPlanComparison], unplanned: [Activity],
                                detail: ReviewSummary, singleDay: Bool,
                                openRecord: @escaping (Activity) -> Void) -> some View {
        let scale = max(plans.map { max($0.planned, $0.actual) }.max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: 12) {
            Text("计划与实际").font(.headline)
            ForEach(plans) { item in
                if item.id != plans.first?.id { Divider() }
                DisclosureGroup {
                    comparisonDetails(item, singleDay: singleDay, openRecord: openRecord)
                } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 7) {
                            CategoryDot(category: item.plan.category)
                            Text(item.plan.title).font(.subheadline.weight(.semibold)).lineLimit(1).help(item.plan.title)
                            Spacer(minLength: 4)
                            if !notesOnly {
                                Text(item.difference).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize()
                            }
                        }
                        let color = Color(nsColor: colorForCategory(item.plan.category))
                        comparisonBar("计划", duration: item.planned, scale: scale, color: .secondary.opacity(0.52))
                        comparisonBar(notesOnly ? "有心得" : "实际", duration: item.actual, scale: scale, color: color)
                    }
                }
            }
            if !unplanned.isEmpty {
                if !plans.isEmpty { Divider() }
                let total = unplanned.reduce(0) { $0 + detail.duration(for: $1) }
                DisclosureGroup {
                    ForEach(unplanned) { record in
                        let start = max(record.start, detail.interval.start)
                        let time = calendarDate(start, format: singleDay ? "HH:mm" : "M-d HH:mm")
                        comparisonRecordLink(record, title: "\(time) · \(record.title)",
                                             seconds: detail.duration(for: record), open: openRecord)
                    }
                    .padding(.top, 5)
                } label: {
                    Text("未关联计划 · \(unplanned.count) 段 · \(durationText(total))")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .padding(16).cardBackground()
    }

    private func comparisonBar(_ label: String, duration: TimeInterval,
                               scale: TimeInterval, color: Color) -> some View {
        HStack(spacing: 9) {
            Text(label).foregroundStyle(.secondary).frame(width: 42, alignment: .leading)
            GeometryReader { geometry in
                Capsule().fill(.quaternary)
                Capsule().fill(color)
                    .frame(width: geometry.size.width * duration / scale)
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            Text(durationText(duration)).fontWeight(.medium).monospacedDigit()
                .frame(width: 108, alignment: .trailing)
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }

    private func comparisonDetails(_ item: ReviewPlanComparison, singleDay: Bool,
                                   openRecord: @escaping (Activity) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(item.plans) { block in
                VStack(alignment: .leading, spacing: 6) {
                    let time = item.timeLabel(for: block, includeDate: !singleDay)
                    Button {
                        editPlan(block)
                    } label: {
                        Label("查看规划 · \(time)", systemImage: "arrow.up.right")
                    }
                    .font(.caption.monospacedDigit())
                    .buttonStyle(.borderless)
                    .help("打开原规划")
                    if let notes = block.notes {
                        Text("计划备注").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        Text(notes).font(.callout).textSelection(.enabled)
                    }
                    PlanComparisonNote(plan: block) { manager.savePlanComparison($0, for: block.id) }
                }
            }
            if !item.linked.isEmpty {
                Divider()
                Text("关联计时").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(item.linked) { entry in
                    let time = entry.timeLabel(for: item.plan, includeDate: !singleDay)
                    let title = entry.record.title == item.plan.title ? "" : " · \(entry.record.title)"
                    comparisonRecordLink(entry.record, title: "\(entry.timing.rawValue) · \(time)\(title)",
                                         seconds: entry.span.seconds, open: openRecord)
                }
            }
            if !item.other.isEmpty {
                Divider()
                Text("时段内的其他活动").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(item.other) { entry in
                    comparisonRecordLink(entry.record, title: entry.record.title,
                                         seconds: entry.seconds, open: openRecord)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 6))
        .padding(.vertical, 4)
    }

    private func comparisonRecordLink(_ record: Activity, title: String, seconds: TimeInterval,
                                      open: @escaping (Activity) -> Void) -> some View {
        Button {
            open(record)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "arrow.up.right")
                Text(title).multilineTextAlignment(.leading)
                Spacer(minLength: 6)
                Text(durationText(seconds)).monospacedDigit().foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .font(.callout)
        .buttonStyle(.borderless)
        .help("跳到计时记录")
    }

    private func timeline(_ detail: ReviewSummary, unplanned: Set<UUID>, singleDay: Bool) -> some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            Text("时间轴").font(.headline)
            ForEach(detail.records) { record in
                VStack(alignment: .leading, spacing: 8) {
                    if !singleDay {
                        Text(calendarDate(max(record.start, detail.interval.start), format: "M 月 d 日"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ActivityRow(manager: manager, record: record, interval: detail.interval,
                                editingReflection: $editingReflection, creditedDuration: detail.duration(for: record),
                                showsUnplanned: unplanned.contains(record.id), edit: { edit(record) },
                                delete: { delete(record) })
                }
                .background {
                    if highlightedRecord == record.id {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.accentColor.opacity(0.1))
                            .padding(-6)
                    }
                }
                .id(record.id)
            }
        }
        .padding(16).cardBackground()
    }

    private func move(_ direction: Int) {
        let origin = period.interval(at: date).start
        date = localCalendar.date(byAdding: period.component, value: direction, to: origin) ?? date
    }

    private func distribution(_ items: ReviewCategoryItems, select: @escaping (ActivityCategory) -> Void) -> some View {
        let summary = items.summary
        let tracked = Set(summary.categories.map(\.category))
        let extra = Set(items.entries.map(\.category)).subtracting(tracked).sorted {
            manager.categoryName($0).localizedStandardCompare(manager.categoryName($1)) == .orderedAscending
        }
        let rows = summary.categories + extra.map { CategoryDuration(category: $0, seconds: 0) }
        let counts = Dictionary(grouping: summary.records, by: \.category).mapValues { $0.count }
        return VStack(alignment: .leading, spacing: 13) {
            Text("按类别分布").font(.headline)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(durationText(summary.total)).font(.system(size: 28, weight: .semibold))
                Text("\(summary.records.count) 段记录").foregroundStyle(.secondary)
            }
            if includedCategories == nil, summary.total > 0 {
                ReviewGroupChart(groups: summary.groupDurations(groupFor: manager.reviewGroup), total: summary.total)
                Divider()
            }
            ForEach(rows) { row in
                Button { select(row.category) } label: {
                    HStack(spacing: 10) {
                        CategoryDot(category: row.category)
                        Text(manager.categoryName(row.category)).lineLimit(1)
                            .frame(width: 76, alignment: .leading)
                        GeometryReader { geometry in
                            Capsule().fill(.quaternary)
                            Capsule().fill(Color(nsColor: colorForCategory(row.category)))
                                .frame(width: geometry.size.width * row.seconds / max(summary.total, 1))
                        }
                        .frame(height: 9)
                        Text("\(counts[row.category, default: 0]) 段")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 39, alignment: .trailing)
                        Text(durationText(row.seconds)).monospacedDigit()
                            .frame(width: 118, alignment: .trailing)
                        Text(summary.total > 0 ? "\(Int((row.seconds / summary.total * 100).rounded()))%" : "—")
                            .monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("查看本\(period.rawValue)\(manager.categoryName(row.category))事项")
                .accessibilityLabel("\(manager.categoryName(row.category))，\(durationText(row.seconds))，查看分类明细")
            }
        }
        .padding(16).cardBackground()
    }

    private func trend(_ summary: ReviewSummary, select: @escaping (TrendSelection?) -> Void) -> some View {
        let days = summary.days
        let selected = days.first { $0.date == trendSelection?.date }
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("每日分类趋势").font(.headline)
                if let category = trendSelection?.category {
                    Label(manager.categoryName(category), systemImage: "square.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color(nsColor: colorForCategory(category)))
                        .accessibilityLabel("对比类别：\(manager.categoryName(category))")
                }
                Spacer()
                Menu("选日期") {
                    ForEach(days) { day in
                        Button(calendarDate(day.date, format: "M 月 d 日 EEEE")) {
                            select(TrendSelection(date: day.date, category: nil))
                        }
                    }
                }
                if trendSelection != nil {
                    Button("查看整个周期") { select(nil) }
                }
            }
            ReviewTrendChart(days: days, categoryName: manager.categoryName,
                             selection: Binding(get: { trendSelection }, set: select))
            if let selected {
                HStack {
                    Text("\(calendarDate(selected.date, format: "M 月 d 日 EEEE")) · \(selected.total > 0 ? durationText(selected.total) : "暂无计时")")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    if trendSelection?.category != nil {
                        Button("查看当天所有所选类别") {
                            select(TrendSelection(date: selected.date, category: nil))
                        }
                        .buttonStyle(.borderless)
                    }
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(selected.categories) { item in
                            Button {
                                select(TrendSelection(date: selected.date, category: item.category))
                            } label: {
                                HStack(spacing: 5) {
                                    CategoryDot(category: item.category)
                                    Text("\(manager.categoryName(item.category)) \(durationText(item.seconds))")
                                }
                            }
                            .font(.caption)
                            .tint(trendSelection?.category == item.category ? .accentColor : nil)
                        }
                    }
                }
            } else {
                Text("点色块查看当天的分类明细，并比较该类别在各天的时长。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16).cardBackground()
    }
}

private struct CategoryReviewSelection: Equatable {
    let category: ActivityCategory
    let day: Date?
}

private struct CategoryReviewCard: View {
    private enum Order: String, CaseIterable, Identifiable {
        case date = "按日期"
        case task = "按事项合并"

        var id: Self { self }
    }

    private enum Contents: String, CaseIterable, Identifiable {
        case all = "全部事项"
        case actual = "实际"
        case planned = "规划"

        var id: Self { self }

        func includes(_ entry: ReviewCategoryItems.Entry) -> Bool {
            switch self {
            case .all: return true
            case .actual: return entry.actual != nil
            case .planned: return entry.actual == nil
            }
        }
    }

    @ObservedObject var manager: TimeManager
    let context: ReviewCategoryItems
    let category: ActivityCategory
    let period: ReviewPeriod
    let notesOnly: Bool
    let edit: (Activity) -> Void
    let editPlan: (WorkPlan) -> Void
    let delete: (Activity) -> Void
    let back: () -> Void
    let wholePeriod: (() -> Void)?
    @State private var order = Order.date
    @State private var contents = Contents.all
    @State private var editingReflection: UUID?

    var body: some View {
        let items = context.entries.filter { $0.category == category }
        let visible = items.filter(contents.includes)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label(manager.categoryName(category), systemImage: "circle.fill")
                    .font(.headline)
                    .foregroundStyle(Color(nsColor: colorForCategory(category)))
                    .accessibilityLabel("分类明细 \(manager.categoryName(category))")
                Spacer()
                Button("返回类别", systemImage: "chevron.backward", action: back)
                    .buttonStyle(.borderless)
            }
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(period.label(at: context.summary.interval.start))
                    Spacer()
                    periodTotals(items)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(period.label(at: context.summary.interval.start))
                    periodTotals(items)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Picker("显示内容", selection: $contents) {
                    ForEach(Contents.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().fixedSize()
                Picker("排列方式", selection: $order) {
                    ForEach(Order.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().fixedSize()
                Spacer(minLength: 0)
                if let wholePeriod {
                    Button("查看整个周期", action: wholePeriod).buttonStyle(.borderless)
                }
            }
            if notesOnly {
                Text("仅看有心得").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            if visible.isEmpty {
                Text("这个范围暂无\(contents == .all ? "事项" : contents.rawValue + "记录")。")
                    .font(.callout).foregroundStyle(.secondary)
            } else if order == .date {
                dateList(visible)
            } else {
                taskList(visible)
            }
        }
        .padding(16)
        .cardBackground()
    }

    private func periodTotals(_ items: [ReviewCategoryItems.Entry]) -> some View {
        let count = items.compactMap(\.actual).count
        let actual = context.summary.categories.first { $0.category == category }?.seconds ?? 0
        return Text("实际 \(durationText(actual)) · \(count) 段记录 · \(items.count - count) 项规划")
            .monospacedDigit()
    }

    private func dateList(_ items: [ReviewCategoryItems.Entry]) -> some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(context.days(for: items)) { day in
                VStack(alignment: .leading, spacing: 9) {
                    Text(day.date.map { calendarDate($0, format: "M 月 d 日 EEEE") } ?? "周期规划")
                        .font(.subheadline.weight(.semibold))
                    ForEach(day.entries) { entry in
                        entryRow(entry)
                    }
                }
            }
        }
    }

    private func taskList(_ items: [ReviewCategoryItems.Entry]) -> some View {
        LazyVStack(alignment: .leading, spacing: 9) {
            ForEach(context.tasks(for: items)) { task in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(context.days(for: task.entries)) { day in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(day.date.map { calendarDate($0, format: "M 月 d 日 EEEE") } ?? "周期规划")
                                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                ForEach(day.entries) { entry in entryRow(entry) }
                            }
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(task.title).font(.subheadline.weight(.semibold))
                        Text(taskTotals(task.entries)).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                }
                Divider()
            }
        }
    }

    private func taskTotals(_ entries: [ReviewCategoryItems.Entry]) -> String {
        let records = entries.compactMap(\.actual)
        let actual = records.reduce(0.0) { $0 + context.summary.duration(for: $1) }
        let planned = context.plannedDuration(for: entries)
        var parts: [String] = []
        if records.count < entries.count {
            let count = entries.count - records.count
            parts.append(planned > 0 ? "规划 \(durationText(planned)) · \(count) 项" : "规划 \(count) 项")
        }
        if !records.isEmpty { parts.append("实际 \(durationText(actual)) · \(records.count) 段") }
        return parts.joined(separator: "  /  ")
    }

    @ViewBuilder
    private func entryRow(_ entry: ReviewCategoryItems.Entry) -> some View {
        switch entry {
        case .actual(let record):
            ActivityRow(manager: manager, record: record, interval: context.summary.interval,
                        editingReflection: $editingReflection, creditedDuration: context.summary.duration(for: record),
                        showsUnplanned: manager.linkedPlanTitle(planID: record.planID, cycleItemID: record.cycleItemID) == nil,
                        edit: { edit(record) }, delete: { delete(record) }, inCategoryDetail: true,
                        collapsesReflection: order == .date, openLinkedPlan: context.linkedPlan(for: record).map { plan in { editPlan(plan) } })
                .padding(.vertical, 3)
        case .planned(let plan):
            let interval = context.summary.interval
            let start = max(interval.start, plan.start)
            let end = min(interval.end, plan.end)
            let endFormat = localCalendar.isDate(start, inSameDayAs: end) ? "HH:mm" : "M/d HH:mm"
            let time = "\(calendarDate(start, format: "HH:mm"))–\(calendarDate(end, format: endFormat))"
            planRow(title: plan.title, time: time, detail: durationText(end.timeIntervalSince(start)),
                    notes: plan.notes, comparisonNote: plan.comparisonNote,
                    linked: context.hasLinkedRecord(for: plan), open: { editPlan(plan) })
        case .cycle(let item, let period, let date):
            planRow(title: item.title, time: PlanCycle(period).title,
                    detail: period == .day ? "本期无时段" : period.label(at: date),
                    notes: item.notes, comparisonNote: nil, linked: context.hasLinkedRecord(for: item), open: nil)
        }
    }

    private func planRow(title: String, time: String, detail: String, notes: String?,
                         comparisonNote: String?, linked: Bool, open: (() -> Void)?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                CategoryDot(category: category)
                Text(time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(linked ? "规划 · 已关联计时" : "规划 · 本期暂无关联计时")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                if let open {
                    Button(action: open) { Image(systemName: "calendar") }
                        .buttonStyle(.borderless).accessibilityLabel("查看规划 \(title)")
                }
            }
            if notes != nil || comparisonNote != nil {
                DisclosureGroup(notes == nil ? "对比心得" : "规划备注") {
                    VStack(alignment: .leading, spacing: 6) {
                        if let notes { Text(notes) }
                        if let comparisonNote {
                            if notes != nil { Text("对比心得").fontWeight(.medium) }
                            Text(comparisonNote)
                        }
                    }
                    .textSelection(.enabled)
                    .padding(.top, 4)
                }
                .font(.callout).foregroundStyle(.secondary)
                .padding(.leading, 16)
            }
        }
        .padding(.vertical, 3)
    }
}

private struct CyclePlanCard: View {
    let manager: TimeManager
    let cycle: PlanCycle
    let date: Date
    let items: [CyclePlanItem]
    let actuals: [UUID: TimeInterval]
    var open: (() -> Void)?

    var body: some View {
        let compact = open != nil
        let groups = TaskTitle.groups(items, by: \.title)
        let visibleItems = groups.prefix(compact ? 4 : groups.count).compactMap(\.first)
        let grouped = Dictionary(uniqueKeysWithValues: groups.compactMap { group in group.first.map { ($0.id, group) } })
        let schedule = items.isEmpty ? [:] : manager.cyclePlanSchedule
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(compact ? "今天的计划" : cycle.title).font(.headline)
                Spacer()
                if let open {
                    Button(groups.count > visibleItems.count ? "查看全部 \(groups.count) 项" : "打开日计划",
                           systemImage: "arrow.up.right", action: open)
                        .buttonStyle(.borderless)
                }
            }
            if items.isEmpty {
                Text("今天还没有日计划。").foregroundStyle(.secondary)
            } else {
                ForEach(visibleItems) { item in
                    let group = grouped[item.id, default: [item]]
                    let details = CyclePlanItemDetails(item: displayItem(item, in: group),
                                                       categoryName: manager.categoryName(item.category),
                                                       blocks: group.flatMap { schedule[$0.id, default: []] }.sorted { $0.start < $1.start },
                                                       date: date, actual: group.reduce(0) { $0 + actuals[$1.id, default: 0] },
                                                       compact: compact)
                    if compact {
                        Button { manager.startCyclePlanItem(item, equivalentItems: group) } label: {
                            HStack {
                                details
                                Image(systemName: "play.circle.fill").foregroundStyle(Color.accentColor)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(manager.active != nil || manager.focusBreak != nil)
                        .accessibilityLabel("开始计时 \(item.title)").help("开始计时并关联此计划")
                    } else {
                        details
                    }
                    if item.id != visibleItems.last?.id { Divider() }
                }
            }
        }
        .padding(16).cardBackground()
    }

    private func displayItem(_ item: CyclePlanItem, in group: [CyclePlanItem]) -> CyclePlanItem {
        var item = item
        let notes = group.compactMap(\.notes)
        item.notes = notes.isEmpty ? nil : notes.joined(separator: "\n")
        return item
    }
}

private struct PeriodSummaryCard: View {
    @ObservedObject var manager: TimeManager
    let period: ReviewPeriod
    let date: Date
    @State private var editing = false

    var body: some View {
        let note = manager.periodSummary(for: period, date: date)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(period.summaryTitle).font(.headline)
                Spacer()
                Button(note == nil ? "写总结" : "编辑总结", systemImage: "square.and.pencil") { editing = true }
                    .buttonStyle(.borderless)
            }
            if let note {
                Text(note).font(.callout).textSelection(.enabled)
            }
            PeriodSummaryReferences(period: period, date: date, summaries: manager.log.periodSummaries ?? [:])
                .id(period.summaryKey(at: date))
        }
        .padding(16)
        .cardBackground()
        .sheet(isPresented: $editing) {
            PeriodSummaryEditor(manager: manager, period: period, date: date, initialNote: note ?? "")
        }
    }
}

private struct PeriodSummaryReferences: View {
    let period: ReviewPeriod
    let date: Date
    let summaries: [String: String]
    var previewHeight: CGFloat? = nil
    @State private var expanded = false
    @State private var selectedDate: Date?

    var body: some View {
        if let referencePeriod = period.summaryReferencePeriod {
            let references = Array(period.summaryReferences(at: date, in: summaries).reversed())
            let selection = references.first { $0.id == selectedDate }
            let visible = selection.map { [$0] } ?? references
            DisclosureGroup("查看\(referencePeriod.summaryTitle)", isExpanded: $expanded) {
                if !references.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        if references.count > 1 {
                            Picker(referencePeriod == .day ? "日期" : "周次", selection: Binding(
                                get: { selection?.id }, set: { selectedDate = $0 }
                            )) {
                                Text(referencePeriod == .day ? "全部日期" : "全部周次").tag(nil as Date?)
                                ForEach(references) { reference in
                                    Text(referencePeriod.label(at: reference.date)).tag(Optional(reference.id))
                                }
                            }
                            .pickerStyle(.menu)
                        }
                        if let previewHeight {
                            ViewThatFits(in: .vertical) {
                                referenceList(visible, period: referencePeriod)
                                ScrollView { referenceList(visible, period: referencePeriod) }
                            }
                            .frame(maxHeight: previewHeight, alignment: .topLeading)
                        } else {
                            referenceList(visible, period: referencePeriod)
                        }
                    }
                    .padding(.top, 6)
                } else {
                    Text("本\(period.rawValue)还没有\(referencePeriod.summaryTitle)。")
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.top, 6)
                }
            }
            .font(.callout)
        }
    }

    private func referenceList(_ references: [PeriodSummaryReference], period: ReviewPeriod) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(references) { reference in
                VStack(alignment: .leading, spacing: 4) {
                    Text(period.label(at: reference.date))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    Text(reference.note)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PeriodSummaryEditor: View {
    @ObservedObject var manager: TimeManager
    let period: ReviewPeriod
    let date: Date
    let initialNote: String
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    @State private var error: String?

    init(manager: TimeManager, period: ReviewPeriod, date: Date, initialNote: String) {
        self.manager = manager
        self.period = period
        self.date = date
        self.initialNote = initialNote
        _draft = State(initialValue: initialNote)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(period.summaryTitle).font(.title3.weight(.semibold))
            Text(period.label(at: date)).font(.callout).foregroundStyle(.secondary)
            NoteTextArea(initialText: initialNote, label: "\(period.summaryTitle)内容") { draft = $0 }
                .frame(height: 175)
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary).allowsHitTesting(false) }
            PeriodSummaryReferences(period: period, date: date, summaries: manager.log.periodSummaries ?? [:],
                                    previewHeight: 180)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存总结") {
                    if manager.savePeriodSummary(draft, for: period, date: date) {
                        dismiss()
                    } else {
                        error = manager.problem
                        manager.problem = nil
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines) == initialNote)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}

private struct ReviewGroupChart: View {
    let groups: [ReviewGroupDuration]
    let total: TimeInterval

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("工作与休息占比").font(.subheadline.weight(.medium))
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    ForEach(groups) { row in
                        Rectangle().fill(color(for: row.group))
                            .frame(width: geometry.size.width * row.seconds / total)
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)
            .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { legend }
                VStack(alignment: .leading, spacing: 5) { legend }
            }
        }
    }

    private var legend: some View {
        ForEach(groups) { row in
            HStack(spacing: 5) {
                Circle().fill(color(for: row.group)).frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(row.group.rawValue).fontWeight(.medium)
                Text(durationText(row.seconds)).foregroundStyle(.secondary)
                Text((row.seconds / total).formatted(.percent.precision(.fractionLength(0...1))))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.caption)
            .fixedSize()
            .accessibilityElement(children: .combine)
        }
    }

    private func color(for group: ReviewCategoryGroup) -> Color {
        switch group {
        case .work: return .teal
        case .rest: return .orange
        case .ungrouped: return .gray
        }
    }
}

private struct PlanComparisonNote: View {
    let plan: WorkPlan
    let save: (String) -> Bool
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if editing {
                Text("对比心得").font(.caption.weight(.semibold))
                TextEditor(text: $draft)
                    .font(.callout)
                    .frame(height: 80)
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary).allowsHitTesting(false) }
                    .focused($focused)
                    .accessibilityLabel("对比心得 \(plan.title)")
                    .onAppear { focused = true }
                HStack {
                    Spacer()
                    Button("取消") { editing = false }
                    Button("保存对比心得") { if save(draft) { editing = false } }
                        .buttonStyle(.borderedProminent)
                }
            } else if let note = plan.comparisonNote {
                HStack {
                    Text("对比心得").font(.caption.weight(.semibold))
                    Spacer()
                    Button(action: beginEditing) { Image(systemName: "pencil") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("编辑对比心得 \(plan.title)")
                }
                Text(note).font(.callout).textSelection(.enabled)
            } else {
                Button("写对比心得", systemImage: "square.and.pencil", action: beginEditing)
                    .font(.caption).buttonStyle(.borderless)
                    .accessibilityLabel("写对比心得 \(plan.title)")
            }
        }
    }

    private func beginEditing() {
        draft = plan.comparisonNote ?? ""
        editing = true
    }
}

private struct TrendSelection: Equatable {
    let date: Date
    let category: ActivityCategory?
}

private struct ReviewTrendChart: View {
    let days: [ReviewDay]
    let categoryName: (ActivityCategory) -> String
    @Binding var selection: TrendSelection?

    private struct Segment: Identifiable {
        let row: CategoryDuration
        let lower: Double
        let upper: Double
        var id: ActivityCategory { row.category }
    }

    var body: some View {
        if days.count > 7 {
            ScrollView(.horizontal) {
                chart.frame(minWidth: CGFloat(days.count) * 50 + 48)
            }
        } else {
            chart
        }
    }

    private var chart: some View {
        let labels = days.map { label($0.date) }
        return Chart {
            if let selection {
                RuleMark(x: .value("所选日期", label(selection.date)))
                    .foregroundStyle(.secondary.opacity(0.5)).accessibilityHidden(true)
            }
            ForEach(days) { day in
                ForEach(segments(for: day)) { segment in
                    segmentMark(segment, day: day)
                }
                if day.total > 0 || selection?.category != nil {
                    durationMark(for: day)
                }
            }
        }
        .chartXScale(domain: labels)
        .chartYScale(domain: 0...max(1, (days.map(\.total).max() ?? 0) / 3600 * 1.18))
        .chartXAxis {
            AxisMarks(values: labels) {
                AxisTick()
                AxisValueLabel()
            }
        }
        .chartYAxisLabel("小时")
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let frame = proxy.plotFrame {
                    let plot = geometry[frame]
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { tap in
                            let x = tap.location.x - plot.minX
                            guard (0...plot.width).contains(x),
                                  let dayLabel = proxy.value(atX: x, as: String.self),
                                  let day = days.first(where: { label($0.date) == dayLabel }) else { return }
                            let y = tap.location.y - plot.minY
                            let category = proxy.value(atY: y, as: Double.self).flatMap { hours in
                                segments(for: day).first { ($0.lower...$0.upper).contains(hours) }?.row.category
                            }
                            selection = TrendSelection(date: day.date, category: category)
                        })
                }
            }
        }
        .frame(height: 192)
    }

    private func label(_ date: Date) -> String { calendarDate(date, format: "M/d") }

    private func segmentMark(_ segment: Segment, day: ReviewDay) -> some ChartContent {
        let category = segment.row.category
        return BarMark(x: .value("日期", label(day.date)),
                       yStart: .value("小时", segment.lower),
                       yEnd: .value("小时", segment.upper))
            .foregroundStyle(Color(nsColor: colorForCategory(category)))
            .opacity(opacity(for: day, category: category))
            .accessibilityLabel(Text("\(label(day.date)) \(categoryName(category))"))
            .accessibilityValue(Text(durationText(segment.row.seconds)))
    }

    private func durationMark(for day: ReviewDay) -> some ChartContent {
        let seconds = labelDuration(for: day)
        let name = selection.flatMap(\.category).map(categoryName) ?? "合计"
        return PointMark(x: .value("日期", label(day.date)),
                         y: .value("小时", day.total / 3600))
            .symbolSize(0)
            .accessibilityLabel(Text("\(label(day.date)) \(name)"))
            .accessibilityValue(Text(durationText(seconds)))
            .annotation(position: .top, spacing: 4) {
                Text(compactDuration(seconds))
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(labelColor)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
    }

    private func segments(for day: ReviewDay) -> [Segment] {
        var hours = 0.0
        return day.categories.sorted { $0.category.rawValue < $1.category.rawValue }.map { row in
            let lower = hours
            hours += row.seconds / 3600
            return Segment(row: row, lower: lower, upper: hours)
        }
    }

    private func opacity(for day: ReviewDay, category: ActivityCategory) -> Double {
        guard let selection else { return 1 }
        if let selectedCategory = selection.category { return selectedCategory == category ? 1 : 0.24 }
        return selection.date == day.date ? 1 : 0.45
    }

    private func labelDuration(for day: ReviewDay) -> TimeInterval {
        guard let category = selection?.category else { return day.total }
        return day.categories.first { $0.category == category }?.seconds ?? 0
    }

    private var labelColor: Color {
        guard let category = selection?.category else { return .primary }
        return Color(nsColor: colorForCategory(category))
    }

    private func compactDuration(_ duration: TimeInterval) -> String {
        let seconds = Int(duration)
        if seconds < 60 { return "\(seconds)秒" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)分" }
        return minutes.isMultiple(of: 60) ? "\(minutes / 60)时" : "\(minutes / 60)时\(minutes % 60)分"
    }
}

private struct TimerDurationField: View {
    let label: String
    let unit: String
    let range: ClosedRange<Int>
    @Binding var value: Int

    var body: some View {
        Stepper(value: $value, in: range) {
            HStack(spacing: 5) {
                Text(label)
                TextField(label, value: Binding(
                    get: { value },
                    set: { value = min(max($0, range.lowerBound), range.upperBound) }
                ), format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .frame(width: 53)
                Text(unit).foregroundStyle(.secondary)
            }
        }
        .fixedSize()
    }
}

private struct FocusTimerSettings: View {
    @ObservedObject var manager: TimeManager
    @AppStorage(FocusCompletionOptions.popupKey) private var showsPopup = true
    @AppStorage(FocusCompletionOptions.secondsKey) private var popupDuration = FocusCompletionDuration.oneMinute
    @AppStorage(FocusCompletionOptions.enabledSoundKey) private var playsSound = true
    @AppStorage(FocusCompletionOptions.soundKey) private var sound = FocusCompletionSound.tink

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("专注计时").font(.headline)
            HStack {
                Text("休息方式")
                FixedSegments("休息方式", selection: $manager.breakMode, values: FocusBreakMode.allCases) { $0.rawValue }
            }
            .frame(maxWidth: 340, alignment: .leading)

            Divider()
            Text("计时提醒").font(.subheadline.weight(.medium))
            Text("手动结束计时、番茄专注到点和开始休息时提醒。")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 14) {
                Toggle("显示弹窗", isOn: $showsPopup)
                Picker("显示时长", selection: $popupDuration) {
                    ForEach(FocusCompletionDuration.allCases) { Text($0.label).tag($0) }
                }
                .frame(maxWidth: 210, alignment: .leading)
                .disabled(!showsPopup)
            }
            HStack(spacing: 14) {
                Toggle("播放声音", isOn: $playsSound)
                Picker("音效", selection: $sound) {
                    ForEach(FocusCompletionSound.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .accessibilityLabel("计时提醒音效")
                .frame(width: 110)
                Button("试听", systemImage: "speaker.wave.2") { manager.previewFocusCompletionSound(sound) }
            }
            Button("预览计时提醒") { manager.previewFocusCompletion() }
                .disabled(!showsPopup && !playsSound)

            Divider()
            Toggle("正计时每满 25 分钟提醒", isOn: $manager.focusRemindersEnabled)
            if !manager.hasNotificationAccess {
                if manager.notificationAccess == .denied {
                    Text("在系统通知设置中允许通知后，可接收正计时阶段和休息结束提醒。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("允许系统计时通知") { manager.requestFocusNotificationPermission() }
                }
            }
        }
    }
}

private struct ThemePicker: View {
    @Binding var theme: InTimeTheme

    var body: some View {
        Picker("主题", selection: $theme) {
            ForEach(InTimeTheme.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.menu)
    }
}

private struct SettingsView: View {
    @ObservedObject var manager: TimeManager
    @Binding var theme: InTimeTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Text("外观").font(.headline)
                ThemePicker(theme: $theme)
                    .frame(maxWidth: 245, alignment: .leading)
            }
            .padding(16)
            .cardBackground()

            VStack(alignment: .leading, spacing: 12) {
                Text("苹果日历").font(.headline)
                if manager.hasCalendarAccess {
                    Picker("计时同步账户", selection: $manager.sourceSelection) {
                        Text("自动选择 iCloud 或本机").tag("")
                        ForEach(manager.availableSources, id: \.sourceIdentifier) { source in
                            Text(source.title).tag(source.sourceIdentifier)
                        }
                    }
                    .frame(maxWidth: 420)
                    Button("刷新日历与重试同步", systemImage: "arrow.clockwise") { manager.refresh() }
                } else {
                    Button("连接苹果日历") { manager.requestCalendar() }
                }
                Text(manager.destinationDescription)
                    .foregroundStyle(.secondary)
                Toggle("将执行心得同步到日历备注", isOn: Binding(
                    get: { manager.syncReflectionsToCalendar },
                    set: { manager.setReflectionCalendarSync($0) }
                ))
                Text("开启后，执行心得会写入对应事件的备注。所选日历的共享权限同样适用于备注。")
                    .font(.caption).foregroundStyle(.secondary)
                if manager.remindersAccess != .fullAccess {
                    Button("连接提醒事项") { manager.requestReminders() }
                }
            }
            .padding(16)
            .cardBackground()

            FocusTimerSettings(manager: manager)
                .padding(16)
                .cardBackground()

            VStack(alignment: .leading, spacing: 12) {
                Text("自动复盘").font(.headline)
                Toggle("自动生成已有记录的日、周、月复盘", isOn: $manager.autoExport)
                DatePicker("晚间复盘时间", selection: Binding(
                    get: { manager.reviewTime }, set: { manager.setReviewTime($0) }
                ), displayedComponents: [.hourAndMinute])
                .frame(maxWidth: 320, alignment: .leading)
                HStack(spacing: 12) {
                    Button(manager.reviewNotificationEnabled ? "关闭晚间通知" : "开启晚间通知") {
                        manager.toggleReviewNotification()
                    }
                    if manager.notificationAccess == .denied {
                        Text("通知权限已关闭，请在系统设置中调整。")
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("登录后启动", isOn: Binding(
                    get: { manager.loginStatus == .enabled || manager.loginStatus == .requiresApproval },
                    set: { manager.setLaunchAtLogin($0) }
                ))
                if manager.loginStatus == .requiresApproval {
                    Text("请在系统设置的「通用 → 登录项与扩展」中允许启动。")
                        .foregroundStyle(.secondary)
                }
                Text("按北京时间统计，周一开始新的一周。自动生成需要应用运行，退出后可重新打开。")
                    .foregroundStyle(.secondary)
                Divider()
                Text("复盘保存文件夹").font(.headline)
                Text(manager.reviewDirectory.path)
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                HStack(spacing: 12) {
                    Button("选择文件夹", systemImage: "folder") { manager.chooseReviewDirectory() }
                    Button("在 Finder 中显示") { manager.showReviewDirectory() }
                    if manager.reviewDirectory != AppPaths.defaultReports {
                        Button("使用默认文件夹") { manager.resetReviewDirectory() }
                    }
                }
            }
            .padding(16)
            .cardBackground()
        }
    }
}

private struct PastRecordForm: View {
    private enum Mode: String {
        case completed = "补记已完成"
        case backdated = "补起点并计时"
    }

    private enum TimerMode: String {
        case countUp = "正计时"
        case countdown = "番茄倒计时"
    }

    @ObservedObject var manager: TimeManager
    @Environment(\.dismiss) private var dismiss
    private let record: Activity?
    @State private var sessionStart: Date?
    @State private var category: ActivityCategory
    @State private var title: String
    @State private var start: Date
    @State private var end: Date
    @State private var reflection: String
    @State private var mode = Mode.completed
    @State private var timerMode = TimerMode.countUp
    @State private var focusPreset: FocusPreset
    @State private var startInput = ""
    @State private var saveError: String?
    @State private var confirmingDeletion = false

    init(manager: TimeManager, record: Activity? = nil) {
        self.manager = manager
        self.record = record
        _sessionStart = State(initialValue: record == nil ? manager.active?.start : nil)
        _category = State(initialValue: record?.category ?? manager.selectedCategory)
        _title = State(initialValue: record?.title ?? "")
        let range = record.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) }
            ?? manager.suggestedPastInterval()
        _start = State(initialValue: range.start)
        _end = State(initialValue: range.end)
        _reflection = State(initialValue: record?.reflection ?? "")
        _focusPreset = State(initialValue: manager.selectedPreset ?? .standard)
    }

    private var usesStartOnly: Bool { record == nil && mode == .backdated }
    private var adjustsTimer: Bool { usesStartOnly && sessionStart != nil }
    private var currentTimer: ActiveActivity? {
        guard let sessionStart, let active = manager.active, active.start == sessionStart else { return nil }
        return active
    }
    private var canStartTimer: Bool { manager.active == nil && manager.focusBreak == nil }
    private var focusMinutes: Int { focusPreset == .custom ? manager.customFocusMinutes : focusPreset.timing.minutes }
    private var saveDisabled: Bool {
        guard usesStartOnly else { return end <= start }
        return startInput.isEmpty || (adjustsTimer ? currentTimer == nil : !canStartTimer)
    }

    var body: some View {
        Form {
            Text(record == nil ? "补记" : "编辑记录").font(.headline)
            if record == nil {
                Picker("补记方式", selection: $mode) {
                    Text(Mode.completed.rawValue).tag(Mode.completed)
                    Text(sessionStart == nil ? Mode.backdated.rawValue : "调整当前起点").tag(Mode.backdated)
                }
                .labelsHidden().pickerStyle(.segmented)
            }
            if adjustsTimer {
                if let currentTimer {
                    LabeledContent("当前计时", value: currentTimer.title)
                    LabeledContent("原起点", value: calendarDate(currentTimer.actualStart, format: "yyyy-MM-dd HH:mm:ss"))
                } else {
                    Text("这轮计时已经结束或更换。").foregroundStyle(.secondary)
                }
            } else {
                TaskTitleField(title: $title, history: manager.taskTitleHistory) {
                    if !saveDisabled { save() }
                }
                LabeledContent("分类") {
                    CategoryPicker(manager: manager, choices: manager.categoriesForEditing(record?.category),
                                   selection: category) { self.category = $0 }
                }
            }
            if usesStartOnly {
                backdatedStartFields
            } else {
                DatePicker("开始", selection: $start, in: ...Date.now)
                DatePicker("结束", selection: $end, in: ...Date.now)
            }
            if let issue = !usesStartOnly && end <= start ? "结束时间须晚于开始时间。" : saveError {
                Label(issue, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            if let record, record.spans.count > 1 {
                Text("调整起止时间时，区间内的暂停仍保留。").font(.caption).foregroundStyle(.secondary)
            }
            if !adjustsTimer {
                VStack(alignment: .leading, spacing: 6) {
                    Text("执行心得（选填）").font(.subheadline.weight(.medium))
                    Text("这次完成了什么？哪里卡住了？下一次可以怎么做？")
                        .font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $reflection)
                        .font(.body).frame(minHeight: 105)
                        .accessibilityLabel("执行心得")
                        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary).allowsHitTesting(false) }
                }
            }
            HStack {
                if record != nil {
                    Button("删除记录…", role: .destructive) { confirmingDeletion = true }
                }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(adjustsTimer ? "保存起点" : (usesStartOnly ? "开始计时" : "保存"), action: save)
                .keyboardShortcut(.defaultAction)
                .disabled(saveDisabled)
            }
        }
        .padding(20)
        .frame(width: 470)
        .onChange(of: start) { _, _ in saveError = nil }
        .onChange(of: end) { _, _ in saveError = nil }
        .onChange(of: mode) { _, _ in saveError = nil }
        .onChange(of: timerMode) { _, _ in saveError = nil }
        .onChange(of: focusPreset) { _, _ in saveError = nil }
        .onChange(of: startInput) { _, _ in saveError = nil }
        .alert("删除执行记录？", isPresented: $confirmingDeletion, presenting: record) { record in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                if manager.deleteRecord(record.id) {
                    dismiss()
                } else {
                    saveError = manager.problem ?? "无法删除这条记录。"
                    manager.problem = nil
                }
            }
        } message: { record in
            Text(ScheduledDeletion.record(record).message)
        }
    }

    private var backdatedStartFields: some View {
        Group {
            if !adjustsTimer {
                Picker("计时模式", selection: $timerMode) {
                    Text(TimerMode.countUp.rawValue).tag(TimerMode.countUp)
                    Text(TimerMode.countdown.rawValue).tag(TimerMode.countdown)
                }
                .pickerStyle(.segmented)
                if timerMode == .countdown {
                    Picker("专注时长", selection: $focusPreset) {
                        ForEach(FocusPreset.allCases) { preset in
                            Text(preset == .custom ? "自定义（\(manager.customFocusMinutes) 分钟）" : "\(preset.label) 分钟")
                                .tag(preset)
                        }
                    }
                }
            }
            TextField("实际开始时间", text: $startInput, prompt: Text("HH:mm 或 YYYY-MM-DD HH:mm"))
            HStack(spacing: 8) {
                ForEach([5, 10, 15], id: \.self) { minutes in
                    Button(adjustsTimer ? "提前 \(minutes) 分钟" : "\(minutes) 分钟前") {
                        let reference = adjustsTimer ? currentTimer?.actualStart : Date.now
                        guard let reference else { return }
                        let start = reference.addingTimeInterval(Double(-minutes) * 60)
                        startInput = calendarDate(start, format: "yyyy-MM-dd HH:mm:ss")
                        saveError = nil
                    }
                }
            }
            .buttonStyle(.bordered).controlSize(.small)
            .disabled(adjustsTimer && currentTimer == nil)
            Text("只填时间时按今天计算。")
                .font(.caption).foregroundStyle(.secondary)
            if !adjustsTimer, timerMode == .countdown, let start = parseStartInput(at: .now), start <= .now {
                let deadline = start.addingTimeInterval(Double(focusMinutes) * 60)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = deadline.timeIntervalSince(context.date)
                    Text(remaining > 0 ? "剩余专注时间 \(focusTimeText(remaining, countdown: true))" : "这轮专注已到时")
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if !adjustsTimer && !canStartTimer {
                Text("请先结束当前计时或休息。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func parseStartInput(at now: Date) -> Date? {
        let fields = startInput.replacingOccurrences(of: "：", with: ":").split(whereSeparator: \.isWhitespace)
        guard (1...2).contains(fields.count) else { return nil }
        let value = fields.count == 1 ? "\(calendarDate(now)) \(fields[0])" : fields.joined(separator: " ")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = localCalendar
        formatter.timeZone = localCalendar.timeZone
        formatter.isLenient = false
        for format in ["HH:mm", "H:mm", "HH:mm:ss", "H:mm:ss"] {
            formatter.dateFormat = "yyyy-MM-dd \(format)"
            if let date = formatter.date(from: value), formatter.string(from: date) == value {
                return date
            }
        }
        return nil
    }

    private func save() {
        let saved: Bool
        if let record {
            saved = manager.editRecord(record, category: category, title: title, from: start, to: end, reflection: reflection)
        } else if usesStartOnly {
            guard let startedAt = parseStartInput(at: .now) else {
                saveError = "请输入有效的时间，例如 09:30 或 \(calendarDate(.now)) 09:30。"
                return
            }
            if let sessionStart {
                saved = manager.adjustActiveStart(to: startedAt, forSession: sessionStart)
            } else {
                guard canStartTimer else {
                    saveError = "请先结束当前计时或休息。"
                    return
                }
                saved = manager.start(category, title: title, preset: timerMode == .countdown ? focusPreset : nil,
                                      startedAt: startedAt, reflection: reflection)
            }
        } else {
            saved = manager.addPast(category: category, title: title, from: start, to: end, reflection: reflection)
        }
        if saved {
            dismiss()
        } else {
            saveError = manager.problem ?? (adjustsTimer ? "无法调整起点。" : "无法保存。")
            manager.problem = nil
        }
    }
}

struct PlanningDatePicker: View {
    let label: String
    @Binding var selection: Date
    var compact = false
    @State private var showingCalendar = false
    @State private var input = ""
    @State private var invalidDate = false
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                TextField(label, text: $input, prompt: Text("YYYY-MM-DD"))
                    .textFieldStyle(.plain)
                    .font(.callout.monospacedDigit())
                    .focused($editing)
                    .padding(.leading, 8)
                    .help("输入日期后按回车，例如 2026-12-03")
                    .accessibilityHint("输入日期后按回车")
                    .onSubmit(applyDate)
                    .onChange(of: input) { _, _ in invalidDate = false }
                    .onExitCommand {
                        resetInput()
                        editing = false
                    }

                Button {
                    showingCalendar.toggle()
                } label: {
                    Image(systemName: "calendar")
                        .foregroundStyle(.secondary)
                        .frame(width: 29, height: 25)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("打开月历")
                .accessibilityLabel("打开月历")
                .popover(isPresented: $showingCalendar, arrowEdge: .bottom) {
                    DatePicker(label, selection: $selection, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .labelsHidden()
                        .frame(width: 268)
                        .padding(12)
                }
            }
            .frame(width: compact ? 144 : 184, height: 27)
            .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(invalidDate ? Color.red : Color.secondary.opacity(0.30))
                    .allowsHitTesting(false)
            }
            if invalidDate {
                Text("请输入有效日期，如 2026-12-03。")
                    .font(.caption2).foregroundStyle(.red)
            }
        }
        .onChange(of: selection, initial: true) { _, _ in
            resetInput()
            showingCalendar = false
        }
        .onChange(of: editing) { _, active in
            if !active { resetInput() }
        }
    }

    private func resetInput() {
        input = calendarDate(selection, format: compact ? "yyyy-MM-dd" : "yyyy 年 M 月 d 日")
        invalidDate = false
    }

    private func applyDate() {
        let normalized = input.filter { !$0.isWhitespace }.replacingOccurrences(of: "日", with: "")
        let fields = normalized.split(omittingEmptySubsequences: false) { "-/.年月".contains($0) }
        guard fields.count == 3, fields[0].count == 4,
              let year = Int(fields[0]), year > 0, let month = Int(fields[1]), (1...12).contains(month),
              let day = Int(fields[2]), (1...31).contains(day),
              let candidate = localCalendar.date(from: DateComponents(year: year, month: month, day: day)) else {
            invalidDate = true
            return
        }
        let actual = localCalendar.dateComponents([.year, .month, .day], from: candidate)
        guard actual.year == year, actual.month == month, actual.day == day else {
            invalidDate = true
            return
        }
        selection = candidate
        resetInput()
        editing = false
    }
}

struct PlanNotesField: View {
    @Binding var notes: String?
    @State private var height: CGFloat = 78
    @GestureState private var dragOffset: CGFloat = 0
    private let heightRange: ClosedRange<CGFloat> = 78...250

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("备注（选填）").font(.subheadline)
            VStack(spacing: 0) {
                NoteTextArea(initialText: notes ?? "", label: "计划备注", focusesOnAppear: false) { notes = $0 }
                    .frame(height: boundedHeight(height + dragOffset))
                resizeHandle
            }
            .clipShape(.rect(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary).allowsHitTesting(false) }
        }
    }

    private var resizeHandle: some View {
        let handle = Image(systemName: "line.3.horizontal")
            .font(.system(size: 8, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 14)
            .background(.quaternary.opacity(0.30))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($dragOffset) { value, offset, _ in
                    offset = value.translation.height
                }
                .onEnded { value in
                    height = boundedHeight(height + value.translation.height)
                })
            .help("向下拖动以放大备注，向上拖动以缩小")
            .accessibilityLabel("备注框高度")
            .accessibilityValue("\(Int(height)) 点")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: height = boundedHeight(height + 32)
                case .decrement: height = boundedHeight(height - 32)
                @unknown default: break
                }
            }
        return Group {
            if #available(macOS 15.0, *) {
                handle.pointerStyle(.rowResize)
            } else {
                handle
            }
        }
    }

    private func boundedHeight(_ proposed: CGFloat) -> CGFloat {
        min(max(proposed, heightRange.lowerBound), heightRange.upperBound)
    }
}

private struct PlanForm: View {
    @ObservedObject var manager: TimeManager
    @Environment(\.dismiss) private var dismiss
    @State var plan: WorkPlan
    @State private var choosingCategory = false
    @State private var copyingToReminders = false
    @State private var choosingReminder = false
    @State private var confirmingDeletion = false
    private var savedPlan: WorkPlan? { manager.plans.first { $0.id == plan.id } }
    private var canSave: Bool {
        plan.end > plan.start && !plan.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Form {
            if savedPlan == nil { Text("新计划").font(.headline) }
            TaskTitleField(label: "计划名称", title: $plan.title, history: manager.taskTitleHistory,
                           focusOnAppear: savedPlan == nil, submit: save)
            LabeledContent("分类") {
                CategoryPicker(manager: manager, choices: manager.categoriesForEditing(plan.category),
                               selection: plan.category, allowsCreation: true,
                               presentation: $choosingCategory) { plan.category = $0 }
            }
            DatePicker("计划开始", selection: $plan.start, displayedComponents: [.date, .hourAndMinute])
            DatePicker("计划结束", selection: $plan.end, displayedComponents: [.date, .hourAndMinute])
            if plan.end <= plan.start {
                Text("结束时间须晚于开始时间。").font(.caption).foregroundStyle(.secondary)
            }
            PlanNotesField(notes: $plan.notes)
            if (savedPlan ?? plan).reminderLink != nil {
                HStack {
                    Label("已关联提醒事项", systemImage: "link").foregroundStyle(.secondary)
                    Spacer()
                    if let savedPlan {
                        Button("取消关联") { _ = manager.unlinkPlanReminder(savedPlan.id) }
                            .buttonStyle(.borderless)
                    }
                }
            } else if savedPlan != nil, manager.remindersAccess == .fullAccess {
                HStack {
                    Button("关联已有待办…") { choosingReminder = true }
                    Button("加入提醒事项…") { copyingToReminders = true }
                }
            }
            HStack {
                if savedPlan != nil { ScheduleDeleteButton(label: "删除计划") { confirmingDeletion = true } }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存计划", action: save)
                .keyboardShortcut(choosingCategory ? nil : .defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(20).frame(width: 490)
        .environment(\.calendar, localCalendar)
        .environment(\.timeZone, localCalendar.timeZone)
        .sheet(isPresented: $copyingToReminders) {
            if let savedPlan { ReminderForm(manager: manager, plan: savedPlan) }
        }
        .sheet(isPresented: $choosingReminder) {
            ReminderLinkForm(manager: manager, planID: plan.id)
        }
        .alert("删除计划时段？", isPresented: $confirmingDeletion) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                if manager.deletePlan(plan) { dismiss() }
            }
        } message: {
            Text(ScheduledDeletion.plan(manager.plans.first { $0.id == plan.id } ?? plan).message)
        }
    }

    private func save() {
        guard canSave else { return }
        plan.title = plan.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if manager.savePlan(plan) { dismiss() }
    }
}

private struct ReminderLinkForm: View {
    @ObservedObject var manager: TimeManager
    let planID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let choices = manager.reminders.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
        VStack(alignment: .leading, spacing: 12) {
            Text("关联已有待办").font(.headline)
            TextField("查找待办", text: $search).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if choices.isEmpty { Text("没有匹配的未完成待办。").foregroundStyle(.secondary) }
                    ForEach(choices) { entry in
                        Button {
                            if manager.linkPlanReminder(planID, to: entry) { dismiss() }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.title)
                                Text("\(entry.item.calendar.title) · \(entry.dateLabel)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(7).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 400, height: 320)
    }
}

struct ScheduleDeleteButton: View {
    let label: String
    let delete: () -> Void

    var body: some View {
        Button(action: delete) { Image(systemName: "trash") }
            .buttonStyle(.borderless)
            .help(label)
            .accessibilityLabel(label)
    }
}

struct ReminderFilterButton: View {
    let manager: TimeManager
    @Binding var scope: ReminderScope
    @Binding var list: String
    @Binding var storedLabels: String
    @State private var filterOptions: FilterOptions?

    private struct FilterOptions: Identifiable {
        let id = UUID()
        let lists: [ReminderListOption]
        let labels: Set<String>
    }

    private struct ReminderListOption: Identifiable {
        let id: String
        let title: String
    }

    private var selectedLabels: Set<String> { ReminderLabels.selection(from: storedLabels) }

    var body: some View {
        let activeCount = selectedLabels.count + (list.isEmpty ? 0 : 1)
        Button {
            let lists = manager.reminderLists.map { ReminderListOption(id: $0.calendarIdentifier, title: $0.title) }
            let labels = manager.reminders.reduce(into: Set<String>()) { $0.formUnion($1.labels) }
            filterOptions = FilterOptions(lists: lists, labels: labels)
        } label: {
            Label(activeCount == 0 ? "筛选" : "筛选（\(activeCount)）", systemImage: "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel("筛选提醒事项")
        .accessibilityValue(selectedLabels.isEmpty ? scope.rawValue : selectedLabels.sorted().map { "#\($0)" }.joined(separator: "、"))
        .popover(item: $filterOptions, arrowEdge: .bottom) { options in
            filterPanel(options)
        }
    }

    private func filterPanel(_ options: FilterOptions) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("筛选提醒事项").font(.headline)
                Spacer()
                if !list.isEmpty || !selectedLabels.isEmpty {
                    Button("清除列表和标签") {
                        list = ""
                        storedLabels = ""
                    }
                    .buttonStyle(.borderless)
                }
                Button("完成") { filterOptions = nil }.keyboardShortcut(.defaultAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    filterSection("日期范围") {
                        Picker("日期范围", selection: $scope) {
                            ForEach(ReminderScope.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.radioGroup).labelsHidden()
                    }
                    Divider()
                    filterSection("文字标签") {
                        Button {
                            storedLabels = ""
                        } label: {
                            Label("不限标签", systemImage: selectedLabels.isEmpty ? "checkmark.circle.fill" : "circle")
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selectedLabels.isEmpty ? .isSelected : [])
                        ForEach(options.labels.union(selectedLabels).sorted(), id: \.self) { tag in
                            Toggle("#\(tag)", isOn: labelSelection(for: tag))
                                .toggleStyle(.checkbox)
                        }
                        if options.labels.isEmpty && selectedLabels.isEmpty {
                            Text("标题或备注里写入 #待读 后，标签会出现在这里。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text("可勾选多个标签，匹配其中任一个即可。")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("在苹果提醒事项查看原生标签", systemImage: "arrow.up.right") {
                            filterOptions = nil
                            openSystemApp("Reminders")
                        }
                        .font(.caption).buttonStyle(.borderless)
                    }
                    Divider()
                    filterSection("苹果提醒事项列表") {
                        Picker("苹果提醒事项列表", selection: $list) {
                            Text("全部列表").tag("")
                            ForEach(options.lists) { item in Text(item.title).tag(item.id) }
                            if !list.isEmpty, !options.lists.contains(where: { $0.id == list }) {
                                Text("该列表已不可用").tag(list)
                            }
                        }
                        .pickerStyle(.radioGroup).labelsHidden()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 10)
            }
            .frame(height: 355)
        }
        .padding(16)
        .frame(width: 345)
    }

    private func labelSelection(for tag: String) -> Binding<Bool> {
        Binding {
            selectedLabels.contains(tag)
        } set: { included in
            var updated = selectedLabels
            if included { updated.insert(tag) }
            else { updated.remove(tag) }
            storedLabels = updated.sorted().joined(separator: ",")
        }
    }

    private func filterSection<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(name).font(.subheadline.weight(.semibold))
            content()
        }
    }
}

struct ReminderForm: View {
    @ObservedObject var manager: TimeManager
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var list: String
    @State private var notes = ""
    @State private var due: Date
    @State private var hasDue: Bool
    @State private var allDay = false
    @State private var frequency = ReminderRepeatFrequency.none
    @State private var repeatInterval = 1
    @State private var weekdays: Set<Int> = []
    @State private var hasRepeatEnd = false
    @State private var repeatEndDate = Date.now
    private let planID: UUID?

    init(manager: TimeManager, plan: WorkPlan? = nil) {
        self.manager = manager
        planID = plan?.id
        _title = State(initialValue: plan?.title ?? "")
        _list = State(initialValue: manager.preferredReminderList)
        let now = Date.now
        let planReminder = plan.map { $0.start.addingTimeInterval(-30 * 60) }
        _due = State(initialValue: planReminder ?? now.addingTimeInterval(600))
        _hasDue = State(initialValue: planReminder != nil)
    }

    private var firstWeekday: Int { localCalendar.component(.weekday, from: due) }
    private var repeatEndMinimum: Date { localCalendar.startOfDay(for: due) }
    private var canSave: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var repeatUnit: String {
        switch frequency {
        case .daily: return "天"
        case .weekly: return "周"
        case .monthly: return "个月"
        case .yearly: return "年"
        case .none: return ""
        }
    }

    private var repeatOptions: some View {
        Group {
            Picker("重复", selection: $frequency) {
                ForEach(ReminderRepeatFrequency.allCases) { Text($0.rawValue).tag($0) }
            }
            if frequency != .none {
                Stepper("每 \(repeatInterval) \(repeatUnit)", value: $repeatInterval, in: 1...99)
                if frequency == .weekly {
                    HStack(spacing: 7) {
                        Text("重复星期")
                        ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
                            let names = ["日", "一", "二", "三", "四", "五", "六"]
                            Toggle(names[day - 1], isOn: Binding(
                                get: { day == firstWeekday || weekdays.contains(day) },
                                set: { selected in
                                    if selected { weekdays.insert(day) }
                                    else { weekdays.remove(day) }
                                }
                            ))
                            .toggleStyle(.button)
                            .disabled(day == firstWeekday)
                            .accessibilityLabel("星期\(names[day - 1])")
                            .help(day == firstWeekday ? "首次提醒的星期" : "额外重复的星期")
                        }
                    }
                }
                Toggle("设置重复结束日期", isOn: $hasRepeatEnd)
                if hasRepeatEnd {
                    DatePicker("结束日期", selection: $repeatEndDate, in: repeatEndMinimum..., displayedComponents: .date)
                }
            }
        }
        .onChange(of: due, initial: true) { _, _ in
            repeatEndDate = max(repeatEndDate, repeatEndMinimum)
        }
    }

    var body: some View {
        Form {
            TaskTitleField(label: "待办标题", title: $title, history: manager.taskTitleHistory,
                           focusOnAppear: true, submit: save)
            Picker("保存到", selection: $list) {
                Text("苹果提醒事项默认列表").tag("")
                ForEach(manager.reminderLists.filter(\.allowsContentModifications), id: \.calendarIdentifier) { calendar in
                    Text(calendar.title).tag(calendar.calendarIdentifier)
                }
            }
            Toggle("设置日期", isOn: $hasDue)
            if hasDue {
                Toggle("全天", isOn: $allDay)
                DatePicker(allDay ? "提醒日期" : "提醒时间", selection: $due,
                           displayedComponents: allDay ? [.date] : [.date, .hourAndMinute])
                if !allDay, due <= .now {
                    Text("这个时间已过。需要通知时，请改成未来的时间。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                repeatOptions
            }
            TextField("备注（选填，可写 #待读）", text: $notes, axis: .vertical).lineLimit(2...4)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("加入苹果提醒事项", action: save)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func save() {
        guard canSave else { return }
        let recurrence = hasDue ? frequency.rule(interval: repeatInterval,
                                                 weekdays: weekdays.union([firstWeekday]),
                                                 through: hasRepeatEnd ? repeatEndDate : nil) : nil
        if manager.addReminder(title: title, due: hasDue ? due : nil, notes: notes,
                               listID: list, planID: planID, allDay: allDay, recurrence: recurrence) { dismiss() }
    }
}

private func openSystemApp(_ name: String) {
    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/\(name).app"))
}

private extension View {
    func cardBackground() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .modifier(InTimeCardSurface(radius: 10))
    }
}

struct InTimeCardSurface: ViewModifier {
    let radius: CGFloat
    @Environment(\.inTimeTheme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        content
            .background(theme.surfaceColor, in: shape)
            .overlay {
                if let border = theme.palette?.border {
                    shape.strokeBorder(border).allowsHitTesting(false)
                } else {
                    shape.strokeBorder(.quaternary).allowsHitTesting(false)
                }
            }
    }
}
