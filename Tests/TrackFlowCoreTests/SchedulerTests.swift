import Foundation
import Testing
@testable import TrackFlowCore

@Suite struct SchedulerTests {
    let cal = Fixtures.tokyo

    func task(_ id: Int64, _ title: String, _ stage: Stage, done: Bool = false) -> TaskItem {
        TaskItem(id: id, projectID: 1, title: title, stage: stage, done: done, source: .manual, createdAt: Fixtures.day("2026-10-01"))
    }

    @Test func feasiblePlanFillsUntilHundred() {
        let input = ScheduleInput(currentScore: 50, deadline: Fixtures.day("2026-10-31"), now: Fixtures.day("2026-10-12 09:00"),
                                  velocityPerActiveDay: 10, workWeekdays: Set(1...7), tasks: [])
        let plan = Scheduler.plan(input, calendar: cal)
        #expect(plan.requiredDays == 5)
        #expect(plan.blocks.count == 5)
        #expect(plan.feasible)
        #expect(plan.blocks.last!.targetScore == 100)
        #expect(cal.isDate(plan.blocks.first!.date, inSameDayAs: Fixtures.day("2026-10-12")))
        #expect(plan.blocks.allSatisfy { !$0.overDeadline })
    }

    @Test func respectsWorkWeekdays() {
        // 2026-10-12 is a Monday. Only Saturdays (7) and Sundays (1).
        let input = ScheduleInput(currentScore: 80, deadline: nil, now: Fixtures.day("2026-10-12 09:00"),
                                  velocityPerActiveDay: 10, workWeekdays: [1, 7], tasks: [])
        let plan = Scheduler.plan(input, calendar: cal)
        #expect(plan.blocks.count == 2)
        #expect(plan.blocks.allSatisfy { [1, 7].contains(cal.component(.weekday, from: $0.date)) })
        #expect(cal.isDate(plan.blocks[0].date, inSameDayAs: Fixtures.day("2026-10-17")))
    }

    @Test func infeasiblePlanProposesAdjustments() {
        // Needs 8 days, only weekends until 10/25 → 4 available days.
        let input = ScheduleInput(currentScore: 20, deadline: Fixtures.day("2026-10-25"), now: Fixtures.day("2026-10-12 09:00"),
                                  velocityPerActiveDay: 10, workWeekdays: [1, 7], tasks: [])
        let plan = Scheduler.plan(input, calendar: cal)
        #expect(!plan.feasible)
        #expect(plan.availableDays == 4)
        #expect(plan.blocks.filter(\.overDeadline).count == 4)
        let extend = plan.adjustments.compactMap { if case .extendDeadline(let d) = $0 { d } else { nil } }.first
        #expect(extend != nil)
        #expect(cal.isDate(extend!, inSameDayAs: plan.blocks.last!.date))
        let add = plan.adjustments.compactMap { if case .addWeekdays(let w) = $0 { w } else { nil } }.first
        #expect(add != nil)
        // With the added weekdays the plan must fit.
        let fixed = Scheduler.plan(ScheduleInput(currentScore: 20, deadline: input.deadline, now: input.now, velocityPerActiveDay: 10,
                                                 workWeekdays: input.workWeekdays.union(add!), tasks: []), calendar: cal)
        #expect(fixed.feasible)
        let pace = plan.adjustments.compactMap { if case .increasePace(let v) = $0 { v } else { nil } }.first
        #expect(pace == 20)
    }

    @Test func tasksGoToBlocksOfTheirStage() {
        let tasks = [task(1, "ボーカル配置", .arrange), task(2, "EQ調整", .mix), task(3, "リミッター", .master),
                     task(4, "済み", .mix, done: true), task(5, "ループ作り", .sketch)]
        let input = ScheduleInput(currentScore: 40, deadline: nil, now: Fixtures.day("2026-10-12 09:00"),
                                  velocityPerActiveDay: 15, workWeekdays: Set(1...7), tasks: tasks)
        let plan = Scheduler.plan(input, calendar: cal)
        let where_ = { (id: Int64) in plan.blocks.firstIndex { $0.taskIDs.contains(id) } }
        #expect(where_(4) == nil)
        #expect(where_(5) == 0)    // overdue earlier-stage task goes first
        #expect(plan.blocks[where_(1)!].stage == .arrange)
        #expect(plan.blocks[where_(2)!].stage == .mix)
        #expect(plan.blocks[where_(3)!].stage == .master)
    }

    @Test func doneProjectHasNoBlocks() {
        let plan = Scheduler.plan(ScheduleInput(currentScore: 100, deadline: nil, now: Fixtures.day("2026-10-12"),
                                                velocityPerActiveDay: 5, workWeekdays: Set(1...7), tasks: []), calendar: cal)
        #expect(plan.blocks.isEmpty)
        #expect(plan.feasible)
    }
}
