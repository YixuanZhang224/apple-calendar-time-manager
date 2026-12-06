import Foundation

struct ActivityCategory: RawRepresentable, Codable, CaseIterable, Hashable, Identifiable {
    static let research = Self(rawValue: "research")!
    static let writing = Self(rawValue: "writing")!
    static let meeting = Self(rawValue: "meeting")!
    static let learning = Self(rawValue: "learning")!
    static let admin = Self(rawValue: "admin")!
    static let life = Self(rawValue: "life")!
    static let rest = Self(rawValue: "rest")!
    static let allCases: [Self] = [.research, .writing, .meeting, .learning, .admin, .life, .rest]
    private static let prefix = "时间记录 · "
    let rawValue: String

    init?(rawValue: String) {
        if ["research", "writing", "meeting", "learning", "admin", "life", "rest"].contains(rawValue) {
            self.rawValue = rawValue
        } else if rawValue.hasPrefix("custom:"),
                  let name = Self.cleanName(String(rawValue.dropFirst(7))) {
            self.rawValue = "custom:" + name
        } else { return nil }
    }

    init?(customName: String) {
        self.init(rawValue: "custom:" + customName)
    }

    private static func cleanName(_ name: String) -> String? {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 24,
              text.rangeOfCharacter(from: CharacterSet.newlines.union(.controlCharacters)) == nil,
              !text.contains("<"), !text.contains(">") else { return nil }
        return text
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let category = Self(rawValue: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "无效的计时分类")
        }
        self = category
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static func fromCalendarName(_ title: String) -> Self? {
        guard title.hasPrefix(prefix) else { return nil }
        return allCases.first { $0.calendarName == title }
            ?? Self(customName: String(title.dropFirst(prefix.count)))
    }

    var id: Self { self }
    var name: String {
        switch self {
        case .research: return "科研"
        case .writing: return "写作"
        case .meeting: return "会议"
        case .learning: return "学习"
        case .admin: return "行政"
        case .life: return "生活"
        case .rest: return "休息"
        default: return String(rawValue.dropFirst(7))
        }
    }

    var hex: UInt32 {
        switch self {
        case .research: return 0x2A7669
        case .writing: return 0x5752A7
        case .meeting: return 0x316F9E
        case .learning: return 0x9D6A1E
        case .admin: return 0x62717C
        case .life: return 0xA14761
        case .rest: return 0x38723E
        default:
            let colors: [UInt32] = [0x397A73, 0x795389, 0x9B5752, 0x376F9C, 0x836B35]
            let index = name.utf8.reduce(0) { ($0 + Int($1)) % colors.count }
            return colors[index]
        }
    }

    var calendarName: String { Self.prefix + name }
}

struct FocusTiming: Codable, Equatable {
    static let focusRange = 1...240
    static let breakRange = 1...120

    let minutes: Int
    let breakMinutes: Int

    init(minutes: Int, breakMinutes: Int) {
        self.minutes = min(max(minutes, Self.focusRange.lowerBound), Self.focusRange.upperBound)
        self.breakMinutes = min(max(breakMinutes, Self.breakRange.lowerBound), Self.breakRange.upperBound)
    }

    var target: TimeInterval { TimeInterval(minutes) * 60 }
}

enum FocusPreset: String, CaseIterable, Codable, Identifiable {
    case quick, standard, deep, custom

    var id: Self { self }
    var timing: FocusTiming {
        switch self {
        case .quick: return FocusTiming(minutes: 10, breakMinutes: 2)
        case .standard, .custom: return FocusTiming(minutes: 25, breakMinutes: 5)
        case .deep: return FocusTiming(minutes: 50, breakMinutes: 10)
        }
    }
    var label: String { self == .custom ? "自定义" : String(timing.minutes) }
}

enum FocusBreakMode: String, CaseIterable, Identifiable {
    case automatic = "自动休息"
    case manual = "手动休息"

    var id: Self { self }
}

struct FocusSpan: Codable {
    var start: Date
    var end: Date
    var seconds: TimeInterval { end.timeIntervalSince(start) }

    func clipped(to window: DateInterval) -> Self? {
        let start = max(start, window.start)
        let end = min(end, window.end)
        return end > start ? Self(start: start, end: end) : nil
    }
}

struct FocusClock: Codable {
    var spans: [FocusSpan] = []
    var runningSince: Date?

    var accumulated: TimeInterval { spans.reduce(0) { $0 + $1.seconds } }
    var effectiveStart: Date? { runningSince?.addingTimeInterval(-accumulated) }
    func deadline(for target: TimeInterval) -> Date? { effectiveStart?.addingTimeInterval(target) }

    func elapsed(at now: Date) -> TimeInterval {
        accumulated + (runningSince.map { max(0, now.timeIntervalSince($0)) } ?? 0)
    }

    func recordedSpans(until now: Date) -> [FocusSpan] {
        guard let runningSince, now > runningSince else { return spans }
        return spans + [FocusSpan(start: runningSince, end: now)]
    }

    mutating func toggle(at now: Date) {
        if runningSince == nil {
            runningSince = now
        } else {
            spans = recordedSpans(until: now)
            runningSince = nil
        }
    }
}

struct FocusBreak: Codable {
    var minutes: Int
    var clock: FocusClock?
    var target: TimeInterval { TimeInterval(minutes * 60) }
}

func focusTimeText(_ seconds: TimeInterval, countdown: Bool = false) -> String {
    let whole = Int(max(0, countdown ? seconds.rounded(.up) : seconds.rounded(.down)))
    let remainder = String(format: "%02d:%02d", (whole / 60) % 60, whole % 60)
    return whole >= 3600 ? "\(whole / 3600):\(remainder)" : remainder
}

struct ActiveActivity: Codable {
    var title: String
    var category: ActivityCategory
    var start: Date
    var planID: UUID?
    var preset: FocusPreset?
    var clock: FocusClock?
    var reflection: String?
    var customTiming: FocusTiming?
    var cycleItemID: UUID?
    var topic: String?
    var executionContent: String?
    var linkedTaskTitle: String?
    var timer: FocusClock { clock ?? FocusClock(runningSince: start) }
    var focusTiming: FocusTiming? { customTiming ?? preset?.timing }

    // Keep the session's original timestamp stable for the open reflection editor and timer actions.
    var actualStart: Date {
        min(start, clock?.spans.first?.start ?? clock?.runningSince ?? start)
    }

