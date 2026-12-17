import Foundation
import SwiftData
import Testing
@testable import Trainy

@Suite("Delay Repay: who pays out from how late")
struct DelayRepayThresholdTests {

    @Test("These operators pay from 30 minutes late",
          arguments: ["GR", "XC", "SR", "HB", "GC", "CS", "ME", "LO", "XR"])
    func thirtyMinuteSchemes(code: String) throws {
        let brand = try #require(OperatorBrand.from(code: code))
        #expect(brand.delayRepayThreshold == 30)
    }

    @Test("The rest pay from 15 minutes late",
          arguments: ["VT", "GW", "SE", "TL", "GN", "LE", "NT", "SN", "SW", "TP", "CC", "EM", "AW"])
    func fifteenMinuteSchemes(code: String) throws {
        let brand = try #require(OperatorBrand.from(code: code))
        #expect(brand.delayRepayThreshold == 15)
    }

    @Test("Operator codes are matched whatever their case")
    func caseInsensitiveCodes() {
        #expect(OperatorBrand.from(code: "gr")?.code == "GR")
        #expect(OperatorBrand.from(code: nil).isNone)
        #expect(OperatorBrand.from(code: "ZZ").isNone)
    }

    @Test("Every operator's claim page is a web address that opens")
    func claimPagesAreURLs() {
        for brand in OperatorBrand.all.values {
            guard let page = brand.delayRepayURL else { continue }
            #expect(URL(string: page)?.scheme == "https", "\(brand.code): \(page)")
        }
    }
}

@Suite("Delay Repay: claims for a train")
@MainActor
struct DelayRepayTrainTests {

    /// Yesterday in the UK: well inside the 28 days a claim can be made in
    let yesterday = Fixtures.ukDay(-1)

    @Test("A train is claimable from its operator's threshold, not a minute before",
          arguments: [
            (atoc: "VT", late: 14, eligible: false),
            (atoc: "VT", late: 15, eligible: true),
            (atoc: "GR", late: 29, eligible: false),
            (atoc: "GR", late: 30, eligible: true),
            (atoc: "NT", late: 0, eligible: false),
          ])
    func threshold(atoc: String, late: Int, eligible: Bool) throws {
        let container = try Fixtures.container()
        let saved = try Fixtures.saved(Fixtures.ranTrain(day: yesterday, late: late, atoc: atoc), isPast: true, in: container)

        #expect(!saved.delayRepay.isNone == eligible)
        if eligible {
            #expect(saved.delayRepay?.delayMinutes == late)
            #expect(saved.delayRepay?.brand.code == atoc)
        }
    }

    @Test("A cancelled train is claimable however late it was")
    func cancelledIsClaimable() throws {
        let container = try Fixtures.container()
        let saved = try Fixtures.saved(Fixtures.ranTrain(day: yesterday, cancelled: true, atoc: "GR"), isPast: true, in: container)

        let claim = try #require(saved.delayRepay)
        #expect(claim.isCancelled)
        #expect(claim.isJourney == false)
    }

    @Test("No claim while the train is still in My Trains")
    func notPastNoClaim() throws {
        let container = try Fixtures.container()
        let saved = try Fixtures.saved(Fixtures.ranTrain(day: yesterday, late: 60), isPast: false, in: container)
        #expect(saved.delayRepay.isNone)
    }

    @Test("No claim for an operator the app has no Delay Repay page for")
    func unknownOperatorNoClaim() throws {
        let container = try Fixtures.container()
        let saved = try Fixtures.saved(Fixtures.ranTrain(day: yesterday, late: 60, atoc: "ZZ"), isPast: true, in: container)
        #expect(saved.delayRepay.isNone)
    }

    @Test("The claim window closes 28 days after the train was due to leave")
    func deadline() throws {
        let container = try Fixtures.container()
        let train = Fixtures.ranTrain(day: yesterday, departs: "10:00", late: 45)
        let saved = try Fixtures.saved(train, isPast: true, in: container)

        let claim = try #require(saved.delayRepay)
        let departure = try #require(train.scheduledDepartureDate)
        #expect(claim.deadline == Calendar.current.date(byAdding: .day, value: 28, to: departure))
        #expect(claim.isOpen)
        #expect(claim.url.absoluteString == OperatorBrand.from(code: "GR")?.delayRepayURL)
    }

    @Test("A claim marked as made is no longer open")
    func claimedIsClosed() throws {
        let container = try Fixtures.container()
        let saved = try Fixtures.saved(Fixtures.ranTrain(day: yesterday, late: 45), isPast: true, in: container)
        let claimed = Date()
        saved.delayRepayClaimedAt = claimed

        let claim = try #require(saved.delayRepay)
        #expect(claim.claimedAt == claimed)
        #expect(!claim.isOpen)
    }

