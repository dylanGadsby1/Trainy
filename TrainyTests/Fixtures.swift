import Foundation
import SwiftData
@testable import Trainy

/// Trains and board entries built from the same JSON the feeds send, so the tests go
/// through the app's own decoding and need no network.
enum Fixtures {

    // MARK: - UK dates

    static let ukCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }()

    /// "yyyy-MM-dd" for the UK day `days` from today
    static func ukDay(_ days: Int, from reference: Date = Date()) -> String {
        let day = ukCalendar.date(byAdding: .day, value: days, to: reference)!
        let parts = ukCalendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    /// A UK wall-clock time on a "yyyy-MM-dd" day
    static func ukDate(_ day: String, _ clock: String) -> Date {
        let d = day.split(separator: "-").map { Int($0)! }
        let t = clock.split(separator: ":").map { Int($0)! }
        return ukCalendar.date(from: DateComponents(year: d[0], month: d[1], day: d[2], hour: t[0], minute: t[1]))!
    }

    // MARK: - Trains

    /// A train as saved from the timetable (Realtime Trains), before Darwin lists it.
    static func timetableTrain(
        identity: String = "gb-nr:Y80917:2026-03-10",
        day: String = "2026-03-10",
        departs: String = "10:00",
        arrives: String? = "11:30",
        origin: String = "PAD",
        destination: String = "BRI",
        atoc: String = "GW"
    ) -> DarwinServiceAdapter {
        var json: [String: Any] = [
            "id": identity,
            "serviceID": identity,
            "userSearchOriginCRS": origin,
            "userSearchDestinationCRS": destination,
            "originCRS": origin,
            "originName": "Origin",
            "destinationCRS": destination,
            "destinationName": "Destination",
            "scheduledDeparture": departs,
            "realtimeDeparture": departs,
            "platform": "TBC",
            "isPlatformConfirmed": false,
            "atocCode": atoc,
            "atocName": atoc,
            "delayMinutes": 0,
            "isCancelledService": false,
            "dataSource": "rtt",
            "rttIdentity": identity,
            "isAwaitingLiveData": true,
            "scheduleMetadata": ["identity": identity, "departureDate": day],
        ]
        if let arrives {
            json["userSearchDestinationScheduledArrivalTime"] = arrives
            json["userSearchDestinationArrivalTime"] = arrives
        }
        return decode(DarwinServiceAdapter.self, json)
    }

    /// A train that has run: `late` minutes late at the destination, or cancelled.
    static func ranTrain(
        day: String,
        departs: String = "10:00",
        arrives: String = "11:00",
        late: Int = 0,
        cancelled: Bool = false,
        origin: String = "KGX",
        destination: String = "YRK",
        atoc: String = "GR"
    ) -> DarwinServiceAdapter {
        var train = timetableTrain(
            identity: "darwin-\(origin)-\(departs)",
            day: day, departs: departs, arrives: arrives,
            origin: origin, destination: destination, atoc: atoc
        )
        train.dataSource = .darwin
        train.isAwaitingLiveData = false
        train.userSearchDestinationArrivalTime = clock(arrives, plus: late)
        train.delayMinutes = late
        train.isCancelledService = cancelled
        train.hasArrived = !cancelled
        return train
    }

    /// "HH:mm" moved on by `minutes`
    static func clock(_ clock: String, plus minutes: Int) -> String {
        let total = (DarwinTime.minutes(clock)! + minutes) % 1440
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    // MARK: - Darwin board entries

    /// One entry of a Darwin departure board, filtered to `destination`.
    static func boardEntry(
        serviceID: String = "darwin-svc-1",
        std: String = "10:00",
        etd: String = "On time",
        platform: String? = "4",
        atoc: String = "GW",
        destination: String = "BRI",
        arrival: String? = "11:30",
        arrivalEstimate: String = "On time",
        isCancelled: Bool = false
    ) -> DarwinServiceModel {
        var json: [String: Any] = [
            "serviceID": serviceID,
            "std": std,
            "etd": etd,
            "operator": atoc,
            "operatorCode": atoc,
            "isCancelled": isCancelled,
            "origin": [["locationName": "London Paddington", "crs": "PAD"]],
            "destination": [["locationName": "Bristol Temple Meads", "crs": destination]],
        ]
        if let platform { json["platform"] = platform }
        if let arrival {
            json["subsequentCallingPoints"] = [[
                "callingPoint": [
                    ["locationName": "Reading", "crs": "RDG", "st": Fixtures.clock(std, plus: 25), "et": "On time"],
                    ["locationName": "Bristol Temple Meads", "crs": destination, "st": arrival, "et": arrivalEstimate],
                ]
            ]]
        }
        return decode(DarwinServiceModel.self, json)
    }

    // MARK: - Saved trains

    /// An in-memory store that never touches iCloud. Keep it for as long as its trains are used.
    static func container() throws -> ModelContainer {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: SavedTrain.self, SavedRoute.self, configurations: configuration)
    }

    @MainActor
    static func saved(
        _ train: DarwinServiceAdapter,
        isPast: Bool = false,
        in container: ModelContainer
    ) throws -> SavedTrain {
        let saved = SavedTrain(id: train.id, isPast: isPast, serviceData: try JSONEncoder().encode(train))
        container.mainContext.insert(saved)
        return saved
    }

    // MARK: -

    private static func decode<T: Decodable>(_ type: T.Type, _ json: [String: Any]) -> T {
        let data = try! JSONSerialization.data(withJSONObject: json)
        return try! JSONDecoder().decode(type, from: data)
    }
}

extension Optional {
    /// For expectations on optionals whose values cannot be compared, such as a claim
    var isNone: Bool {
        if case .none = self { return true }
        return false
    }
}
