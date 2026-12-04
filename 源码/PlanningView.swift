import EventKit
import SwiftUI

private let planningSpace = "planning-workspace"
private let planningHourHeight: CGFloat = 66

private enum PlanningFrame: Hashable { case canvas, viewport }

private struct PlanningFrames: PreferenceKey {
    static let defaultValue: [PlanningFrame: CGRect] = [:]

    static func reduce(value: inout [PlanningFrame: CGRect], nextValue: () -> [PlanningFrame: CGRect]) {
        value.merge(nextValue()) { _, next in next }
    }
}

private struct PlanningFrameReader: View {
    let region: PlanningFrame

    var body: some View {
        GeometryReader { geometry in
            Color.clear.preference(key: PlanningFrames.self,
                                   value: [region: geometry.frame(in: .named(planningSpace))])
        }
    }
}

private enum PlanningMode: String, CaseIterable, Identifiable {
    case day = "日"
    case week = "周"
    case agenda = "清单"

    var id: Self { self }
}

private enum PlanningContent: String, CaseIterable, Identifiable {
    case planning = "纯规划"
    case combined = "规划＋实际"
    case actual = "实际"

    var id: Self { self }
    var title: String { self == .planning ? "规划" : rawValue }
}

private struct PlanningEntry: Identifiable {
    let id: String
    let title: String
    let interval: DateInterval
    let plan: WorkPlan?
    let event: EKEvent?
    let actual: Activity?
    let allDay: Bool

    init(_ plan: WorkPlan) {
        id = plan.id.uuidString
        title = plan.title
        interval = DateInterval(start: plan.start, end: plan.end)
        self.plan = plan
        event = nil
        actual = nil
        allDay = false
    }

    init(_ event: EKEvent, occurrence: Int) {
        id = "calendar-\(occurrence)"
        title = event.title ?? "日历事件"
        interval = DateInterval(start: event.startDate, end: max(event.endDate, event.startDate.addingTimeInterval(60)))
        plan = nil
        self.event = event
        actual = nil
        allDay = event.isAllDay
    }

    init(_ slice: PlanningActualSlice) {
        id = slice.id
        title = slice.record.title
        interval = slice.interval
        plan = nil
        event = nil
        actual = slice.record
        allDay = false
    }

    var tint: Color {
        guard let hex = (plan?.category ?? actual?.category)?.hex else { return .secondary }
        return Color(red: Double(hex >> 16) / 255,
                     green: Double((hex >> 8) & 255) / 255,
                     blue: Double(hex & 255) / 255)
    }
}

struct PlanningView: View {
    @ObservedObject var manager: TimeManager
    @Binding var date: Date
    let delete: (ScheduledDeletion) -> Void
    let editRecord: (Activity) -> Void
    let edit: (WorkPlan) -> Void

    @AppStorage("planningViewMode") private var mode = PlanningMode.day
    @AppStorage("planningAgendaPeriod") private var agendaPeriod = ReviewPeriod.week
    @AppStorage("planningContent") private var content = PlanningContent.combined
    @AppStorage("planningDisplayedHours") private var storedHours = "0-24"
    @State private var showingHours = false
    @State private var firstHour = 0
    @State private var lastHour = 24
    @State private var calendarEntries: [PlanningEntry] = []
    @State private var draft: WorkPlan?
    @State private var showingReminders = true
    @State private var addingReminder = false
    @AppStorage("planningReminderScope") private var reminderScope = ReminderScope.all
    @AppStorage("visibleReminderList") private var reminderList = ""
    @AppStorage("visibleReminderLabel") private var reminderLabels = ""
    @State private var frames: [PlanningFrame: CGRect] = [:]
    @GestureState private var reminderPoint: CGPoint?

    private var days: [PlanningDay] { PlanningDay.days(in: visibleRange) }

    private var displayedHours: Range<Int> {
        let parts = storedHours.split(separator: "-")
        guard parts.count == 2, let first = Int(parts[0]), let last = Int(parts[1]),
              first >= 0, first < last, last <= 24 else { return 0..<24 }
        return first..<last
    }

    private var visiblePeriod: ReviewPeriod {
        switch mode {
        case .day: return .day
        case .week: return .week
        case .agenda: return agendaPeriod
        }
    }

    private var visibleRange: DateInterval { visiblePeriod.interval(at: date) }
    private var canStart: Bool { manager.active == nil && manager.focusBreak == nil }

    private var showsPlanning: Bool { mode == .agenda || content != .actual }

