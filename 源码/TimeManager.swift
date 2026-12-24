import Combine
import CoreGraphics
import EventKit
import Foundation
import SwiftUI
import UserNotifications
#if os(macOS)
import AppKit
import ServiceManagement
#endif

struct ReminderEntry: Identifiable {
    let item: EKReminder
    let due: Date?
    let labels: Set<String>

    var id: String { item.calendarItemIdentifier }
    var title: String { item.title ?? "提醒事项" }
    var listID: String { item.calendar.calendarIdentifier }
    var hasTime: Bool { item.dueDateComponents?.hour != nil }
    var repeats: Bool { item.recurrenceRules?.isEmpty == false }

    var planLink: PlanReminderLink {
        PlanReminderLink(id: id, externalID: item.calendarItemExternalIdentifier, listID: listID)
    }

    init(_ item: EKReminder) {
        self.item = item
        due = item.dueDateComponents.flatMap { components in
            var dated = components
            if components.hour == nil || components.timeZone == nil {
                dated.calendar = localCalendar
                dated.timeZone = localCalendar.timeZone
            }
            return dated.date ?? localCalendar.date(from: dated)
        }
        labels = ReminderLabels.read(title: item.title ?? "", notes: item.notes ?? "")
    }

    var dateLabel: String {
        guard let due else { return "无日期" }
        return calendarDate(due, format: hasTime ? "M 月 d 日 HH:mm" : "M 月 d 日")
    }
}

enum ReminderRepeatFrequency: String, CaseIterable, Identifiable {
    case none = "不重复"
    case daily = "每天"
    case weekly = "每周"
    case monthly = "每月"
    case yearly = "每年"

    var id: Self { self }

    func rule(interval: Int, weekdays: Set<Int>, through endDate: Date?) -> EKRecurrenceRule? {
        let frequency: EKRecurrenceFrequency
        switch self {
        case .none: return nil
        case .daily: frequency = .daily
        case .weekly: frequency = .weekly
        case .monthly: frequency = .monthly
        case .yearly: frequency = .yearly
        }
        let days = self == .weekly ? weekdays.sorted().compactMap { day in
            EKWeekday(rawValue: day).map { EKRecurrenceDayOfWeek($0) }
        } : []
        let end = endDate.flatMap { date in
            localCalendar.dateInterval(of: .day, for: date).map {
                EKRecurrenceEnd(end: $0.end.addingTimeInterval(-1))
            }
        }
        return EKRecurrenceRule(recurrenceWith: frequency, interval: interval, daysOfTheWeek: days.isEmpty ? nil : days,
                                daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil,
                                daysOfTheYear: nil, setPositions: nil, end: end)
    }
}

struct ReminderOccurrence: Identifiable {
    struct ID: Hashable {
        let reminder: String
        let date: Date
    }

    let entry: ReminderEntry
    let due: Date
    var id: ID { ID(reminder: entry.id, date: due) }
    var isPreview: Bool { entry.due != due }
    var time: String { entry.hasTime ? calendarDate(due, format: "HH:mm") : "全天" }
    var title: String { entry.title }

    static func byDay(_ entries: [ReminderEntry], in range: DateInterval) -> [Date: [ReminderOccurrence]] {
        var days: [Date: [ReminderOccurrence]] = [:]
        for entry in entries {
            guard let due = entry.due else { continue }
            let visibleDates = predictionDates(for: entry, after: due, in: range)
            for date in [due] + visibleDates where date >= range.start && date < range.end {
                days[localCalendar.startOfDay(for: date), default: []].append(.init(entry: entry, due: date))
            }
        }
        return days.mapValues { values in
            values.sorted {
                if $0.due != $1.due { return $0.due < $1.due }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        }
    }

    private static func predictionDates(for entry: ReminderEntry, after due: Date, in range: DateInterval) -> [Date] {
        guard due < range.end, let rules = entry.item.recurrenceRules, rules.count == 1,
              let rule = rules.first, let pattern = ReminderRepeatPreview(rule) else { return [] }
        var calendar = localCalendar
        if entry.hasTime, let zone = entry.item.dueDateComponents?.timeZone {
            calendar.timeZone = zone
        }
        if (1...7).contains(rule.firstDayOfTheWeek) { calendar.firstWeekday = rule.firstDayOfTheWeek }
        return pattern.dates(after: due, in: range, calendar: calendar)
    }
}

struct ReminderRepeatPreview {
    let frequency: EKRecurrenceFrequency
    let interval: Int
    let weekdays: Set<Int>
    let end: Date?

    init?(_ rule: EKRecurrenceRule) {
        let days = rule.daysOfTheWeek ?? []
        guard rule.interval > 0, (rule.recurrenceEnd?.occurrenceCount ?? 0) == 0,
              days.allSatisfy({ $0.weekNumber == 0 }), days.isEmpty || rule.frequency == .weekly,
              rule.daysOfTheMonth?.isEmpty != false, rule.monthsOfTheYear?.isEmpty != false,
              rule.weeksOfTheYear?.isEmpty != false, rule.daysOfTheYear?.isEmpty != false,
              rule.setPositions?.isEmpty != false else { return nil }
        frequency = rule.frequency
        interval = rule.interval
        weekdays = Set(days.map { $0.dayOfTheWeek.rawValue })
        end = rule.recurrenceEnd?.endDate
    }

