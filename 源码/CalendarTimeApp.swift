import Charts
import EventKit
import SwiftUI
import UserNotifications

@main
struct CalendarTimeApp: App {
    @StateObject private var manager = TimeManager()

    var body: some Scene {
        Window("苹果日历时间管理", id: "main") {
            MainView(manager: manager)
                .environment(\.timeZone, localCalendar.timeZone)
        }
        .defaultSize(width: 920, height: 710)

        MenuBarExtra {
            TimerMenu(manager: manager)
        } label: {
            if manager.menuBarTitle.isEmpty {
                Label("苹果日历时间管理", systemImage: "timer").labelStyle(.iconOnly)
            } else {
                Text(manager.menuBarTitle)
            }
        }
    }
}

private struct TimerMenu: View {
    @ObservedObject var manager: TimeManager
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let active = manager.active {
            Text(active.title)
            Button(active.timer.runningSince == nil ? "继续计时" : "暂停计时") { manager.togglePause() }
            Button("结束并记录") { manager.finish() }
                .keyboardShortcut(.return, modifiers: [])
        } else if let rest = manager.focusBreak {
            if let clock = rest.clock {
                Button(clock.runningSince == nil ? "继续休息" : "暂停休息") { manager.togglePause() }
            } else {
                Button("开始 \(rest.minutes) 分钟休息") { manager.startBreak() }
            }
            Button("跳过休息") { manager.skipBreak() }
        } else {
            Menu("开始正计时") {
                ForEach(manager.categories) { category in
                    Button(category.name) { manager.start(category) }
                }
            }
            Button("开始番茄倒计时") {
                manager.start(manager.selectedCategory, preset: manager.selectedPreset ?? .standard)
            }
        }
        Divider()
        Button("打开时间管理") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("退出") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

private enum Screen: String, CaseIterable, Identifiable {
    case today = "今日"
    case planning = "规划"
    case review = "复盘"
    case settings = "设置"

