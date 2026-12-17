import Foundation
import SwiftData
import Testing
@testable import Trainy

/// How many times each feed was asked
private final class FeedLog {
    var live = 0
    var identity = 0
    var timetable = 0
}

/// A TrainSync whose feeds answer from the test, never the network.
@MainActor
private func makeSync(
    live: DarwinServiceAdapter? = nil,
    identity: String? = nil,
    timetable: @escaping (DarwinServiceAdapter) -> DarwinServiceAdapter? = { _ in nil }
) -> (TrainSync, FeedLog) {
    let log = FeedLog()
    let feeds = TrainSync.Feeds(
        live: { _ in log.live += 1; return live },
        timetableIdentity: { _ in log.identity += 1; return identity },
        timetable: { train in log.timetable += 1; return timetable(train) }
    )
    return (TrainSync(feeds: feeds), log)
}

@Suite("Train sync: which feed a train is read from")
@MainActor
struct TrainSyncFeedTests {

    /// Six hours before the 10:00 leaves
    let early = Fixtures.ukDate("2026-03-10", "04:00")
    /// Half an hour after it left
    let running = Fixtures.ukDate("2026-03-10", "10:30")

    @Test("Darwin's live data wins whenever Darwin lists the train")
    func darwinFirst() async {
        let timetable = Fixtures.timetableTrain()
        var live = timetable
        live.adoptDarwinIdentity(of: Fixtures.boardEntry(serviceID: "darwin-svc-1"))
        let (sync, log) = makeSync(live: live)

        let result = await sync.refreshed(timetable, now: early)

        #expect(result?.id == "darwin-svc-1")
        #expect(result?.dataSource == .darwin)
        #expect(log.timetable == 0)
    }

    @Test("Reads Realtime Trains when Darwin does not list the train")
    func timetableFallback() async {
        let (sync, log) = makeSync { train in
            var read = train
            read.platform = "7"
            return read
        }

        let result = await sync.refreshed(Fixtures.timetableTrain(), now: early)

        #expect(log.live == 1)
        #expect(log.timetable == 1)
        #expect(result?.platform == "7")
        #expect(result?.dataSource == .rtt)
    }

    @Test("Hours ahead, Realtime Trains is read at most every half hour")
    func timetableEveryHalfHourAhead() async {
        let (sync, log) = makeSync { $0 }
        let train = Fixtures.timetableTrain()

        _ = await sync.refreshed(train, now: early)
        let soon = await sync.refreshed(train, now: early.addingTimeInterval(29 * 60))
        #expect(soon == nil)
        #expect(log.timetable == 1)
        // Darwin is still asked every time, so the hand-off is not held up
        #expect(log.live == 2)

        _ = await sync.refreshed(train, now: early.addingTimeInterval(31 * 60))
        #expect(log.timetable == 2)
    }

    @Test("Once the train has left, Realtime Trains is read every five minutes")
    func timetableEveryFiveMinutesRunning() async {
        let (sync, log) = makeSync { $0 }
        let train = Fixtures.timetableTrain()

        _ = await sync.refreshed(train, now: running)
        #expect(await sync.refreshed(train, now: running.addingTimeInterval(4 * 60)) == nil)
        #expect(log.timetable == 1)

        _ = await sync.refreshed(train, now: running.addingTimeInterval(6 * 60))
        #expect(log.timetable == 2)
    }

    @Test("A Darwin train that Darwin has dropped gets its Realtime Trains identity, looked up once")
    func identityLookedUpOnce() async {
        var dropped = Fixtures.timetableTrain()
        dropped.adoptDarwinIdentity(of: Fixtures.boardEntry(serviceID: "darwin-svc-1"))
        dropped.rttIdentity = nil
        // The timetable read fails both times
        let (sync, log) = makeSync(identity: "gb-nr:Y80917:2026-03-10")

        let first = await sync.refreshed(dropped, now: running)
        // Handed back even though the read failed, so it is not looked up again
        #expect(first?.rttIdentity == "gb-nr:Y80917:2026-03-10")
        #expect(first?.id == "darwin-svc-1")
        #expect(log.identity == 1)

        _ = await sync.refreshed(first!, now: running.addingTimeInterval(6 * 60))
        #expect(log.identity == 1)
        #expect(log.timetable == 2)
    }

    @Test("A failed timetable read still hands the train back unchanged")
    func failedReadReturnsTrain() async {
        let (sync, _) = makeSync()
        let train = Fixtures.timetableTrain()
        #expect(await sync.refreshed(train, now: early) == train)
    }
}