    mutating func extendStart(to earlier: Date) {
        let original = actualStart
        guard earlier < original else { return }
        var timer = self.timer
        if timer.spans.first?.start == original {
            timer.spans[0].start = earlier
        } else if timer.runningSince == original {
            timer.runningSince = earlier
        } else {
            timer.spans.insert(FocusSpan(start: earlier, end: original), at: 0)
        }
        clock = timer
    }
}

struct Activity: Identifiable, Codable {
    var id = UUID()
    var title: String
    var category: ActivityCategory
    var start: Date
    var end: Date
    var mirrored = false
    var planID: UUID?
    var segments: [FocusSpan]?
    var revision: Date?
    var previousRanges: [FocusSpan]?
    var calendarSourceID: String?
    var reflection: String?
    var cycleItemID: UUID?
    var topic: String?
    var executionContent: String?
    var linkedTaskTitle: String?

    var spans: [FocusSpan] { segments ?? [FocusSpan(start: start, end: end)] }
    var elapsed: TimeInterval { spans.reduce(0) { $0 + $1.seconds } }

    mutating func reassignCategory(_ newCategory: ActivityCategory) {
        category = newCategory
        mirrored = false
        revision = max(.now, (revision ?? .distantPast).addingTimeInterval(0.001))
    }

    func editedSpans(from newStart: Date, to newEnd: Date) -> [FocusSpan] {
        guard segments != nil else { return [FocusSpan(start: newStart, end: newEnd)] }
        let duration = end.timeIntervalSince(start)
        let moved = newEnd.timeIntervalSince(newStart) == duration || newStart >= end || newEnd <= start
        let delta = moved ? newStart.timeIntervalSince(start) : 0
        let window = DateInterval(start: newStart, end: newEnd)
        var adjusted = spans.map {
            FocusSpan(start: $0.start.addingTimeInterval(delta), end: $0.end.addingTimeInterval(delta))
        }.compactMap { $0.clipped(to: window) }
        if newStart < start.addingTimeInterval(delta), !adjusted.isEmpty { adjusted[0].start = newStart }
        if newEnd > end.addingTimeInterval(delta), !adjusted.isEmpty { adjusted[adjusted.count - 1].end = newEnd }
        return adjusted
    }

    var calendarMarker: String { "计时记录 ID \(id.uuidString)" }

    func calendarNotes(for segmentIndex: Int, includeReflection: Bool) -> String {
        let note = includeReflection ? reflection : nil
        guard spans.count > 1 || revision != nil || note != nil else { return calendarMarker }
        let stamp = CalendarRecordStamp(index: segmentIndex, count: spans.count, revision: revision)
        let metadata = calendarMarker + "\n" + stamp.text
        guard let note, !note.isEmpty else { return metadata }
        return metadata + "\n\n执行心得\n" + note
    }

    static func calendarID(from notes: String?) -> UUID? {
        let prefix = "计时记录 ID "
        guard let notes, notes.hasPrefix(prefix) else { return nil }
        return notes.split(whereSeparator: \.isNewline).first.flatMap { UUID(uuidString: String($0.dropFirst(prefix.count))) }
    }

    func duration(in interval: DateInterval) -> TimeInterval {
        spans.compactMap { $0.clipped(to: interval) }.reduce(0) { $0 + $1.seconds }
    }
}

struct CalendarRecordStamp {
    let index: Int
    let count: Int
    let revision: Date?

    init(index: Int, count: Int, revision: Date?) {
        self.index = index
        self.count = count
        self.revision = revision
    }

    init?(notes: String?) {
        guard let notes, Activity.calendarID(from: notes) != nil else { return nil }
        let lines = notes.split(whereSeparator: \.isNewline)
        guard lines.count > 1 else {
            self.init(index: 0, count: 1, revision: nil)
            return
        }
        let fields = lines[1].split(separator: " ")
        guard fields.count == 4, fields[0] == "v2", let index = Int(fields[1]),
              let count = Int(fields[2]), (0..<max(0, count)).contains(index),
              let time = Double(fields[3]), time.isFinite else { return nil }
        self.init(index: index, count: count, revision: time == 0 ? nil : Date(timeIntervalSinceReferenceDate: time))
    }

    var text: String { "v2 \(index) \(count) \(revision?.timeIntervalSinceReferenceDate ?? 0)" }
}

struct PlanReminderLink: Codable, Equatable {
    let id: String
    let externalID: String?
    let listID: String

    func matches(_ other: Self) -> Bool {
        if id == other.id { return true }
        guard listID == other.listID, let externalID, !externalID.isEmpty else { return false }
        return externalID == other.externalID
    }
}

struct WorkPlan: Identifiable, Codable {
    var id = UUID()
    var title: String
    var category: ActivityCategory
    var start: Date
    var end: Date
    var reminderLink: PlanReminderLink?
    var comparisonNote: String?
    var notes: String?
    var cycleItemID: UUID?
    var topic: String?
}

struct CyclePlanItem: Identifiable, Codable {
    var id = UUID()
    var title: String
    var category: ActivityCategory
    var notes: String?
    var topic: String?
}