    var id: Self { self }
}

private struct MainView: View {
    @ObservedObject var manager: TimeManager
    @State private var screen = Screen.today
    @State private var showingCalendarSetup = false
    @State private var addingRecord = false
    @State private var addingReminder = false
    @State private var title = ""
    @State private var editingRecord: Activity?
    @State private var editingReflection: UUID?
    @State private var editingPlan: WorkPlan?
    @State private var planDay = Date.now
    @State private var addingCategory = false
    @State private var categoryName = ""
    @Environment(\.controlActiveState) private var controlState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if screen == .planning {
                PlanningView(manager: manager, date: $planDay) { editingPlan = $0 }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        Group {
                            switch screen {
                            case .today: today
                            case .planning: EmptyView()
                            case .review: ReviewView(manager: manager) { editingRecord = $0 }
                            case .settings: SettingsView(manager: manager)
                            }
                        }
                        .frame(maxWidth: 1050)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 30)
                        .padding(.vertical, 24)
                    }
                    .onChange(of: editingReflection) { _, value in
                        if let value { proxy.scrollTo(value, anchor: .center) }
                    }
                }
            }
            if !manager.status.isEmpty || manager.pendingCount > 0 {
                Divider()
                HStack(spacing: 12) {
                    if !manager.status.isEmpty { Text(manager.status) }
                    Spacer()
                    if manager.pendingCount > 0 {
                        Button("\(manager.pendingCount) 条待同步") { screen = .settings }
                            .buttonStyle(.borderless)
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 30)
                .padding(.vertical, 9)
            }
        }
        .frame(minWidth: 720, minHeight: 570)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: controlState) { _, state in
            if state == .key { manager.refresh() }
        }
        .alert("时间管理", isPresented: Binding(
            get: { manager.problem != nil }, set: { if !$0 { manager.problem = nil } }
        )) {
            Button("好") { manager.problem = nil }
        } message: {
            Text(manager.problem ?? "")
        }
        .onAppear {
            if manager.offerCalendarSetupOnce() { showingCalendarSetup = true }
        }
        .sheet(isPresented: $showingCalendarSetup) {
            VStack(alignment: .leading, spacing: 13) {
                Text("连接苹果日历和提醒事项").font(.headline)
                Text("显示计划日程和到期提醒，并把计时记录写入分类日历。macOS 会分别请你确认日历与提醒事项的访问权限。")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("稍后") { showingCalendarSetup = false }.keyboardShortcut(.cancelAction)
                    Button("连接") {
                        showingCalendarSetup = false
                        manager.connectCalendarServices()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 420)
        }
        .sheet(isPresented: $addingRecord) { PastRecordForm(manager: manager) }
        .sheet(isPresented: $addingReminder) { ReminderForm(manager: manager) }
        .sheet(item: $editingRecord) { PastRecordForm(manager: manager, record: $0) }
        .sheet(item: $editingPlan) { PlanForm(manager: manager, plan: $0) }
        .sheet(isPresented: $addingCategory) {
            VStack(alignment: .leading, spacing: 14) {
                Text("新增分类").font(.headline)
                TextField("分类名称", text: $categoryName).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { addingCategory = false }.keyboardShortcut(.cancelAction)
                    Button("添加") {
                        if manager.addCategory(categoryName) != nil { addingCategory = false }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(categoryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || categoryName.count > 24)
                }
            }
            .padding(20).frame(width: 350)
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 5) {
                Text("时间管理").font(.system(size: 27, weight: .semibold))
                Text(calendarDate(.now, format: "M 月 d 日 EEEE"))
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
            }
            Spacer()
            Picker("视图", selection: $screen) {
                ForEach(Screen.allCases) { item in Text(item.rawValue).tag(item) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 288)
            .controlSize(.large)
        }
        .padding(.horizontal, 30)
        .padding(.vertical, 17)
    }

    private var today: some View {
        VStack(alignment: .leading, spacing: 18) {
            timerCard
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 18) {
                    planCard
                    remindersCard
                }
                .frame(maxWidth: .infinity)
                activityCard.frame(maxWidth: .infinity)
            }
        }
    }

    private var timerCard: some View {
        FocusCard(manager: manager, title: $title) {
            categoryName = ""
            addingCategory = true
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
                Button("打开规划", systemImage: "calendar") { screen = .planning }
            }
            HStack(spacing: 8) {
                PlanningDatePicker(label: "计划日期", selection: $planDay)
                Button("今天") { planDay = .now }.buttonStyle(.borderless)
            }
            ForEach(plans) { plan in
                HStack(spacing: 9) {
                    Text("\(calendarDate(plan.start, format: "HH:mm"))–\(calendarDate(plan.end, format: "HH:mm"))")
                        .monospacedDigit().foregroundStyle(.secondary)
                    Text(plan.title)
                    Spacer()
                    Button { editingPlan = plan } label: { Image(systemName: "pencil") }
                        .accessibilityLabel("编辑计划 \(plan.title)").buttonStyle(.borderless)
                    Button {
                        manager.start(plan.category, title: plan.title, preset: manager.selectedPreset, planID: plan.id)
                    } label: { Image(systemName: "play.circle.fill") }
                    .accessibilityLabel("开始计时 \(plan.title)").buttonStyle(.borderless).disabled(!canStart)
                }
            }
            if plans.isEmpty {
                Text("这一天还没有计划时段。").foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Text("苹果日历").font(.subheadline.weight(.semibold))
                Spacer()
                Button("打开日历", systemImage: "arrow.up.right") { openSystemApp("Calendar") }
                    .buttonStyle(.borderless)
            }
            if !manager.hasCalendarAccess {
                Button("连接苹果日历") { manager.requestCalendar() }
            } else if manager.plannedEvents.isEmpty {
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
                    }
                }
            }
        }
        .padding(16)
        .cardBackground()
    }

    private var remindersCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("今日安排与提醒").font(.headline)
                Spacer()
                Button("打开提醒事项", systemImage: "arrow.up.right") { openSystemApp("Reminders") }
                    .buttonStyle(.borderless)
            }
            if manager.remindersAccess != .fullAccess {
                Button("连接提醒事项") { manager.requestReminders() }
            } else {
                if manager.dueReminders.isEmpty {
                    Text("没有今天到期或已逾期的提醒。").foregroundStyle(.secondary)
                }
                ForEach(manager.dueReminders, id: \.calendarItemIdentifier) { reminder in
                    HStack {
                        Button {
                            manager.complete(reminder)
                        } label: {
                            Image(systemName: "circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("完成 \(reminder.title ?? "提醒事项")")
                        VStack(alignment: .leading, spacing: 3) {
                            Button(reminder.title ?? "提醒事项") {
                                manager.start(manager.selectedCategory, title: reminder.title ?? "提醒事项",
                                              preset: manager.selectedPreset)
                            }
                            .buttonStyle(.plain).disabled(!canStart)
                            if let notes = reminder.notes, !notes.isEmpty {
                                Text(notes).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        Button {
                            manager.start(manager.selectedCategory, title: reminder.title ?? "提醒事项",
                                          preset: manager.selectedPreset)
                        } label: { Image(systemName: "play.circle.fill") }
                        .accessibilityLabel("开始计时 \(reminder.title ?? "提醒事项")")
                        .buttonStyle(.borderless).disabled(!canStart)
                    }
                }
                Button("添加今日安排", systemImage: "plus") { addingReminder = true }
            }
        }
        .padding(16)
        .cardBackground()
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
                                editingReflection: $editingReflection) { editingRecord = record }
                        .id(record.id)
                }
            }
        }
        .padding(16)
        .cardBackground()
    }
}