    private var visibleEntries: [PlanningEntry] {
        let range = visibleRange
        let planned = showsPlanning
            ? manager.plans.filter { $0.start < range.end && $0.end > range.start }.map(PlanningEntry.init) + calendarEntries
            : []
        guard mode != .agenda, content != .planning else { return planned }
        return planned + PlanningActualSlice.visible(in: range, records: manager.log.records).map(PlanningEntry.init)
    }

    var body: some View {
        let entries = visibleEntries
        VStack(alignment: .leading, spacing: 13) {
            toolbar
            if mode == .agenda { agendaToolbar } else { contentPicker }
            HStack(alignment: .top, spacing: 12) {
                Group {
                    if mode == .agenda {
                        agenda(entries)
                    } else {
                        PlanningGrid(days: days, entries: entries, hours: displayedHours,
                                     canStart: canStart, canAddPlan: showsPlanning, split: content == .combined,
                                     reminderPreview: reminderPoint.flatMap(reminderSlot),
                                     create: addDraft, save: { _ = manager.savePlan($0) },
                                     edit: edit, editRecord: editRecord, start: start, delete: delete,
                                     showDay: { date = $0; mode = .day })
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary).allowsHitTesting(false) }

                if showsPlanning && showingReminders { reminders }
            }
            if mode != .agenda {
                HStack {
                    if showsPlanning {
                        Text("在空白处拖出时段 · 拖动计划块移动 · 拉上下边缘调整时长")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    hoursButton
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 13)
        .coordinateSpace(name: planningSpace)
        .onPreferenceChange(PlanningFrames.self) { frames = $0 }
        .task(id: visibleRange) { refreshCalendar() }
        .onReceive(manager.$plannedEvents) { _ in refreshCalendar() }
        .sheet(item: $draft) { QuickPlanForm(manager: manager, plan: $0) }
        .sheet(isPresented: $addingReminder) { ReminderForm(manager: manager) }
    }

    private var toolbar: some View {
        let unit = visiblePeriod == .day ? "天" : visiblePeriod.rawValue
        return HStack(spacing: 9) {
            Button { move(-1) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("前一\(unit)")
            Button { move(1) } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("后一\(unit)")
            Button(visiblePeriod == .day ? "今天" : "本\(unit)") { date = .now }
            PlanningDatePicker(label: "规划日期", selection: $date)
            Picker("规划视图", selection: $mode) {
                ForEach(PlanningMode.allCases) { item in Text(item.rawValue).tag(item) }
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 146)
            Spacer(minLength: 0)
            if showsPlanning {
                Button("添加时段", systemImage: "plus") {
                    let day = PlanningDay(at: date)
                    let minute = day.minute(at: .now)
                    let hours = displayedHours
                    let defaultMinute = hours.contains(9) ? 540 : Double(hours.lowerBound * 60)
                    addDraft(day.slot(at: day.window(for: hours).contains(.now) ? minute : defaultMinute, hours: hours))
                }
                .buttonStyle(.borderedProminent)
                Button {
                    showingReminders.toggle()
                } label: { Image(systemName: "sidebar.right") }
                .accessibilityLabel(showingReminders ? "隐藏提醒侧栏" : "显示提醒侧栏")
                .help(showingReminders ? "隐藏提醒侧栏" : "显示提醒侧栏")
            }
        }
    }

    private var agendaToolbar: some View {
        HStack(spacing: 12) {
            Picker("清单范围", selection: $agendaPeriod) {
                ForEach(ReviewPeriod.allCases) { period in
                    Text("\(period.rawValue)清单").tag(period)
                }
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 234)
            Text(agendaPeriod.label(at: date))
                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private var contentPicker: some View {
        HStack(spacing: 12) {
            Picker("显示内容", selection: $content) {
                ForEach(PlanningContent.allCases) { item in Text(item.title).tag(item) }
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 242)
            if content == .actual {
                Label("实际计时", systemImage: "clock.fill")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var hoursButton: some View {
        let hours = displayedHours
        return Button {
            firstHour = hours.lowerBound
            lastHour = hours.upperBound
            showingHours = true
        } label: {
            Label("\(hourText(hours.lowerBound))–\(hourText(hours.upperBound))", systemImage: "slider.horizontal.3")
                .monospacedDigit()
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("显示时段")
        .accessibilityValue("\(hourText(hours.lowerBound))–\(hourText(hours.upperBound))")
        .help("设置日视图和周视图的显示时段")
        .popover(isPresented: $showingHours, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Text("显示时段").font(.headline)
                Picker("开始", selection: $firstHour) {
                    ForEach(0..<24, id: \.self) { hour in Text(hourText(hour)).tag(hour) }
                }
                Picker("结束", selection: $lastHour) {
                    ForEach(1...24, id: \.self) { hour in Text(hourText(hour)).tag(hour) }
                }
                HStack {
                    Button("显示全天") { applyHours(0, 24) }.buttonStyle(.borderless)
                    Spacer()
                    Button("应用") { applyHours(firstHour, lastHour) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(firstHour >= lastHour)
                }
            }
            .padding(16)
            .frame(width: 238)
        }
    }

    private func applyHours(_ first: Int, _ last: Int) {
        storedHours = "\(first)-\(last)"
        showingHours = false
    }

    private func hourText(_ hour: Int) -> String { String(format: "%02d:00", hour) }

    private var reminders: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("待安排提醒").font(.headline)
                Spacer(minLength: 4)
                if manager.remindersAccess == .fullAccess {
                    Button { addingReminder = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("添加待办")
                        .help("添加待办到苹果提醒事项")
                        .keyboardShortcut("r", modifiers: [.command, .shift])
                }
            }
            if manager.remindersAccess == .fullAccess {
                ReminderFilterButton(manager: manager, scope: $reminderScope, list: $reminderList, storedLabels: $reminderLabels)
                Text(reminderScope.rawValue).font(.caption).foregroundStyle(.secondary)
                let items = manager.filteredReminders(scope: reminderScope, list: reminderList, labels: ReminderLabels.selection(from: reminderLabels))
                if items.isEmpty {
                    Text("当前筛选下没有未完成的提醒。").font(.caption).foregroundStyle(.secondary)
                } else {
                    if mode != .agenda {
                        Text("拖到网格安排 30 分钟").font(.caption).foregroundStyle(.secondary)
                    }
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(items) { entry in
                                let linked = manager.planLinking(entry, on: date)
                                HStack(alignment: .top, spacing: 5) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Label(entry.title, systemImage: "line.3.horizontal").lineLimit(3)
                                        Text(linked.map { "已安排 · \(calendarDate($0.start, format: "HH:mm"))" }
                                             ?? "\(entry.item.calendar.title) · \(entry.dateLabel)")
                                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                    .gesture(reminderGesture(entry))
                                    Button {
                                        if let linked { edit(linked) }
                                        else {
                                            let slot = PlanningDay(at: date).reminderSlot(due: entry.due, hours: displayedHours)
                                            edit(reminderPlan(entry, in: slot))
                                        }
                                    } label: {
                                        Image(systemName: linked == nil ? "calendar.badge.plus" : "link")
                                    }
                                    .buttonStyle(.borderless)
                                    .help(linked == nil ? "安排进规划" : "打开关联计划")
                                    .accessibilityLabel("\(linked == nil ? "安排进规划" : "打开关联计划") \(entry.title)")
                                    if entry.item.calendar.allowsContentModifications {
                                        ScheduleDeleteButton(label: "删除待办 \(entry.title)") { delete(.reminder(entry)) }
                                    }
                                }
                                .font(.callout)
                                .padding(8)
                                .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 7))
                            }
                        }
                    }
                }
            } else {
                Button("连接提醒事项") { manager.requestReminders() }
            }
            Spacer(minLength: 8)
            if !manager.hasCalendarAccess {
                Button("显示苹果日历") { manager.requestCalendar() }
            }
        }
        .padding(12)
        .frame(width: 190).frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary).allowsHitTesting(false) }
    }

    private func agenda(_ entries: [PlanningEntry]) -> some View {
        let dated = manager.filteredReminders(scope: .all, list: reminderList, labels: ReminderLabels.selection(from: reminderLabels))
            .compactMap { entry in entry.due.map { (day: localCalendar.startOfDay(for: $0), entry: entry) } }
        let remindersByDay = Dictionary(grouping: dated, by: \.day)
        let ordered = entries.sorted { $0.interval.start < $1.interval.start }
        let sections = days.compactMap { day -> AgendaDay? in
            let items = ordered.compactMap { item in
                day.clipped(item.interval).map { (entry: item, interval: $0) }
            }
            let due = remindersByDay[day.id, default: []].map(\.entry)
            if agendaPeriod == .month, items.isEmpty, due.isEmpty { return nil }
            return AgendaDay(day: day, items: items, reminders: due)
        }
        return ScrollView {
            if sections.isEmpty {
                Text("这段时间暂无安排").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            } else {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(calendarDate(section.day.id, format: "M 月 d 日 EEEE"))
                                .font(.headline).accessibilityAddTraits(.isHeader)
                            if section.items.isEmpty && section.reminders.isEmpty {
                                Text("暂无安排").font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(section.items, id: \.entry.id) { item in
                                agendaEntry(item.entry, during: item.interval, on: section.day)
                            }
                            if !section.reminders.isEmpty {
                                Text("到期提醒").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                ForEach(section.reminders) { agendaReminder($0) }
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
    }

    private struct AgendaDay: Identifiable {
        let day: PlanningDay
        let items: [(entry: PlanningEntry, interval: DateInterval)]
        let reminders: [ReminderEntry]

        var id: Date { day.id }
    }

    private func agendaEntry(_ item: PlanningEntry, during interval: DateInterval, on day: PlanningDay) -> some View {
        let startTime = calendarDate(interval.start, format: "HH:mm")
        let endTime = interval.end == day.interval.end ? "24:00" : calendarDate(interval.end, format: "HH:mm")
        return HStack(spacing: 10) {
            Text(item.allDay ? "全天" : "\(startTime)–\(endTime)")
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 105, alignment: .leading)
            Circle().fill(item.tint).frame(width: 7, height: 7)
            Text(item.title)
            Spacer()
            if let plan = item.plan {
                Button { start(plan) } label: { Image(systemName: "play.fill") }
                    .accessibilityLabel("开始计时 \(plan.title)").disabled(!canStart)
                Button { edit(plan) } label: { Image(systemName: "pencil") }
                    .accessibilityLabel("编辑计划 \(plan.title)")
                ScheduleDeleteButton(label: "删除计划 \(plan.title)") { delete(.plan(plan)) }
            } else if let event = item.event, event.calendar?.allowsContentModifications == true {
                ScheduleDeleteButton(label: "删除日程 \(item.title)") { delete(.event(event)) }
            }
        }
        .font(.callout).buttonStyle(.borderless)
    }

    private func agendaReminder(_ reminder: ReminderEntry) -> some View {
        HStack(spacing: 10) {
            let time = reminder.item.dueDateComponents?.hour == nil
                ? "全天" : reminder.due.map { calendarDate($0, format: "HH:mm") } ?? "全天"
            Text(time)
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 105, alignment: .leading)
            Image(systemName: "checklist").foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(reminder.title)
                Text(reminder.item.calendar.title).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { manager.complete(reminder.item) } label: { Image(systemName: "circle") }
                .disabled(!reminder.item.calendar.allowsContentModifications)
                .accessibilityLabel("完成提醒 \(reminder.title)")
            if reminder.item.calendar.allowsContentModifications {
                ScheduleDeleteButton(label: "删除待办 \(reminder.title)") { delete(.reminder(reminder)) }
            }
        }
        .font(.callout).buttonStyle(.borderless)
    }

    private func move(_ amount: Int) {
        date = localCalendar.date(byAdding: visiblePeriod.component, value: amount, to: date) ?? date
    }

    private func refreshCalendar() {
        calendarEntries = manager.scheduledEvents(in: visibleRange).enumerated().map {
            PlanningEntry($0.element, occurrence: $0.offset)
        }
    }

    private func addDraft(_ interval: DateInterval) {
        draft = WorkPlan(title: "", category: manager.selectedCategory, start: interval.start, end: interval.end)
    }

    private func reminderPlan(_ entry: ReminderEntry, in slot: DateInterval) -> WorkPlan {
        WorkPlan(title: entry.title, category: manager.selectedCategory, start: slot.start,
                 end: slot.end, reminderLink: entry.planLink)
    }

    private func reminderGesture(_ entry: ReminderEntry) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(planningSpace))
            .updating($reminderPoint) { value, point, _ in point = value.location }
            .onEnded { value in
                guard let interval = reminderSlot(at: value.location) else { return }
                if let linked = manager.planLinking(entry, on: interval.start) {
                    edit(linked)
                } else {
                    draft = reminderPlan(entry, in: interval)
                }
            }
    }

    private func reminderSlot(at point: CGPoint) -> DateInterval? {
        guard mode != .agenda, !days.isEmpty, let canvas = frames[.canvas], let viewport = frames[.viewport],
              canvas.width > 0, canvas.intersection(viewport).contains(point) else { return nil }
        let columns = PlanningGridColumns(width: canvas.width, dayCount: days.count, split: content == .combined)
        guard let column = columns.planningDayIndex(at: point.x - canvas.minX) else { return nil }
        let hours = displayedHours
        let minutes = Double(hours.lowerBound * 60) + Double((point.y - canvas.minY) / planningHourHeight) * 60
        return days[column].slot(at: minutes, hours: hours)
    }

    private func start(_ plan: WorkPlan) {
        manager.startPlan(plan)
    }
}

private struct PlanningGrid: View {
    let days: [PlanningDay]
    let entries: [PlanningEntry]
    let hours: Range<Int>
    let canStart: Bool
    let canAddPlan: Bool
    let split: Bool
    let reminderPreview: DateInterval?
    let create: (DateInterval) -> Void
    let save: (WorkPlan) -> Void
    let edit: (WorkPlan) -> Void
    let editRecord: (Activity) -> Void
    let start: (WorkPlan) -> Void
    let delete: (ScheduledDeletion) -> Void
    let showDay: (Date) -> Void

