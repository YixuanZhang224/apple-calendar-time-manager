import Foundation

struct PlanningMonthLayout {
    static let columns = 7
    static let inset: CGFloat = 6
    static let spacing: CGFloat = 2
    static let weekdayHeight: CGFloat = 22
    static let cellInset: CGFloat = 5

    let cellCount: Int
    let cellHeight: CGFloat
    let dayLabelHeight: CGFloat
    let itemHeight: CGFloat

    init(height: CGFloat, dayCount: Int, leading: Int, dayLabelHeight: CGFloat, itemHeight: CGFloat) {
        let weeks = max(1, (leading + dayCount + Self.columns - 1) / Self.columns)
        cellCount = weeks * Self.columns
        self.itemHeight = itemHeight
        let available = height - Self.inset * 2 - Self.weekdayHeight - Self.spacing * CGFloat(weeks)
        cellHeight = max(0, (available / CGFloat(weeks) * 2).rounded(.down) / 2)
        self.dayLabelHeight = min(dayLabelHeight, max(0, cellHeight - Self.cellInset * 2))
    }

    func itemRows(hasReminders: Bool) -> Int {
        let usableHeight = max(0, cellHeight - Self.cellInset * 2 - dayLabelHeight)
        let rows = Int((usableHeight / itemHeight).rounded(.down))
        return max(0, rows - (hasReminders ? 1 : 0))
    }

    func visibleItemCount(total: Int, hasReminders: Bool) -> Int {
        let lines = itemRows(hasReminders: hasReminders)
        return total <= lines ? total : max(0, lines - 1)
    }
}

struct PlanningQueue {
    struct Scheduled: Identifiable {
        enum ID: Hashable {
            case slot(UUID)
            case cycle(UUID)
            case task(String, ActivityCategory)
        }

        let id: ID
        let source: CyclePlanSource?
        let blocks: [WorkPlan]

        var title: String { blocks[0].title }
        var category: ActivityCategory { blocks[0].category }
    }

    let pending: [CyclePlanItem]
    let scheduled: [Scheduled]

    init(period: ReviewPeriod, date: Date, log: ActivityLog) {
        let plans = (log.plans ?? []).filter { $0.end > $0.start }
        let scheduledIDs = Set(plans.compactMap(\.cycleItemID))
        pending = (log.cyclePlans?[PlanCycle(period).key(at: date)] ?? []).filter { !scheduledIDs.contains($0.id) }

        let range = period.interval(at: date)
        let sources = log.cyclePlanSources
        let visible = plans.filter { $0.overlaps(range) }.sorted {
            $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start
        }
        func groupID(for plan: WorkPlan) -> Scheduled.ID {
            if period != .day { return .task(TaskTitle.key(plan.title), plan.category) }
            if let id = plan.cycleItemID, sources[id] != nil { return .cycle(id) }
            return .slot(plan.id)
        }
        let groups = Dictionary(grouping: visible, by: groupID)
        scheduled = visible.compactMap { plan in
            let id = groupID(for: plan)
            guard let blocks = groups[id], blocks.first?.id == plan.id else { return nil }
            let source = plan.cycleItemID.flatMap { parentID in
                blocks.allSatisfy { $0.cycleItemID == parentID } ? sources[parentID] : nil
            }
            return Scheduled(id: id, source: source, blocks: blocks)
        }
    }
}

struct PlanningActualSlice: Identifiable {
    let record: Activity
    let spanIndex: Int
    let interval: DateInterval

    var id: String { "\(record.id.uuidString)-actual-\(spanIndex)" }

    static func visible(in range: DateInterval, records: [Activity]) -> [Self] {
        records.flatMap { record -> [Self] in
            guard record.start < range.end && record.end > range.start else { return [] }
            return record.spans.enumerated().compactMap { index, span in
                guard let clipped = span.clipped(to: range) else { return nil }
                return Self(record: record, spanIndex: index,
                            interval: DateInterval(start: clipped.start, end: clipped.end))
            }
        }
    }
}

struct PlanningGridColumns {
    let width: CGFloat
    let dayCount: Int
    let split: Bool

    var dayWidth: CGFloat { width / CGFloat(max(dayCount, 1)) }
    var laneWidth: CGFloat { split ? dayWidth / 2 : dayWidth }

    func origin(for day: Int, actual: Bool = false) -> CGFloat {
        CGFloat(day) * dayWidth + (split && actual ? laneWidth : 0)
    }

    func dayIndex(at x: CGFloat) -> Int {
        Int(min(CGFloat(max(dayCount - 1, 0)), max(0, x / max(dayWidth, 1))))
    }

    func planningDayIndex(at x: CGFloat) -> Int? {
        guard dayCount > 0, x >= 0, x < width else { return nil }
        let index = dayIndex(at: x)
        if split && x >= origin(for: index, actual: true) { return nil }
        return index
    }
}

struct PlanningDay: Identifiable, Equatable {
    static let snap = 15.0
    static let defaultDuration = 30.0 * 60

    let interval: DateInterval
    var id: Date { interval.start }

    init(at date: Date) {
        interval = ReviewPeriod.day.interval(at: date)
    }

