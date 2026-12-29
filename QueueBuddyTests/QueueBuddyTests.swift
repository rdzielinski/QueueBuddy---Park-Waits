//
//  QueueBuddyTests.swift
//  QueueBuddyTests
//
//  Created by Robby Dzielinski on 7/13/25.
//

import Foundation
import Testing
@testable import QueueBuddy___Park_Waits

struct QueueBuddyTests {

    @Test func overlayNamesResolveToTheirRide() {
        // Renamed for the season: no name match, so the entity UUID decides.
        let land = StaticData.themeparksWikiUuid(for: 156)
        #expect(land != nil)
        #expect(StaticData.internalAttractionId(forName: "Living with the Land – Glimmering Greenhouses", tpwUuid: land) == 156)
        #expect(StaticData.internalAttractionId(forName: "Jingle Cruise", tpwUuid: StaticData.themeparksWikiUuid(for: 134)) == 134)
        // Accents don't break a name match.
        #expect(StaticData.internalAttractionId(forName: "Palais du Cinéma") == 13779)
        // A ride and its single-rider lane share a UUID: the ride wins.
        #expect(StaticData.internalAttractionId(forName: "Renamed Test Track", tpwUuid: StaticData.themeparksWikiUuid(for: 10900)) == 160)
        // Unknown name and UUID stays unmatched.
        #expect(StaticData.internalAttractionId(forName: "Nope", tpwUuid: "00000000-0000-0000-0000-000000000000") == nil)
    }

    @Test func attractionWaitDisplayHandlesClosedWalkOnAndUnknown() {
        let closed = Attraction(
            id: 1,
            name: "Closed Ride",
            wait_time: 10,
            status: "CLOSED",
            is_open: false
        )
        #expect(closed.waitTimeDisplay == "Closed")
        #expect(closed.comparableWaitTime == Int.max)

        let walkOn = Attraction(
            id: 2,
            name: "Walk On",
            wait_time: 0,
            status: "OPERATING",
            is_open: true
        )
        #expect(walkOn.waitTimeDisplay == "Walk-on")
        #expect(walkOn.comparableWaitTime == 0)

        let unknown = Attraction(
            id: 3,
            name: "Unknown",
            wait_time: nil,
            status: "OPERATING",
            is_open: true
        )
        #expect(unknown.waitTimeDisplay == "N/A")
        #expect(unknown.comparableWaitTime == Int.max - 1)
    }

    @Test func routeDecisionDecodesExpectedSnakeCasePayload() throws {
        let json = """
        {
          "reroute_triggered": true,
          "next_destination": {
            "attraction_id": "123",
            "attraction_name": "Space Mountain",
            "action_type": "Ride",
            "expected_wait_minutes": 15
          },
          "lock_screen_message": "Space Mountain is your best next move."
        }
        """

        let decision = try JSONDecoder().decode(RouteDecision.self, from: Data(json.utf8))
        #expect(decision.rerouteTriggered)
        #expect(decision.nextDestination.attractionName == "Space Mountain")
        #expect(decision.nextDestination.actionType == .ride)
        #expect(decision.id == "123|Space Mountain is your best next move.")
    }

    // MARK: - Wait history

    private func historyPoint(_ minute: Int, _ wait: Int?, low: Int? = nil, high: Int? = nil) -> WaitHistoryPoint {
        WaitHistoryPoint(at: Date(timeIntervalSince1970: TimeInterval(minute * 60)),
                         minutes: wait, low: low, high: high)
    }

    @Test func historySeriesSplitsOnClosuresAndDowntime() {
        // 10-minute samples: two running, a down stretch, one running,
        // an overnight gap, then two more.
        let series = WaitHistorySeries(
            points: [
                historyPoint(0, 30), historyPoint(10, 35),
                historyPoint(20, nil), historyPoint(30, nil),
                historyPoint(40, 20),
                historyPoint(600, 15), historyPoint(610, 25),
            ],
            bucket: 600, range: .day
        )
        #expect(series.segments.map(\.count) == [2, 1, 2])
        #expect(series.downSpans.count == 1)
        #expect(series.downSpans.first?.lowerBound == Date(timeIntervalSince1970: 20 * 60))
        #expect(series.downSpans.first?.upperBound == Date(timeIntervalSince1970: 40 * 60))
        #expect(series.lowest == 15)
        #expect(series.highest == 35)
        #expect(series.average == 25)
    }

