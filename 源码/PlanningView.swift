import Combine
import EventKit
import SwiftUI

private let planningSpace = "planning-workspace"
private let planningHourHeight: CGFloat = 66

private enum PlanningFrame: Hashable { case canvas, viewport, monthDay(Date) }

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

private struct PlanningJump: Equatable {
    let id = UUID()
    let planID: UUID
    let day: Date
    let hour: Int
    let endHour: Int
}

private enum PlanningPresentation: String, CaseIterable, Identifiable {
    case grid = "网格"
    case list = "清单"

    var id: Self { self }
    var title: String { self == .grid ? "时间表" : rawValue }
}

enum PlanningQueuePage {
    case year
    case reminders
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
    @Binding var period: ReviewPeriod
    @Binding var queuePage: PlanningQueuePage?
    @Binding var queueOverride: Bool?
    let delete: (ScheduledDeletion) -> Void
    let editRecord: (Activity) -> Void
    let edit: (WorkPlan) -> Void

    @AppStorage("planningDayWeekPresentation") private var dayWeekPresentation = PlanningView.initialPresentation
    @AppStorage("planningMonthPresentation") private var monthPresentation = PlanningPresentation.list
    @AppStorage("planningContent") private var content = PlanningContent.combined
    @AppStorage("planningDisplayedHours") private var storedHours = "0-24"
    @AppStorage("planningQueueWidth") private var storedQueueWidth = 220.0
    @ScaledMetric(relativeTo: .callout) private var monthDayLabelHeight = 17.0
    @ScaledMetric(relativeTo: .caption2) private var monthItemHeight = 15.0
    @State private var showingHours = false
    @State private var firstHour = 0
    @State private var lastHour = 24
    @State private var calendarEntries: [PlanningEntry] = []
    @State private var planJump: PlanningJump?
    @State private var cycleDraft: CycleEdit?
    @State private var cycleDeletion: CycleEdit?
    @State private var addingReminder = false
    @AppStorage("planningReminderScope") private var reminderScope = ReminderScope.all
    @AppStorage("visibleReminderList") private var reminderList = ""
    @AppStorage("visibleReminderLabel") private var reminderLabels = ""
    @State private var frames: [PlanningFrame: CGRect] = [:]
    @GestureState private var queuePreview: DateInterval?
    @GestureState private var queueDragOffset: CGFloat = 0

    private let queueMinimumWidth: CGFloat = 200
    private let planningMinimumWidth: CGFloat = 430
    private let queueDividerWidth: CGFloat = 12

    private struct CycleEdit: Identifiable {
        let cycle: PlanCycle
        let date: Date
        let item: CyclePlanItem
        var id: UUID { item.id }
    }

    static var initialPeriod: ReviewPeriod {
        let defaults = UserDefaults.standard
        let mode = defaults.string(forKey: "planningViewMode")
        let value = mode == "清单" ? defaults.string(forKey: "planningAgendaPeriod") : mode
        return value.flatMap(ReviewPeriod.init(rawValue:)) ?? .day
    }

    private static var initialPresentation: PlanningPresentation {
        UserDefaults.standard.string(forKey: "planningViewMode") == "清单" && initialPeriod != .month ? .list : .grid
    }

    private var presentation: Binding<PlanningPresentation> {
        period == .month ? $monthPresentation : $dayWeekPresentation
    }

    private var usesGrid: Bool { presentation.wrappedValue == .grid }
    private var showingQueue: Bool { queueOverride ?? usesGrid }
    private var queueCycle: PlanCycle? {
        switch queuePage {
        case .year: return .year
        case .reminders: return nil
        case nil: return PlanCycle(period)
        }
    }

    private var queuePeriod: Binding<ReviewPeriod?> {
        Binding {
            queuePage == nil ? period : nil
        } set: { selected in
            guard let selected else { return }
            let currentPresentation = presentation.wrappedValue
            if selected == .month {
                monthPresentation = currentPresentation
            } else {
                dayWeekPresentation = currentPresentation
            }
            queuePage = nil
            period = selected
        }
    }
    private var days: [PlanningDay] { PlanningDay.days(in: visibleRange) }

    private var displayedHours: Range<Int> {
        let parts = storedHours.split(separator: "-")
        guard parts.count == 2, let first = Int(parts[0]), let last = Int(parts[1]),
              first >= 0, first < last, last <= 24 else { return 0..<24 }
        return first..<last
    }

    private var gridJump: PlanningJump? {
        guard period == .day, let planJump, localCalendar.isDate(date, inSameDayAs: planJump.day) else { return nil }
        return planJump
    }

    private var gridHours: Range<Int> {
        let hours = displayedHours
        guard let jump = gridJump else { return hours }
        return min(jump.hour, hours.lowerBound)..<max(jump.endHour, hours.upperBound)
    }

    private var visibleRange: DateInterval { period.interval(at: date) }
    private var canStart: Bool { manager.active == nil && manager.focusBreak == nil }

    private var showsPlanning: Bool { content != .actual }
    private var canDragFromQueue: Bool { usesGrid && showsPlanning }