    static func days(in period: DateInterval) -> [Self] {
        let calendar = localCalendar
        let count = calendar.dateComponents([.day], from: period.start, to: period.end).day ?? 0
        return (0..<count).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: period.start).map { Self(at: $0) }
        }
    }

    func minute(at date: Date) -> Double { date.timeIntervalSince(interval.start) / 60 }

    func window(for hours: Range<Int>) -> DateInterval {
        DateInterval(start: date(at: Double(hours.lowerBound * 60)),
                     end: date(at: Double(hours.upperBound * 60)))
    }

    func clipped(_ range: DateInterval, hours: Range<Int> = 0..<24) -> DateInterval? {
        let visible = window(for: hours)
        let start = max(range.start, visible.start)
        let end = min(range.end, visible.end)
        return start < end ? DateInterval(start: start, end: end) : nil
    }

    func selection(from first: Double, to last: Double, hours: Range<Int> = 0..<24) -> DateInterval {
        let lower = snapped(min(first, last), hours: hours)
        let upper = snapped(max(first, last), hours: hours)
        if upper == lower {
            return slot(at: lower, duration: Self.snap * 60, hours: hours)
        }
        return DateInterval(start: date(at: lower), end: date(at: upper))
    }

    func slot(at minute: Double, duration: TimeInterval = Self.defaultDuration,
              hours: Range<Int> = 0..<24) -> DateInterval {
        let visible = window(for: hours)
        let duration = min(duration, visible.duration)
        let start = min(date(at: snapped(minute, hours: hours)), visible.end.addingTimeInterval(-duration))
        return DateInterval(start: start, duration: duration)
    }

    func reminderSlot(due: Date?, now: Date = .now, hours: Range<Int> = 0..<24) -> DateInterval {
        let visible = window(for: hours)
        let start = due.flatMap { visible.contains($0) ? $0 : nil }
        let defaultMinute = hours.contains(9) ? 540 : Double(hours.lowerBound * 60)
        let proposed = start ?? (visible.contains(now) ? now : nil)
        return slot(at: proposed.map(minute(at:)) ?? defaultMinute, hours: hours)
    }

    func moving(_ range: DateInterval, from source: Self, offset: Double) -> DateInterval {
        let change = (offset / Self.snap).rounded() * Self.snap
        let proposed = interval.start.addingTimeInterval((source.minute(at: range.start) + change) * 60)
        if range.start >= source.interval.start, range.end <= source.interval.end, range.duration <= interval.duration {
            let start = min(max(proposed, interval.start), interval.end.addingTimeInterval(-range.duration))
            return DateInterval(start: start, duration: range.duration)
        }
        // Keep the full interval when a block continues across midnight.
        return DateInterval(start: proposed, duration: range.duration)
    }

    func resizing(_ range: DateInterval, edge: PlanningEdge, to minute: Double,
                  hours: Range<Int> = 0..<24) -> DateInterval {
        let proposed = date(at: snapped(minute, hours: hours))
        let minimum = min(range.duration, Self.snap * 60)
        switch edge {
        case .start:
            let start = min(proposed, range.end.addingTimeInterval(-minimum))
            return DateInterval(start: start, end: range.end)
        case .end:
            let end = max(proposed, range.start.addingTimeInterval(minimum))
            return DateInterval(start: range.start, end: end)
        }
    }

    private func snapped(_ minute: Double, hours: Range<Int>) -> Double {
        min(max((minute / Self.snap).rounded() * Self.snap, Double(hours.lowerBound * 60)),
            Double(hours.upperBound * 60))
    }

    private func date(at minute: Double) -> Date { interval.start.addingTimeInterval(minute * 60) }
}

enum PlanningEdge { case start, end }

struct PlanningPlacement<Entry: Identifiable>: Identifiable {
    let entry: Entry
    let interval: DateInterval
    let column: Int
    let columns: Int
    var id: Entry.ID { entry.id }

    static func layout(_ entries: [Entry], on day: PlanningDay, hours: Range<Int> = 0..<24,
                       interval: (Entry) -> DateInterval) -> [Self] {
        var slices: [(entry: Entry, interval: DateInterval)] = []
        for entry in entries {
            if let visible = day.clipped(interval(entry), hours: hours) { slices.append((entry, visible)) }
        }
        slices.sort {
            if $0.interval.start == $1.interval.start { return $0.interval.end < $1.interval.end }
            return $0.interval.start < $1.interval.start
        }

        var placements: [Self] = []
        var group: [(entry: Entry, interval: DateInterval, column: Int)] = []
        var columnEnds: [Date] = []

        func flush() {
            placements.append(contentsOf: group.map {
                Self(entry: $0.entry, interval: $0.interval, column: $0.column, columns: columnEnds.count)
            })
            group.removeAll(keepingCapacity: true)
            columnEnds.removeAll(keepingCapacity: true)
        }

        for slice in slices {
            if columnEnds.allSatisfy({ $0 <= slice.interval.start }) { flush() }
            let column = columnEnds.firstIndex { $0 <= slice.interval.start } ?? columnEnds.count
            if column == columnEnds.count {
                columnEnds.append(slice.interval.end)
            } else {
                columnEnds[column] = slice.interval.end
            }
            group.append((slice.entry, slice.interval, column))
        }
        flush()
        return placements
    }
}
