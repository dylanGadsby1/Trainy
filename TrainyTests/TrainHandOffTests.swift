import Foundation
import Testing
@testable import Trainy

/// A train saved from the timetable carries a Realtime Trains identity. Once Darwin lists
/// it, it is matched by its journey and takes on its Darwin identity (TrainSync.swift).
@Suite("Hand-off from Realtime Trains to Darwin")
struct TrainHandOffTests {

    // MARK: - Finding the train on Darwin's board

    @Test("Matches a board entry by its departure and arrival times, whoever runs it")
    func matchesByDepartureAndArrival() {
        let train = Fixtures.timetableTrain()
        #expect(train.isSameTrain(as: Fixtures.boardEntry(atoc: "GW")))
        #expect(train.isSameTrain(as: Fixtures.boardEntry(atoc: "XC")))
    }

    @Test("Never matches a train leaving at another minute")
    func rejectsAnotherDepartureMinute() {
        let train = Fixtures.timetableTrain()
        #expect(!train.isSameTrain(as: Fixtures.boardEntry(std: "10:01")))
        #expect(!train.isSameTrain(as: Fixtures.boardEntry(std: "09:59")))
    }

    @Test("Tells apart two trains leaving in the same minute by operator when arrivals differ")
    func sameMinuteDifferentTrain() {
        let train = Fixtures.timetableTrain(arrives: "11:30", atoc: "GW")
        #expect(!train.isSameTrain(as: Fixtures.boardEntry(atoc: "XC", arrival: "11:45")))
    }

    @Test("Falls back to the operator when the arrival time is not known")
    func matchesByOperatorWithoutArrival() {
        let train = Fixtures.timetableTrain(arrives: nil, atoc: "GW")
        #expect(train.isSameTrain(as: Fixtures.boardEntry(atoc: "GW")))
        #expect(!train.isSameTrain(as: Fixtures.boardEntry(atoc: "XC")))
    }

    // MARK: - Taking on the Darwin identity

    @Test("Takes the Darwin ID but keeps its journey key and Realtime Trains identity")
    func adoptsDarwinIdentity() {
        var train = Fixtures.timetableTrain(identity: "gb-nr:Y80917:2026-03-10")
        let journeyKey = train.journeyKey

        train.adoptDarwinIdentity(of: Fixtures.boardEntry(serviceID: "darwin-svc-1"))

        #expect(train.id == "darwin-svc-1")
        #expect(train.serviceID == "darwin-svc-1")
        #expect(train.scheduleMetadata?.identity == "darwin-svc-1")
        #expect(train.dataSource == .darwin)
        // Kept, so the train can be followed on Realtime Trains again once Darwin drops it
        #expect(train.rttIdentity == "gb-nr:Y80917:2026-03-10")
        // The server, alerts and the Live Activity know the train by this key
        #expect(train.journeyKey == journeyKey)
        #expect(train.journeyKey == "2026-03-10-10:00-PAD-BRI")
    }

    @Test("Starts reporting Darwin's live times, platform and delay")
    func appliesLiveData() {
        var train = Fixtures.timetableTrain()
        #expect(train.trainStatus == .scheduled)
        #expect(!train.hasConfirmedPlatform)

        train.adoptDarwinIdentity(of: Fixtures.boardEntry(etd: "10:07", platform: "4"))

        #expect(train.isAwaitingLiveData == false)
        #expect(train.platform == "4")
        #expect(train.hasConfirmedPlatform)
        #expect(train.realtimeDeparture == "10:07")
        #expect(train.delayMinutes == 7)
        #expect(train.trainStatus == .delayed)
        #expect(train.stops?.map(\.crs) == ["PAD", "RDG", "BRI"])
    }

    @Test("A cancellation on Darwin's board cancels the saved train")
    func appliesCancellation() {
        var train = Fixtures.timetableTrain()
        train.adoptDarwinIdentity(of: Fixtures.boardEntry(etd: "Cancelled", isCancelled: true))
        #expect(train.isCancelledService)
        #expect(train.trainStatus == .cancelled)
    }

    @Test("The same train from each feed is the same journey, with the same key")
    func sameJourneyAcrossFeeds() {
        let timetable = Fixtures.timetableTrain(day: "2026-03-10")
        let boardTime = Fixtures.ukDate("2026-03-10", "09:00")
        let live = DarwinServiceAdapter(from: Fixtures.boardEntry(), origin: "PAD", destination: "BRI", date: boardTime)

        #expect(live.isSameJourney(as: timetable))
        #expect(timetable.isSameJourney(as: live))
        #expect(live.journeyKey == timetable.journeyKey)
    }

    @Test("The same timetable slot on another day is another journey")
    func otherDayIsAnotherJourney() {
        let today = Fixtures.timetableTrain(day: "2026-03-10")
        let tomorrow = Fixtures.timetableTrain(day: "2026-03-11")
        #expect(!today.isSameJourney(as: tomorrow))
        #expect(today.journeyKey != tomorrow.journeyKey)
    }

    @Test("A board read just before midnight puts a train after midnight on the next day")
    func runDateAcrossMidnight() {
        let lateEvening = Fixtures.ukDate("2026-03-10", "23:50")
        let afterMidnight = DarwinServiceAdapter(from: Fixtures.boardEntry(std: "00:10", arrival: nil), origin: "PAD", destination: "BRI", date: lateEvening)
        let beforeMidnight = DarwinServiceAdapter(from: Fixtures.boardEntry(std: "23:55", arrival: nil), origin: "PAD", destination: "BRI", date: lateEvening)

        #expect(afterMidnight.scheduleMetadata?.departureDate == "2026-03-11")
        #expect(beforeMidnight.scheduleMetadata?.departureDate == "2026-03-10")
    }

    // MARK: - When Darwin can list the train

    @Test("Darwin's boards reach about four hours ahead and three hours back",
          arguments: [
            (minutes: 238, listed: true),
            (minutes: 239, listed: false),
            (minutes: 0, listed: true),
            (minutes: -180, listed: true),
            (minutes: -181, listed: false),
          ])
    func departureBoardReach(minutes: Int, listed: Bool) {
        let now = Fixtures.ukDate("2026-03-10", "12:00")
        let departure = now.addingTimeInterval(TimeInterval(minutes * 60))
        #expect(DarwinService.listsDeparture(at: departure, now: now) == listed)
    }
}