private struct FocusCard: View {
    @ObservedObject var manager: TimeManager
    @Binding var title: String
    let addCategory: () -> Void
    let addRecord: () -> Void
    let writeReflection: (Activity) -> Void
    @Environment(\.colorScheme) private var scheme

    private var idle: Bool { manager.active == nil && manager.focusBreak == nil }
    private var isRest: Bool { manager.focusBreak != nil }
    private var clock: FocusClock? { manager.active?.timer ?? manager.focusBreak?.clock }
    private var preset: FocusPreset? { idle ? manager.selectedPreset : manager.active?.preset }
    private var target: TimeInterval? { manager.focusBreak?.target ?? preset?.target }
    private var elapsed: TimeInterval { clock?.elapsed(at: manager.timerNow) ?? 0 }
    private var paused: Bool { clock != nil && clock?.runningSince == nil }
    private var paper: Color { tone(light: 0xf9f7ef, dark: 0x17231f) }
    private var ink: Color { tone(light: 0x172c26, dark: 0xf2f5ef) }
    private var muted: Color { tone(light: 0x4c6258, dark: 0xb3c5ba) }
    private var accent: Color {
        isRest ? tone(light: 0x9a693a, dark: 0xd1a875) : tone(light: 0x3e7961, dark: 0x8ec9a9)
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
                            .background(tone(light: 0xeeeee4, dark: 0x24362e), in: Capsule())
                    }
                    Button("补记", systemImage: "plus", action: addRecord).buttonStyle(.borderless)
                }
                if idle {
                    Picker("计时模式", selection: Binding(
                        get: { manager.selectedPreset != nil },
                        set: { manager.selectedPreset = $0 ? .standard : nil }
                    )) {
                        Text("番茄倒计时").tag(true)
                        Text("正计时").tag(false)
                    }
                    .labelsHidden().pickerStyle(.segmented)
                    HStack(spacing: 8) {
                        TextField("工作内容", text: $title).textFieldStyle(.roundedBorder)
                            .onSubmit { begin() }
                        Picker("分类", selection: $manager.selectedCategory) {
                            ForEach(manager.categories) { Text($0.name).tag($0) }
                        }.labelsHidden().frame(maxWidth: 125)
                        Button("新增分类", systemImage: "plus.circle", action: addCategory)
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                            .help("新增分类")
                    }
                    if let preset {
                        Picker("专注 / 休息（分钟）", selection: Binding(
                            get: { preset }, set: { manager.selectedPreset = $0 }
                        )) {
                            ForEach(FocusPreset.allCases) { Text($0.label).tag($0) }
                        }.pickerStyle(.segmented)
                    }
                } else if let active = manager.active {
                    HStack(spacing: 8) {
                        CategoryDot(category: active.category)
                        Text(active.title).font(.title3.weight(.medium)).lineLimit(2)
                    }
                    Text(active.category.name).foregroundStyle(muted)
                } else {
                    Text("休息 \(manager.focusBreak?.minutes ?? 0) 分钟").font(.title3.weight(.medium))
                }
                HStack {
                    if idle {
                        primary(preset == nil ? "开始计时" : "开始专注", icon: "play.fill") { begin() }
                    } else if isRest, clock == nil {
                        primary("开始休息", icon: "play.fill") { manager.startBreak() }
                    } else {
                        primary(paused ? "继续" : "暂停", icon: paused ? "play.fill" : "pause.fill") {
                            manager.togglePause()
                        }
                    }
                    if isRest {
                        Button("跳过休息") { manager.skipBreak() }
                    } else if !idle {
                        Button("结束并记录") { manager.finish() }
                    }
                    if manager.active == nil, let id = manager.latestFinishedID,
                       let record = manager.log.records.first(where: { $0.id == id }), record.reflection == nil {
                        Button("写执行心得", systemImage: "square.and.pencil") { writeReflection(record) }
                            .help(record.title)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 24).padding(.vertical, 20)
        .foregroundStyle(ink)
        .background(paper, in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(tone(light: 0xdddcd2, dark: 0x3a4b43)).allowsHitTesting(false) }
    }

    private var dial: some View {
        let remaining = target.map { max(0, $0 - elapsed) }
        let progress = target.map { max(0, min(1, 1 - elapsed / $0)) }
            ?? (elapsed.truncatingRemainder(dividingBy: 1500) / 1500)
        let phase = idle ? (target == nil ? "准备计时" : "准备专注")
            : (paused ? "已暂停" : (isRest ? (clock == nil ? "专注完成" : "休息中") : "专注中"))
        return ZStack {
            Circle().stroke(tone(light: 0xdce7da, dark: 0x344b40), lineWidth: 7)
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

    private func primary(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.callout.weight(.semibold))
                .padding(.horizontal, 16).padding(.vertical, 8)
                .foregroundStyle(tone(light: 0xfffdf5, dark: 0x12271d))
                .background(tone(light: 0x244f41, dark: 0xa8d7bf), in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain)
    }

    private func tone(light: Int, dark: Int) -> Color {
        let hex = scheme == .dark ? dark : light
        return Color(red: Double(hex >> 16) / 255,
                     green: Double((hex >> 8) & 255) / 255,
                     blue: Double(hex & 255) / 255)
    }

    private func begin() {
        manager.start(manager.selectedCategory, title: title, preset: manager.selectedPreset)
        if manager.active != nil { title = "" }
    }
}