enum TaskTitle {
    static func key(_ title: String) -> String {
        folded(title).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func searchKey(_ title: String) -> String {
        String(folded(title).unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    static func groups<Item>(_ items: [Item], by title: (Item) -> String) -> [[Item]] {
        let grouped = Dictionary(grouping: items) { key(title($0)) }
        var seen = Set<String>()
        return items.compactMap { item in
            let name = key(title(item))
            return seen.insert(name).inserted ? grouped[name] : nil
        }
    }

    static func suggestions(for input: String, titles: [String], limit: Int = 6) -> [String] {
        let query = searchKey(input)
        guard !query.isEmpty, limit > 0 else { return [] }
        let inputKey = key(input)
        var seen = Set<String>()
        var exact: String?
        var prefixes: [String] = []
        var others: [String] = []
        for candidate in titles {
            let name = key(candidate)
            let searchable = searchKey(candidate)
            guard searchable.contains(query), seen.insert(name).inserted else { continue }
            if name == inputKey {
                exact = candidate
            } else if searchable.hasPrefix(query), prefixes.count < limit {
                prefixes.append(candidate)
            } else if !searchable.hasPrefix(query), others.count < limit {
                others.append(candidate)
            }
            if exact != nil, prefixes.count >= limit - 1 { break }
        }
        return Array(([exact].compactMap { $0 } + prefixes + others).prefix(limit))
    }

    private static func folded(_ title: String) -> String {
        title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                      locale: Locale(identifier: "en_US_POSIX"))
    }
}

struct FocusPlanLink: Equatable {
    let planID: UUID?
    let cycleItemID: UUID?
    var taskTitle: String? = nil

    static func matching(title: String, topic: String? = nil, at date: Date, plans: [WorkPlan],
                         dayItems: [CyclePlanItem]) -> Self? {
        let key = TaskTitle.searchKey(title)
        guard !key.isEmpty else { return nil }
        let identity = TaskTitle.key(title)
        let day = ReviewPeriod.day.interval(at: date)
        let blocks = plans.filter { $0.start < day.end && $0.end > day.start }
        let rankedBlocks = blocks.map { ($0, score(key, identity: identity, against: $0.title)) }
        let rankedItems = dayItems.map { ($0, score(key, identity: identity, against: $0.title)) }
        let best = max(rankedBlocks.map(\.1).max() ?? 0, rankedItems.map(\.1).max() ?? 0)
        guard best > 0 else { return nil }

        let matchingBlocks = rankedBlocks.filter { $0.1 == best }.map(\.0)
        var matchingItems = rankedItems.filter { $0.1 == best }.map(\.0)
        let taskNames = Set((matchingBlocks.map(\.title) + matchingItems.map(\.title)).map(TaskTitle.key))
        let owners = Set(matchingBlocks.map { $0.cycleItemID ?? $0.id } + matchingItems.map(\.id))
        guard taskNames.count == 1 || owners.count == 1 else { return nil }

        let itemIDs = Set(matchingItems.map(\.id))
        var matchingSchedule = matchingBlocks.isEmpty
            ? blocks.filter { $0.cycleItemID.map(itemIDs.contains) == true } : matchingBlocks
        let topicsByItem = Dictionary(dayItems.compactMap { item in item.topic.map { (item.id, $0) } },
                                      uniquingKeysWith: { first, _ in first })
        func scheduledTopic(_ plan: WorkPlan) -> String? {
            plan.topic ?? plan.cycleItemID.flatMap { topicsByItem[$0] }
        }
        let knownTopics = Set((matchingSchedule.compactMap(scheduledTopic) + matchingItems.compactMap(\.topic)).map(TaskTitle.key))
        let task = matchingBlocks.first?.title ?? matchingItems.first?.title ?? title
        if let chosen = topic.map(TaskTitle.key) ?? (knownTopics.count == 1 ? knownTopics.first : nil),
           !knownTopics.isEmpty {
            guard knownTopics.contains(chosen) else { return Self(planID: nil, cycleItemID: nil, taskTitle: task) }
            matchingSchedule = matchingSchedule.filter { scheduledTopic($0).map(TaskTitle.key) == chosen }
            matchingItems = matchingItems.filter { $0.topic.map(TaskTitle.key) == chosen }
        } else if knownTopics.count > 1 {
            return Self(planID: nil, cycleItemID: nil, taskTitle: task)
        }
        if let block = closestBlock(in: matchingSchedule, at: date) {
            return Self(planID: block.id, cycleItemID: block.cycleItemID ??
                matchingItems.first { TaskTitle.key($0.title) == TaskTitle.key(block.title) }?.id)
        }
        guard let item = matchingItems.first else { return nil }
        return forCycleItem(item.id, at: date, plans: blocks, matchingTitle: item.title, matchingTopic: item.topic)
    }

    static func forCycleItem(_ id: UUID, at date: Date, plans: [WorkPlan], matchingTitle: String? = nil,
                             matchingTopic: String? = nil, equivalentIDs: Set<UUID> = []) -> Self {
        let day = ReviewPeriod.day.interval(at: date)
        let ids = equivalentIDs.union([id])
        let blocks = plans.filter {
            $0.cycleItemID.map(ids.contains) == true && $0.start < day.end && $0.end > day.start
        }
        if blocks.isEmpty, let matchingTitle {
            let named = matching(title: matchingTitle, topic: matchingTopic, at: date,
                                 plans: plans.filter { $0.cycleItemID == nil }, dayItems: [])
            return Self(planID: named?.planID, cycleItemID: id)
        }
        let topicBlocks = matchingTopic.map { topic in
            blocks.filter { $0.topic.map(TaskTitle.key) == TaskTitle.key(topic) }
        } ?? blocks
        let block = closestBlock(in: topicBlocks, at: date)
        return Self(planID: block?.id, cycleItemID: block?.cycleItemID ?? id)
    }

    private static func closestBlock(in blocks: [WorkPlan], at date: Date) -> WorkPlan? {
        blocks.min { a, b in
            let aDistance = max(a.start.timeIntervalSince(date), date.timeIntervalSince(a.end), 0)
            let bDistance = max(b.start.timeIntervalSince(date), date.timeIntervalSince(b.end), 0)
            if aDistance != bDistance { return aDistance < bDistance }
            let aIsCurrent = a.start <= date && date < a.end
            let bIsCurrent = b.start <= date && date < b.end
            if aIsCurrent != bIsCurrent { return aIsCurrent }
            if a.start != b.start { return a.start < b.start }
            return a.id.uuidString < b.id.uuidString
        }
    }

    private static func score(_ key: String, identity: String, against title: String) -> Int {
        if identity == TaskTitle.key(title) { return 3 }
        let candidate = TaskTitle.searchKey(title)
        if key == candidate { return 2 }
        guard min(key.count, candidate.count) >= 4 else { return 0 }
        return key.contains(candidate) || candidate.contains(key) ? 1 : 0
    }
}

enum PlanCycle: String, CaseIterable, Identifiable {
    case day = "日"
    case week = "周"
    case month = "月"
    case year = "年"

    var id: Self { self }
    var title: String { "\(rawValue)计划" }
    var reviewPeriod: ReviewPeriod? { ReviewPeriod(rawValue: rawValue) }
    var component: Calendar.Component { reviewPeriod?.component ?? .year }

    init(_ period: ReviewPeriod) {
        switch period {
        case .day: self = .day
        case .week: self = .week
        case .month: self = .month
        }
    }

    func key(at date: Date) -> String {
        reviewPeriod?.summaryKey(at: date) ?? "年|\(calendarDate(date, format: "yyyy"))"
    }

    func label(at date: Date) -> String {
        reviewPeriod?.label(at: date) ?? calendarDate(date, format: "yyyy 年")
    }
}

enum ReminderScope: String, CaseIterable, Identifiable {
    case todayAndUndated = "今日、逾期和无日期"
    case due = "今日和逾期"
    case undated = "仅无日期"
    case all = "全部未完成"

    var id: Self { self }

    func includes(due date: Date?, before nextDay: Date) -> Bool {
        switch self {
        case .todayAndUndated: return date.map { $0 < nextDay } ?? true
        case .due: return date.map { $0 < nextDay } ?? false
        case .undated: return date == nil
        case .all: return true
        }
    }
}

enum ReminderLabels {
    private static let hashtag = #/(?:^|[^\p{L}\p{N}_])[#＃]([\p{L}\p{N}_-]+)/#
    private static let titlePrefix = #/^([\p{L}\p{N}_-]{1,12})[:：]/#

    static func selection(from stored: String) -> Set<String> {
        Set(stored.split(separator: ",").map(String.init))
    }

    static func matches(_ labels: Set<String>, anyOf selected: Set<String>) -> Bool {
        selected.isEmpty || !labels.isDisjoint(with: selected)
    }

    static func read(title: String, notes: String) -> Set<String> {
        var labels = Set((title + "\n" + notes).matches(of: hashtag).map { String($0.output.1).lowercased() })
        if let prefix = title.firstMatch(of: titlePrefix) {
            labels.insert(String(prefix.output.1).lowercased())
        }
        return labels
    }
}

struct PendingReview: Codable, Hashable {
    let period: ReviewPeriod
    let date: Date
    var directoryPath: String?
}

enum ReviewCategoryGroup: String, CaseIterable, Codable, Identifiable {
    case work = "工作"
    case rest = "休息"
    case ungrouped = "未分组"

    var id: Self { self }

    static func defaultGroup(for category: ActivityCategory) -> Self {
        switch category {
        case .research, .writing, .meeting, .learning, .admin: return .work
        case .life, .rest: return .rest
        default: return .ungrouped
        }
    }
}

struct CategorySettings: Codable {
    var names: [String: String] = [:]
    var inactive: Set<ActivityCategory> = []
    var reviewGroups: [String: ReviewCategoryGroup]?
    var deletedReplacements: [String: ActivityCategory]?

    func name(for category: ActivityCategory) -> String {
        names[category.rawValue] ?? category.name
    }

    func reviewGroup(for category: ActivityCategory) -> ReviewCategoryGroup {
        reviewGroups?[category.rawValue] ?? ReviewCategoryGroup.defaultGroup(for: category)
    }
}

struct ActivityDeletion: Codable {
    let id: UUID
    var pendingRanges: [FocusSpan]
    var calendarSourceID: String?

    init(_ record: Activity) {
        id = record.id
        pendingRanges = (record.previousRanges ?? []) + [FocusSpan(start: record.start, end: record.end)]
        calendarSourceID = record.calendarSourceID
    }
}

struct ActivityLog: Codable {
    var active: ActiveActivity?
    var records: [Activity] = []
    var customCategories: [ActivityCategory]?
    var categorySettings: CategorySettings?
    var completedRounds: Int?
    var focusBreak: FocusBreak?
    var plans: [WorkPlan]?
    var cyclePlans: [String: [CyclePlanItem]]?
    var dirtyReports: [PendingReview]?
    var periodSummaries: [String: String]?
    var syncReflectionsToCalendar: Bool?
    var deletedActivities: [ActivityDeletion]?

    mutating func mergeCalendarRecords(_ incoming: [Activity]) -> Bool {
        var indices = Dictionary(records.enumerated().map { ($0.element.id, $0.offset) },
                                 uniquingKeysWith: { first, _ in first })
        var deletions = deletedActivities ?? []
        let deletedIndices = Dictionary(deletions.enumerated().map { ($0.element.id, $0.offset) },
                                        uniquingKeysWith: { first, _ in first })
        var changed = false
        for item in incoming {
            if let index = deletedIndices[item.id] {
                if !deletions[index].pendingRanges.contains(where: { $0.start <= item.start && $0.end >= item.end }) {
                    if deletions[index].pendingRanges.isEmpty {
                        deletions[index].calendarSourceID = item.calendarSourceID
                    }
                    deletions[index].pendingRanges.append(FocusSpan(start: item.start, end: item.end))
                    changed = true
                }
                continue
            }
            var updated = item
            if let index = indices[item.id] {
                guard records[index].mirrored,
                      (item.revision ?? .distantPast) > (records[index].revision ?? .distantPast) else { continue }
                updated.reflection = records[index].reflection
                updated.planID = records[index].planID
                updated.cycleItemID = records[index].cycleItemID
                updated.topic = records[index].topic
                updated.executionContent = records[index].executionContent
                updated.linkedTaskTitle = records[index].linkedTaskTitle
            }
            if let replacement = categorySettings?.deletedReplacements?[item.category.rawValue] {
                updated.reassignCategory(replacement)
            }
            if let index = indices[item.id] {
                records[index] = updated
            } else {
                indices[item.id] = records.count
                records.append(updated)
            }
            changed = true
        }
        if !deletions.isEmpty { deletedActivities = deletions }
        return changed
    }
}

enum ReviewPeriod: String, CaseIterable, Codable, Identifiable {
    case day = "日"
    case week = "周"
    case month = "月"

    var id: Self { self }

    var component: Calendar.Component {
        switch self {
        case .day: return .day
        case .week: return .weekOfYear
        case .month: return .month
        }
    }

    func interval(at date: Date) -> DateInterval {
        localCalendar.dateInterval(of: component, for: date) ?? DateInterval(start: date, duration: 0)
    }

    var summaryTitle: String { "每\(rawValue)总结" }

    func summaryKey(at date: Date) -> String {
        "\(rawValue)|\(calendarDate(interval(at: date).start))"
    }

    func label(at date: Date) -> String {
        let interval = interval(at: date)
        switch self {
        case .day: return calendarDate(interval.start)
        case .week:
            return "\(calendarDate(interval.start)) 至 \(calendarDate(interval.end.addingTimeInterval(-1)))"
        case .month: return calendarDate(interval.start, format: "yyyy-MM")
        }
    }
}

var localCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
    calendar.firstWeekday = 2
    calendar.minimumDaysInFirstWeek = 4
    return calendar
}

func calendarDate(_ date: Date, format: String = "yyyy-MM-dd") -> String {
    let formatter = DateFormatter()
    formatter.calendar = localCalendar
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.timeZone = localCalendar.timeZone
    formatter.dateFormat = format
    return formatter.string(from: date)
}

func durationText(_ duration: TimeInterval) -> String {
    let seconds = Int(max(0, duration))
    if seconds < 60 { return "\(seconds) 秒" }
    let hours = seconds / 3600
    let minutes = (seconds / 60) % 60
    return hours == 0 ? "\(minutes) 分钟" : "\(hours) 小时 \(minutes) 分钟"
}

struct CategoryDuration: Identifiable {
    var category: ActivityCategory
    var seconds: TimeInterval
    var id: ActivityCategory { category }
}

struct ReviewFilter {
    var categories: Set<ActivityCategory>? = nil
    var notesOnly = false