    @Test func historySeriesUsesHourlyLowAndHighForExtremes() {
        let series = WaitHistorySeries(
            points: [historyPoint(0, 40, low: 25, high: 60), historyPoint(60, 50, low: 45, high: 55)],
            bucket: 3600, range: .week
        )
        #expect(series.lowest == 25)
        #expect(series.highest == 60)
        #expect(series.average == 45)
        #expect(WaitHistoryChart.valueText(for: series.points[0]) == "AVG 40 MIN · 25–60")
        #expect(WaitHistoryChart.valueText(for: historyPoint(0, nil)) == "DOWN")
        #expect(WaitHistoryChart.valueText(for: historyPoint(0, 30)) == "30 MIN")
    }

    @Test func historyScrubFindsThePointOrReportsAGap() {
        let series = WaitHistorySeries(
            points: [historyPoint(0, 30), historyPoint(10, 35), historyPoint(600, 15)],
            bucket: 600, range: .day
        )
        let at = { (minute: Int) in Date(timeIntervalSince1970: TimeInterval(minute * 60)) }
        #expect(series.point(nearest: at(12))?.minutes == 35)
        #expect(series.point(nearest: at(300)) == nil)   // closed overnight
        #expect(series.point(nearest: at(598))?.minutes == 15)
    }

    @Test func localSamplesOnlyExtendTheServerSeries() {
        let at = { (minute: Int) in Date(timeIntervalSince1970: TimeInterval(minute * 60)) }
        let server = WaitHistorySeries(
            points: [historyPoint(0, 30), historyPoint(10, 35)], bucket: 600, range: .day
        )
        let local = [
            WaitHistoryStore.Sample(at: at(5), minutes: 99),    // older than the server's last point
            WaitHistoryStore.Sample(at: at(12), minutes: 99),   // inside the last server bucket
            WaitHistoryStore.Sample(at: at(21), minutes: 40),
        ]
        let merged = WaitHistoryStore.merging(server, local: local)
        #expect(merged.points.map(\.minutes) == [30, 35, 40])

        // With nothing from the server, the on-device samples are the series.
        let offline = WaitHistoryStore.merging(.empty(.day), local: local)
        #expect(offline.points.count == 3)
    }

    @Test func historyURLIsStableAndPrefersTheEntityId() throws {
        let base = try #require(URL(string: "https://example.test"))
        let byId = WaitHistoryClient.historyURL(base: base, entityId: "abc-123",
                                                attractionName: "Space Mountain", range: .week)
        #expect(byId?.absoluteString == "https://example.test/history?id=abc-123&range=week")
        let byName = WaitHistoryClient.historyURL(base: base, entityId: nil,
                                                  attractionName: "Space Mountain", range: .day)
        #expect(byName?.absoluteString == "https://example.test/history?name=Space%20Mountain&range=day")
    }

    @Test func historyResponseDecodesBothWorkerVersions() throws {
        let current = """
        {"ok":true,"id":"e","range":"week","bucket":3600,
         "samples":[{"at":100,"wait":45,"lo":30,"hi":60,"status":"OPERATING"},
                    {"at":3700,"wait":null,"status":"DOWN"}]}
        """
        let decoded = try JSONDecoder().decode(WaitHistoryClient.Response.self, from: Data(current.utf8))
        #expect(decoded.bucket == 3600)
        let points = decoded.samples.map(WaitHistoryPoint.init(sample:))
        #expect(points[0].low == 30)
        #expect(points[1].isDown)

        let legacy = """
        {"ok":true,"samples":[{"at":100,"wait":45,"status":"OPERATING"}]}
        """
        let old = try JSONDecoder().decode(WaitHistoryClient.Response.self, from: Data(legacy.utf8))
        #expect(old.bucket == nil)
        #expect(old.samples.first?.wait == 45)
    }

