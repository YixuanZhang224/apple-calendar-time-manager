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

protocol PlanDetails {
    var title: String { get set }
    var category: ActivityCategory { get set }
    var notes: String? { get set }
}

extension PlanDetails {
    func hasSameDetails(as other: some PlanDetails) -> Bool {
        title == other.title && category == other.category && notes == other.notes
    }

    func applyChanges(from previous: Self, to target: inout some PlanDetails) {
        if title != previous.title { target.title = title }
        if category != previous.category { target.category = category }
        if notes != previous.notes { target.notes = notes }
    }
}

struct WorkPlan: Identifiable, Codable, PlanDetails {
    var id = UUID()
    var title: String
    var category: ActivityCategory
    var start: Date
    var end: Date
    var reminderLink: PlanReminderLink?
    var comparisonNote: String?
    var notes: String?
    var cycleItemID: UUID?

    func overlaps(_ range: DateInterval) -> Bool {
        end > start && start < range.end && end > range.start
    }
}

struct CyclePlanItem: Identifiable, Codable, PlanDetails {
    var id = UUID()
    var title: String
    var category: ActivityCategory
    var notes: String?
}

enum CategorySearch {
    static func suggestions(for input: String, in choices: [ActivityCategory],
                            name: (ActivityCategory) -> String) -> [ActivityCategory] {
        let identity = TaskTitle.key(input)
        guard !identity.isEmpty else { return choices }
        let query = TaskTitle.searchKey(input)
        var exact: [ActivityCategory] = []
        var prefixes: [ActivityCategory] = []
        var containing: [ActivityCategory] = []
        for choice in choices {
            let title = name(choice)
            let titleKey = TaskTitle.key(title)
            let searchKey = TaskTitle.searchKey(title)
            if titleKey == identity {
                exact.append(choice)
            } else if titleKey.hasPrefix(identity) || (!query.isEmpty && searchKey.hasPrefix(query)) {
                prefixes.append(choice)
            } else if titleKey.contains(identity) || (!query.isEmpty && searchKey.contains(query)) {
                containing.append(choice)
            }
        }
        return exact + prefixes + containing
    }
}