    @Test("A journey more than 28 days ago still shows its claim, but closed")
    func expiredIsClosed() throws {
        let container = try Fixtures.container()
        let saved = try Fixtures.saved(Fixtures.ranTrain(day: Fixtures.ukDay(-40), late: 45), isPast: true, in: container)

        let claim = try #require(saved.delayRepay)
        #expect(!claim.isOpen)
        #expect(claim.daysLeft == 0)
    }

    @Test("Days left to claim, in words",
          arguments: [
            (hours: 6, text: "Last day to claim"),
            (hours: 30, text: "1 day left"),
            (hours: 246, text: "10 days left"),
          ])
    func daysLeftText(hours: Int, text: String) throws {
        let brand = try #require(OperatorBrand.from(code: "GR"))
        let claim = DelayRepayClaim(
            brand: brand,
            url: URL(string: "https://example.com")!,
            delayMinutes: 30,
            isCancelled: false,
            deadline: Date().addingTimeInterval(TimeInterval(hours * 3600)),
            claimedAt: nil
        )
        #expect(claim.daysLeftText == text)
    }
}

@Suite("Delay Repay: claims for a journey with a change")
@MainActor
struct DelayRepayJourneyTests {

    let yesterday = Fixtures.ukDay(-1)

    /// Paddington to Reading on GWR, then Reading to Birmingham on CrossCountry
    private func makeJourney(
        in container: ModelContainer,
        firstLate: Int = 0,
        secondLate: Int = 0,
        plannedArrival: String? = nil,
        disruptedBy: String? = nil,
        secondIsPast: Bool = true
    ) throws -> SavedJourney {
        let first = Fixtures.ranTrain(day: yesterday, departs: "10:00", arrives: "10:30", late: firstLate,
                                      origin: "PAD", destination: "RDG", atoc: "GW")
        let second = Fixtures.ranTrain(day: yesterday, departs: "10:45", arrives: "12:00", late: secondLate,
                                       origin: "RDG", destination: "BHM", atoc: "XC")
        let legs = [
            try Fixtures.saved(first, isPast: true, in: container),
            try Fixtures.saved(second, isPast: secondIsPast, in: container),
        ]
        for (index, leg) in legs.enumerated() {
            leg.journeyID = "journey-1"
            leg.legIndex = index
            leg.journeyPlannedArrival = plannedArrival.map { Fixtures.ukDate(yesterday, $0) }
            leg.journeyDisruptedBy = disruptedBy
        }
        return SavedJourney(id: "journey-1", legs: legs)
    }

    @Test("Claimed from the operator whose train was late first, by how late the journey ended")
    func claimFromFirstLateOperator() throws {
        let container = try Fixtures.container()
        let journey = try makeJourney(in: container, firstLate: 10, secondLate: 20)

        let (train, claim) = try #require(journey.delayRepay)
        #expect(claim.brand.code == "GW")
        #expect(claim.delayMinutes == 20)
        #expect(claim.isJourney)
        // Recorded against the first train, so "claimed" is kept in one place
        #expect(train === journey.legs.first)
    }

    @Test("Lateness counts from when the journey was first planned to end")
    func lateAgainstOriginalPlan() throws {
        let container = try Fixtures.container()
        // A missed change meant a later train: it was on time, but the journey ended 30 minutes late
        let journey = try makeJourney(in: container, firstLate: 10, plannedArrival: "11:30")

        #expect(journey.minutesLate == 30)
        #expect(journey.delayRepay?.claim.delayMinutes == 30)
    }

    @Test("A re-planned journey is claimed from the operator that disrupted it, at its threshold")
    func claimFromDisruptingOperator() throws {
        let container = try Fixtures.container()
        // LNER pays from 30 minutes: 20 is not enough
        let short = try makeJourney(in: container, secondLate: 20, disruptedBy: "GR")
        #expect(short.delayRepay.isNone)

        let long = try makeJourney(in: container, plannedArrival: "11:30", disruptedBy: "GR")
        #expect(long.delayRepay?.claim.brand.code == "GR")
    }

    @Test("No claim until every train of the journey has run")
    func waitsForEveryLeg() throws {
        let container = try Fixtures.container()
        let journey = try makeJourney(in: container, firstLate: 40, secondLate: 40, secondIsPast: false)
        #expect(journey.delayRepay.isNone)
    }

    @Test("No claim for a journey that ran to time")
    func onTimeNoClaim() throws {
        let container = try Fixtures.container()
        let journey = try makeJourney(in: container)
        #expect(journey.minutesLate == 0)
        #expect(journey.delayRepay.isNone)
    }

    @Test("A single train left alone is claimed as a train, not a journey")
    func singleTrainIsNotAJourney() throws {
        let container = try Fixtures.container()
        let saved = try Fixtures.saved(Fixtures.ranTrain(day: yesterday, late: 45), isPast: true, in: container)
        #expect(SavedJourney(id: "solo", legs: [saved]).delayRepay.isNone)
        #expect(!saved.delayRepay.isNone)
    }
}