    func dates(after due: Date, in range: DateInterval, calendar: Calendar) -> [Date] {
        let cutoff = min(range.end, end ?? .distantFuture)
        guard cutoff >= range.start, cutoff > due else { return [] }
        let dueDay = calendar.startOfDay(for: due)
        let clock = calendar.dateComponents([.hour, .minute, .second], from: due)
        let original = calendar.dateComponents([.year, .month, .day, .weekday], from: due)
        var result: [Date] = []
        var day = calendar.startOfDay(for: max(range.start, due))
        while day <= cutoff {
            if day > dueDay, matches(day, original: original, dueDay: dueDay, calendar: calendar),
               let date = calendar.date(bySettingHour: clock.hour ?? 0, minute: clock.minute ?? 0,
                                        second: clock.second ?? 0, of: day,
                                        matchingPolicy: .nextTimePreservingSmallerComponents),
               calendar.isDate(day, inSameDayAs: date), date >= range.start, date < range.end, date <= cutoff {
                result.append(date)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result
    }

    private func matches(_ day: Date, original: DateComponents, dueDay: Date, calendar: Calendar) -> Bool {
        let date = calendar.dateComponents([.year, .month, .day, .weekday], from: day)
        switch frequency {
        case .daily:
            let days = calendar.dateComponents([.day], from: dueDay, to: day).day ?? 0
            return days % interval == 0
        case .weekly:
            guard let weekday = date.weekday,
                  weekdays.isEmpty ? weekday == original.weekday : weekdays.contains(weekday),
                  let first = calendar.dateInterval(of: .weekOfYear, for: dueDay)?.start,
                  let current = calendar.dateInterval(of: .weekOfYear, for: day)?.start else { return false }
            let weeks = (calendar.dateComponents([.day], from: first, to: current).day ?? 0) / 7
            return weeks % interval == 0
        case .monthly:
            guard let year = date.year, let startYear = original.year,
                  let month = date.month, let startMonth = original.month else { return false }
            return date.day == original.day && ((year - startYear) * 12 + month - startMonth) % interval == 0
        case .yearly:
            guard let year = date.year, let startYear = original.year else { return false }
            return date.month == original.month && date.day == original.day && (year - startYear) % interval == 0
        @unknown default:
            return false
        }
    }
}

struct ReminderGroups {
    let dated: [ReminderEntry]
    let overdue: [ReminderEntry]
    let undated: [ReminderEntry]
    let otherDates: [ReminderEntry]

    init(_ entries: [ReminderEntry], in range: DateInterval, today: Date = .now) {
        let startOfToday = localCalendar.startOfDay(for: today)
        var dated: [ReminderEntry] = []
        var overdue: [ReminderEntry] = []
        var undated: [ReminderEntry] = []
        var otherDates: [ReminderEntry] = []
        for entry in entries {
            if let due = entry.due {
                if due >= range.start && due < range.end {
                    dated.append(entry)
                } else if due < startOfToday {
                    overdue.append(entry)
                } else {
                    otherDates.append(entry)
                }
            } else {
                undated.append(entry)
            }
        }
        self.dated = dated
        self.overdue = overdue
        self.undated = undated
        self.otherDates = otherDates
    }
}

// Only the dial observes the clock. The status item subscribes independently.
// Publishing either on TimeManager makes every open screen recompute each second.
@MainActor
final class TimerDisplay: ObservableObject {
    @Published private(set) var now = Date()
    private let title = CurrentValueSubject<String, Never>("")
    var menuBarTitle: AnyPublisher<String, Never> { title.eraseToAnyPublisher() }

    func update(at instant: Date, label: String) {
        guard label != title.value else { return }
        now = instant
        title.send(label)
    }
}

@MainActor
final class TimeManager: ObservableObject {
    @Published private(set) var log = ActivityLog()
    @Published private(set) var plannedEvents: [EKEvent] = []
    @Published private(set) var reminders: [ReminderEntry] = []
    @Published private(set) var reminderLists: [EKCalendar] = []
    @Published private(set) var availableSources: [EKSource] = []
    @Published private(set) var calendarAccess = EKEventStore.authorizationStatus(for: .event)
    @Published private(set) var remindersAccess = EKEventStore.authorizationStatus(for: .reminder)
    @Published private(set) var notificationAccess = UNAuthorizationStatus.notDetermined
    #if os(macOS)
    @Published private(set) var loginStatus = SMAppService.mainApp.status
    #endif
    @Published private(set) var status = ""
    @Published var problem: String?
    @Published var selectedCategory: ActivityCategory = .research
    @Published var selectedPreset: FocusPreset? = .standard
    @Published var customFocusMinutes = 25 {
        didSet { defaults.set(customFocusMinutes, forKey: "customFocusMinutes") }
    }
    @Published var customBreakMinutes = 5 {
        didSet { defaults.set(customBreakMinutes, forKey: "customBreakMinutes") }
    }
    @Published var breakMode = FocusBreakMode.manual {
        didSet { defaults.set(breakMode.rawValue, forKey: "focusBreakMode") }
    }
    let timerDisplay = TimerDisplay()
    private var clockTask: Task<Void, Never>?
    private var windowOpen = false
    @Published private(set) var latestFinishedID: UUID?
    @Published private(set) var reviewDirectory = AppPaths.defaultReports
    private var keepDeadlineNotificationUntil = Date.distantPast
    private var focusReflectionDraft: String?
    private var focusReflectionSaveTask: Task<Void, Never>?

    @Published var autoExport = true {
        didSet {
            defaults.set(autoExport, forKey: "autoExport")
            if autoExport { exportScheduledReports() }
        }
    }

    @Published var focusRemindersEnabled = true {
        didSet {
            defaults.set(focusRemindersEnabled, forKey: "focusRemindersEnabled")
            updateFocusReminders()
        }
    }

    @Published var sourceSelection = "" {
        didSet {
            defaults.set(sourceSelection, forKey: "calendarSource")
            if hasCalendarAccess { refreshCalendarStatus(includeHistory: true) }
        }
    }

    @Published private(set) var reviewTime = Date()

    private let store = EKEventStore()
    private var reminderFetchVersion = 0
    private let defaults = UserDefaults.standard
    private let logURL: URL
    #if os(macOS)
    private let completionReminder = FocusCompletionReminder()
    #endif
    private let notifications = UNUserNotificationCenter.current()
    private let notificationID = "nightly-review"
    private let foregroundNotifications = ForegroundNotificationDelegate()
    private let focusReminders = FocusReminderScheduler()
    private var canWriteLog = true
    private var reportStamps: [String: Int] = [:]
    private var nextHistoryRefresh = Date.distantPast
    private var historyChanged = false
    private var pendingWindowRefresh: Task<Void, Never>?

    var active: ActiveActivity? { log.active }
    var focusBreak: FocusBreak? { log.focusBreak }
    var selectedFocusTiming: FocusTiming? {
        selectedPreset == .custom ? customFocusTiming : selectedPreset?.timing
    }
    private var customFocusTiming: FocusTiming {
        FocusTiming(minutes: customFocusMinutes, breakMinutes: customBreakMinutes)
    }

    var roundNumber: Int { (log.completedRounds ?? 0) % 4 + 1 }
    var plans: [WorkPlan] { (log.plans ?? []).sorted { $0.start < $1.start } }
    var taskTitleHistory: [String] {
        let executed = log.records.sorted { $0.start > $1.start }.map(\.title)
        let scheduled = plans.reversed().map(\.title)
        let periods = (log.cyclePlans ?? [:]).sorted {
            let first = $0.key.split(separator: "|").last ?? ""
            let second = $1.key.split(separator: "|").last ?? ""
            return first == second ? $0.key < $1.key : first > second
        }.flatMap { $0.value.reversed().map(\.title) }
        return executed + scheduled + periods + reminders.map(\.title)
    }

    var cyclePlanSchedule: [UUID: [WorkPlan]] {
        plans.reduce(into: [:]) { result, block in
            if let id = block.cycleItemID { result[id, default: []].append(block) }
        }
    }

    var allCategories: [ActivityCategory] {
        var seen = Set<ActivityCategory>()
        let deleted = categorySettings.deletedReplacements ?? [:]
        let cycleCategories = log.cyclePlans?.values.flatMap { $0.map(\.category) } ?? []
        let used = log.records.map(\.category) + (log.plans ?? []).map(\.category) + cycleCategories
            + [active?.category, selectedCategory].compactMap { $0 }
        return (ActivityCategory.allCases + (log.customCategories ?? []) + used).filter {
            deleted[$0.rawValue] == nil && seen.insert($0).inserted
        }
    }

    var categories: [ActivityCategory] {
        let inactive = categorySettings.inactive
        return allCategories.filter { !inactive.contains($0) }
    }

    private var categorySettings: CategorySettings { log.categorySettings ?? .init() }

    func categoryName(_ category: ActivityCategory) -> String {
        categorySettings.name(for: category)
    }

    func reviewGroup(for category: ActivityCategory) -> ReviewCategoryGroup {
        categorySettings.reviewGroup(for: category)
    }

    func reviewCategories(in group: ReviewCategoryGroup) -> Set<ActivityCategory> {
        Set(allCategories.filter { reviewGroup(for: $0) == group })
    }

    func isCategoryActive(_ category: ActivityCategory) -> Bool {
        categorySettings.deletedReplacements?[category.rawValue] == nil && !categorySettings.inactive.contains(category)
    }

    func currentCategory(_ category: ActivityCategory) -> ActivityCategory {
        categorySettings.deletedReplacements?[category.rawValue] ?? category
    }

    func categoriesForEditing(_ category: ActivityCategory?) -> [ActivityCategory] {
        guard let category, currentCategory(category) == category, !isCategoryActive(category) else { return categories }
        return categories + [category]
    }

    var syncReflectionsToCalendar: Bool { log.syncReflectionsToCalendar ?? false }

    var dueReminders: [EKReminder] { filteredReminders(scope: .due).map(\.item) }

    var preferredReminderList: String {
        if let lastUsed = defaults.string(forKey: "lastReminderList"),
           reminderLists.contains(where: { $0.calendarIdentifier == lastUsed && $0.allowsContentModifications }) {
            return lastUsed
        }
        return ""
    }

    func filteredReminders(scope: ReminderScope, list: String = "", labels: Set<String> = []) -> [ReminderEntry] {
        let nextDay = ReviewPeriod.day.interval(at: .now).end
        return reminders.filter {
            scope.includes(due: $0.due, before: nextDay) &&
                (list.isEmpty || $0.listID == list) &&
                ReminderLabels.matches($0.labels, anyOf: labels)
        }
    }

    var pendingCount: Int {
        log.records.filter { !$0.mirrored }.count
            + (log.deletedActivities?.filter { !$0.pendingRanges.isEmpty }.count ?? 0)
    }
    var hasCalendarAccess: Bool { calendarAccess == .fullAccess }
    var hasNotificationAccess: Bool { notificationAccess == .authorized || notificationAccess == .provisional }

    init() {
        logURL = AppPaths.log(defaults: .standard)
        _reviewDirectory = Published(initialValue: AppPaths.reports(defaults: .standard))
        selectedCategory = ActivityCategory(rawValue: defaults.string(forKey: "category") ?? "") ?? .research
        _autoExport = Published(initialValue: defaults.object(forKey: "autoExport") as? Bool ?? true)
        _focusRemindersEnabled = Published(initialValue: defaults.object(forKey: "focusRemindersEnabled") as? Bool ?? true)
        let timing = FocusTiming(minutes: defaults.object(forKey: "customFocusMinutes") as? Int ?? 25,
                                 breakMinutes: defaults.object(forKey: "customBreakMinutes") as? Int ?? 5)
        _customFocusMinutes = Published(initialValue: timing.minutes)
        _customBreakMinutes = Published(initialValue: timing.breakMinutes)
        breakMode = FocusBreakMode(rawValue: defaults.string(forKey: "focusBreakMode") ?? "") ?? .manual
        #if os(macOS)
        notifications.removePendingNotificationRequests(withIdentifiers: [FocusCompletionReminder.quitNotificationID])
        #endif
        notifications.delegate = foregroundNotifications
        _sourceSelection = Published(initialValue: defaults.string(forKey: "calendarSource") ?? "")
        let hour = defaults.object(forKey: "reviewHour") as? Int ?? 21
        let minute = defaults.object(forKey: "reviewMinute") as? Int ?? 30
        reviewTime = localCalendar.date(bySettingHour: hour, minute: minute, second: 0, of: .now) ?? .now

        do {
            let fileManager = FileManager.default
            try fileManager.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: logURL.path) {
                log = try JSONDecoder().decode(ActivityLog.self, from: Data(contentsOf: logURL))
            }
        } catch {
            canWriteLog = false
            problem = "无法打开计时记录。原文件已保留。\(error.localizedDescription)"
        }

        selectActiveCategoryIfNeeded()

        #if os(macOS)
        tickTimer()
        #endif
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .EKEventStoreChanged) {
                guard let self else { return }
                self.historyChanged = true
                self.refreshTodayEvents()
                await self.refreshReminders()
            }
        }
        Task { [weak self] in
            await self?.reloadPermissions(includeHistory: false)
            while !Task.isCancelled {
                self?.retryChangedReports()
                self?.exportScheduledReports()
                try? await Task.sleep(for: .seconds(60))
                self?.refreshCalendarStatus()
                self?.updateReminderAccess()
                await self?.refreshReminders()
                await self?.refreshNotificationSettings()
            }
        }
    }

    @discardableResult
    func start(_ category: ActivityCategory, title: String = "", preset: FocusPreset? = nil,
               planID: UUID? = nil, cycleItemID: UUID? = nil, startedAt: Date = .now,
               reflection: String = "") -> Bool {
        guard active == nil, focusBreak == nil else { return false }
        let now = Date.now
        guard startedAt <= now else {
            problem = "开始时间不能晚于现在。"
            return false
        }
        let category = currentCategory(category)
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let association = planID == nil && cycleItemID == nil ? matchingPlan(title: text, at: startedAt) : nil
        let session = ActiveActivity(title: text.isEmpty ? categoryName(category) : text, category: category,
                                     start: startedAt, planID: planID ?? association?.planID,
                                     preset: preset == .custom ? .standard : preset,
                                     reflection: normalizedReflection(reflection),
                                     customTiming: preset == .custom ? customFocusTiming : nil,
                                     cycleItemID: cycleItemID ?? association?.cycleItemID)
        if let timing = session.focusTiming, now.timeIntervalSince(startedAt) >= timing.target {
            problem = "这轮专注已到时。可以调长专注时长，或用「补记已完成」保存。"
            return false
        }
        return beginTimer(session)
    }

    func adjustActiveStart(to earlier: Date, forSession startedAt: Date) -> Bool {
        guard var session = active, session.start == startedAt else {
            problem = "这轮计时已经结束或更换。"
            return false
        }
        guard earlier < session.actualStart else {
            problem = "请填写比这轮原起点更早的时间。"
            return false
        }
        session.extendStart(to: earlier)
        if let timing = session.focusTiming, session.timer.elapsed(at: .now) >= timing.target {
            problem = "补上这段后，本轮已达到设定时长。请选择更晚的起点。"
            return false
        }
        if let draft = focusReflectionDraft { session.reflection = normalizedReflection(draft) }
        var next = log
        next.active = session
        guard saveLog(next) else { return false }
        status = "已调整当前计时起点"
        // Align the next display update and deadline to the corrected start.
        clockTask?.cancel()
        clockTask = nil
        tickTimer()
        updateFocusReminders()
        return true
    }