private struct ActivityRow: View {
    @ObservedObject var manager: TimeManager
    let record: Activity
    let interval: DateInterval
    @Binding var editingReflection: UUID?
    let edit: () -> Void
    @State private var draft = ""
    @FocusState private var reflectionFocused: Bool

    private var isEditing: Bool { editingReflection == record.id }

    var body: some View {
        let start = calendarDate(max(record.start, interval.start), format: "HH:mm")
        let end = calendarDate(min(record.end, interval.end), format: "HH:mm")
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                CategoryDot(category: record.category)
                Text("\(start)–\(end)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.title)
                    Text(record.category.name).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(durationText(record.duration(in: interval)))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button(action: edit) { Image(systemName: "pencil") }
                    .buttonStyle(.borderless).accessibilityLabel("编辑记录 \(record.title)")
            }
            Group {
                if isEditing { reflectionEditor }
                else if let reflection = record.reflection { reflectionCard(reflection) }
                else {
                    Button("写心得", systemImage: "square.and.pencil") { editingReflection = record.id }
                        .font(.caption).buttonStyle(.borderless)
                        .accessibilityLabel("写心得 \(record.title)")
                }
            }
            .padding(.leading, 16)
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
                Text("执行心得").font(.caption.weight(.semibold))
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

private struct ReviewView: View {
    @ObservedObject var manager: TimeManager
    let edit: (Activity) -> Void
    @State private var period = ReviewPeriod.day
    @State private var date = Date.now
    @State private var editingReflection: UUID?

    var body: some View {
        let summary = ReviewSummary(period: period, date: date, records: manager.log.records)
        let plans = manager.plans.filter { $0.start < summary.interval.end && $0.end > summary.interval.start }
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Picker("复盘周期", selection: $period) {
                    ForEach(ReviewPeriod.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 132)
                Button { move(-1) } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("上一周期")
                Text(period.label(at: date)).monospacedDigit().font(.headline)
                Button { move(1) } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel("下一周期")
                    .disabled(period.interval(at: date).end > Date.now)
                Button("本期") { date = .now }
                Spacer()
                Button("生成并打开复盘", systemImage: "square.and.pencil") {
                    manager.export(period, date: date, open: true)
                }
                .buttonStyle(.borderedProminent)
            }
            if !plans.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("计划与实际").font(.headline)
                    ForEach(plans) { plan in
                        let actual = plan.actual(in: summary.interval, records: manager.log.records)
                        let format = period == .day ? "HH:mm" : "M-d HH:mm"
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(calendarDate(plan.start, format: format))–\(calendarDate(plan.end, format: format))　\(plan.title) · 计划 \(durationText(plan.end.timeIntervalSince(plan.start)))")
                                .font(.subheadline.weight(.medium))
                            if actual.isEmpty {
                                Text("暂无实际计时").foregroundStyle(.secondary)
                            }
                            ForEach(actual, id: \.record.id) { item in
                                Text("\(item.record.planID == plan.id ? "按此计划启动" : "时段内的其他活动")　\(item.record.title) · \(durationText(item.seconds))")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(16).cardBackground()
            }
            if summary.records.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("本期还没有计时记录").font(.headline)
                    Text("可以生成复盘笔记，写下计划或补记后再回来查看。")
                        .foregroundStyle(.secondary)
                }
                .padding(18)
                .cardBackground()
            } else {
                distribution(summary)
                if period != .day { trend(summary) }
                let timeline = period == .month ? summary.records.filter { $0.reflection != nil } : summary.records
                if !timeline.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("时间轴").font(.headline)
                        ForEach(timeline) { record in
                            if period != .day {
                                Text(calendarDate(record.start, format: "M 月 d 日"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            ActivityRow(manager: manager, record: record, interval: summary.interval,
                                        editingReflection: $editingReflection) { edit(record) }
                        }
                    }
                    .padding(16)
                    .cardBackground()
                }
            }
        }
    }

    private func move(_ direction: Int) {
        let origin = period.interval(at: date).start
        date = localCalendar.date(byAdding: period.component, value: direction, to: origin) ?? date
    }

    private func distribution(_ summary: ReviewSummary) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("按类别分布").font(.headline)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(durationText(summary.total)).font(.system(size: 28, weight: .semibold))
                Text("\(summary.records.count) 段记录").foregroundStyle(.secondary)
            }
            ForEach(summary.categories) { row in
                HStack(spacing: 10) {
                    Text(row.category.name).frame(width: 42, alignment: .leading)
                    GeometryReader { geometry in
                        Capsule().fill(.quaternary)
                        Capsule().fill(Color(nsColor: colorForCategory(row.category)))
                            .frame(width: geometry.size.width * row.seconds / max(summary.total, 1))
                    }
                    .frame(height: 9)
                    Text(durationText(row.seconds))
                        .monospacedDigit()
                        .frame(width: 118, alignment: .trailing)
                    Text("\(Int((row.seconds / summary.total * 100).rounded()))%")
                        .monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }
            }
        }
        .padding(16)
        .cardBackground()
    }

    private func trend(_ summary: ReviewSummary) -> some View {
        let dayCount = localCalendar.dateComponents([.day], from: summary.interval.start, to: summary.interval.end).day ?? 0
        let days = (0..<dayCount).compactMap {
            localCalendar.date(byAdding: .day, value: $0, to: summary.interval.start)
        }
        return VStack(alignment: .leading, spacing: 9) {
            Text("每日趋势").font(.headline)
            Chart(days, id: \.self) { day in
                let interval = ReviewPeriod.day.interval(at: day)
                let seconds = ReviewSummary(period: .day, date: interval.start, records: summary.records).total
                BarMark(x: .value("日期", day, unit: .day),
                        y: .value("小时", seconds / 3600))
                    .foregroundStyle(Color(nsColor: colorForCategory(.research)))
                    .accessibilityLabel(calendarDate(day))
                    .accessibilityValue(durationText(seconds))
            }
            .chartYAxisLabel("小时")
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: period == .week ? 7 : 6)) {
                    AxisTick()
                    AxisValueLabel(format: .dateTime.month().day())
                }
            }
            .frame(height: 145)
        }
        .padding(16)
        .cardBackground()
    }
}