enum TaskTitle {
    static func key(_ title: String) -> String {
        folded(title).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func searchKey(_ title: String) -> String {
        String(folded(title).unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    static func groups<Item>(_ items: [Item], by title: KeyPath<Item, String>) -> [[Item]] {
        let grouped = Dictionary(grouping: items) { key($0[keyPath: title]) }
        var seen = Set<String>()
        return items.compactMap { item in
            let name = key(item[keyPath: title])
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

    static func matching(title: String, at date: Date, plans: [WorkPlan],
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
        let matchingItems = rankedItems.filter { $0.1 == best }.map(\.0)
        let taskNames = Set((matchingBlocks.map(\.title) + matchingItems.map(\.title)).map(TaskTitle.key))
        let owners = Set(matchingBlocks.map { $0.cycleItemID ?? $0.id } + matchingItems.map(\.id))
        guard taskNames.count == 1 || owners.count == 1 else { return nil }

        let itemIDs = Set(matchingItems.map(\.id))
        let matchingSchedule = matchingBlocks.isEmpty
            ? blocks.filter { $0.cycleItemID.map(itemIDs.contains) == true } : matchingBlocks
        if let block = closestBlock(in: matchingSchedule, at: date) {
            return Self(planID: block.id, cycleItemID: block.cycleItemID ?? matchingItems.first?.id)
        }
        guard let item = matchingItems.first else { return nil }
        return forCycleItem(item.id, at: date, plans: blocks, matchingTitle: item.title)
    }

    static func forCycleItem(_ id: UUID, at date: Date, plans: [WorkPlan], matchingTitle: String? = nil,
                             equivalentIDs: Set<UUID> = []) -> Self {
        let day = ReviewPeriod.day.interval(at: date)
        let ids = equivalentIDs.union([id])
        let blocks = plans.filter {
            $0.cycleItemID.map(ids.contains) == true && $0.start < day.end && $0.end > day.start
        }
        if blocks.isEmpty, let matchingTitle {
            let named = matching(title: matchingTitle, at: date,
                                 plans: plans.filter { $0.cycleItemID == nil }, dayItems: [])
            return Self(planID: named?.planID, cycleItemID: id)
        }
        let block = closestBlock(in: blocks, at: date)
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

struct CyclePlanSource {
    let key: String
    let item: CyclePlanItem

    var period: (cycle: PlanCycle, date: Date)? {
        let parts = key.split(separator: "|", maxSplits: 1)
        guard parts.count == 2, let cycle = PlanCycle(rawValue: String(parts[0])) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = localCalendar
        formatter.timeZone = localCalendar.timeZone
        formatter.dateFormat = cycle == .year ? "yyyy" : "yyyy-MM-dd"
        guard let date = formatter.date(from: String(parts[1])), cycle.key(at: date) == key else { return nil }
        return (cycle, date)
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

    var cyclePlanSources: [UUID: CyclePlanSource] {
        (cyclePlans ?? [:]).reduce(into: [:]) { sources, bucket in
            for item in bucket.value {
                sources[item.id] = CyclePlanSource(key: bucket.key, item: item)
            }
        }
    }

    mutating func synchronizePlanDetails<Details: PlanDetails>(
        of source: CyclePlanSource, from previous: Details, to updated: Details
    ) -> [WorkPlan] {
        guard !updated.hasSameDetails(as: previous) else { return [] }
        if let index = cyclePlans?[source.key]?.firstIndex(where: { $0.id == source.item.id }) {
            var item = source.item
            updated.applyChanges(from: previous, to: &item)
            cyclePlans?[source.key]?[index] = item
        }
        guard var blocks = plans else { return [] }
        var affected: [WorkPlan] = []
        for index in blocks.indices where blocks[index].cycleItemID == source.item.id {
            let block = blocks[index]
            updated.applyChanges(from: previous, to: &blocks[index])
            if !blocks[index].hasSameDetails(as: block) { affected.append(blocks[index]) }
        }
        if !affected.isEmpty { plans = blocks }
        return affected
    }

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

struct PeriodSummaryReference: Identifiable {
    let date: Date
    let note: String
    var id: Date { date }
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

    var summaryReferencePeriod: ReviewPeriod? {
        switch self {
        case .day: return nil
        case .week: return .day
        case .month: return .week
        }
    }

    func summaryKey(at date: Date) -> String {
        "\(rawValue)|\(calendarDate(interval(at: date).start))"
    }

    func summaryReferences(at date: Date, in summaries: [String: String]) -> [PeriodSummaryReference] {
        guard let referencePeriod = summaryReferencePeriod, !summaries.isEmpty else { return [] }
        let range = interval(at: date)
        var referenceRange = referencePeriod.interval(at: range.start)
        var references: [PeriodSummaryReference] = []
        while referenceRange.start < range.end, referenceRange.duration > 0 {
            let start = referenceRange.start
            if let note = summaries[referencePeriod.summaryKey(at: start)],
               !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                references.append(PeriodSummaryReference(date: start, note: note))
            }
            referenceRange = referencePeriod.interval(at: referenceRange.end)
        }
        return references.reversed()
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

// Reuse immutable formatters across time-axis rows. Keep the cache bounded
// and let the system discard entries under memory pressure.
private let calendarFormatters: NSCache<NSString, DateFormatter> = {
    let cache = NSCache<NSString, DateFormatter>()
    cache.countLimit = 12
    return cache
}()

func calendarDate(_ date: Date, format: String = "yyyy-MM-dd") -> String {
    let key = format as NSString
    if let formatter = calendarFormatters.object(forKey: key) {
        return formatter.string(from: date)
    }
    let formatter = DateFormatter()
    formatter.calendar = localCalendar
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.timeZone = localCalendar.timeZone
    formatter.dateFormat = format
    calendarFormatters.setObject(formatter, forKey: key)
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

struct ReviewPlanComparison: Identifiable {
    struct Entry: Identifiable {
        let record: Activity
        let seconds: TimeInterval
        var id: UUID { record.id }
    }

    struct Execution: Identifiable {
        enum Timing: String {
            case before = "提前执行"
            case during = "计划内执行"
            case between = "规划时段之间"
            case after = "计划后补做"
        }

        let record: Activity
        let span: FocusSpan
        let timing: Timing

        var id: String { "\(record.id.uuidString)-\(span.start.timeIntervalSinceReferenceDate)" }

        func timeLabel(for plan: WorkPlan, includeDate: Bool) -> String {
            let calendar = localCalendar
            let sameDay = calendar.isDate(span.start, inSameDayAs: plan.start)
            let start = calendarDate(span.start, format: includeDate || !sameDay ? "yyyy-MM-dd HH:mm" : "HH:mm")
            let end = calendarDate(span.end, format: calendar.isDate(span.start, inSameDayAs: span.end) ? "HH:mm" : "yyyy-MM-dd HH:mm")
            return "\(start)–\(end)"
        }
    }

    let plans: [WorkPlan]
    let windows: [DateInterval]
    let linked: [Execution]
    let other: [Entry]

    var plan: WorkPlan { plans[0] }
    var id: UUID { plan.id }
    var planned: TimeInterval { windows.reduce(0) { $0 + $1.duration } }
    var actual: TimeInterval { linked.reduce(0) { $0 + $1.span.seconds } }
    var difference: String {
        let delta = actual - planned
        if linked.isEmpty { return "暂无关联计时" }
        if abs(delta) < 1 { return "与计划一致" }
        return "\(delta > 0 ? "多用" : "少用") \(durationText(abs(delta)))"
    }

    func timeLabel(for block: WorkPlan, includeDate: Bool) -> String {
        let format = includeDate ? "M-d HH:mm" : "HH:mm"
        let endFormat = localCalendar.isDate(block.start, inSameDayAs: block.end) ? format : "yyyy-MM-dd HH:mm"
        return "\(calendarDate(block.start, format: format))–\(calendarDate(block.end, format: endFormat))"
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

    func cycleDurations(with plans: [WorkPlan]) -> [UUID: TimeInterval] {
        let links = plans.compactMap { block in block.cycleItemID.map { (block.id, $0) } }
        let idsByBlock = Dictionary(links, uniquingKeysWith: { first, _ in first })
        return records.reduce(into: [:]) { totals, record in
            if let id = record.planID.flatMap({ idsByBlock[$0] }) ?? record.cycleItemID {
                totals[id, default: 0] += duration(for: record)
            }
        }
    }

    func comparisons(with plans: [WorkPlan]) -> [ReviewPlanComparison] {
        let scheduled = plans.filter {
            (filter.categories?.contains($0.category) ?? true) &&
                $0.start >= interval.start && $0.start < interval.end && $0.end > $0.start
        }.sorted { $0.start < $1.start }
        guard !scheduled.isEmpty else { return [] }
        let planKeys = Dictionary(scheduled.map { ($0.id, TaskTitle.key($0.title)) }, uniquingKeysWith: { first, _ in first })
        let cycleBlocks = Dictionary(grouping: plans.filter { $0.cycleItemID != nil }, by: \.cycleItemID)
        func taskKey(for record: Activity) -> String? {
            if let id = record.planID { return planKeys[id] }
            guard let id = record.cycleItemID, let blocks = cycleBlocks[id] else { return nil }
            return FocusPlanLink.forCycleItem(id, at: record.start, plans: blocks).planID.flatMap { planKeys[$0] }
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
            let executions = linkedByTask[key, default: []].flatMap { record in
                credited[record.id, default: []].flatMap {
                    Self.executions(for: record, span: $0, in: windows)
                }
            }.sorted { $0.span.start < $1.span.start }
            let other = comparisonRecords.compactMap { record -> ReviewPlanComparison.Entry? in
                guard taskKey(for: record) != key else { return nil }
                let seconds = windows.reduce(0) { $0 + Self.duration(of: credited[record.id], in: $1) }
                guard seconds > 0 else { return nil }
                return .init(record: record, seconds: seconds)
            }.sorted { $0.record.start < $1.record.start }
            guard !filter.notesOnly || group.contains(where: { $0.comparisonNote != nil })
                    || !executions.isEmpty || !other.isEmpty else { return nil }
            return ReviewPlanComparison(plans: group, windows: windows, linked: executions, other: other)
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

    private static func executions(for record: Activity, span: FocusSpan,
                                   in windows: [DateInterval]) -> [ReviewPlanComparison.Execution] {
        var parts: [ReviewPlanComparison.Execution] = []
        func append(_ start: Date, _ end: Date, _ timing: ReviewPlanComparison.Execution.Timing) {
            if end > start {
                parts.append(.init(record: record, span: FocusSpan(start: start, end: end), timing: timing))
            }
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

    func unplannedRecords(in plans: [WorkPlan]) -> [Activity] {
        let planIDs = Set(plans.map(\.id))
        return records.filter { record in
            record.cycleItemID == nil && !(record.planID.map(planIDs.contains) ?? false)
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

struct ReviewCategoryItems {
    enum Entry: Identifiable {
        enum ID: Hashable { case actual(UUID), planned(UUID), cycle(UUID) }

        case actual(Activity)
        case planned(WorkPlan)
        case cycle(CyclePlanItem, ReviewPeriod, Date)

        var id: ID {
            switch self {
            case .actual(let record): return .actual(record.id)
            case .planned(let plan): return .planned(plan.id)
            case .cycle(let item, _, _): return .cycle(item.id)
            }
        }

        var title: String {
            switch self {
            case .actual(let record): return record.title
            case .planned(let plan): return plan.title
            case .cycle(let item, _, _): return item.title
            }
        }

        var category: ActivityCategory {
            switch self {
            case .actual(let record): return record.category
            case .planned(let plan): return plan.category
            case .cycle(let item, _, _): return item.category
            }
        }

        var actual: Activity? {
            if case .actual(let record) = self { return record }
            return nil
        }

        func start(in interval: DateInterval) -> Date? {
            switch self {
            case .actual(let record):
                return record.spans.compactMap { $0.clipped(to: interval)?.start }.min()
            case .planned(let plan):
                return max(plan.start, interval.start)
            case .cycle(_, let period, let date):
                return period == .day ? date : nil
            }
        }
    }

    struct Day: Identifiable {
        let date: Date?
        let entries: [Entry]
        var id: Date? { date }
    }

    struct Task: Identifiable {
        let id: String
        let title: String
        let entries: [Entry]
    }

    let summary: ReviewSummary
    let entries: [Entry]
    private let plansByID: [UUID: WorkPlan]
    private let cycleSources: [UUID: CyclePlanSource]

    init(summary: ReviewSummary, period: ReviewPeriod, plans: [WorkPlan],
         cyclePlans: [String: [CyclePlanItem]], filter: ReviewFilter) {
        self.summary = summary
        plansByID = Dictionary(plans.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        cycleSources = cyclePlans.reduce(into: [:]) { sources, bucket in
            for item in bucket.value {
                sources[item.id] = CyclePlanSource(key: bucket.key, item: item)
            }
        }

        let interval = summary.interval
        let scheduled = plans.filter { $0.overlaps(interval) }
        let scheduledIDs = Set(scheduled.compactMap(\.cycleItemID))
        let timed = scheduled.filter { plan in
            (filter.categories?.contains(plan.category) ?? true) &&
                (!filter.notesOnly || plan.comparisonNote?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        }
        var all = summary.records.map(Entry.actual) + timed.map(Entry.planned)
        if !filter.notesOnly {
            for bucketPeriod in Self.componentPeriods(for: period) {
                var window = bucketPeriod.interval(at: interval.start)
                while window.start < interval.end, window.duration > 0 {
                    let key = bucketPeriod.summaryKey(at: window.start)
                    for item in cyclePlans[key, default: []]
                    where !scheduledIDs.contains(item.id) && (filter.categories?.contains(item.category) ?? true) {
                        all.append(.cycle(item, bucketPeriod, window.start))
                    }
                    window = bucketPeriod.interval(at: window.end)
                }
            }
        }
        entries = all.enumerated().map { (offset: $0.offset, entry: $0.element, start: $0.element.start(in: interval)) }
            .sorted { lhs, rhs in
                let left = lhs.start ?? .distantFuture
                let right = rhs.start ?? .distantFuture
                return left == right ? lhs.offset < rhs.offset : left < right
            }
            .map(\.entry)
    }

    private static func componentPeriods(for period: ReviewPeriod) -> [ReviewPeriod] {
        switch period {
        case .day: return [.day]
        case .week: return [.day, .week]
        case .month: return [.day, .week, .month]
        }
    }

    func days(for items: [Entry]) -> [Day] {
        let groups = Dictionary(grouping: items) { item in
            item.start(in: summary.interval).map { localCalendar.startOfDay(for: $0) }
        }
        return groups.keys.sorted { ($0 ?? .distantFuture) < ($1 ?? .distantFuture) }
            .map { Day(date: $0, entries: groups[$0, default: []]) }
    }

    func tasks(for items: [Entry]) -> [Task] {
        let titles = items.map { item in (title: taskTitle(for: item), item: item) }
        let groups = Dictionary(grouping: titles) { TaskTitle.key($0.title) }
        var seen = Set<String>()
        return titles.compactMap { row in
            let key = TaskTitle.key(row.title)
            guard seen.insert(key).inserted else { return nil }
            return Task(id: key, title: row.title, entries: groups[key, default: []].map(\.item))
        }
    }

    private func taskTitle(for item: Entry) -> String {
        guard let record = item.actual else { return item.title }
        return linkedPlan(for: record)?.title
            ?? record.cycleItemID.flatMap { cycleSources[$0]?.item.title }
            ?? item.title
    }

    func linkedPlan(for record: Activity) -> WorkPlan? {
        record.planID.flatMap { plansByID[$0] }
    }

    func hasLinkedRecord(for plan: WorkPlan) -> Bool {
        summary.records.contains { $0.planID == plan.id }
    }

    func hasLinkedRecord(for item: CyclePlanItem) -> Bool {
        summary.records.contains {
            $0.cycleItemID == item.id || linkedPlan(for: $0)?.cycleItemID == item.id
        }
    }

    func plannedDuration(for entries: [Entry]) -> TimeInterval {
        let interval = summary.interval
        let blocks = entries.compactMap { entry -> FocusSpan? in
            guard case .planned(let plan) = entry else { return nil }
            return FocusSpan(start: plan.start, end: plan.end).clipped(to: interval)
        }.sorted { $0.start < $1.start }
        var coveredUntil = interval.start
        var total: TimeInterval = 0
        for block in blocks where block.end > coveredUntil {
            total += block.end.timeIntervalSince(max(coveredUntil, block.start))
            coveredUntil = block.end
        }
        return total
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
        if !cycleItems.isEmpty {
            let execution = summary.cycleDurations(with: plans)
            lines += ["", "### \(PlanCycle(period).title)", ""]
            for group in TaskTitle.groups(cycleItems, by: \.title) {
                guard let item = group.first else { continue }
                let category = plain(categorySettings.name(for: item.category))
                let actual = group.reduce(0) { $0 + execution[$1.id, default: 0] }
                let spent = actual > 0 ? " · 本期实际 \(durationText(actual))" : ""
                lines.append("- \(plain(item.title)) · \(category)\(spent)")
                for notes in group.compactMap(\.notes) {
                    lines += [""] + reflectionQuote(notes).map { "  " + $0 } + [""]
                }
            }
        }
        if let periodSummary {
            lines += ["", "### \(period.summaryTitle)", ""] + reflectionQuote(periodSummary)
        }
        let comparisons = summary.comparisons(with: plans)
        let format = period == .day ? "HH:mm" : "M-d HH:mm"
        if !comparisons.isEmpty {
            let actualLabel = notesOnly ? "有心得的关联计时" : "关联计时"
            lines += ["", "### 计划与实际", ""]
            for item in comparisons {
                let sortedCategories = Set(item.plans.map { categorySettings.name(for: $0.category) }).sorted()
                let categories = sortedCategories.map(plain).joined(separator: "、")
                let difference = notesOnly ? "" : " · \(item.difference)"
                let time = item.plans.map { item.timeLabel(for: $0, includeDate: period != .day) }.joined(separator: "、")
                lines.append("- \(time)　\(categories)　\(plain(item.plan.title)) · 计划 \(durationText(item.planned)) · \(actualLabel) \(durationText(item.actual))\(difference)")
                for plan in item.plans {
                    if let notes = plan.notes {
                        let heading = item.plans.count == 1 ? "计划备注" : "计划备注 · \(item.timeLabel(for: plan, includeDate: period != .day))"
                        lines += ["", "  > **\(heading)**", "  >"] + reflectionQuote(notes).map { "  " + $0 } + [""]
                    }
                }
                for entry in item.linked {
                    let time = entry.timeLabel(for: item.plan, includeDate: period != .day)
                    lines.append("  - \(entry.timing.rawValue)　\(time)　\(plain(entry.record.title))　\(durationText(entry.span.seconds))")
                }
                for entry in item.other {
                    lines.append("  - 时段内的其他活动　\(plain(entry.record.title))　\(durationText(entry.seconds))")
                }
                for plan in item.plans {
                    if let note = plan.comparisonNote, !note.isEmpty {
                        let heading = item.plans.count == 1 ? "对比心得" : "对比心得 · \(item.timeLabel(for: plan, includeDate: period != .day))"
                        lines += ["", "  > **\(heading)**", "  >"] + reflectionQuote(note).map { "  " + $0 } + [""]
                    }
                }
            }
        }

        let unplanned = summary.unplannedRecords(in: plans)
        if !unplanned.isEmpty {
            let total = unplanned.reduce(0) { $0 + summary.duration(for: $1) }
            lines += ["", "### 未关联计划", "", "\(unplanned.count) 段 · \(durationText(total))"]
        }
        if !summary.records.isEmpty {
            let unplannedIDs = Set(unplanned.map(\.id))
            lines += ["", "### 时间轴", ""]
            for record in summary.records {
                let start = max(record.start, summary.interval.start)
                let end = min(record.end, summary.interval.end)
                let link = unplannedIDs.contains(record.id) ? " · 未关联计划" : ""
                lines.append("- \(calendarDate(start, format: format)) 至 \(calendarDate(end, format: format))　\(plain(categorySettings.name(for: record.category)))　\(plain(record.title)) · \(durationText(summary.duration(for: record)))\(link)")
                if let note = record.reflection, !note.isEmpty {
                    lines += ["", "  > **执行心得**", "  >"] + reflectionQuote(note).map { "  " + $0 } + [""]
                }
            }
        }
        return (lines + ["", endMarker]).joined(separator: "\n")
    }
}