    @discardableResult
    private func beginTimer(_ session: ActiveActivity) -> Bool {
        var next = log
        next.active = session
        next.focusBreak = nil
        guard saveLog(next) else { return false }
        #if os(macOS)
        completionReminder.dismiss()
        #endif
        if isCategoryActive(session.category) { selectCategory(session.category) }
        status = "已开始计时"
        tickTimer()
        updateFocusReminders()
        return true
    }

    func addCategory(_ input: String, selectForTimer: Bool = true) -> ActivityCategory? {
        guard let proposed = ActivityCategory(customName: input) else {
            problem = "请输入 1 到 24 个字的分类名称。"
            return nil
        }
        guard canUseCategoryName(proposed.name) else { return nil }
        guard !allCategories.contains(where: { $0.calendarName == proposed.calendarName }) else {
            problem = "此名称曾用于另一个分类，请选择不同的名称。"
            return nil
        }
        let category = ActivityCategory.fromCalendarName(proposed.calendarName) ?? proposed
        var next = log
        if var settings = next.categorySettings, settings.deletedReplacements?[category.rawValue] != nil {
            settings.deletedReplacements?.removeValue(forKey: category.rawValue)
            next.categorySettings = settings
        }
        if !ActivityCategory.allCases.contains(category) {
            next.customCategories = (next.customCategories ?? []) + [category]
        }
        guard saveLog(next) else { return nil }
        if selectForTimer { selectCategory(category) }
        return category
    }

    func renameCategory(_ category: ActivityCategory, to input: String) -> Bool {
        guard let name = ActivityCategory(customName: input)?.name else {
            problem = "请输入 1 到 24 个字的分类名称。"
            return false
        }
        guard canUseCategoryName(name, excluding: category) else { return false }
        guard name != categoryName(category) else { return true }
        var settings = categorySettings
        settings.names[category.rawValue] = name == category.name ? nil : name
        return saveCategorySettings(settings, for: category)
    }

    func setReviewGroup(_ group: ReviewCategoryGroup, for category: ActivityCategory) -> Bool {
        guard reviewGroup(for: category) != group else { return true }
        var settings = categorySettings
        var groups = settings.reviewGroups ?? [:]
        groups[category.rawValue] = group == ReviewCategoryGroup.defaultGroup(for: category) ? nil : group
        settings.reviewGroups = groups.isEmpty ? nil : groups
        return saveCategorySettings(settings, for: category)
    }

    func setCategoryActive(_ category: ActivityCategory, active: Bool) -> Bool {
        guard isCategoryActive(category) != active else { return true }
        var settings = categorySettings
        if active {
            settings.inactive.remove(category)
        } else {
            guard categories.count > 1 else {
                problem = "请至少保留一个启用的分类。"
                return false
            }
            settings.inactive.insert(category)
        }
        guard saveCategorySettings(settings, for: category) else { return false }
        selectActiveCategoryIfNeeded()
        return true
    }

    func categoryIsInUse(_ category: ActivityCategory) -> Bool {
        active?.category == category || log.records.contains { $0.category == category }
            || (log.plans?.contains { $0.category == category } ?? false)
            || (log.cyclePlans?.values.contains { $0.contains { $0.category == category } } ?? false)
    }

    func categoryDeletionChoices(for category: ActivityCategory) -> [ActivityCategory] {
        categories.filter { $0 != category }
    }

    func deleteCategory(_ category: ActivityCategory, movingTo replacement: ActivityCategory) -> Bool {
        guard allCategories.contains(category) else { return true }
        guard categoryDeletionChoices(for: category).contains(replacement) else {
            problem = "请选择另一个启用的分类。"
            return false
        }
        var settings = categorySettings
        let existingReplacements = settings.deletedReplacements ?? [:]
        settings.deletedReplacements = existingReplacements.mapValues { $0 == category ? replacement : $0 }
        settings.deletedReplacements?[category.rawValue] = replacement
        settings.inactive.remove(category)
        settings.names.removeValue(forKey: category.rawValue)
        settings.reviewGroups?.removeValue(forKey: category.rawValue)

        var next = log
        next.categorySettings = settings
        next.customCategories?.removeAll { $0 == category }
        if next.active?.category == category { next.active?.category = replacement }
        let affectedRecords = next.records.filter { $0.category == category }
        for index in next.records.indices where next.records[index].category == category {
            next.records[index].reassignCategory(replacement)
        }
        let affectedPlans = (next.plans ?? []).filter { $0.category == category }
        if var plans = next.plans {
            for index in plans.indices where plans[index].category == category {
                plans[index].category = replacement
            }
            next.plans = plans
        }
        migrateCycleCategories(from: category, to: replacement, in: &next)
        queueReports(for: affectedRecords, affectingPlans: affectedPlans, in: &next)
        guard saveLog(next) else { return false }
        if selectedCategory == category { selectCategory(replacement) }
        status = "已删除分类"
        mirrorPending()
        retryChangedReports()
        exportScheduledReports()
        return true
    }

    private func migrateCycleCategories(from category: ActivityCategory, to replacement: ActivityCategory,
                                        in next: inout ActivityLog) {
        guard var cycles = next.cyclePlans else { return }
        let dateParser = ISO8601DateFormatter()
        dateParser.formatOptions = [.withFullDate]
        dateParser.timeZone = localCalendar.timeZone
        var reports: [URL: PendingReview] = [:]
        for (key, items) in cycles where items.contains(where: { $0.category == category }) {
            cycles[key] = items.map { item in
                var item = item
                if item.category == category { item.category = replacement }
                return item
            }
            let fields = key.split(separator: "|", maxSplits: 1)
            if fields.count == 2, let period = ReviewPeriod(rawValue: String(fields[0])),
               let date = dateParser.date(from: String(fields[1])) {
                let url = ReviewWriter.url(for: period, date: date, directory: reviewDirectory)
                reports[url] = PendingReview(period: period, date: date)
            }
        }
        next.cyclePlans = cycles
        queueExistingReports(reports, in: &next)
    }

    private func saveCategorySettings(_ settings: CategorySettings, for category: ActivityCategory) -> Bool {
        var next = log
        next.categorySettings = settings
        if !ActivityCategory.allCases.contains(category), !(next.customCategories ?? []).contains(category) {
            next.customCategories = (next.customCategories ?? []) + [category]
        }
        return saveLog(next)
    }

    private func canUseCategoryName(_ name: String, excluding category: ActivityCategory? = nil) -> Bool {
        guard !allCategories.contains(where: {
            $0 != category && categoryName($0).localizedCaseInsensitiveCompare(name) == .orderedSame
        }) else {
            problem = "已有同名分类，可在管理列表中找到它。"
            return false
        }
        return true
    }

    private func selectActiveCategoryIfNeeded() {
        if !isCategoryActive(selectedCategory), let first = categories.first {
            selectCategory(first)
        }
    }

    private func selectCategory(_ category: ActivityCategory) {
        selectedCategory = category
        defaults.set(category.rawValue, forKey: "category")
    }

    func planLinking(_ entry: ReminderEntry, on date: Date) -> WorkPlan? {
        let day = ReviewPeriod.day.interval(at: date)
        return plans.first {
            $0.start < day.end && $0.end > day.start && $0.reminderLink?.matches(entry.planLink) == true
        }
    }

    func startPlan(_ plan: WorkPlan) {
        guard let saved = plans.first(where: { $0.id == plan.id }) else { return }
        start(saved.category, title: saved.title, preset: selectedPreset, planID: saved.id, cycleItemID: saved.cycleItemID)
    }

    func startCyclePlanItem(_ item: CyclePlanItem, equivalentItems: [CyclePlanItem] = []) {
        guard let saved = cycleItem(withID: item.id) else { return }
        let now = Date.now
        let sameTitle = TaskTitle.key(saved.title)
        let equivalentIDs = Set(equivalentItems.filter { TaskTitle.key($0.title) == sameTitle }.map(\.id))
        let association = FocusPlanLink.forCycleItem(saved.id, at: now, plans: log.plans ?? [],
                                                     matchingTitle: saved.title, equivalentIDs: equivalentIDs)
        start(saved.category, title: saved.title, preset: selectedPreset,
              planID: association.planID, cycleItemID: association.cycleItemID, startedAt: now)
    }

    private func matchingPlan(title: String, at date: Date) -> FocusPlanLink? {
        FocusPlanLink.matching(title: title, at: date, plans: log.plans ?? [],
                               dayItems: cyclePlanItems(for: .day, date: date))
    }

    func linkedPlanTitle(planID: UUID?, cycleItemID: UUID?) -> String? {
        planID.flatMap { id in log.plans?.first { $0.id == id }?.title }
            ?? cycleItemID.flatMap { cycleItem(withID: $0)?.title }
    }

    private func cycleItem(withID id: UUID) -> CyclePlanItem? {
        log.cyclePlans?.values.lazy.flatMap { $0 }.first { $0.id == id }
    }

    func cyclePlanItems(for cycle: PlanCycle, date: Date) -> [CyclePlanItem] {
        log.cyclePlans?[cycle.key(at: date)] ?? []
    }