private struct SettingsView: View {
    @ObservedObject var manager: TimeManager

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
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

            VStack(alignment: .leading, spacing: 10) {
                Toggle("正计时每满 25 分钟提醒", isOn: $manager.focusRemindersEnabled)
                Text("暂停期间不累计，恢复后继续计算。番茄倒计时会在专注或休息结束时提醒。")
                    .foregroundStyle(.secondary)
                if manager.focusRemindersEnabled, !manager.hasNotificationAccess {
                    if manager.notificationAccess == .denied {
                        Text("请在系统设置的「通知」中允许发送通知。")
                            .foregroundStyle(.secondary)
                    } else {
                        Button("允许计时通知") { manager.requestFocusNotificationPermission() }
                    }
                }
            }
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
    @ObservedObject var manager: TimeManager
    @Environment(\.dismiss) private var dismiss
    private let record: Activity?
    @State private var category: ActivityCategory
    @State private var title: String
    @State private var start: Date
    @State private var end: Date
    @State private var reflection: String

    init(manager: TimeManager, record: Activity? = nil) {
        self.manager = manager
        self.record = record
        _category = State(initialValue: record?.category ?? manager.selectedCategory)
        _title = State(initialValue: record?.title ?? "")
        _start = State(initialValue: record?.start ?? .now.addingTimeInterval(-1800))
        _end = State(initialValue: record?.end ?? .now)
        _reflection = State(initialValue: record?.reflection ?? "")
    }