    private var visibleEntries: [PlanningEntry] {
        let range = visibleRange
        let planned = showsPlanning
            ? manager.plans.filter { $0.overlaps(range) }.map(PlanningEntry.init) + calendarEntries
            : []
        guard content != .planning else { return planned }
        return planned + PlanningActualSlice.visible(in: range, records: manager.log.records).map(PlanningEntry.init)
    }

    var body: some View {
        let entries = visibleEntries
        let due = remindersByDay
        return VStack(alignment: .leading, spacing: 9) {
            toolbar
            GeometryReader { geometry in
                let maximum = max(queueMinimumWidth, geometry.size.width - planningMinimumWidth - queueDividerWidth)
                let limits = queueMinimumWidth...maximum
                let width = min(max(CGFloat(storedQueueWidth), limits.lowerBound), limits.upperBound)
                let displayedWidth = min(max(width - queueDragOffset, limits.lowerBound), limits.upperBound)

                HStack(alignment: .top, spacing: 0) {
                    schedule(entries, remindersByDay: due)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .modifier(InTimeCardSurface(radius: 10))

                    if showingQueue {
                        queueDivider(width: width, limits: limits)
                        queue.frame(width: displayedWidth)
                    }
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .coordinateSpace(name: planningSpace)
        .onChange(of: usesGrid) { _, _ in queueOverride = nil }
        .onChange(of: period) { _, _ in queuePage = nil }
        .onChange(of: visibleRange) { _, _ in
            if gridJump == nil { planJump = nil }
        }
        .onPreferenceChange(PlanningFrames.self) { frames = $0 }
        // The task owns initial loading. Published also emits immediately on subscription.
        .task(id: showsPlanning ? visibleRange : nil) { refreshCalendar() }
        .onReceive(manager.$plannedEvents.dropFirst()) { _ in refreshCalendar() }
        .sheet(isPresented: $addingReminder) { ReminderForm(manager: manager) }
        .sheet(item: $cycleDraft) { request in
            CyclePlanForm(manager: manager, cycle: request.cycle, date: request.date, item: request.item,
                          defaultSlot: defaultSlot) {
                if !showsPlanning { content = .combined }
            }
        }
        .alert("删除计划条目？", isPresented: Binding(
            get: { cycleDeletion != nil }, set: { if !$0 { cycleDeletion = nil } }
        ), presenting: cycleDeletion) { request in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                _ = manager.deleteCyclePlanItem(request.item, from: request.cycle, date: request.date)
            }
        } message: { request in
            Text("从\(request.cycle.title)移除「\(request.item.title)」。")
        }
    }

    @ViewBuilder
    private func schedule(_ entries: [PlanningEntry], remindersByDay: [Date: [ReminderOccurrence]]) -> some View {
        if !usesGrid {
            agenda(entries, remindersByDay: remindersByDay)
        } else if period == .month {
            monthGrid(entries, remindersByDay: remindersByDay)
        } else {
            PlanningGrid(days: days, entries: entries, hours: gridHours, jump: gridJump,
                         canStart: canStart, canAddPlan: showsPlanning, split: content == .combined,
                         remindersByDay: remindersByDay, completeReminder: { manager.complete($0.item) },
                         queuePreview: queuePreview,
                         create: addDraft, save: { _ = manager.savePlan($0) },
                         edit: edit, editRecord: editRecord, start: start, delete: delete,
                         showDay: showDay)
        }
    }

    private func queueDivider(width: CGFloat, limits: ClosedRange<CGFloat>) -> some View {
        let divider = Rectangle()
            .fill(.separator)
            .frame(width: 1)
            .frame(width: queueDividerWidth)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(planningSpace))
                .updating($queueDragOffset) { value, offset, _ in
                    offset = value.translation.width
                }
                .onEnded { value in
                    saveQueueWidth(width - value.translation.width, within: limits)
                })
            .help("拖动调整待安排宽度")
            .accessibilityLabel("待安排宽度")
            .accessibilityValue("\(Int(width)) 点")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: saveQueueWidth(width + 20, within: limits)
                case .decrement: saveQueueWidth(width - 20, within: limits)
                @unknown default: break
                }
            }
        return Group {
            if #available(macOS 15.0, *) {
                divider.pointerStyle(.columnResize)
            } else {
                divider
            }
        }
    }

    private func saveQueueWidth(_ width: CGFloat, within limits: ClosedRange<CGFloat>) {
        storedQueueWidth = Double(min(max(width, limits.lowerBound), limits.upperBound))
    }

    private var toolbar: some View {
        HStack(spacing: 7) {
            dateControls
            viewControls
            Spacer(minLength: 4)
            toolbarActions
        }
        .controlSize(.small)
    }

    private var dateControls: some View {
        let unit = period == .day ? "天" : period.rawValue
        return HStack(spacing: 7) {
            Button { move(-1) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("前一\(unit)")
            Button { move(1) } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("后一\(unit)")
            Button(period == .day ? "今天" : "本\(unit)") { date = .now }
            PlanningDatePicker(label: "规划日期", selection: $date, compact: true)
            FixedSegments("规划范围", selection: $period, values: ReviewPeriod.allCases) { $0.rawValue }
                .frame(width: 96)
        }
    }

    private var viewControls: some View {
        HStack(spacing: 7) {
            Picker("呈现方式", selection: presentation) {
                ForEach(PlanningPresentation.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden().pickerStyle(.menu).fixedSize()
            Menu {
                Picker("显示内容", selection: $content) {
                    ForEach(PlanningContent.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                if usesGrid && period != .month {
                    Divider()
                    Button("显示时段…") {
                        firstHour = displayedHours.lowerBound
                        lastHour = displayedHours.upperBound
                        showingHours = true
                    }
                }
            } label: {
                Text("显示：\(content.title)")
            }
            .fixedSize()
            .accessibilityLabel("显示内容")
            .accessibilityValue(content.title)
            .popover(isPresented: $showingHours, arrowEdge: .bottom) { hoursEditor }
        }
    }

    private var toolbarActions: some View {
        HStack(spacing: 7) {
            if showsPlanning {
                Button { addDraft(defaultSlot) } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel("添加时段").help("添加时段")
            }
            if !showingQueue {
                Button {
                    queueOverride = true
                } label: {
                    Label("待安排", systemImage: "sidebar.right")
                }
                .accessibilityLabel("显示待安排").help("显示待安排")
                .fixedSize()
            }
        }
    }

    private var hoursEditor: some View {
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

    private func applyHours(_ first: Int, _ last: Int) {
        storedHours = "\(first)-\(last)"
        showingHours = false
    }

    private func hourText(_ hour: Int) -> String { String(format: "%02d:00", hour) }

    private var queue: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("待安排").font(.headline)
                Spacer()
                if let cycle = queueCycle {
                    Button {
                        cycleDraft = CycleEdit(cycle: cycle, date: date,
                                               item: CyclePlanItem(title: "", category: manager.selectedCategory))
                    } label: { Image(systemName: "plus") }
                    .accessibilityLabel("添加\(cycle.title)").help("添加\(cycle.title)")
                } else if manager.remindersAccess == .fullAccess {
                    Button { addingReminder = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("添加待办").help("添加待办到苹果提醒事项")
                        .keyboardShortcut("r", modifiers: [.command, .shift])
                }
                Button {
                    queueOverride = false
                } label: { Image(systemName: "sidebar.right") }
                .accessibilityLabel("收起待安排").help("收起待安排")
            }
            HStack(spacing: 6) {
                FixedSegments("待安排周期", selection: queuePeriod,
                              values: ReviewPeriod.allCases.map(Optional.some)) { $0?.rawValue ?? "" }
                Divider().frame(height: 16)
                queuePageButton(.year, title: "年计划", icon: "calendar.badge.clock")
                queuePageButton(.reminders, title: "苹果提醒事项", icon: "bell")
            }
            if let cycle = queueCycle {
                cycleQueue(cycle)
            } else {
                reminderQueue
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(InTimeCardSurface(radius: 9))
    }

    private func queuePageButton(_ page: PlanningQueuePage, title: String, icon: String) -> some View {
        Button {
            queuePage = queuePage == page ? nil : page
        } label: {
            Image(systemName: icon)
                .foregroundStyle(queuePage == page ? Color.accentColor : .secondary)
        }
        .buttonStyle(.borderless).fixedSize()
        .accessibilityLabel(title)
        .accessibilityAddTraits(queuePage == page ? .isSelected : [])
        .help(title)
    }

    private func cycleQueue(_ cycle: PlanCycle) -> some View {
        let projection = cycle.reviewPeriod.map { PlanningQueue(period: $0, date: date, log: manager.log) }
        let items = projection?.pending ?? manager.cyclePlanItems(for: cycle, date: date)
        let scheduled = projection?.scheduled ?? []
        let yearSlots = cycle == .year && !items.isEmpty ? manager.cyclePlanSchedule : [:]
        return VStack(alignment: .leading, spacing: 6) {
            Text(cycle == .year ? "\(cycle.label(at: date))计划" : cycle.label(at: date))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.75)
            if items.isEmpty && scheduled.isEmpty {
                Text("暂无\(cycle.title)").font(.callout).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        if !items.isEmpty && !scheduled.isEmpty {
                            queueSectionTitle("未排期")
                        }
                        ForEach(items) { item in
                            cycleQueueRow(item, cycle: cycle, slots: yearSlots[item.id, default: []])
                        }
                        if !scheduled.isEmpty {
                            DisclosureGroup {
                                ForEach(scheduled) { group in scheduledQueueRow(group) }
                            } label: {
                                queueSectionTitle("已安排 · \(scheduled.count) 项")
                            }
                            .id(cycle.key(at: date))
                        }
                    }
                }
            }
        }
    }

    private func queueSectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            .padding(.top, 3)
            .accessibilityAddTraits(.isHeader)
    }

    private func scheduledQueueRow(_ group: PlanningQueue.Scheduled) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if group.blocks.count == 1, let block = group.blocks.first {
                scheduledTitle(group, draggable: block)
                scheduledBlockRow(block)
            } else {
                DisclosureGroup {
                    ForEach(group.blocks) { block in
                        scheduledBlockRow(block).padding(.top, 3)
                    }
                } label: {
                    HStack(spacing: 5) {
                        scheduledTitle(group)
                        Text("\(group.blocks.count) 段").foregroundStyle(.secondary).fixedSize()
                    }
                }
            }
        }
        .font(.caption)
        .padding(.vertical, 4)
        .contextMenu {
            if let source = group.source { cyclePlanActions(source) }
        }
    }

    private func scheduledTitle(_ group: PlanningQueue.Scheduled, draggable block: WorkPlan? = nil) -> some View {
        queuePlanTitle(group.title, category: group.category)
            .contentShape(Rectangle())
            .gesture(scheduleGesture(duration: block.map { $0.end.timeIntervalSince($0.start) }) { interval in
                if let block { moveScheduledPlan(block, to: interval.start) }
            }, including: block != nil && canDragFromQueue ? .all : .subviews)
    }

    private func queuePlanTitle(_ title: String, category: ActivityCategory) -> some View {
        let hex = category.hex
        return HStack(spacing: 5) {
            Circle().fill(Color(red: Double(hex >> 16) / 255,
                                green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255))
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(title).font(.callout.weight(.medium)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("\(title) · \(manager.categoryName(category))")
    }

    private func scheduledBlockRow(_ block: WorkPlan) -> some View {
        let label = planTimeLabel(block, relativeTo: period == .day ? date : nil)
        let drag = scheduleGesture(duration: block.end.timeIntervalSince(block.start)) {
            moveScheduledPlan(block, to: $0.start)
        }
        return HStack(spacing: 4) {
            if canDragFromQueue { queueDragHandle(drag, hint: "拖动更改此时段") }
            Button { locatePlan(block) } label: {
                Text(label).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            }
            .buttonStyle(.borderless)
            .help("在时间表定位")
            .accessibilityLabel("定位 \(block.title) \(label)")
            Spacer(minLength: 0)
            Button { edit(block) } label: { Image(systemName: "pencil") }
                .buttonStyle(.borderless).help("编辑或改期")
                .accessibilityLabel("编辑时段 \(block.title) \(label)")
            Menu {
                Button("开始计时") { start(block) }.disabled(!canStart)
                if let id = block.cycleItemID, let source = manager.log.cyclePlanSources[id] {
                    cyclePlanActions(source)
                }
                Button("删除时段…", role: .destructive) { delete(.plan(block)) }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("时段操作 \(block.title) \(label)")
        }
    }

    @ViewBuilder
    private func cyclePlanActions(_ source: CyclePlanSource) -> some View {
        if let origin = source.period {
            let request = CycleEdit(cycle: origin.cycle, date: origin.date, item: source.item)
            Button("另排时段…") { openCycleTimeEditor(source.item, in: defaultSlot) }
            Button("编辑\(origin.cycle.title)") { cycleDraft = request }
            Button("移除\(origin.cycle.title)…", role: .destructive) { cycleDeletion = request }
        }
    }

    private func cycleQueueRow(_ item: CyclePlanItem, cycle: PlanCycle, slots: [WorkPlan]) -> some View {
        let request = CycleEdit(cycle: cycle, date: date, item: item)
        let drag = scheduleGesture { placeCycleItem(item, in: $0) }
        return HStack(alignment: .top, spacing: 5) {
            if canDragFromQueue {
                queueDragHandle(drag, hint: "拖到时间表安排时段")
            }
            Group {
                if cycle == .year {
                    CyclePlanItemDetails(item: item, categoryName: manager.categoryName(item.category),
                                         blocks: slots, date: date, compact: true)
                } else {
                    queuePlanTitle(item.title, category: item.category)
                }
            }
                .contentShape(Rectangle())
                .gesture(drag, including: canDragFromQueue ? .all : .subviews)
                .onTapGesture(count: 2) { cycleDraft = request }
            Button {
                manager.startCyclePlanItem(item)
            } label: { Image(systemName: "play.fill") }
            .buttonStyle(.borderless)
            .disabled(!canStart)
            .accessibilityLabel("开始计时 \(item.title)").help("开始计时")
            Menu {
                Button("安排时段…") { openCycleTimeEditor(item, in: defaultSlot) }
                Button("编辑计划") { cycleDraft = request }
                Button("删除计划…", role: .destructive) { cycleDeletion = request }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("计划操作 \(item.title)")
        }
        .font(.caption)
        .padding(6).background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 6))
    }

    private func queueDragHandle(_ drag: some Gesture, hint: String) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(.caption).foregroundStyle(.secondary)
            .frame(width: 18, height: 18)
            .contentShape(Rectangle())
            .gesture(drag)
            .help(hint)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var reminderQueue: some View {
        if manager.remindersAccess == .fullAccess {
            HStack(spacing: 6) {
                ReminderFilterButton(manager: manager, scope: $reminderScope, list: $reminderList, storedLabels: $reminderLabels)
                Text(reminderScope.rawValue).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            let items = manager.filteredReminders(scope: reminderScope, list: reminderList,
                                                   labels: ReminderLabels.selection(from: reminderLabels))
            let groups = ReminderGroups(items, in: visibleRange)
            if items.isEmpty {
                Text("当前筛选下没有未完成的提醒。").font(.callout).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        reminderQueueGroup("本\(period.rawValue)到期", groups.dated)
                        reminderQueueGroup("逾期待办", groups.overdue)
                        reminderQueueGroup("无提醒待办", groups.undated)
                        reminderQueueGroup("其他日期", groups.otherDates)
                    }
                }
            }
        } else {
            Text("提醒事项未连接").font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func reminderQueueGroup(_ title: String, _ entries: [ReminderEntry]) -> some View {
        if !entries.isEmpty {
            Text(title).font(.caption.weight(.semibold)).padding(.top, 4)
            ForEach(entries) { entry in reminderQueueRow(entry) }
        }
    }

    private func reminderQueueRow(_ entry: ReminderEntry) -> some View {
        let linked = manager.planLinking(entry, on: date)
        return HStack(alignment: .top, spacing: 5) {
            VStack(alignment: .leading, spacing: 3) {
                Label(entry.title, systemImage: "line.3.horizontal").lineLimit(3)
                Text(linked.map { "已安排 · \(calendarDate($0.start, format: "HH:mm"))" }
                     ?? "\(entry.item.calendar.title) · \(entry.dateLabel)\(entry.repeats ? " · 重复" : "")")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(scheduleGesture { placeReminder(entry, in: $0) },
                     including: canDragFromQueue ? .all : .subviews)
            Button {
                let slot = PlanningDay(at: date).reminderSlot(due: entry.due, hours: displayedHours)
                edit(linked ?? reminderPlan(entry, in: slot))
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
        .padding(6).background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 6))
    }

    private var remindersByDay: [Date: [ReminderOccurrence]] {
        guard showsPlanning else { return [:] }
        let entries = manager.filteredReminders(scope: .all, list: reminderList,
                                                 labels: ReminderLabels.selection(from: reminderLabels))
        return ReminderOccurrence.byDay(entries, in: visibleRange)
    }

    private func agenda(_ entries: [PlanningEntry], remindersByDay: [Date: [ReminderOccurrence]]) -> some View {
        let ordered = entries.sorted { $0.interval.start < $1.interval.start }
        let sections = days.compactMap { day -> AgendaDay? in
            let items = ordered.compactMap { item in
                day.clipped(item.interval).map { (entry: item, interval: $0) }
            }
            let due = remindersByDay[day.id, default: []]
            if period == .month, items.isEmpty, due.isEmpty { return nil }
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
        let reminders: [ReminderOccurrence]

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
            if item.actual != nil, content == .combined {
                Text("实际").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let plan = item.plan {
                Button { start(plan) } label: { Image(systemName: "play.fill") }
                    .accessibilityLabel("开始计时 \(plan.title)").disabled(!canStart)
                Button { edit(plan) } label: { Image(systemName: "pencil") }
                    .accessibilityLabel("编辑计划 \(plan.title)")
                ScheduleDeleteButton(label: "删除计划 \(plan.title)") { delete(.plan(plan)) }
            } else if let record = item.actual {
                Button { editRecord(record) } label: { Image(systemName: "pencil") }
                    .accessibilityLabel("编辑记录 \(record.title)")
                ScheduleDeleteButton(label: "删除执行记录 \(record.title)") { delete(.record(record)) }
            } else if let event = item.event, event.calendar?.allowsContentModifications == true {
                ScheduleDeleteButton(label: "删除日程 \(item.title)") { delete(.event(event)) }
            }
        }
        .font(.callout).buttonStyle(.borderless)
    }

    private func agendaReminder(_ reminder: ReminderOccurrence) -> some View {
        HStack(spacing: 10) {
            let entry = reminder.entry
            Text(reminder.time)
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 105, alignment: .leading)
            Image(systemName: reminder.isPreview ? "repeat" : "checklist")
                .foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(reminder.title)
                Text(reminder.isPreview ? "重复预览 · \(entry.item.calendar.title)" : entry.item.calendar.title)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !reminder.isPreview, entry.item.calendar.allowsContentModifications {
                Button { manager.complete(entry.item) } label: { Image(systemName: "circle") }
                    .accessibilityLabel("完成提醒 \(reminder.title)")
                ScheduleDeleteButton(label: "删除待办 \(reminder.title)") { delete(.reminder(entry)) }
            }
        }
        .font(.callout).buttonStyle(.borderless)
    }

    private func move(_ amount: Int) {
        date = localCalendar.date(byAdding: period.component, value: amount, to: date) ?? date
    }

    private func showDay(_ day: Date) {
        date = day
        period = .day
        dayWeekPresentation = .grid
    }

    private func locatePlan(_ block: WorkPlan) {
        showDay(block.start)
        if !showsPlanning { content = .combined }
        let day = PlanningDay(at: block.start)
        let lastHour = Int(ceil(day.minute(at: min(block.end, day.interval.end)) / 60))
        planJump = PlanningJump(planID: block.id, day: day.id,
                                hour: localCalendar.component(.hour, from: block.start), endHour: lastHour)
    }

    private func monthGrid(_ entries: [PlanningEntry], remindersByDay: [Date: [ReminderOccurrence]]) -> some View {
        let firstWeekday = localCalendar.component(.weekday, from: visibleRange.start)
        let weekSize = PlanningMonthLayout.columns
        let spacing = PlanningMonthLayout.spacing
        let leading = (firstWeekday - localCalendar.firstWeekday + weekSize) % weekSize
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: spacing), count: weekSize)
        let monthDays = days
        let dropDay = queuePreview.map { localCalendar.startOfDay(for: $0.start) }
        return GeometryReader { geometry in
            let layout = PlanningMonthLayout(height: geometry.size.height, dayCount: monthDays.count,
                                             leading: leading, dayLabelHeight: monthDayLabelHeight,
                                             itemHeight: monthItemHeight)
            LazyVGrid(columns: columns, spacing: spacing) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { weekday in
                    Text(weekday).font(.caption).foregroundStyle(.secondary)
                        .frame(height: PlanningMonthLayout.weekdayHeight)
                }
                ForEach(0..<layout.cellCount, id: \.self) { index in
                    let dayIndex = index - leading
                    if monthDays.indices.contains(dayIndex) {
                        let day = monthDays[dayIndex]
                        let items = entries.filter { day.clipped($0.interval) != nil }
                            .sorted { $0.interval.start < $1.interval.start }
                        monthCell(day, items: items, reminders: remindersByDay[day.id, default: []],
                                  layout: layout, isDropTarget: day.id == dropDay)
                    } else {
                        RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.025))
                            .frame(height: layout.cellHeight)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(PlanningMonthLayout.inset)
        }
        .background { PlanningFrameReader(region: .viewport) }
    }

    private func monthCell(_ day: PlanningDay, items: [PlanningEntry], reminders: [ReminderOccurrence],
                           layout: PlanningMonthLayout, isDropTarget: Bool) -> some View {
        let hasReminders = !reminders.isEmpty
        let visible = layout.visibleItemCount(total: items.count, hasReminders: hasReminders)
        return Button { showDay(day.id) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(calendarDate(day.id, format: "d")).font(.callout.weight(.semibold))
                    .foregroundStyle(localCalendar.isDateInToday(day.id) ? Color.accentColor : .primary)
                    .frame(height: layout.dayLabelHeight)
                if layout.itemRows(hasReminders: false) > 0, let first = reminders.first {
                    HStack(spacing: 3) {
                        Image(systemName: first.isPreview ? "repeat" : "checklist")
                        Text(first.title).lineLimit(1)
                        if reminders.count > 1 { Text("+\(reminders.count - 1)").fixedSize() }
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                    .frame(height: layout.itemHeight)
                }
                ForEach(items.prefix(visible)) { entry in
                    Text(entry.title).font(.caption2).foregroundStyle(entry.tint).lineLimit(1)
                        .frame(height: layout.itemHeight)
                }
                if items.count > visible && layout.itemRows(hasReminders: hasReminders) > 0 {
                    Text("+\(items.count - visible)").font(.caption2).foregroundStyle(.secondary)
                        .frame(height: layout.itemHeight)
                }
            }
            .padding(PlanningMonthLayout.cellInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: layout.cellHeight, alignment: .topLeading)
            .clipped()
            .background(isDropTarget ? Color.accentColor.opacity(0.20) : Color.secondary.opacity(0.06),
                        in: .rect(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(calendarDate(day.id, format: "M 月 d 日 EEEE"))
        .accessibilityHint("打开当天网格")
        .accessibilityValue(reminders.isEmpty ? "\(items.count) 项安排" : "\(items.count) 项安排，\(reminders.count) 项待办")
        .help(reminders.map { $0.isPreview ? "\($0.title)（重复预览）" : $0.title }.joined(separator: "\n"))
        .background { PlanningFrameReader(region: .monthDay(day.id)) }
    }

    private func refreshCalendar() {
        guard showsPlanning else {
            if !calendarEntries.isEmpty { calendarEntries = [] }
            return
        }
        calendarEntries = manager.scheduledEvents(in: visibleRange).enumerated().map {
            PlanningEntry($0.element, occurrence: $0.offset)
        }
    }

    private func addDraft(_ interval: DateInterval) {
        edit(WorkPlan(title: "", category: manager.selectedCategory, start: interval.start, end: interval.end))
    }

    private var defaultSlot: DateInterval {
        PlanningDay(at: date).reminderSlot(due: nil, hours: displayedHours)
    }

    private func openCycleTimeEditor(_ item: CyclePlanItem, in interval: DateInterval) {
        guard let block = manager.draftTimeBlock(for: item.id, in: interval) else { return }
        if !showsPlanning { content = .combined }
        edit(block)
    }

    private func placeCycleItem(_ item: CyclePlanItem, in interval: DateInterval) {
        if period == .month {
            openCycleTimeEditor(item, in: interval)
        } else if let block = manager.draftTimeBlock(for: item.id, in: interval) {
            _ = manager.savePlan(block)
        }
    }

    private func moveScheduledPlan(_ plan: WorkPlan, to start: Date) {
        guard let saved = manager.plans.first(where: { $0.id == plan.id }), saved.start != start else { return }
        var updated = saved
        updated.start = start
        updated.end = start.addingTimeInterval(saved.end.timeIntervalSince(saved.start))
        if period == .month { edit(updated) }
        else { _ = manager.savePlan(updated) }
    }

    private func reminderPlan(_ entry: ReminderEntry, in slot: DateInterval) -> WorkPlan {
        WorkPlan(title: entry.title, category: manager.selectedCategory, start: slot.start,
                 end: slot.end, reminderLink: entry.planLink, notes: entry.item.notes)
    }

    private func placeReminder(_ entry: ReminderEntry, in interval: DateInterval) {
        if let linked = manager.planLinking(entry, on: interval.start) {
            edit(linked)
        } else {
            edit(reminderPlan(entry, in: interval))
        }
    }

    private func scheduleGesture(duration: TimeInterval? = nil,
                                 _ place: @escaping (DateInterval) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(planningSpace))
            .updating($queuePreview) { value, preview, _ in
                preview = dropSlot(at: value.location)
                if let slot = preview, let duration {
                    preview = DateInterval(start: slot.start, duration: duration)
                }
            }
            .onEnded { value in
                if let interval = dropSlot(at: value.location) { place(interval) }
            }
    }

    private func monthDay(at point: CGPoint) -> Date? {
        guard frames[.viewport]?.contains(point) == true else { return nil }
        return frames.first { key, frame in
            if case .monthDay = key { return frame.contains(point) }
            return false
        }.flatMap { key, _ in
            if case .monthDay(let day) = key { return day }
            return nil
        }
    }

    private func dropSlot(at point: CGPoint) -> DateInterval? {
        guard canDragFromQueue else { return nil }
        if period == .month {
            return monthDay(at: point).map { PlanningDay(at: $0).reminderSlot(due: nil, hours: displayedHours) }
        }
        guard !days.isEmpty, let canvas = frames[.canvas], let viewport = frames[.viewport],
              canvas.width > 0, canvas.intersection(viewport).contains(point) else { return nil }
        let columns = PlanningGridColumns(width: canvas.width, dayCount: days.count, split: false)
        let column = columns.dayIndex(at: point.x - canvas.minX)
        let hours = gridHours
        let minutes = Double(hours.lowerBound * 60) + Double((point.y - canvas.minY) / planningHourHeight) * 60
        return days[column].slot(at: minutes, hours: hours)
    }

    private func start(_ plan: WorkPlan) {
        manager.startPlan(plan)
    }
}

struct CyclePlanItemDetails: View {
    let item: CyclePlanItem
    let categoryName: String
    let blocks: [WorkPlan]
    let date: Date
    var actual: TimeInterval = 0
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(item.title).font(.callout.weight(.medium))
                Text(categoryName).font(.caption).foregroundStyle(.secondary)
            }
            if let notes = item.notes {
                Text(notes).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(compact ? 2 : nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !blocks.isEmpty {
                Text(blocks.map { planTimeLabel($0, relativeTo: date) }.joined(separator: " · "))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(compact ? 1 : nil)
            }
            if actual > 0 {
                Text("本期实际 \(durationText(actual))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

}

private func planTimeLabel(_ block: WorkPlan, relativeTo date: Date?) -> String {
    let sameDay = date.map { localCalendar.isDate(block.start, inSameDayAs: $0) } ?? false
    let startFormat = sameDay ? "HH:mm" : "M/d HH:mm"
    let endFormat = localCalendar.isDate(block.end, inSameDayAs: block.start) ? "HH:mm" : "M/d HH:mm"
    return "\(calendarDate(block.start, format: startFormat))–\(calendarDate(block.end, format: endFormat))"
}

private struct CyclePlanForm: View {
    @ObservedObject var manager: TimeManager
    let cycle: PlanCycle
    let date: Date
    @State var item: CyclePlanItem
    private let editingBlockID: UUID?
    private let hasMultipleBlocks: Bool
    private let didSchedule: () -> Void
    @State private var choosingCategory = false
    @State private var schedulesExecution: Bool
    @State private var executionStart: Date
    @State private var executionEnd: Date
    @Environment(\.dismiss) private var dismiss
    private var canSave: Bool {
        !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            (!schedulesExecution || executionEnd > executionStart)
    }

    init(manager: TimeManager, cycle: PlanCycle, date: Date, item: CyclePlanItem, defaultSlot: DateInterval,
         didSchedule: @escaping () -> Void) {
        self.manager = manager
        self.cycle = cycle
        self.date = date
        self.didSchedule = didSchedule
        _item = State(initialValue: item)
        let blocks = manager.cyclePlanSchedule[item.id, default: []]
        let existing = cycle != .year && blocks.count == 1 ? blocks.first : nil
        editingBlockID = existing?.id
        hasMultipleBlocks = blocks.count > 1
        _schedulesExecution = State(initialValue: existing != nil)
        _executionStart = State(initialValue: existing?.start ?? defaultSlot.start)
        _executionEnd = State(initialValue: existing?.end ?? defaultSlot.end)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(cycle.title).font(.headline)
            Text(cycle.label(at: date)).foregroundStyle(.secondary)
            TaskTitleField(label: "计划名称", title: $item.title, history: manager.taskTitleHistory,
                           focusOnAppear: true, submit: save)
            LabeledContent("分类") {
                CategoryPicker(manager: manager, choices: manager.categoriesForEditing(item.category),
                               selection: item.category, allowsCreation: true,
                               presentation: $choosingCategory) { item.category = $0 }
            }
            if cycle != .year, editingBlockID == nil {
                Toggle(hasMultipleBlocks ? "另排执行时段" : "安排执行时间", isOn: $schedulesExecution)
                    .toggleStyle(.checkbox)
            }
            if schedulesExecution {
                DatePicker("执行开始", selection: $executionStart, displayedComponents: [.date, .hourAndMinute])
                DatePicker("执行结束", selection: $executionEnd, displayedComponents: [.date, .hourAndMinute])
                if executionEnd <= executionStart {
                    Text("结束时间须晚于开始时间。").font(.caption).foregroundStyle(.secondary)
                }
            }
            PlanNotesField(notes: $item.notes)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存计划", action: save)
                .keyboardShortcut(choosingCategory ? nil : .defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(20).frame(width: 400)
        .environment(\.calendar, localCalendar)
        .environment(\.timeZone, localCalendar.timeZone)
        .onChange(of: executionStart) { previous, current in
            let duration = executionEnd.timeIntervalSince(previous)
            if duration > 0 { executionEnd = current.addingTimeInterval(duration) }
        }
    }

    private func save() {
        guard canSave else { return }
        let executionTime = schedulesExecution ? DateInterval(start: executionStart, end: executionEnd) : nil
        if manager.saveCyclePlanItem(item, for: cycle, date: date, executionTime: executionTime,
                                     editingBlockID: editingBlockID) {
            if executionTime != nil { didSchedule() }
            dismiss()
        }
    }
}

private struct PlanningGrid: View {
    let days: [PlanningDay]
    let entries: [PlanningEntry]
    let hours: Range<Int>
    let jump: PlanningJump?
    let canStart: Bool
    let canAddPlan: Bool
    let split: Bool
    let remindersByDay: [Date: [ReminderOccurrence]]
    let completeReminder: (ReminderEntry) -> Void
    let queuePreview: DateInterval?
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
            if !remindersByDay.isEmpty {
                Divider()
                dueStrip
            }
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
                .onAppear { scrollToPlan(proxy) }
                .onChange(of: jump) { _, _ in scrollToPlan(proxy) }
                .onChange(of: hours) { _, _ in
                    clearPreview()
                    scrollToPlan(proxy)
                }
                .onChange(of: canAddPlan) { _, _ in clearPreview() }
                .onChange(of: split) { _, _ in clearPreview() }
                .onChange(of: days) { _, _ in
                    clearPreview()
                    scrollToPlan(proxy)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func scrollToPlan(_ proxy: ScrollViewProxy) {
        proxy.scrollTo(jump?.hour ?? initialHour, anchor: .top)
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

    private var dueStrip: some View {
        HStack(alignment: .top, spacing: 0) {
            Text("待办").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                .frame(width: rail - 8, alignment: .trailing)
                .frame(width: rail, alignment: .leading)
            ForEach(days) { day in
                PlanningDueCell(reminders: remindersByDay[day.id, default: []], complete: completeReminder)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 4)
        .background(.quaternary.opacity(0.15))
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

            if let highlighted = adjustment.map({ DateInterval(start: $0.start, end: $0.end) }) ?? selection ?? queuePreview {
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
                    .overlay {
                        if jump?.planID == plan.id {
                            RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2)
                                .allowsHitTesting(false)
                        }
                    }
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
                    .contextMenu {
                        Button("编辑计时记录…") { editRecord(record) }
                        Button("删除执行记录…", role: .destructive) { delete(.record(record)) }
                    }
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

private struct PlanningDueCell: View {
    let reminders: [ReminderOccurrence]
    let complete: (ReminderEntry) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(reminders.prefix(2)) { row($0) }
            if reminders.count > 2 {
                Button("+\(reminders.count - 2)") { expanded = true }
                    .buttonStyle(.borderless).font(.caption2)
                    .accessibilityLabel("显示当天全部 \(reminders.count) 项待办")
                    .popover(isPresented: $expanded, arrowEdge: .bottom) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(reminders) { row($0, wrapping: true) }
                            }
                            .padding(12)
                        }
                        .frame(width: 270, height: min(CGFloat(reminders.count) * 30 + 24, 230))
                    }
            }
        }
    }

    private func row(_ item: ReminderOccurrence, wrapping: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            if item.isPreview {
                Image(systemName: "repeat")
                    .foregroundStyle(.secondary).accessibilityLabel("重复预览")
            } else {
                Button { complete(item.entry) } label: {
                    Image(systemName: "square")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("完成待办 \(item.title)")
                .disabled(item.entry.item.calendar?.allowsContentModifications != true)
            }
            if item.entry.hasTime {
                Text(item.time).monospacedDigit().foregroundStyle(.secondary)
            }
            Text(item.title).lineLimit(wrapping ? nil : 1)
                .help(item.isPreview ? "\(item.title)（重复预览）" : item.title)
        }
        .font(.caption2)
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

private func planningTime(_ range: DateInterval) -> String {
    "\(calendarDate(range.start, format: "HH:mm"))–\(calendarDate(range.end, format: "HH:mm"))"
}