    func saveCyclePlanItem(_ item: CyclePlanItem, for cycle: PlanCycle, date: Date,
                           executionTime: DateInterval? = nil, editingBlockID: UUID? = nil) -> Bool {
        var updated = item
        updated.category = currentCategory(item.category)
        updated.title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !updated.title.isEmpty else {
            problem = "请填写计划名称。"
            return false
        }
        updated.notes = item.notes.flatMap(normalizedReflection)
        var items = cyclePlanItems(for: cycle, date: date)
        let originalItem = items.first { $0.id == item.id }
        var scheduledBlock: WorkPlan?
        if let executionTime {
            guard executionTime.duration > 0 else {
                problem = "结束时间须晚于开始时间。"
                return false
            }
            let existing = editingBlockID.flatMap { id in
                plans.first { $0.id == id && $0.cycleItemID == item.id }
            }
            guard editingBlockID == nil || existing != nil else {
                problem = "执行时段已变更，请重新打开计划。"
                return false
            }
            var block = existing ?? WorkPlan(title: updated.title, category: updated.category,
                                             start: executionTime.start, end: executionTime.end,
                                             notes: updated.notes, cycleItemID: updated.id)
            block.start = executionTime.start
            block.end = executionTime.end
            scheduledBlock = block
        }
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = updated
        } else {
            items.append(updated)
        }
        return commitCyclePlan(items, for: cycle, date: date, status: "已保存\(cycle.title)",
                               scheduledBlock: scheduledBlock, revision: originalItem.map { ($0, updated) })
    }

    func deleteCyclePlanItem(_ item: CyclePlanItem, from cycle: PlanCycle, date: Date) -> Bool {
        let items = cyclePlanItems(for: cycle, date: date)
        guard items.contains(where: { $0.id == item.id }) else { return true }
        return commitCyclePlan(items.filter { $0.id != item.id }, for: cycle, date: date,
                               status: "已删除计划条目", removingLinkTo: item.id)
    }

    private func commitCyclePlan(_ items: [CyclePlanItem], for cycle: PlanCycle, date: Date,
                                 status message: String, removingLinkTo removedID: UUID? = nil,
                                 scheduledBlock: WorkPlan? = nil,
                                 revision: (previous: CyclePlanItem, updated: CyclePlanItem)? = nil) -> Bool {
        let key = cycle.key(at: date)
        var next = log
        var allItems = next.cyclePlans ?? [:]
        allItems[key] = items.isEmpty ? nil : items
        next.cyclePlans = allItems.isEmpty ? nil : allItems
        var affectedBlocks: [WorkPlan] = []
        if let scheduledBlock {
            let previous = next.plans?.first { $0.id == scheduledBlock.id }
            next.plans = (next.plans ?? []).filter { $0.id != scheduledBlock.id } + [scheduledBlock]
            affectedBlocks = [previous, scheduledBlock].compactMap { $0 }
        }
        if let revision {
            let source = CyclePlanSource(key: key, item: revision.updated)
            affectedBlocks += next.synchronizePlanDetails(of: source, from: revision.previous, to: revision.updated)
        }
        if !affectedBlocks.isEmpty { queueReports(for: [], affectingPlans: affectedBlocks, in: &next) }
        if let removedID {
            let affected = next.records.filter { $0.cycleItemID == removedID }
            if let blocks = next.plans {
                next.plans = blocks.map { block in
                    var block = block
                    if block.cycleItemID == removedID { block.cycleItemID = nil }
                    return block
                }
            }
            if next.active?.cycleItemID == removedID { next.active?.cycleItemID = nil }
            for index in next.records.indices where next.records[index].cycleItemID == removedID {
                next.records[index].cycleItemID = nil
            }
            if !affected.isEmpty { queueReports(for: affected, in: &next) }
        }
        queueCycleReport(for: cycle, at: date, in: &next)
        guard saveLog(next) else { return false }
        reportStamps.removeValue(forKey: key)
        status = message
        retryChangedReports()
        exportScheduledReports()
        return true
    }

    func draftTimeBlock(for itemID: UUID, in interval: DateInterval) -> WorkPlan? {
        guard let item = cycleItem(withID: itemID) else { return nil }
        return WorkPlan(title: item.title, category: item.category, start: interval.start, end: interval.end,
                        notes: item.notes, cycleItemID: itemID)
    }

    func savePlan(_ plan: WorkPlan) -> Bool {
        guard plan.end > plan.start, !plan.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            problem = "请填写工作内容，并选择有效的计划时段。"
            return false
        }
        let existing = plans.first { $0.id == plan.id }
        var updated = plan
        updated.category = currentCategory(plan.category)
        updated.notes = plan.notes.flatMap(normalizedReflection)
        if let existing {
            updated.reminderLink = existing.reminderLink
            updated.comparisonNote = existing.comparisonNote
            updated.cycleItemID = existing.cycleItemID
        } else if let id = updated.cycleItemID, cycleItem(withID: id) == nil {
            problem = "原计划已无法关联，请重新选择计划时段。"
            return false
        }
        return commitPlan(updated, replacing: existing, status: "已保存计划时段")
    }

    func savePlanComparison(_ note: String, for id: UUID) -> Bool {
        guard let plan = plans.first(where: { $0.id == id }) else { return false }
        var updated = plan
        updated.comparisonNote = normalizedReflection(note)
        if updated.comparisonNote == plan.comparisonNote { return true }
        return commitPlan(updated, replacing: plan, status: "已保存对比心得")
    }

    func linkPlanReminder(_ id: UUID, to entry: ReminderEntry) -> Bool {
        guard let plan = plans.first(where: { $0.id == id }) else { return false }
        var updated = plan
        updated.reminderLink = entry.planLink
        return commitPlan(updated, replacing: plan, status: "已关联到提醒事项")
    }

    func unlinkPlanReminder(_ id: UUID) -> Bool {
        guard let plan = plans.first(where: { $0.id == id }) else { return false }
        var updated = plan
        updated.reminderLink = nil
        return commitPlan(updated, replacing: plan, status: "已取消计划与提醒事项的关联")
    }

    func deletePlan(_ plan: WorkPlan) -> Bool {
        guard let saved = plans.first(where: { $0.id == plan.id }) else { return true }
        return commitPlan(nil, replacing: saved, status: "已删除计划时段")
    }

    private func commitPlan(_ plan: WorkPlan?, replacing previous: WorkPlan?, status message: String) -> Bool {
        var next = log
        var updated = plans
        if let previous { updated.removeAll { $0.id == previous.id } }
        if let plan { updated.append(plan) }
        next.plans = updated
        var affectedPlans = [plan, previous].compactMap { $0 }
        if let plan, let previous, !plan.hasSameDetails(as: previous),
           let id = plan.cycleItemID, let source = next.cyclePlanSources[id] {
            affectedPlans += next.synchronizePlanDetails(of: source, from: previous, to: plan)
            if let (cycle, date) = source.period { queueCycleReport(for: cycle, at: date, in: &next) }
        }
        let unlinked = plan == nil ? previous.map { removed in next.records.filter { $0.planID == removed.id } } ?? [] : []
        queueReports(for: unlinked, affectingPlans: affectedPlans, in: &next)
        guard saveLog(next) else { return false }
        status = message
        retryChangedReports()
        exportScheduledReports()
        return true
    }

    func tickTimer() {
        let now = Date.now
        if active != nil || focusBreak != nil {
            if let active, let timing = active.focusTiming,
               let end = active.timer.deadline(for: timing.target), end <= now {
                finish(at: end, completed: timing)
            } else if let rest = focusBreak, let end = rest.clock?.deadline(for: rest.target), end <= now {
                skipBreak(completed: true)
            }
        }
        var label = ""
        if let active {
            let title = Self.menuTitle(active.title)
            let elapsed = active.timer.elapsed(at: now)
            let remaining = active.focusTiming.map { $0.target - elapsed }
            let pause = active.timer.runningSince == nil ? "暂停 " : ""
            label = "\(title) · \(pause)\(remaining == nil ? "" : "剩余 ")\(focusTimeText(remaining ?? elapsed, countdown: remaining != nil))"
        } else if let rest = focusBreak, let clock = rest.clock {
            let pause = clock.runningSince == nil ? "暂停 " : ""
            label = "休息 · \(pause)剩余 \(focusTimeText(rest.target - clock.elapsed(at: now), countdown: true))"
        }
        timerDisplay.update(at: now, label: label)
        #if os(macOS)
        updateClockTask()
        #endif
    }

    // Wake only for a running clock. A late wake always recomputes from the
    // recorded timestamps, including after system sleep and pauses.
    private func updateClockTask() {
        guard let clock = active?.timer ?? focusBreak?.clock, clock.runningSince != nil else {
            clockTask?.cancel()
            clockTask = nil
            return
        }
        guard clockTask == nil else { return }
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let clock = self?.active?.timer ?? self?.focusBreak?.clock,
                      clock.runningSince != nil else { return }
                let elapsed = clock.elapsed(at: .now)
                let untilNextSecond = 1 - elapsed.truncatingRemainder(dividingBy: 1)
                do {
                    try await Task.sleep(for: .seconds(max(0.01, untilNextSecond)), tolerance: .milliseconds(15))
                } catch { return }
                guard !Task.isCancelled else { return }
                self?.tickTimer()
            }
        }
    }

    private static func menuTitle(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > 12 ? String(line.prefix(12)) + "…" : line
    }

    func togglePause() {
        tickTimer()
        let now = Date.now
        var next = log
        if var active = next.active {
            var clock = active.timer
            clock.toggle(at: now)
            active.clock = clock
            next.active = active
        } else if var rest = next.focusBreak, var clock = rest.clock {
            clock.toggle(at: now)
            rest.clock = clock
            next.focusBreak = rest
        } else { return }
        if saveLog(next) {
            tickTimer()
            updateFocusReminders()
        }
    }

    func startBreak() {
        guard let rest = focusBreak, rest.clock == nil else { return }
        beginBreak(rest)
    }

    private func beginBreak(_ pending: FocusBreak) {
        var rest = pending
        rest.clock = FocusClock(runningSince: .now)
        var next = log
        next.focusBreak = rest
        guard saveLog(next) else { return }
        tickTimer()
        updateFocusReminders()
        announceBreakStart(rest)
    }

    private func announceBreakStart(_ rest: FocusBreak, recordedDuration: TimeInterval? = nil,
                                    continuing previous: ActiveActivity? = nil) {
        let duration = "休息 \(rest.minutes) 分钟"
        if let recordedDuration {
            status = "已记录 \(durationText(recordedDuration)) · 开始\(duration)"
        } else {
            status = "开始\(duration)"
        }
        #if os(macOS)
        let detail = recordedDuration == nil ? duration : "本轮专注结束 · \(duration)"
        showFocusCompletion(title: "休息开始", detail: detail,
                            actions: previous.flatMap { completionActions(from: $0, offerBreak: false) })
        #endif
    }

    func skipBreak(completed: Bool = false) {
        guard focusBreak != nil else { return }
        var next = log
        next.focusBreak = nil
        guard saveLog(next) else { return }
        #if os(macOS)
        completionReminder.dismiss()
        #endif
        if completed { keepDeadlineNotificationUntil = .now.addingTimeInterval(2) }
        status = completed ? "休息结束" : "已跳过休息"
        if !completed { tickTimer() }
        updateFocusReminders()
    }

    var focusReflectionText: String { focusReflectionDraft ?? active?.reflection ?? "" }

    func updateFocusReflectionDraft(_ text: String, startedAt start: Date) {
        guard active?.start == start else { return }
        focusReflectionDraft = text
        focusReflectionSaveTask?.cancel()
        focusReflectionSaveTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(400))
            } catch {
                return
            }
            self?.saveFocusReflection()
        }
    }

    @discardableResult
    func saveFocusReflection() -> Bool {
        focusReflectionSaveTask?.cancel()
        focusReflectionSaveTask = nil
        guard let draft = focusReflectionDraft, var current = active else { return true }
        let note = normalizedReflection(draft)
        guard current.reflection != note else { return true }
        current.reflection = note
        var next = log
        next.active = current
        return saveLog(next)
    }

    private func clearFocusReflectionDraft() {
        focusReflectionSaveTask?.cancel()
        focusReflectionSaveTask = nil
        focusReflectionDraft = nil
    }

    func cancelFocus(startedAt start: Date) {
        guard active?.start == start else { return }
        var next = log
        next.active = nil
        guard saveLog(next) else { return }
        clearFocusReflectionDraft()
        focusReminders.update(start: nil)
        status = "已取消计时"
        tickTimer()
    }

    func finish() {
        guard let active else { return }
        if let timing = active.focusTiming, let deadline = active.timer.deadline(for: timing.target), deadline <= .now {
            finish(at: deadline, completed: timing)
        } else {
            finish(at: .now, completed: nil)
        }
        tickTimer()
    }

    private func finish(at end: Date, completed: FocusTiming?) {
        guard let current = active else { return }
        let spans = current.timer.recordedSpans(until: end)
        var next = log
        next.active = nil
        var automaticBreak: FocusBreak?
        if let completed {
            let rounds = (next.completedRounds ?? 0) + 1
            next.completedRounds = rounds
            let minutes = current.customTiming == nil && rounds % 4 == 0 ? 15 : completed.breakMinutes
            let clock = breakMode == .automatic ? FocusClock(runningSince: .now) : nil
            let rest = FocusBreak(minutes: minutes, clock: clock)
            next.focusBreak = rest
            if clock != nil { automaticBreak = rest }
        }
        guard let first = spans.first, let last = spans.last else {
            if saveLog(next) {
                clearFocusReflectionDraft()
                updateFocusReminders()
                if let automaticBreak { announceBreakStart(automaticBreak) }
            }
            return
        }
        let activity = Activity(title: current.title, category: current.category, start: first.start, end: last.end,
                                planID: current.planID, segments: spans.count > 1 ? spans : nil,
                                reflection: normalizedReflection(focusReflectionText), cycleItemID: current.cycleItemID)
        next.records.append(activity)
        queueReports(for: [activity], in: &next)
        guard saveLog(next) else { return }
        clearFocusReflectionDraft()
        latestFinishedID = activity.id
        #if !os(macOS)
        if completed != nil { keepDeadlineNotificationUntil = .now.addingTimeInterval(2) }
        #endif
        updateFocusReminders()
        if let automaticBreak {
            announceBreakStart(automaticBreak, recordedDuration: activity.elapsed, continuing: current)
        } else {
            status = "已记录 \(durationText(activity.elapsed))"
            #if os(macOS)
            let message = completed == nil ? "计时结束" : "本轮专注结束"
            showFocusCompletion(title: message, detail: status, actions: completionActions(from: current, offerBreak: true))
            #endif
        }
        mirrorPending()
        retryChangedReports()
        exportScheduledReports()
    }

    func suggestedPastInterval(endingAt end: Date = .now) -> DateInterval {
        let duration: TimeInterval = 30 * 60
        let dayStart = localCalendar.startOfDay(for: end)
        let running = active?.timer.recordedSpans(until: end) ?? []
        let occupied = (log.records.flatMap(\.spans) + running)
            .filter { $0.start < end && $0.end > dayStart }
            .sorted { $0.end > $1.end }
        var finish = end
        for span in occupied where span.start < finish {
            if finish.timeIntervalSince(span.end) >= 60 {
                return DateInterval(start: max(span.end, finish.addingTimeInterval(-duration)), end: finish)
            }
            finish = max(dayStart, span.start)
        }
        if finish > dayStart {
            return DateInterval(start: max(dayStart, finish.addingTimeInterval(-duration)), end: finish)
        }
        return DateInterval(start: end.addingTimeInterval(-duration), end: end)
    }

    @discardableResult
    func addPast(category: ActivityCategory, title: String, from start: Date, to end: Date, reflection: String = "") -> Bool {
        let category = currentCategory(category)
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let association = matchingPlan(title: text, at: start)
        let activity = Activity(title: text.isEmpty ? categoryName(category) : text, category: category, start: start, end: end,
                                planID: association?.planID, reflection: normalizedReflection(reflection),
                                cycleItemID: association?.cycleItemID)
        guard validateRecordTime(activity) else { return false }
        var next = log
        next.records.append(activity)
        queueReports(for: [activity], in: &next)
        guard saveLog(next) else { return false }
        status = "已记录 \(durationText(activity.elapsed))"
        mirrorPending()
        retryChangedReports()
        exportScheduledReports()
        return true
    }

    func editRecord(_ original: Activity, category: ActivityCategory, title: String, from start: Date, to end: Date,
                    reflection: String) -> Bool {
        guard let index = log.records.firstIndex(where: { $0.id == original.id }),
              end > start, end <= .now else {
            problem = "请选择有效的起止时间。结束时间不能晚于现在。"
            return false
        }
        let previous = log.records[index]
        var edited = previous
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.category = currentCategory(category)
        edited.title = text.isEmpty ? categoryName(edited.category) : text
        edited.reflection = normalizedReflection(reflection)
        let timeChanged = start != previous.start || end != previous.end
        if timeChanged {
            edited.start = start
            edited.end = end
            if edited.segments != nil {
                let spans = previous.editedSpans(from: start, to: end)
                edited.start = spans.first?.start ?? start
                edited.end = spans.last?.end ?? end
                edited.segments = spans.count == 1 ? nil : spans
            }
            guard validateRecordTime(edited) else { return false }
        }
        let calendarChanged = timeChanged || edited.category != previous.category || edited.title != previous.title
        if calendarChanged {
            edited.revision = max(.now, (previous.revision ?? .distantPast).addingTimeInterval(0.001))
            edited.previousRanges = (previous.previousRanges ?? []) + [FocusSpan(start: previous.start, end: previous.end)]
        } else if edited.reflection == previous.reflection {
            return true
        }
        return commitRecordEdit(edited, at: index, timingChanged: calendarChanged)
    }

    @discardableResult
    func deleteRecord(_ id: UUID) -> Bool {
        guard let record = log.records.first(where: { $0.id == id }) else { return true }
        var next = log
        next.records.removeAll { $0.id == id }
        var deletions = next.deletedActivities ?? []
        deletions.append(ActivityDeletion(record))
        next.deletedActivities = deletions
        queueReports(for: [record], in: &next)
        guard saveLog(next) else { return false }
        if latestFinishedID == id { latestFinishedID = nil }
        status = "已删除执行记录"
        syncDeletedActivities()
        retryChangedReports()
        exportScheduledReports()
        return true
    }

    func setRecordPlan(_ id: UUID, planID: UUID?) -> Bool {
        guard let index = log.records.firstIndex(where: { $0.id == id }) else {
            problem = "这条计时记录已不存在。"
            return false
        }
        let plan = planID.flatMap { id in log.plans?.first(where: { $0.id == id }) }
        if planID != nil, plan == nil {
            problem = "这个计划已不存在，请重新选择。"
            return false
        }
        var record = log.records[index]
        guard record.planID != planID || record.cycleItemID != plan?.cycleItemID else { return true }
        record.planID = planID
        record.cycleItemID = plan?.cycleItemID
        return commitRecordEdit(record, at: index, timingChanged: false,
                                message: planID == nil ? "已解除计划关联" : "已关联计时与计划")
    }

    func saveReflection(_ reflection: String, for id: UUID) -> Bool {
        guard let index = log.records.firstIndex(where: { $0.id == id }) else { return false }
        var edited = log.records[index]
        let text = normalizedReflection(reflection)
        guard edited.reflection != text else { return true }
        edited.reflection = text
        return commitRecordEdit(edited, at: index, timingChanged: false)
    }

    private func commitRecordEdit(_ record: Activity, at index: Int, timingChanged: Bool,
                                  message: String? = nil) -> Bool {
        let previous = log.records[index]
        let shouldMirror = timingChanged || (syncReflectionsToCalendar && record.reflection != previous.reflection)
        var edited = record
        if shouldMirror { edited.mirrored = false }
        var next = log
        next.records[index] = edited
        queueReports(for: [previous, edited], in: &next)
        guard saveLog(next) else { return false }
        status = message ?? (timingChanged ? "已更新计时记录" : "已保存执行心得")
        if shouldMirror { mirrorPending() }
        retryChangedReports()
        exportScheduledReports()
        return true
    }

    func setReflectionCalendarSync(_ enabled: Bool) {
        guard enabled != syncReflectionsToCalendar else { return }
        var next = log
        next.syncReflectionsToCalendar = enabled
        for index in next.records.indices where next.records[index].reflection != nil {
            next.records[index].mirrored = false
        }
        guard saveLog(next) else { return }
        status = enabled ? "已开启日历备注同步" : "已关闭日历备注同步"
        mirrorPending()
    }

    private func normalizedReflection(_ text: String) -> String? {
        let value = text.replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func validateRecordTime(_ activity: Activity) -> Bool {
        guard activity.end > activity.start, activity.end <= .now, activity.elapsed > 0 else {
            problem = "请选择有效的起止时间。结束时间不能晚于现在。"
            return false
        }
        return true
    }

    private func saveLog(_ next: ActivityLog) -> Bool {
        guard canWriteLog else {
            problem = "计时记录文件无法读取，写入已暂停。"
            return false
        }
        do {
            try JSONEncoder().encode(next).write(to: logURL, options: .atomic)
            log = next
            return true
        } catch {
            problem = "无法保存计时记录。\(error.localizedDescription)"
            return false
        }
    }

    func requestCalendar() {
        Task {
            do {
                _ = try await store.requestFullAccessToEvents()
                refreshCalendarStatus(includeHistory: true)
                if !hasCalendarAccess { problem = "请在系统设置的「隐私与安全性 → 日历」中启用访问权限。" }
            } catch {
                problem = "无法连接苹果日历。\(error.localizedDescription)"
            }
        }
    }

    func requestReminders() {
        Task {
            do {
                _ = try await store.requestFullAccessToReminders()
                updateReminderAccess()
                await refreshReminders()
                if remindersAccess != .fullAccess {
                    problem = "请在系统设置的「隐私与安全性 → 提醒事项」中启用访问权限。"
                }
            } catch {
                problem = "无法连接提醒事项。\(error.localizedDescription)"
            }
        }
    }

    // Closing the window keeps recording, mirroring and report scheduling alive.
    // Only the window consumes these EventKit objects. Ignore in-flight fetches.
    func setWindowOpen(_ open: Bool) {
        guard windowOpen != open else { return }
        windowOpen = open
        if open {
            windowBecameKey()
        } else {
            pendingWindowRefresh?.cancel()
            pendingWindowRefresh = nil
            reminderFetchVersion += 1
            plannedEvents = []
            reminders = []
            reminderLists = []
        }
    }

    // Opening and gaining focus can happen in the same run-loop turn.
    // Preserve immediate history refresh on a store change or a manual request.
    func windowBecameKey() {
        guard windowOpen, pendingWindowRefresh == nil else { return }
        pendingWindowRefresh = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard let self, self.windowOpen else { return }
            self.pendingWindowRefresh = nil
            await self.reloadPermissions(includeHistory: self.historyChanged)
        }
    }

    func refresh() {
        pendingWindowRefresh?.cancel()
        pendingWindowRefresh = nil
        Task { await reloadPermissions(includeHistory: true) }
    }

    private func updateReminderAccess() {
        let access = EKEventStore.authorizationStatus(for: .reminder)
        if remindersAccess != access { remindersAccess = access }
    }

    private func reloadPermissions(includeHistory: Bool) async {
        refreshCalendarStatus(includeHistory: includeHistory)
        updateReminderAccess()
        await refreshReminders()
        await refreshNotificationSettings()
        #if os(macOS)
        let currentLoginStatus = SMAppService.mainApp.status
        if loginStatus != currentLoginStatus { loginStatus = currentLoginStatus }
        #endif

        if hasNotificationAccess, reviewNotificationEnabled {
            let pending = await notifications.pendingNotificationRequests()
            if reviewNotificationEnabled, !pending.contains(where: { $0.identifier == notificationID }) {
                await scheduleReviewNotification()
            }
        }
    }

    private func refreshCalendarStatus(includeHistory: Bool = false) {
        let access = EKEventStore.authorizationStatus(for: .event)
        if calendarAccess != access { calendarAccess = access }
        guard hasCalendarAccess else {
            nextHistoryRefresh = .distantPast
            if !plannedEvents.isEmpty { plannedEvents = [] }
            if !availableSources.isEmpty { availableSources = [] }
            return
        }
        availableSources = store.sources.filter { $0.sourceType == .calDAV || $0.sourceType == .local }
        refreshTodayEvents()
        if includeHistory || Date.now >= nextHistoryRefresh {
            historyChanged = false
            importCalendarHistory()
            nextHistoryRefresh = .now.addingTimeInterval(300)
        }
        mirrorPending()
    }

    private func importCalendarHistory() {
        guard canWriteLog, let source = calendarSource(), source.sourceType == .calDAV else { return }
        let calendars = store.calendars(for: .event).filter {
            $0.source.sourceIdentifier == source.sourceIdentifier && ActivityCategory.fromCalendarName($0.title) != nil
        }
        let now = Date.now
        guard !calendars.isEmpty,
              let since = localCalendar.date(byAdding: .year, value: -3, to: now) else { return }
        let predicate = store.predicateForEvents(withStart: since, end: now, calendars: calendars)
        let entries = store.events(matching: predicate).compactMap { event -> (Activity, CalendarRecordStamp)? in
            guard let eventCalendar = event.calendar,
                  let category = ActivityCategory.fromCalendarName(eventCalendar.title),
                  let id = Activity.calendarID(from: event.notes),
                  let stamp = CalendarRecordStamp(notes: event.notes),
                  let start = event.startDate, let end = event.endDate,
                  event.status != .canceled, end > start, end <= now else { return nil }

            return (Activity(id: id, title: event.title ?? category.name, category: category,
                             start: start, end: end, mirrored: true, revision: stamp.revision,
                             calendarSourceID: source.sourceIdentifier), stamp)
        }
        let groups = Dictionary(grouping: entries) { $0.0.id }
        let incoming = groups.values.compactMap { group -> Activity? in
            let revisions = Dictionary(grouping: group) { $0.1.revision ?? .distantPast }
            for revision in revisions.keys.sorted(by: >) {
                let parts = revisions[revision] ?? []
                guard let first = parts.first else { continue }
                let indexed = Dictionary(parts.map { ($0.1.index, $0.0) }, uniquingKeysWith: { left, _ in left })
                let ordered = indexed.keys.sorted().compactMap { indexed[$0] }
                guard ordered.count == first.1.count, let last = ordered.last, var activity = ordered.first,
                      parts.allSatisfy({ $0.1.count == first.1.count }) else { continue }
                activity.end = last.end
                if ordered.count > 1 {
                    activity.segments = ordered.map { FocusSpan(start: $0.start, end: $0.end) }
                }
                return activity
            }
            return nil
        }
        var next = log
        let before = Dictionary(log.records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard next.mergeCalendarRecords(incoming) else { return }
        let changed = next.records.filter { item in
            guard let old = before[item.id] else { return true }
            return item.revision != old.revision
        }
        queueReports(for: changed + changed.compactMap { before[$0.id] }, in: &next)
        if saveLog(next) {
            status = "已接收日历中的计时记录"
            retryChangedReports()
            exportScheduledReports()
        }
    }

    private func refreshTodayEvents() {
        guard windowOpen else { return }
        plannedEvents = scheduledEvents(in: ReviewPeriod.day.interval(at: .now))
    }

    func scheduledEvents(in interval: DateInterval) -> [EKEvent] {
        guard hasCalendarAccess else { return [] }
        let predicate = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: nil)
        return store.events(matching: predicate).filter {
            $0.status != .canceled && Activity.calendarID(from: $0.notes) == nil
        }
        .sorted { $0.startDate < $1.startDate }
    }

    func deleteEvent(_ event: EKEvent) {
        guard hasCalendarAccess, event.calendar?.allowsContentModifications == true,
              Activity.calendarID(from: event.notes) == nil else {
            problem = "无法删除该日程。请检查日历访问权限。"
            return
        }
        do {
            try store.remove(event, span: .thisEvent, commit: true)
            refreshTodayEvents()
            status = "已删除日历日程"
        } catch {
            problem = "无法删除日历日程。\(error.localizedDescription)"
        }
    }

    private func calendarSource() -> EKSource? {
        if !sourceSelection.isEmpty {
            return availableSources.first { $0.sourceIdentifier == sourceSelection }
        }
        let iCloud = availableSources.first {
            $0.sourceType == .calDAV && $0.title.localizedCaseInsensitiveCompare("iCloud") == .orderedSame
        }
        #if os(macOS)
        return iCloud ?? availableSources.first { $0.sourceType == .local }
        #else
        return iCloud
        #endif
    }

    var destinationDescription: String {
        guard hasCalendarAccess else { return "授权后可同步计时记录。" }
        return calendarSource().map { "计时记录将写入「\($0.title)」下按类别创建的日历。" }
            ?? "请选择日历账户。开通 iCloud 日历后可跨设备同步。"
    }

    private func mirrorPending() {
        guard hasCalendarAccess, canWriteLog else { return }
        syncDeletedActivities()
        var next = log
        var didMirror = false
        var failed = false
        for index in next.records.indices where !next.records[index].mirrored {
            let activity = next.records[index]
            let source = activity.calendarSourceID.flatMap { id in
                availableSources.first { $0.sourceIdentifier == id }
            } ?? (activity.calendarSourceID == nil ? calendarSource() : nil)
            guard let source else { continue }
            do {
                let calendar = try calendar(for: activity.category, source: source)
                try mirror(activity, to: calendar)
                next.records[index].mirrored = true
                next.records[index].calendarSourceID = source.sourceIdentifier
                next.records[index].previousRanges = nil
                didMirror = true
            } catch {
                store.reset()
                problem = "计时记录已保存在本机，日历同步待重试。\(error.localizedDescription)"
                failed = true
                break
            }
        }
        if didMirror, saveLog(next), !failed {
            status = "已同步到苹果日历"
        }
    }

    private func syncDeletedActivities() {
        guard hasCalendarAccess, canWriteLog, var deletions = log.deletedActivities,
              deletions.contains(where: { !$0.pendingRanges.isEmpty }) else { return }
        let sources = Set(store.sources.map(\.sourceIdentifier))
        let calendars = store.calendars(for: .event).filter {
            ActivityCategory.fromCalendarName($0.title) != nil
        }
        var changed = false
        for index in deletions.indices where !deletions[index].pendingRanges.isEmpty {
            let deletion = deletions[index]
            guard deletion.calendarSourceID.map(sources.contains) ?? true else { continue }
            let events = mirroredEvents(for: deletion.id, covering: deletion.pendingRanges, in: calendars)
            do {
                for event in events { try store.remove(event, span: .thisEvent, commit: false) }
                if !events.isEmpty { try store.commit() }
                deletions[index].pendingRanges = []
                changed = true
            } catch {
                store.reset()
                problem = "执行记录已从 InTime 删除，苹果日历中的对应记录待重试。\(error.localizedDescription)"
                break
            }
        }
        if changed {
            var next = log
            next.deletedActivities = deletions
            _ = saveLog(next)
        }
    }

    private func calendar(for category: ActivityCategory, source: EKSource) throws -> EKCalendar {
        if let match = store.calendars(for: .event).first(where: {
            $0.title == category.calendarName && $0.source.sourceIdentifier == source.sourceIdentifier
                && $0.allowsContentModifications
        }) {
            return match
        }

        let calendar = EKCalendar(for: .event, eventStore: store)
        calendar.title = category.calendarName
        calendar.source = source
        let hex = category.hex
        calendar.cgColor = CGColor(srgbRed: CGFloat(hex >> 16) / 255,
                                   green: CGFloat((hex >> 8) & 255) / 255,
                                   blue: CGFloat(hex & 255) / 255, alpha: 1)
        try store.saveCalendar(calendar, commit: true)
        return calendar
    }

    private func mirror(_ activity: Activity, to calendar: EKCalendar) throws {
        let calendars = store.calendars(for: .event).filter {
            $0.source.sourceIdentifier == calendar.source.sourceIdentifier
                && ActivityCategory.fromCalendarName($0.title) != nil
        }
        let ranges = (activity.previousRanges ?? []) + [FocusSpan(start: activity.start, end: activity.end)]
        var unused = mirroredEvents(for: activity.id, covering: ranges, in: calendars)
        for (index, span) in activity.spans.enumerated() {
            let match = unused.firstIndex { CalendarRecordStamp(notes: $0.notes)?.index == index }
            let event = match.map { unused.remove(at: $0) } ?? EKEvent(eventStore: store)
            event.calendar = calendar
            event.title = activity.title
            event.startDate = span.start
            event.endDate = span.end
            event.notes = activity.calendarNotes(for: index, includeReflection: syncReflectionsToCalendar)
            event.availability = .free
            try store.save(event, span: .thisEvent, commit: false)
        }
        for event in unused { try store.remove(event, span: .thisEvent, commit: false) }
        try store.commit()
    }

    private func mirroredEvents(for id: UUID, covering ranges: [FocusSpan], in calendars: [EKCalendar]) -> [EKEvent] {
        guard !calendars.isEmpty else { return [] }
        var existing: [String: EKEvent] = [:]
        for range in ranges {
            let query = store.predicateForEvents(withStart: range.start.addingTimeInterval(-60),
                                                 end: range.end.addingTimeInterval(60), calendars: calendars)
            for event in store.events(matching: query) where Activity.calendarID(from: event.notes) == id {
                if let identifier = event.eventIdentifier { existing[identifier] = event }
            }
        }
        return existing.values.sorted { $0.startDate < $1.startDate }
    }

    private func refreshReminders() async {
        guard windowOpen else { return }
        reminderFetchVersion += 1
        let version = reminderFetchVersion
        guard remindersAccess == .fullAccess else {
            if !reminders.isEmpty { reminders = [] }
            if !reminderLists.isEmpty { reminderLists = [] }
            return
        }
        reminderLists = store.calendars(for: .reminder).sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let open: [EKReminder] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { items in
                continuation.resume(returning: (items ?? []).filter { !$0.isCompleted })
            }
        }
        guard version == reminderFetchVersion else { return }
        reminders = open.map(ReminderEntry.init).sorted {
            let first = $0.due ?? .distantFuture
            let second = $1.due ?? .distantFuture
            if first != second { return first < second }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    @discardableResult
    func addReminder(title: String, due: Date?, notes: String = "", listID: String = "",
                     planID: UUID? = nil, allDay: Bool = false, recurrence: EKRecurrenceRule? = nil) -> Bool {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        guard remindersAccess == .fullAccess else {
            problem = "请先连接苹果提醒事项。"
            return false
        }
        guard recurrence == nil || due != nil else {
            problem = "重复待办需要设置首次提醒日期。"
            return false
        }
        let linkedPlan = planID.flatMap { id in plans.first { $0.id == id } }
        if planID != nil {
            guard let linkedPlan, linkedPlan.reminderLink == nil, canWriteLog else {
                problem = "请保存计划，并确认它可关联新的提醒。"
                return false
            }
        }
        let destination = listID.isEmpty ? store.defaultCalendarForNewReminders() : store.calendar(withIdentifier: listID)
        guard let destination, destination.allowedEntityTypes.contains(.reminder),
              destination.allowsContentModifications else {
            problem = "请选择一个可写入的苹果提醒事项列表。"
            return false
        }
        let reminder = EKReminder(eventStore: store)
        reminder.calendar = destination
        reminder.title = text
        let details = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !details.isEmpty { reminder.notes = details }
        if let due {
            let fields: Set<Calendar.Component> = allDay ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute]
            var components = localCalendar.dateComponents(fields, from: due)
            components.calendar = localCalendar
            if !allDay { components.timeZone = localCalendar.timeZone }
            #if os(iOS)
            reminder.startDateComponents = components
            #else
            if recurrence != nil { reminder.startDateComponents = components }
            #endif
            reminder.dueDateComponents = components
            if let recurrence { reminder.addRecurrenceRule(recurrence) }
            if !allDay {
                let alarm = recurrence == nil ? EKAlarm(absoluteDate: components.date ?? due) : EKAlarm(relativeOffset: 0)
                reminder.addAlarm(alarm)
            }
        }
        do {
            try store.save(reminder, commit: true)
            if let linkedPlan {
                var updated = linkedPlan
                updated.reminderLink = ReminderEntry(reminder).planLink
                if !commitPlan(updated, replacing: linkedPlan, status: "已关联到计划") {
                    do {
                        try store.remove(reminder, commit: true)
                    } catch {
                        problem = "提醒已创建，但计划关联未能保存。可以在苹果提醒事项中找到它。"
                    }
                    Task { await refreshReminders() }
                    return false
                }
            }
            defaults.set(listID, forKey: "lastReminderList")
            status = "已加入苹果提醒事项 · \(destination.title)"
            Task { await refreshReminders() }
            return true
        } catch {
            problem = "无法添加提醒事项。\(error.localizedDescription)"
            return false
        }
    }

    func complete(_ reminder: EKReminder) {
        let wasCompleted = reminder.isCompleted
        reminder.isCompleted = true
        do {
            try store.save(reminder, commit: true)
            reminderFetchVersion += 1
            reminders.removeAll { $0.id == reminder.calendarItemIdentifier }
            Task { await refreshReminders() }
        } catch {
            reminder.isCompleted = wasCompleted
            problem = "无法完成提醒事项。\(error.localizedDescription)"
        }
    }

    func deleteReminder(_ entry: ReminderEntry) {
        guard remindersAccess == .fullAccess else {
            problem = "请先连接苹果提醒事项。"
            return
        }
        do {
            if let reminder = store.calendarItem(withIdentifier: entry.id) as? EKReminder {
                try store.remove(reminder, commit: true)
            }
            reminderFetchVersion += 1
            reminders.removeAll { $0.id == entry.id }
            status = "已删除提醒事项"
            Task { await refreshReminders() }
        } catch {
            problem = "无法删除提醒事项。\(error.localizedDescription)"
        }
    }

    func periodSummary(for period: ReviewPeriod, date: Date) -> String? {
        log.periodSummaries?[period.summaryKey(at: date)]
    }

    func savePeriodSummary(_ text: String, for period: ReviewPeriod, date: Date) -> Bool {
        let key = period.summaryKey(at: date)
        let note = normalizedReflection(text)
        guard log.periodSummaries?[key] != note else { return true }

        var next = log
        var summaries = next.periodSummaries ?? [:]
        summaries[key] = note
        next.periodSummaries = summaries.isEmpty ? nil : summaries
        let start = period.interval(at: date).start
        let url = ReviewWriter.url(for: period, date: start, directory: reviewDirectory)
        queueExistingReports([url: PendingReview(period: period, date: start)], in: &next)
        guard saveLog(next) else { return false }
        status = "已保存\(period.summaryTitle)"
        reportStamps.removeValue(forKey: key)
        retryChangedReports()
        exportScheduledReports()
        return true
    }

    @discardableResult
    func export(_ period: ReviewPeriod, date: Date, open: Bool) -> URL? {
        do {
            let url = try ReviewWriter.write(period, date: date, records: log.records, plans: plans,
                                             directory: reviewDirectory, categorySettings: categorySettings,
                                             periodSummary: periodSummary(for: period, date: date),
                                             cycleItems: cyclePlanItems(for: PlanCycle(period), date: date))
            status = "已生成 \(period.rawValue)复盘"
            #if os(macOS)
            if open { openReview(url) }
            #endif
            return url
        } catch {
            problem = "无法写入复盘。\(error.localizedDescription)"
            return nil
        }
    }

    #if os(macOS)
    func exportSelection(_ period: ReviewPeriod, date: Date, filter: ReviewFilter) {
        do {
            let url = try ReviewWriter.writeSelection(period, date: date, records: log.records, plans: plans,
                                                      filter: filter, directory: reviewDirectory,
                                                      categorySettings: categorySettings,
                                                      periodSummary: periodSummary(for: period, date: date),
                                                      cycleItems: cyclePlanItems(for: PlanCycle(period), date: date))
            status = "已导出当前视图"
            openReview(url)
        } catch {
            problem = "无法写入专题复盘。\(error.localizedDescription)"
        }
    }

    func chooseReviewDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择复盘保存文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        panel.directoryURL = reviewDirectory
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.setReviewDirectory(url)
        }
    }

    func resetReviewDirectory() {
        setReviewDirectory(AppPaths.defaultReports)
    }

    private func setReviewDirectory(_ url: URL) {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            guard FileManager.default.isWritableFile(atPath: url.path) else {
                problem = "该文件夹无法写入。请选择有写入权限的文件夹。"
                return
            }
            retryChangedReports()
            if url == AppPaths.defaultReports {
                defaults.removeObject(forKey: "reviewFolderPath")
            } else {
                defaults.set(url.path, forKey: "reviewFolderPath")
            }
            reviewDirectory = url
            reportStamps.removeAll()
            status = "已更新复盘保存位置"
        } catch {
            problem = "无法使用这个文件夹。\(error.localizedDescription)"
        }
    }

    func showReviewDirectory() {
        do {
            try FileManager.default.createDirectory(at: reviewDirectory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(reviewDirectory)
        } catch {
            problem = "无法打开复盘文件夹。\(error.localizedDescription)"
        }
    }

    private func openReview(_ url: URL) {
        let workspace = NSWorkspace.shared
        if isInObsidianVault(url) {
            var components = URLComponents()
            components.scheme = "obsidian"
            components.host = "open"
            components.queryItems = [URLQueryItem(name: "path", value: url.path)]
            if let link = components.url, workspace.urlForApplication(toOpen: link) != nil, workspace.open(link) { return }
        }
        if !workspace.open(url) { workspace.activateFileViewerSelecting([url]) }
    }

    private func isInObsidianVault(_ url: URL) -> Bool {
        var folder = url.deletingLastPathComponent()
        while folder.path != "/" {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".obsidian").path) { return true }
            folder = folder.deletingLastPathComponent()
        }
        return false
    }
    #endif

    private func queueReports(for records: [Activity], affectingPlans plans: [WorkPlan] = [],
                              in next: inout ActivityLog) {
        let linkedIDs = Set(records.compactMap(\.planID))
        let relatedPlans = plans + (next.plans ?? []).filter { linkedIDs.contains($0.id) }
        let spans = records.map { FocusSpan(start: $0.start, end: $0.end) }
            + relatedPlans.map { FocusSpan(start: $0.start, end: $0.end) }
        let reports = ReviewWriter.affectedReports(by: spans, directory: reviewDirectory)
        queueExistingReports(reports, in: &next)
        reportStamps.removeAll()
    }

    private func queueExistingReports(_ reports: [URL: PendingReview], in next: inout ActivityLog) {
        let changes = reports.compactMap { url, report -> PendingReview? in
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            var pending = report
            pending.directoryPath = reviewDirectory.path
            return pending
        }
        if !changes.isEmpty {
            next.dirtyReports = Array(Set((next.dirtyReports ?? []) + changes))
        }
    }

    private func queueCycleReport(for cycle: PlanCycle, at date: Date, in next: inout ActivityLog) {
        guard let period = cycle.reviewPeriod else { return }
        let start = period.interval(at: date).start
        let url = ReviewWriter.url(for: period, date: start, directory: reviewDirectory)
        queueExistingReports([url: PendingReview(period: period, date: start)], in: &next)
    }

    private func retryChangedReports() {
        guard canWriteLog, let pending = log.dirtyReports, !pending.isEmpty else { return }
        var remaining: [PendingReview] = []
        for item in pending {
            let directory = item.directoryPath.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? reviewDirectory
            let url = ReviewWriter.url(for: item.period, date: item.date, directory: directory)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                _ = try ReviewWriter.write(item.period, date: item.date, records: log.records, plans: plans,
                                           directory: directory, categorySettings: categorySettings,
                                           periodSummary: periodSummary(for: item.period, date: item.date),
                                           cycleItems: cyclePlanItems(for: PlanCycle(item.period), date: item.date))
            } catch {
                var retry = item
                retry.directoryPath = directory.path
                remaining.append(retry)
                problem = "复盘更新待重试。\(error.localizedDescription)"
            }
        }
        if pending != remaining {
            var next = log
            next.dirtyReports = remaining
            _ = saveLog(next)
        }
    }

    private func exportScheduledReports() {
        guard autoExport, canWriteLog,
              !log.records.isEmpty || !plans.isEmpty || log.periodSummaries?.isEmpty == false
                  || log.cyclePlans?.isEmpty == false else { return }
        let now = Date.now
        let clock = localCalendar.dateComponents([.hour, .minute], from: reviewTime)
        let cutoff = localCalendar.date(bySettingHour: clock.hour ?? 21, minute: clock.minute ?? 30,
                                        second: 0, of: now) ?? now
        let previousDay = ReviewPeriod.day.interval(at: now).start.addingTimeInterval(-1)
        let candidates: [(ReviewPeriod, Date)] = [
            (.day, now >= cutoff ? now : previousDay),
            (.week, ReviewPeriod.week.interval(at: now).start.addingTimeInterval(-1)),
            (.month, ReviewPeriod.month.interval(at: now).start.addingTimeInterval(-1))
        ]
        for (period, date) in candidates {
            let summary = ReviewSummary(period: period, date: date, records: log.records)
            let key = period.summaryKey(at: date)
            let note = log.periodSummaries?[key]
            let cycleItems = cyclePlanItems(for: PlanCycle(period), date: date)
            let planCount = plans.filter { $0.start < summary.interval.end && $0.end > summary.interval.start }.count
            let count = summary.records.count + planCount + cycleItems.count + (note == nil ? 0 : 1)
            guard count > 0, reportStamps[key] != count else { continue }
            do {
                _ = try ReviewWriter.write(period, date: date, records: log.records, plans: plans,
                                             directory: reviewDirectory, categorySettings: categorySettings,
                                             periodSummary: note, cycleItems: cycleItems)
                reportStamps[key] = count
            } catch {
                reportStamps[key] = count
                problem = "自动复盘写入失败。\(error.localizedDescription)"
            }
        }
    }

    func setReviewTime(_ time: Date) {
        reviewTime = time
        let clock = localCalendar.dateComponents([.hour, .minute], from: time)
        defaults.set(clock.hour, forKey: "reviewHour")
        defaults.set(clock.minute, forKey: "reviewMinute")
        if defaults.bool(forKey: "reviewNotifications") {
            Task { await scheduleReviewNotification() }
        }
    }

    #if os(macOS)
    func previewFocusCompletion() {
        showFocusCompletion(title: "提醒预览", detail: "预览按钮不会开始计时",
                            actions: FocusCompletionActions(nextFocus: nil, startBreak: {}, continueFocus: {}))
    }

    func previewFocusCompletionSound(_ sound: FocusCompletionSound) {
        completionReminder.play(sound)
    }

    private func completionActions(from previous: ActiveActivity, offerBreak: Bool) -> FocusCompletionActions? {
        guard let timing = previous.focusTiming, let recordID = latestFinishedID else { return nil }
        let summary = "\(previous.title) · \(categoryName(previous.category)) · \(timing.minutes) 分钟"
        var actions = FocusCompletionActions(nextFocus: summary, startBreak: nil, continueFocus: { [weak self] in
            guard let self, self.active == nil, self.latestFinishedID == recordID,
                  let recorded = self.log.records.first(where: { $0.id == recordID }) else { return }
            self.beginTimer(ActiveActivity(title: recorded.title, category: recorded.category, start: .now,
                                           planID: recorded.planID, preset: previous.preset,
                                           customTiming: previous.customTiming, cycleItemID: recorded.cycleItemID))
        })
        if offerBreak {
            actions.startBreak = { [weak self] in
                guard let self, self.active == nil, self.latestFinishedID == recordID,
                      self.focusBreak?.clock == nil else { return }
                self.beginBreak(self.focusBreak ?? FocusBreak(minutes: timing.breakMinutes))
            }
        }
        return actions
    }

    private func showFocusCompletion(title: String, detail: String, actions: FocusCompletionActions? = nil) {
        completionReminder.present(title: title, detail: detail, options: FocusCompletionOptions(defaults: defaults),
                                   actions: actions)
    }

    func focusEndFallbackRequest() -> UNNotificationRequest? {
        guard hasNotificationAccess, let active, let timing = active.focusTiming,
              let deadline = active.timer.deadline(for: timing.target), deadline > .now else { return nil }
        let options = FocusCompletionOptions(defaults: defaults)
        guard options.showsPopup else { return nil }
        let content = UNMutableNotificationContent()
        content.title = "本轮专注结束"
        if options.playsSound { content.sound = .default }
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, deadline.timeIntervalSinceNow), repeats: false)
        return UNNotificationRequest(identifier: FocusCompletionReminder.quitNotificationID, content: content, trigger: trigger)
    }

    func scheduleFocusEndFallback(_ request: UNNotificationRequest) async {
        try? await notifications.add(request)
    }
    #endif

    private func updateFocusReminders() {
        guard Date.now >= keepDeadlineNotificationUntil else {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                self?.updateFocusReminders()
            }
            return
        }
        guard hasNotificationAccess else {
            focusReminders.update(start: nil)
            return
        }
        if let active, let timing = active.focusTiming {
            #if os(macOS)
            focusReminders.update(start: nil)
            #else
            focusReminders.update(start: nil, deadline: active.timer.deadline(for: timing.target), rest: false)
            #endif
        } else if let rest = focusBreak {
            focusReminders.update(start: nil, deadline: rest.clock?.deadline(for: rest.target), rest: true)
        } else {
            focusReminders.update(start: focusRemindersEnabled ? active?.timer.effectiveStart : nil)
        }
    }

    private func refreshNotificationSettings() async {
        let access = await notifications.notificationSettings().authorizationStatus
        if notificationAccess != access { notificationAccess = access }
        updateFocusReminders()
    }

    func requestFocusNotificationPermission() {
        Task { _ = await requestNotificationPermission() }
    }

    private func requestNotificationPermission() async -> Bool {
        do {
            let allowed = try await notifications.requestAuthorization(options: [.alert, .sound])
            await refreshNotificationSettings()
            if !allowed {
                problem = "请在系统设置的「通知」中允许 InTime 发送通知。"
            }
            return allowed
        } catch {
            problem = "无法开启通知。\(error.localizedDescription)"
            return false
        }
    }

    func toggleReviewNotification() {
        if defaults.bool(forKey: "reviewNotifications") {
            notifications.removePendingNotificationRequests(withIdentifiers: [notificationID])
            defaults.set(false, forKey: "reviewNotifications")
            status = "已关闭晚间提醒"
            return
        }
        Task {
            if await requestNotificationPermission(), !reviewNotificationEnabled {
                await scheduleReviewNotification()
            }
        }
    }

    var reviewNotificationEnabled: Bool { defaults.bool(forKey: "reviewNotifications") }

    private func scheduleReviewNotification() async {
        let clock = localCalendar.dateComponents([.hour, .minute], from: reviewTime)
        var components = DateComponents()
        components.timeZone = localCalendar.timeZone
        components.hour = clock.hour
        components.minute = clock.minute
        let content = UNMutableNotificationContent()
        content.title = "今天的时间用在哪里了？"
        content.body = "留 5 到 10 分钟回看时间轴，写下一项想保留的做法和一项想调整的安排。"
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        do {
            try await notifications.add(UNNotificationRequest(identifier: notificationID, content: content, trigger: trigger))
            defaults.set(true, forKey: "reviewNotifications")
            status = "已设置 \(calendarDate(reviewTime, format: "HH:mm")) 晚间提醒"
        } catch {
            problem = "无法保存晚间提醒。\(error.localizedDescription)"
        }
    }

    #if os(macOS)
    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                if SMAppService.mainApp.status == .notRegistered { try SMAppService.mainApp.register() }
            } else if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            problem = "无法更改登录项。\(error.localizedDescription)"
        }
        loginStatus = SMAppService.mainApp.status
    }
    #endif
}

#if os(macOS)
func colorForCategory(_ category: ActivityCategory) -> NSColor {
    let hex = category.hex
    return NSColor(srgbRed: CGFloat(hex >> 16) / 255,
                   green: CGFloat((hex >> 8) & 255) / 255,
                   blue: CGFloat(hex & 255) / 255, alpha: 1)
}
#endif