    var body: some View {
        Form {
            Text(record == nil ? "补记" : "编辑记录").font(.headline)
            TextField("工作内容", text: $title)
            Picker("分类", selection: $category) {
                ForEach(manager.categories) { Text($0.name).tag($0) }
            }
            DatePicker("开始", selection: $start, in: ...Date.now)
            DatePicker("结束", selection: $end, in: ...Date.now)
            if let record, record.spans.count > 1 {
                Text("调整起止时间时，区间内的暂停仍保留。").font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("执行心得（选填）").font(.subheadline.weight(.medium))
                Text("这次完成了什么？哪里卡住了？下一次可以怎么做？")
                    .font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $reflection)
                    .font(.body).frame(minHeight: 105)
                    .accessibilityLabel("执行心得")
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary).allowsHitTesting(false) }
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    if let record {
                        if manager.editRecord(record, category: category, title: title, from: start, to: end, reflection: reflection) { dismiss() }
                    } else {
                        let count = manager.log.records.count
                        manager.addPast(category: category, title: title, from: start, to: end, reflection: reflection)
                        if manager.log.records.count > count { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(end <= start)
            }
        }
        .padding(20)
        .frame(width: 470)
    }
}

struct PlanningDatePicker: View {
    let label: String
    @Binding var selection: Date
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
            .frame(width: 184, height: 27)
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
        input = calendarDate(selection, format: "yyyy 年 M 月 d 日")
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

private struct PlanForm: View {
    @ObservedObject var manager: TimeManager
    @Environment(\.dismiss) private var dismiss
    @State var plan: WorkPlan

    var body: some View {
        Form {
            TextField("计划名称", text: $plan.title)
            Picker("分类", selection: $plan.category) {
                ForEach(manager.categories) { Text($0.name).tag($0) }
            }
            DatePicker("计划开始", selection: $plan.start)
            DatePicker("计划结束", selection: $plan.end)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存计划") {
                    plan.title = plan.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if manager.savePlan(plan) { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(plan.end <= plan.start || plan.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20).frame(width: 450)
    }
}

private struct ReminderForm: View {
    @ObservedObject var manager: TimeManager
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var notes = ""
    @State private var due = Date.now.addingTimeInterval(600)

    var body: some View {
        Form {
            TextField("工作内容", text: $title)
            TextField("安排详情（选填）", text: $notes, axis: .vertical).lineLimit(2...5)
            DatePicker("提醒时间", selection: $due)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("添加") {
                    manager.addReminder(title: title, due: due, notes: notes)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

private func openSystemApp(_ name: String) {
    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/\(name).app"))
}

private extension View {
    func cardBackground() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary, lineWidth: 1).allowsHitTesting(false) }
    }
}