    var isActive: Bool { categories != nil || notesOnly }

    func includes(_ record: Activity) -> Bool {
        guard categories?.contains(record.category) ?? true else { return false }
        return !notesOnly || !(record.reflection ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct ReviewGroupDuration: Identifiable {
    let group: ReviewCategoryGroup
    let seconds: TimeInterval

    var id: ReviewCategoryGroup { group }
}

struct ReviewDay: Identifiable {
    let date: Date
    let categories: [CategoryDuration]
    var total: TimeInterval { categories.reduce(0) { $0 + $1.seconds } }
    var id: Date { date }
}

struct ReviewExecutionRound: Identifiable {
    let record: Activity
    let planID: UUID?
    let spans: [FocusSpan]
    var timings: [String] = []

    var id: UUID { record.id }
    var seconds: TimeInterval { spans.reduce(0) { $0 + $1.seconds } }

    func timeLabel(includeDate: Bool) -> String {
        let sameDay = localCalendar.isDate(record.start, inSameDayAs: record.end)
        let start = calendarDate(record.start, format: includeDate || !sameDay ? "M-d HH:mm" : "HH:mm")
        let end = calendarDate(record.end, format: sameDay ? "HH:mm" : "M-d HH:mm")
        return "\(start)–\(end)"
    }
}

struct ReviewPlanComparison: Identifiable {
    struct Entry: Identifiable {
        let record: Activity
        let seconds: TimeInterval
        var id: UUID { record.id }
    }

    enum Timing: String {
        case before = "提前执行"
        case during = "计划内执行"
        case between = "规划时段之间"
        case after = "计划后补做"
    }

    let plans: [WorkPlan]
    let windows: [DateInterval]
    let rounds: [ReviewExecutionRound]
    let other: [Entry]

    var plan: WorkPlan { plans[0] }
    var id: UUID { plan.id }
    var planned: TimeInterval { windows.reduce(0) { $0 + $1.duration } }
    var actual: TimeInterval { rounds.reduce(0) { $0 + $1.seconds } }
    var difference: String {
        let delta = actual - planned
        if rounds.isEmpty { return "暂无关联计时" }
        if abs(delta) < 1 { return "与计划一致" }
        return "\(delta > 0 ? "多用" : "少用") \(durationText(abs(delta)))"
    }

    func timeLabel(for block: WorkPlan, includeDate: Bool) -> String {
        let format = includeDate ? "M-d HH:mm" : "HH:mm"
        let endFormat = localCalendar.isDate(block.start, inSameDayAs: block.end) ? format : "yyyy-MM-dd HH:mm"
        return "\(calendarDate(block.start, format: format))–\(calendarDate(block.end, format: endFormat))"
    }

    func rounds(for planID: UUID?) -> [ReviewExecutionRound] {
        rounds.filter { $0.planID == planID }
    }
}

struct ReviewSummary {
    let interval: DateInterval
    let records: [Activity]
    let categories: [CategoryDuration]
    private let sourceRecords: [Activity]
    private let spansByRecord: [UUID: [FocusSpan]]
    private let filter: ReviewFilter

    init(period: ReviewPeriod, date: Date, records: [Activity], filter: ReviewFilter = ReviewFilter()) {
        let window = period.interval(at: date)
        interval = window
        self.filter = filter
        sourceRecords = records
        let ordered = records.filter { $0.duration(in: window) > 0 }
            .sorted {
                if $0.start != $1.start { return $0.start < $1.start }
                return $0.id.uuidString < $1.id.uuidString
            }
        let included = ordered.filter(filter.includes)
        self.records = included
        let credited = Self.creditedSpans(in: window, records: ordered, filter: filter)
        spansByRecord = credited
        categories = Self.breakdown(included, spans: credited, in: window)
    }

    private static func creditedSpans(in window: DateInterval, records: [Activity],
                                      filter: ReviewFilter) -> [UUID: [FocusSpan]] {
        // Allocate overlaps before filtering by category or splitting time by day.
        let slices = records.flatMap { record in
            record.spans.map { (span: $0, record: record) }
        }.sorted {
            if $0.span.start != $1.span.start { return $0.span.start < $1.span.start }
            if $0.record.start != $1.record.start { return $0.record.start < $1.record.start }
            return $0.record.id.uuidString < $1.record.id.uuidString
        }
        let visibleIDs = Set(records.filter(filter.includes).map(\.id))
        var coveredUntil = window.start
        var credited: [UUID: [FocusSpan]] = [:]
        for slice in slices {
            let start = max(slice.span.start, coveredUntil)
            let end = min(slice.span.end, window.end)
            guard end > start else { continue }
            coveredUntil = end
            if visibleIDs.contains(slice.record.id) {
                credited[slice.record.id, default: []].append(FocusSpan(start: start, end: end))
            }
        }
        return credited
    }

    var total: TimeInterval { categories.reduce(0) { $0 + $1.seconds } }

    func groupDurations(groupFor: (ActivityCategory) -> ReviewCategoryGroup) -> [ReviewGroupDuration] {
        let totals = categories.reduce(into: [ReviewCategoryGroup: TimeInterval]()) { values, category in
            values[groupFor(category.category), default: 0] += category.seconds
        }
        return ReviewCategoryGroup.allCases.compactMap { group in
            let seconds = totals[group, default: 0]
            if group == .ungrouped, seconds == 0 { return nil }
            return ReviewGroupDuration(group: group, seconds: seconds)
        }
    }

    var days: [ReviewDay] {
        var result: [ReviewDay] = []
        var day = interval.start
        while day < interval.end {
            let window = ReviewPeriod.day.interval(at: day)
            guard window.end > day else { break }
            let breakdown = Self.breakdown(records, spans: spansByRecord, in: window)
            result.append(ReviewDay(date: window.start, categories: breakdown))
            day = window.end
        }
        return result
    }

    func duration(for record: Activity) -> TimeInterval {
        (spansByRecord[record.id] ?? []).reduce(0) { $0 + $1.seconds }
    }

    func executionRound(for record: Activity) -> ReviewExecutionRound {
        .init(record: record, planID: record.planID, spans: spansByRecord[record.id] ?? [])
    }

    func cycleRounds(with plans: [WorkPlan], items: [CyclePlanItem]) -> [UUID: [ReviewExecutionRound]] {
        let links = plans.compactMap { block in block.cycleItemID.map { (block.id, $0) } }
        let idsByBlock = Dictionary(links, uniquingKeysWith: { first, _ in first })
        let itemIDs = Set(items.map(\.id))
        let itemsByTask = Dictionary(grouping: items) { TaskTitle.key($0.title) }
        return records.reduce(into: [:]) { rounds, record in
            let sameTask = itemsByTask[TaskTitle.key(record.linkedTaskTitle ?? record.title), default: []]
            let linkedID = record.planID.flatMap { idsByBlock[$0] } ?? record.cycleItemID
            let sameTopic = sameTask.first { $0.topic.map(TaskTitle.key) == record.topic.map(TaskTitle.key) }
            guard linkedID != nil || record.linkedTaskTitle != nil else { return }
            let displayedID = linkedID.flatMap { itemIDs.contains($0) ? $0 : nil }
                ?? sameTopic?.id ?? sameTask.first?.id
            if let displayedID { rounds[displayedID, default: []].append(executionRound(for: record)) }
        }
    }

    func comparisons(with plans: [WorkPlan]) -> [ReviewPlanComparison] {
        let scheduled = plans.filter {
            (filter.categories?.contains($0.category) ?? true) &&
                $0.start >= interval.start && $0.start < interval.end && $0.end > $0.start
        }.sorted { $0.start < $1.start }
        guard !scheduled.isEmpty else { return [] }
        let planKeys = Dictionary(scheduled.map { ($0.id, TaskTitle.key($0.title)) }, uniquingKeysWith: { first, _ in first })
        let titleKeys = Set(planKeys.values)
        let cycleBlocks = Dictionary(grouping: plans.filter { $0.cycleItemID != nil }, by: \.cycleItemID)
        func blockID(for record: Activity) -> UUID? {
            if let id = record.planID { return id }
            guard let id = record.cycleItemID, let blocks = cycleBlocks[id] else { return nil }
            return FocusPlanLink.forCycleItem(id, at: record.start, plans: blocks, matchingTopic: record.topic).planID
        }
        func taskKey(for record: Activity) -> String? {
            if let id = blockID(for: record) { return planKeys[id] }
            guard record.start >= interval.start, record.start < interval.end,
                  let title = record.linkedTaskTitle ?? (record.cycleItemID == nil ? nil : record.title) else { return nil }
            let key = TaskTitle.key(title)
            return titleKeys.contains(key) ? key : nil
        }
        let linked = sourceRecords.filter { record in
            taskKey(for: record) != nil && filter.includes(record)
        }
        let linkedByTask = Dictionary(grouping: linked, by: taskKey)

        // The comparison belongs to the plan's start date. Timeline totals stay in the review interval.
        let comparisonRange = DateInterval(
            start: min(interval.start, linked.map(\.start).min() ?? interval.start),
            end: max(interval.end, linked.map(\.end).max() ?? interval.end, scheduled.map(\.end).max() ?? interval.end)
        )
        let comparisonRecords = comparisonRange == interval ? records : sourceRecords.filter {
            $0.start < comparisonRange.end && $0.end > comparisonRange.start
        }
        let credited = comparisonRange == interval ? spansByRecord :
            Self.creditedSpans(in: comparisonRange, records: comparisonRecords, filter: filter)

        return TaskTitle.groups(scheduled, by: \.title).compactMap { group in
            guard let first = group.first else { return nil }
            let key = TaskTitle.key(first.title)
            let windows = Self.plannedWindows(for: group)
            let rounds = linkedByTask[key, default: []].map { record in
                let spans = credited[record.id] ?? []
                var seen = Set<String>()
                let timings = record.spans.flatMap { span in
                    Self.timings(for: span, in: windows).map(\.rawValue)
                }.filter { seen.insert($0).inserted }
                return ReviewExecutionRound(record: record, planID: blockID(for: record), spans: spans, timings: timings)
            }.sorted { $0.record.start < $1.record.start }
            let other = comparisonRecords.compactMap { record -> ReviewPlanComparison.Entry? in
                guard taskKey(for: record) != key else { return nil }
                let seconds = windows.reduce(0) { $0 + Self.duration(of: credited[record.id], in: $1) }
                guard seconds > 0 else { return nil }
                return .init(record: record, seconds: seconds)
            }.sorted { $0.record.start < $1.record.start }
            guard !filter.notesOnly || group.contains(where: { $0.comparisonNote != nil })
                    || !rounds.isEmpty || !other.isEmpty else { return nil }
            return ReviewPlanComparison(plans: group, windows: windows, rounds: rounds, other: other)
        }
    }

    private static func plannedWindows(for plans: [WorkPlan]) -> [DateInterval] {
        var windows: [DateInterval] = []
        for plan in plans {
            if let last = windows.last, plan.start <= last.end {
                windows[windows.count - 1] = DateInterval(start: last.start, end: max(last.end, plan.end))
            } else {
                windows.append(DateInterval(start: plan.start, end: plan.end))
            }
        }
        return windows
    }

    private static func timings(for span: FocusSpan, in windows: [DateInterval]) -> [ReviewPlanComparison.Timing] {
        var parts: [ReviewPlanComparison.Timing] = []
        func append(_ start: Date, _ end: Date, _ timing: ReviewPlanComparison.Timing) {
            if end > start { parts.append(timing) }
        }
        var start = span.start
        for (index, window) in windows.enumerated() {
            if window.end <= start { continue }
            append(start, min(span.end, window.start), index == 0 ? .before : .between)
            if window.start >= span.end { return parts }
            append(max(start, window.start), min(span.end, window.end), .during)
            start = window.end
            if start >= span.end { return parts }
        }
        append(start, span.end, .after)
        return parts
    }

    func unplannedRecords(in plans: [WorkPlan], cycleItems: [CyclePlanItem] = []) -> [Activity] {
        let planIDs = Set(plans.map(\.id))
        let titles = Set((plans.map(\.title) + cycleItems.map(\.title)).map(TaskTitle.key))
        return records.filter { record in
            record.cycleItemID == nil && !(record.planID.map(planIDs.contains) ?? false) &&
                !(record.linkedTaskTitle.map { titles.contains(TaskTitle.key($0)) } ?? false)
        }
    }

    private static func duration(of spans: [FocusSpan]?, in window: DateInterval) -> TimeInterval {
        (spans ?? []).compactMap { $0.clipped(to: window) }.reduce(0) { $0 + $1.seconds }
    }

    private static func breakdown(_ records: [Activity], spans: [UUID: [FocusSpan]],
                                  in window: DateInterval) -> [CategoryDuration] {
        var totals: [ActivityCategory: TimeInterval] = [:]
        for record in records {
            let seconds = duration(of: spans[record.id], in: window)
            if seconds > 0 { totals[record.category, default: 0] += seconds }
        }
        return totals.map { CategoryDuration(category: $0.key, seconds: $0.value) }
            .sorted {
                if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
                if $0.category.name != $1.category.name { return $0.category.name < $1.category.name }
                return $0.category.rawValue < $1.category.rawValue
            }
    }
}

enum AppPaths {
    static let work = URL.applicationSupportDirectory.appending(path: "CalendarTime", directoryHint: .isDirectory)

    static func log(defaults: UserDefaults) -> URL {
        #if os(macOS)
        if let path = defaults.string(forKey: "recordFilePath"), path.hasPrefix("/") {
            return URL(filePath: path, directoryHint: .notDirectory)
        }
        #endif
        return work.appending(path: "计时记录.json", directoryHint: .notDirectory)
    }

    static let defaultReports = work.appending(path: "复盘", directoryHint: .isDirectory)

    static func reports(defaults: UserDefaults) -> URL {
        #if os(macOS)
        if let path = defaults.string(forKey: "reviewFolderPath"), path.hasPrefix("/") {
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        #endif
        return defaultReports
    }
}

enum ReviewWriter {
    private static let startMarker = "<!-- 苹果日历时间管理：自动统计开始 -->"
    private static let endMarker = "<!-- 苹果日历时间管理：自动统计结束 -->"

    static func url(for period: ReviewPeriod, date: Date, directory: URL) -> URL {
        directory.appendingPathComponent("\(period.label(at: date)) \(period.rawValue)复盘.md")
    }

    static func affectedReports(by spans: [FocusSpan], directory: URL) -> [URL: PendingReview] {
        var reports: [URL: PendingReview] = [:]
        for span in spans where span.end > span.start {
            for period in ReviewPeriod.allCases {
                var window = period.interval(at: span.start)
                while window.start < span.end, window.duration > 0 {
                    reports[url(for: period, date: window.start, directory: directory)] = PendingReview(period: period, date: window.start)
                    window = period.interval(at: window.end)
                }
            }
        }
        return reports
    }

    static func write(_ period: ReviewPeriod, date: Date, records: [Activity], plans: [WorkPlan] = [], directory: URL,
                      categorySettings: CategorySettings = .init(), periodSummary: String? = nil,
                      cycleItems: [CyclePlanItem] = []) throws -> URL {
        let summary = ReviewSummary(period: period, date: date, records: records)
        let label = period.label(at: date)
        let title = "\(label) \(period.rawValue)复盘"
        let url = url(for: period, date: date, directory: directory)
        let content = render(summary, period: period, plans: plans,
                             categorySettings: categorySettings, periodSummary: periodSummary, cycleItems: cycleItems)

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) {
            let previous = try String(contentsOf: url, encoding: .utf8)
            guard let start = previous.range(of: startMarker),
                  let end = previous.range(of: endMarker, range: start.upperBound..<previous.endIndex)
            else {
                throw NSError(domain: "时间管理", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "已有同名复盘，找不到自动统计区域。请在 Obsidian 中查看该笔记。"
                ])
            }
            let next = previous.replacingCharacters(in: start.lowerBound..<end.upperBound, with: content)
            if next != previous {
                try next.write(to: url, atomically: true, encoding: .utf8)
            }
        } else {
            let prompts = """
            ## 复盘

            - 哪些投入推进了重要目标？
            - 哪段时间被打断或高估了？
            - 接下来想保留或调整什么？
            """
            try "# \(title)\n\n\(content)\n\n\(prompts)\n".write(to: url, atomically: true, encoding: .utf8)
        }
        return url
    }

    static func writeSelection(_ period: ReviewPeriod, date: Date, records: [Activity], plans: [WorkPlan],
                               filter: ReviewFilter, directory: URL, categorySettings: CategorySettings = .init(),
                               periodSummary: String? = nil, cycleItems: [CyclePlanItem] = []) throws -> URL {
        let summary = ReviewSummary(period: period, date: date, records: records, filter: filter)
        let title = "\(period.label(at: date)) \(period.rawValue)专题复盘"
        let suffix = UUID().uuidString.prefix(8)
        let stamp = calendarDate(.now, format: "yyyyMMdd-HHmmss")
        let url = directory.appendingPathComponent("\(title) \(stamp)-\(suffix).md")
        let categories = filter.categories.map { items in
            items.isEmpty ? "未选类别" : items.map { plain(categorySettings.name(for: $0)) }.sorted().joined(separator: "、")
        } ?? "全部类别"
        let mode = filter.notesOnly ? " · 仅有心得" : ""
        let content = render(summary, period: period, plans: plans, notesOnly: filter.notesOnly,
                             categorySettings: categorySettings, periodSummary: periodSummary,
                             cycleItems: cycleItems.filter { filter.categories?.contains($0.category) ?? true })
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "# \(title)\n\n范围：\(period.label(at: date)) · \(categories)\(mode)\n\n\(content)\n"
            .write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func reflectionQuote(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).map { line in
            let escaped = line.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            return escaped.isEmpty ? ">" : "> " + escaped
        }
    }

    private static func noteLines(_ note: String?, label: String, indent: String) -> [String] {
        guard let note, !note.isEmpty else { return [] }
        return ["", indent + "> **\(label)**", indent + ">"] +
            reflectionQuote(note).map { indent + $0 } + [""]
    }

    private static func executionLines(_ round: ReviewExecutionRound, indent: String) -> [String] {
        let record = round.record
        let topic = record.topic.map { " · 本次主题 \(plain($0))" } ??
            (record.linkedTaskTitle == nil ? "" : " · 主题待确认")
        let timings = round.timings.isEmpty ? "" : " · " + round.timings.joined(separator: "、")
        let text = "- \(round.timeLabel(includeDate: true)) · \(durationText(round.seconds))\(topic)\(timings)"
        return [indent + text] +
            noteLines(record.executionContent, label: "实际执行内容", indent: indent + "  ") +
            noteLines(record.reflection, label: "执行心得", indent: indent + "  ")
    }

    private static func render(_ summary: ReviewSummary, period: ReviewPeriod, plans: [WorkPlan],
                               notesOnly: Bool = false, categorySettings: CategorySettings, periodSummary: String?,
                               cycleItems: [CyclePlanItem]) -> String {
        var lines = [
            startMarker, "## 实际时间记录", "",
            "共 \(summary.records.count) 段，累计 \(durationText(summary.total))。统计来自主动计时及补记。",
            ""
        ]
        let counts = Dictionary(grouping: summary.records, by: \.category).mapValues { $0.count }
        for row in summary.categories {
            let share = Int((row.seconds / max(1, summary.total) * 100).rounded())
            lines.append("- \(plain(categorySettings.name(for: row.category)))　\(durationText(row.seconds))（\(share)%） · \(counts[row.category, default: 0]) 段")
        }
        if summary.records.isEmpty { lines.append("本期还没有计时记录。") }
        if period != .day, !summary.records.isEmpty {
            lines += ["", "### 每日分类趋势", "", "| 日期 | 合计 | 各类别用时 |", "| --- | --- | --- |"]
            for day in summary.days where day.total > 0 {
                let categories = day.categories.map {
                    "\(plain(categorySettings.name(for: $0.category)).replacingOccurrences(of: "|", with: "&#124;")) \(durationText($0.seconds))"
                }.joined(separator: "、")
                lines.append("| \(calendarDate(day.date)) | \(durationText(day.total)) | \(categories) |")
            }
        }
        let comparisons = summary.comparisons(with: plans)
        if !cycleItems.isEmpty {
            let execution = summary.cycleRounds(with: plans, items: cycleItems)
            let comparedIDs = Set(comparisons.flatMap(\.rounds).map(\.id))
            lines += ["", "### \(PlanCycle(period).title)", ""]
            for group in TaskTitle.groups(cycleItems, by: \.title) {
                guard let item = group.first else { continue }
                let category = plain(categorySettings.name(for: item.category))
                let rounds = group.flatMap { execution[$0.id, default: []] }.sorted { $0.record.start < $1.record.start }
                let actual = rounds.reduce(0) { $0 + $1.seconds }
                let spent = actual > 0 ? " · 本期实际 \(durationText(actual))" : ""
                lines.append("- \(plain(item.title)) · \(category)\(spent)")
                for item in group {
                    if let topic = item.topic {
                        lines.append("  - 本次主题 · \(plain(topic))")
                        lines += noteLines(item.notes, label: "计划备注", indent: "    ")
                    } else {
                        lines += noteLines(item.notes, label: "计划备注", indent: "  ")
                    }
                }
                for round in rounds where !comparedIDs.contains(round.id) {
                    lines += executionLines(round, indent: "  ")
                }
            }
        }
        if let periodSummary {
            lines += ["", "### \(period.summaryTitle)", ""] + reflectionQuote(periodSummary)
        }
        let format = period == .day ? "HH:mm" : "M-d HH:mm"
        if !comparisons.isEmpty {
            let actualLabel = notesOnly ? "有心得的关联计时" : "关联计时"
            lines += ["", "### 计划与实际", ""]
            for item in comparisons {
                let sortedCategories = Set(item.plans.map { categorySettings.name(for: $0.category) }).sorted()
                let categories = sortedCategories.map(plain).joined(separator: "、")
                let difference = notesOnly ? "" : " · \(item.difference)"
                lines.append("- **\(plain(item.plan.title))** · \(categories) · 计划 \(durationText(item.planned)) · \(actualLabel) \(durationText(item.actual))\(difference)")
                for plan in item.plans {
                    let time = item.timeLabel(for: plan, includeDate: period != .day)
                    let rounds = item.rounds(for: plan.id)
                    let actual = durationText(rounds.reduce(0) { $0 + $1.seconds })
                    let topic = plan.topic.map { "本次主题 \(plain($0))" } ?? "未填写主题"
                    lines.append("  - \(time) · \(topic) · 实际 \(actual)")
                    lines += noteLines(plan.notes, label: "计划备注", indent: "    ")
                    for round in rounds { lines += executionLines(round, indent: "    ") }
                    lines += noteLines(plan.comparisonNote, label: "对比心得", indent: "    ")
                }
                let taskRounds = item.rounds(for: nil)
                if !taskRounds.isEmpty {
                    lines.append("  - 仅关联任务")
                    for round in taskRounds { lines += executionLines(round, indent: "    ") }
                }
                for entry in item.other {
                    lines.append("  - 时段内的其他活动　\(plain(entry.record.title))　\(durationText(entry.seconds))")
                }
            }
        }

        let unplanned = summary.unplannedRecords(in: plans, cycleItems: cycleItems)
        if !unplanned.isEmpty {
            let total = unplanned.reduce(0) { $0 + summary.duration(for: $1) }
            lines += ["", "### 未关联计划", "", "\(unplanned.count) 段 · \(durationText(total))"]
            for group in TaskTitle.groups(unplanned, by: \.title) {
                guard let first = group.first else { continue }
                let rounds = group.map { summary.executionRound(for: $0) }
                let duration = durationText(rounds.reduce(0) { $0 + $1.seconds })
                lines.append("- **\(plain(first.title))** · \(group.count) 轮 · \(duration)")
                for round in rounds { lines += executionLines(round, indent: "  ") }
            }
        }
        if !summary.records.isEmpty {
            let unplannedIDs = Set(unplanned.map(\.id))
            lines += ["", "### 时间轴", ""]
            for record in summary.records {
                let start = max(record.start, summary.interval.start)
                let end = min(record.end, summary.interval.end)
                let link = unplannedIDs.contains(record.id) ? " · 未关联计划" : ""
                let topic = record.topic.map { " · 本次主题 \(plain($0))" } ?? ""
                lines.append("- \(calendarDate(start, format: format)) 至 \(calendarDate(end, format: format))　\(plain(categorySettings.name(for: record.category)))　\(plain(record.title)) · \(durationText(summary.duration(for: record)))\(topic)\(link)")
                lines += noteLines(record.executionContent, label: "实际执行内容", indent: "  ")
                lines += noteLines(record.reflection, label: "执行心得", indent: "  ")
            }
        }
        return (lines + ["", endMarker]).joined(separator: "\n")
    }
}