    @State private var selection: DateInterval?
    @State private var adjustment: WorkPlan?
    private let hourHeight = planningHourHeight
    private let rail: CGFloat = 50
    private let coordinates = "planning-grid"
    private var gridHeight: CGFloat { CGFloat(hours.count) * hourHeight }

    var body: some View {
        VStack(spacing: 0) {
            headlines
            Divider()
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        hourLabels
                        GeometryReader { geometry in
                            surface(columns: PlanningGridColumns(width: geometry.size.width, dayCount: days.count, split: split))
                        }
                        .background { PlanningFrameReader(region: .canvas) }
                        .frame(height: gridHeight)
                    }
                }
                .background { PlanningFrameReader(region: .viewport) }
                .scrollIndicators(.hidden)
                .onAppear { proxy.scrollTo(initialHour, anchor: .top) }
                .onChange(of: hours) { _, _ in
                    clearPreview()
                    proxy.scrollTo(initialHour, anchor: .top)
                }
                .onChange(of: canAddPlan) { _, _ in clearPreview() }
                .onChange(of: split) { _, _ in clearPreview() }
                .onChange(of: days) { _, _ in
                    clearPreview()
                    proxy.scrollTo(initialHour, anchor: .top)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var initialHour: Int {
        if hours != 0..<24 { return hours.lowerBound }
        if days.contains(where: { $0.interval.contains(.now) }) {
            let hour = localCalendar.component(.hour, from: .now)
            return min(17, max(0, hour - 1))
        }
        let first = entries.filter { !$0.allDay }.map { localCalendar.component(.hour, from: $0.interval.start) }.min()
        return max(0, min(8, first ?? 8))
    }

    private var headlines: some View {
        let allDay = entries.filter(\.allDay)
        let rowHeight: CGFloat = (allDay.isEmpty ? 40 : 62) + (split ? 17 : 0)
        return HStack(alignment: .top, spacing: 0) {
            Text("全天").font(.caption2).foregroundStyle(.secondary)
                .opacity(allDay.isEmpty ? 0 : 1)
                .frame(width: rail, height: rowHeight - 4, alignment: .bottom)
            ForEach(days) { day in
                let events = allDay.filter { day.clipped($0.interval) != nil }
                VStack(spacing: 3) {
                    if days.count > 1 {
                        Button(calendarDate(day.id, format: "M/d EEE")) { showDay(day.id) }
                            .buttonStyle(.plain).help("打开这一天的规划")
                    } else {
                        Text(calendarDate(day.id, format: "M 月 d 日 EEEE"))
                    }
                    if split {
                        HStack(spacing: 0) {
                            Text("规划").frame(maxWidth: .infinity)
                            Text("实际").frame(maxWidth: .infinity)
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    }
                    if !allDay.isEmpty {
                        HStack(spacing: 0) {
                            allDayTitles(events)
                            if split { Color.clear.frame(maxWidth: .infinity) }
                        }
                        .frame(height: 16)
                    }
                }
                .font(.callout.weight(.semibold)).lineLimit(1)
                .foregroundStyle(day.interval.contains(.now) ? Color.accentColor : .primary)
                .frame(maxWidth: .infinity, minHeight: rowHeight)
            }
        }
        .background(.quaternary.opacity(0.22))
    }

    private func allDayTitles(_ events: [PlanningEntry]) -> some View {
        Text(events.map(\.title).joined(separator: " · "))
            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            .frame(maxWidth: .infinity)
            .help(events.map(\.title).joined(separator: "\n"))
            .contextMenu {
                ForEach(events) { entry in
                    if let event = entry.event, event.calendar?.allowsContentModifications == true {
                        Button("删除 \(entry.title)…", role: .destructive) { delete(.event(event)) }
                    }
                }
            }
    }

    private var hourLabels: some View {
        VStack(spacing: 0) {
            ForEach(hours, id: \.self) { hour in
                Text(String(format: "%02d:00", hour))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: rail - 8, height: hourHeight, alignment: .topTrailing)
                    .frame(width: rail, alignment: .leading)
                    .id(hour)
            }
        }
        .accessibilityHidden(true)
    }

    private func surface(columns: PlanningGridColumns) -> some View {
        let planned = entries.filter { !$0.allDay && $0.actual == nil }
        let actual = entries.filter { $0.actual != nil }
        return ZStack(alignment: .topLeading) {
            gridLines(columns: columns).allowsHitTesting(false)

            ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                if canAddPlan {
                    Color.clear
                        .frame(width: columns.laneWidth, height: gridHeight)
                        .contentShape(Rectangle())
                        .gesture(drawGesture(columns: columns))
                        .offset(x: columns.origin(for: index))
                        .accessibilityLabel("规划网格")
                }
                ForEach(PlanningPlacement.layout(planned, on: day, hours: hours, interval: \.interval)) { placement in
                    block(placement, day: day, index: index, columns: columns)
                }
                ForEach(PlanningPlacement.layout(actual, on: day, hours: hours, interval: \.interval)) { placement in
                    block(placement, day: day, index: index, columns: columns)
                }
            }

            if let highlighted = adjustment.map({ DateInterval(start: $0.start, end: $0.end) }) ?? selection ?? reminderPreview {
                highlight(highlighted, columns: columns).allowsHitTesting(false)
            }
            TimelineView(.periodic(from: .now, by: 60)) { context in
                if let index = days.firstIndex(where: { $0.window(for: hours).contains(context.date) }) {
                    Rectangle().fill(Color.accentColor).frame(width: columns.dayWidth, height: 1)
                        .offset(x: columns.origin(for: index), y: vertical(days[index].minute(at: context.date)))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(width: columns.width, height: gridHeight, alignment: .topLeading)
        .coordinateSpace(name: coordinates)
    }

    private func gridLines(columns: PlanningGridColumns) -> some View {
        Canvas { context, size in
            var major = Path()
            var minor = Path()
            var separators = Path()
            for hour in 0..<hours.count {
                let y = CGFloat(hour) * hourHeight
                major.move(to: CGPoint(x: 0, y: y))
                major.addLine(to: CGPoint(x: size.width, y: y))
                minor.move(to: CGPoint(x: 0, y: y + hourHeight / 2))
                minor.addLine(to: CGPoint(x: size.width, y: y + hourHeight / 2))
            }
            for index in days.indices {
                let x = columns.origin(for: index)
                major.move(to: CGPoint(x: x, y: 0))
                major.addLine(to: CGPoint(x: x, y: size.height))
                if split {
                    let middle = columns.origin(for: index, actual: true)
                    let actualLane = CGRect(x: middle, y: 0, width: columns.laneWidth, height: size.height)
                    context.fill(Path(actualLane), with: .color(.secondary.opacity(0.035)))
                    separators.move(to: CGPoint(x: middle, y: 0))
                    separators.addLine(to: CGPoint(x: middle, y: size.height))
                }
            }
            context.stroke(major, with: .color(.secondary.opacity(0.24)), lineWidth: 1)
            context.stroke(minor, with: .color(.secondary.opacity(0.13)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            context.stroke(separators, with: .color(.secondary.opacity(0.25)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
        }
    }

    private func block(_ placement: PlanningPlacement<PlanningEntry>, day: PlanningDay,
                       index: Int, columns: PlanningGridColumns) -> some View {
        let startMinute = day.minute(at: placement.interval.start)
        let endMinute = day.minute(at: placement.interval.end)
        let columnWidth = columns.laneWidth / CGFloat(placement.columns)
        let blockWidth = max(1, columnWidth - 6)
        let height = max(12, durationHeight(endMinute - startMinute) - 2)
        let x = columns.origin(for: index, actual: placement.entry.actual != nil)
            + CGFloat(placement.column) * columnWidth + 3
        let y = min(vertical(startMinute) + 1, gridHeight - height)
        let item = placement.entry

        return Group {
            if let plan = item.plan {
                PlanningBlock(plan: plan, tint: item.tint, height: height, compact: blockWidth < 140,
                              showStartGrip: plan.start >= day.window(for: hours).start,
                              showEndGrip: plan.end <= day.window(for: hours).end,
                              canStart: canStart,
                              move: adjustmentGesture(plan, from: day, columns: columns),
                              resizeStart: adjustmentGesture(plan, from: day, columns: columns, edge: .start),
                              resizeEnd: adjustmentGesture(plan, from: day, columns: columns, edge: .end),
                              open: { edit(plan) }, start: { start(plan) }, delete: { delete(.plan(plan)) })
                    .opacity(adjustment?.id == plan.id ? 0.4 : 1)
            } else if let record = item.actual {
                HStack(spacing: 4) {
                    if blockWidth >= 58 { Image(systemName: "clock.fill").accessibilityHidden(true) }
                    Text(item.title)
                }
                    .font(.caption.weight(.semibold)).lineLimit(1)
                    .padding(.horizontal, 5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .clipped()
                    .background(item.tint.opacity(0.28), in: RoundedRectangle(cornerRadius: 5))
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(item.tint.opacity(0.7)).allowsHitTesting(false) }
                    .contentShape(Rectangle())
                    .help("实际 · \(item.title) · \(planningTime(placement.interval))")
                    .accessibilityLabel("实际 · \(item.title) · \(planningTime(placement.interval))")
                    .onTapGesture(count: 2) { editRecord(record) }
                    .contextMenu { Button("编辑计时记录…") { editRecord(record) } }
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "calendar").accessibilityHidden(true)
                    Text(item.title).lineLimit(1)
                }
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 5))
                .help("\(item.title) · \(planningTime(item.interval))")
                .contentShape(Rectangle())
                .gesture(drawGesture(columns: columns))
                .contextMenu {
                    if let event = item.event, event.calendar?.allowsContentModifications == true {
                        Button("删除日程…", role: .destructive) { delete(.event(event)) }
                    }
                }
            }
        }
        .frame(width: blockWidth, height: height)
        .offset(x: x, y: y)
    }

    private func highlight(_ range: DateInterval, columns: PlanningGridColumns) -> some View {
        ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
            if let slice = day.clipped(range, hours: hours) {
                Text(planningTime(slice)).font(.caption2.monospacedDigit()).lineLimit(1)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: max(1, columns.laneWidth - 6), height: max(14, durationHeight(slice.duration / 60)))
                    .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 1) }
                    .offset(x: columns.origin(for: index) + 3, y: vertical(day.minute(at: slice.start)))
            }
        }
    }