    @Test func parkOrderAppliesSavedOrderAndKeepsNewParksLast() {
        let groups = [
            ResortGroup(name: "Universal Orlando", parks: [Park(id: 64, name: "Islands"), Park(id: 65, name: "Studios"), Park(id: 334, name: "Epic")]),
            ResortGroup(name: "Walt Disney World", parks: [Park(id: 8, name: "AK"), Park(id: 7, name: "HS"), Park(id: 5, name: "EPCOT"), Park(id: 6, name: "MK")]),
        ]
        // 334 and the Universal resort were never saved: they keep their
        // relative place after everything the saved order names.
        let sorted = ParkOrder.sorted(groups, resortOrder: ["Walt Disney World"], parkOrder: [6, 5, 65])
        #expect(sorted.map(\.name) == ["Walt Disney World", "Universal Orlando"])
        #expect(sorted[0].parks.map(\.id) == [6, 5, 8, 7])
        #expect(sorted[1].parks.map(\.id) == [65, 64, 334])
        #expect(ParkOrder.sorted(groups, resortOrder: [], parkOrder: []).flatMap(\.parks).map(\.id) == [64, 65, 334, 8, 7, 5, 6])
    }

    @Test func parkOrderRoundTripsThroughDefaults() throws {
        let defaults = try #require(UserDefaults(suiteName: "qb.tests.parkOrder"))
        defaults.removePersistentDomain(forName: "qb.tests.parkOrder")
        let groups = [
            ResortGroup(name: "A", parks: [Park(id: 1, name: "one"), Park(id: 2, name: "two")]),
            ResortGroup(name: "B", parks: [Park(id: 3, name: "three")]),
        ]
        ParkOrder.save([groups[1], ResortGroup(name: "A", parks: groups[0].parks.reversed())], defaults: defaults)
        let restored = ParkOrder.apply(to: groups, defaults: defaults)
        #expect(restored.map(\.name) == ["B", "A"])
        #expect(restored[1].parks.map(\.id) == [2, 1])
        ParkOrder.reset(defaults: defaults)
        #expect(ParkOrder.apply(to: groups, defaults: defaults).map(\.name) == ["A", "B"])
    }

    @MainActor @Test func waitsGoStaleAfterAFewMinutesAway() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(WaitTimeViewModel.isStale(lastRefresh: nil, now: now))
        #expect(!WaitTimeViewModel.isStale(lastRefresh: now.addingTimeInterval(-60), now: now))
        #expect(WaitTimeViewModel.isStale(lastRefresh: now.addingTimeInterval(-4 * 60), now: now))
        #expect(WaitTimeViewModel.backgroundRefreshDelay(hasAlerts: true) < WaitTimeViewModel.backgroundRefreshDelay(hasAlerts: false))
    }

    @Test func alertPayloadCarriesOnlyRidesTheWorkerCanFollow() {
        let prefs = [
            NotificationPreference(id: 138, attractionName: "Space Mountain", thresholdMinutes: 30),
            NotificationPreference(id: 999, attractionName: "Unmapped Ride", thresholdMinutes: 15),
        ]
        let lookup: (Int) -> (entityId: String, parkUUID: String)? = { $0 == 138 ? ("entity-138", "park-mk") : nil }
        let built = AlertPushBackend.payload(
            deviceToken: "abc", preferences: prefs, notificationsEnabled: true,
            quietHours: (start: 1320, end: 480), timeZone: TimeZone(identifier: "America/Chicago")!, lookup: lookup
        )
        #expect(built.handledIds == [138])
        #expect(built.payload.alerts == [.init(entityId: "entity-138", parkUUID: "park-mk", name: "Space Mountain", threshold: 30)])
        #expect(built.payload.timeZone == "America/Chicago")
        #expect(built.payload.quietStart == 1320 && built.payload.quietEnd == 480)

        // Notifications off: an empty list, which removes the phone.
        let off = AlertPushBackend.payload(
            deviceToken: "abc", preferences: prefs, notificationsEnabled: false, quietHours: nil, lookup: lookup
        )
        #expect(off.payload.alerts.isEmpty && off.handledIds.isEmpty && off.payload.quietStart == nil)
    }

    @Test func alertedRidesResolveToWorkerIds() {
        // Space Mountain: the worker needs both ids to follow it.
        let detail = StaticData.getAttractionDetails()[138]
        #expect(detail?.tpwUuid == "b2260923-9315-40fd-9c6b-44dd811dbe64")
        #expect(detail.flatMap { StaticData.parkUUIDByInternalId[$0.parkId] } == "75ea578a-adc8-4116-a54d-dccb60765ef9")
    }
}