@Suite("Train sync: when a train is checked and when it moves to Rail History")
@MainActor
struct TrainSyncRuleTests {

    let day = "2026-03-10"

    // MARK: - Timetable interval

    @Test("Half an hour before departure, five minutes after")
    func timetableInterval() {
        let train = Fixtures.timetableTrain(day: day, departs: "10:00")
        #expect(TrainSync.timetableInterval(for: train, now: Fixtures.ukDate(day, "09:59")) == 30 * 60)
        #expect(TrainSync.timetableInterval(for: train, now: Fixtures.ukDate(day, "10:00")) == 5 * 60)
        #expect(TrainSync.timetableInterval(for: train, now: Fixtures.ukDate(day, "10:30")) == 5 * 60)
    }

    @Test("A train with no known departure date is checked every five minutes")
    func timetableIntervalWithoutDate() {
        var train = Fixtures.timetableTrain()
        train.scheduleMetadata = nil
        #expect(TrainSync.timetableInterval(for: train, now: Date()) == 5 * 60)
    }

    // MARK: - Following past trains

    @Test("Trains still to come are always refreshed")
    func refreshesUpcoming() throws {
        let container = try Fixtures.container()
        let train = Fixtures.timetableTrain()
        let saved = try Fixtures.saved(train, in: container)
        #expect(TrainSync.needsRefresh(saved, train))
    }

    @Test("A past train is followed for three hours, until it is seen arriving")
    func followsPastTrainUntilArrival() throws {
        let container = try Fixtures.container()
        var train = Fixtures.ranTrain(day: day, late: 10)
        train.hasArrived = false
        let saved = try Fixtures.saved(train, isPast: true, in: container)
        let movedAt = Fixtures.ukDate(day, "11:10")
        saved.movedToPastAt = movedAt

        #expect(TrainSync.needsRefresh(saved, train, now: movedAt.addingTimeInterval(2 * 3600)))
        #expect(!TrainSync.needsRefresh(saved, train, now: movedAt.addingTimeInterval(3 * 3600 + 60)))

        train.hasArrived = true
        #expect(!TrainSync.needsRefresh(saved, train, now: movedAt.addingTimeInterval(60)))
    }

    @Test("A past cancelled train, or one with no finish time, is not followed")
    func ignoresFinishedPastTrains() throws {
        let container = try Fixtures.container()
        let cancelled = Fixtures.ranTrain(day: day, cancelled: true)
        let saved = try Fixtures.saved(cancelled, isPast: true, in: container)
        saved.movedToPastAt = Fixtures.ukDate(day, "10:00")
        #expect(!TrainSync.needsRefresh(saved, cancelled, now: Fixtures.ukDate(day, "10:05")))

        var running = Fixtures.ranTrain(day: day)
        running.hasArrived = false
        let noFinish = try Fixtures.saved(running, isPast: true, in: container)
        #expect(!TrainSync.needsRefresh(noFinish, running, now: Fixtures.ukDate(day, "11:05")))
    }

    // MARK: - Moving to Rail History

    @Test("A cancelled train stays in My Trains until it would have left")
    func cancelledStaysUntilDeparture() {
        let train = Fixtures.ranTrain(day: day, departs: "10:00", cancelled: true)
        let before = Fixtures.ukDate(day, "09:59")
        let after = Fixtures.ukDate(day, "10:00")
        #expect(TrainSync.finishedAt(train, addedAt: before, now: before) == nil)
        #expect(TrainSync.finishedAt(train, addedAt: before, now: after) == after)
    }

    @Test("A train moves to Rail History at its real arrival, delay included")
    func finishesAtExpectedArrival() {
        let train = Fixtures.ranTrain(day: day, departs: "10:00", arrives: "11:00", late: 20)
        let added = Fixtures.ukDate(day, "08:00")
        #expect(TrainSync.finishedAt(train, addedAt: added, now: Fixtures.ukDate(day, "11:19")) == nil)
        #expect(TrainSync.finishedAt(train, addedAt: added, now: Fixtures.ukDate(day, "11:30")) == Fixtures.ukDate(day, "11:20"))
    }

    @Test("With no arrival time known, a train moves four hours after it was due to leave")
    func finishesFourHoursAfterDeparture() {
        let train = Fixtures.timetableTrain(day: day, departs: "10:00", arrives: nil)
        let added = Fixtures.ukDate(day, "08:00")
        #expect(TrainSync.finishedAt(train, addedAt: added, now: Fixtures.ukDate(day, "13:59")) == nil)
        let later = Fixtures.ukDate(day, "14:01")
        #expect(TrainSync.finishedAt(train, addedAt: added, now: later) == later)
    }
}