    private func drawGesture(columns: PlanningGridColumns) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(coordinates))
            .onChanged { value in
                let day = days[columns.dayIndex(at: value.startLocation.x)]
                selection = day.selection(from: wallMinute(value.startLocation.y), to: wallMinute(value.location.y), hours: hours)
            }
            .onEnded { value in
                let day = days[columns.dayIndex(at: value.startLocation.x)]
                selection = nil
                create(day.selection(from: wallMinute(value.startLocation.y), to: wallMinute(value.location.y), hours: hours))
            }
    }

    private func adjustmentGesture(_ plan: WorkPlan, from source: PlanningDay, columns: PlanningGridColumns,
                                   edge: PlanningEdge? = nil) -> AnyGesture<DragGesture.Value> {
        AnyGesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(coordinates))
            .onChanged { value in
                adjustment = adjusted(plan, value: value, source: source, columns: columns, edge: edge)
            }
            .onEnded { value in
                adjustment = nil
                guard let updated = adjusted(plan, value: value, source: source, columns: columns, edge: edge) else { return }
                if updated.start != plan.start || updated.end != plan.end { save(updated) }
            })
    }

    private func adjusted(_ plan: WorkPlan, value: DragGesture.Value, source: PlanningDay,
                          columns: PlanningGridColumns, edge: PlanningEdge?) -> WorkPlan? {
        let original = DateInterval(start: plan.start, end: plan.end)
        let delta = minute(value.translation.height)
        let result: DateInterval
        if let edge {
            let baseline = edge == .start ? plan.start : plan.end
            result = source.resizing(original, edge: edge, to: source.minute(at: baseline) + delta, hours: hours)
        } else {
            let x = value.location.x
            let target = split ? columns.planningDayIndex(at: x) : columns.dayIndex(at: x)
            guard let target else { return nil }
            result = days[target].moving(original, from: source, offset: delta)
        }
        var updated = plan
        updated.start = result.start
        updated.end = result.end
        return updated
    }

    private func minute(_ y: CGFloat) -> Double { Double(y / hourHeight) * 60 }
    private func wallMinute(_ y: CGFloat) -> Double { Double(hours.lowerBound * 60) + minute(y) }
    private func durationHeight(_ minutes: Double) -> CGFloat { CGFloat(minutes / 60) * hourHeight }
    private func vertical(_ minute: Double) -> CGFloat { durationHeight(minute - Double(hours.lowerBound * 60)) }

    private func clearPreview() {
        selection = nil
        adjustment = nil
    }
}

private struct PlanningBlock: View {
    let plan: WorkPlan
    let tint: Color
    let height: CGFloat
    let compact: Bool
    let showStartGrip: Bool
    let showEndGrip: Bool
    let canStart: Bool
    let move: AnyGesture<DragGesture.Value>
    let resizeStart: AnyGesture<DragGesture.Value>
    let resizeEnd: AnyGesture<DragGesture.Value>
    let open: () -> Void
    let start: () -> Void
    let delete: () -> Void

    var body: some View {
        let gripHeight = min(7, height / 5)
        VStack(spacing: 0) {
            if showStartGrip { grip(gripHeight, action: resizeStart) }
            HStack(spacing: 3) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(plan.title).font(compact ? .caption2.weight(.semibold) : .callout.weight(.medium))
                        .lineLimit(1)
                    if height >= 50 {
                        Text(planningTime(DateInterval(start: plan.start, end: plan.end)))
                            .font(.caption2.monospacedDigit()).lineLimit(1).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                Button(action: start) { Image(systemName: "play.fill").font(.caption2) }
                    .buttonStyle(.plain).disabled(!canStart)
                    .accessibilityLabel("开始计时 \(plan.title)")
                if !compact {
                    Button(action: open) { Image(systemName: "pencil").font(.caption) }
                        .buttonStyle(.plain).accessibilityLabel("编辑计划 \(plan.title)")
                }
            }
            .padding(.horizontal, 5)
            .clipped()
            .contentShape(Rectangle())
            .gesture(move)
            .onTapGesture(count: 2, perform: open)
            if showEndGrip { grip(gripHeight, action: resizeEnd) }
        }
        .frame(maxHeight: .infinity)
        .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .leading) {
            Capsule().fill(tint).frame(width: 3).allowsHitTesting(false)
        }
        .help("\(plan.title) · \(planningTime(DateInterval(start: plan.start, end: plan.end)))")
        .contextMenu {
            Button("编辑计划", action: open)
            Button("开始计时", action: start).disabled(!canStart)
            Button("删除计划…", role: .destructive, action: delete)
        }
    }

    private func grip(_ height: CGFloat, action: AnyGesture<DragGesture.Value>) -> some View {
        ZStack {
            Color.clear
            Capsule().fill(tint.opacity(0.55)).frame(width: 12, height: 2)
        }
        .frame(height: height)
        .contentShape(Rectangle())
        .gesture(action)
        .accessibilityHidden(true)
    }
}

private struct QuickPlanForm: View {
    @ObservedObject var manager: TimeManager
    @Environment(\.dismiss) private var dismiss
    @FocusState private var titleFocused: Bool
    @State var plan: WorkPlan

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("新计划").font(.headline)
            Text("\(calendarDate(plan.start, format: "M 月 d 日 EEEE"))  \(planningTime(DateInterval(start: plan.start, end: plan.end)))")
                .foregroundStyle(.secondary)
            TextField("计划名称", text: $plan.title)
                .textFieldStyle(.roundedBorder)
                .focused($titleFocused)
                .onSubmit(save)
            Picker("类别", selection: $plan.category) {
                ForEach(manager.categories) { Text(manager.categoryName($0)).tag($0) }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20).frame(width: 360)
        .onAppear { titleFocused = true }
    }

    private func save() {
        plan.title = plan.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !plan.title.isEmpty, manager.savePlan(plan) { dismiss() }
    }
}

private func planningTime(_ range: DateInterval) -> String {
    "\(calendarDate(range.start, format: "HH:mm"))–\(calendarDate(range.end, format: "HH:mm"))"
}
