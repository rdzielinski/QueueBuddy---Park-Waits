//
//  QueueBuddyTests.swift
//  QueueBuddyTests
//
//  Created by Robby Dzielinski on 7/13/25.
//

import Foundation
import Testing
import UIKit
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

    // MARK: - Icons

    @Test func everyListedRideIconIsInTheBundle() {
        let missing = AttractionGlyph.pngAttractionIds.sorted().filter { UIImage(named: "Attraction_\($0)") == nil }
        #expect(missing.isEmpty, "no image for ride ids \(missing)")
        for parkId in [5, 6, 7, 8, 64, 65, 334] {
            let name = ParkGlyph.assetName(for: parkId)
            #expect(name != nil && UIImage(named: name ?? "") != nil, "no park icon for park \(parkId)")
        }
    }

    // MARK: - Personal bests

    @Test func personalBestIsTheLowestLoggedWait() {
        let day: TimeInterval = 86_400
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let entries = [
            RideLogEntry(attractionId: 138, attractionName: "Space Mountain", waitMinutes: 40, date: t0),
            RideLogEntry(attractionId: 138, attractionName: "Space Mountain", waitMinutes: 20, date: t0.addingTimeInterval(day)),
            RideLogEntry(attractionId: 138, attractionName: "Space Mountain", waitMinutes: 20, date: t0.addingTimeInterval(2 * day)),
            RideLogEntry(attractionId: 138, attractionName: "Space Mountain", waitMinutes: 55, date: t0.addingTimeInterval(3 * day)),
            RideLogEntry(attractionId: 129, attractionName: "Seven Dwarfs Mine Train", waitMinutes: 70, date: t0),
        ]
        // Order in the log must not matter.
        let bests = RideLogStore.personalBests(from: entries.reversed())
        #expect(bests[138]?.waitMinutes == 20)
        // A later tie keeps the day the best was first set.
        #expect(bests[138]?.date == t0.addingTimeInterval(day))
        #expect(bests[138]?.rideCount == 4)
        #expect(bests[138]?.lastRide == t0.addingTimeInterval(3 * day))
        #expect(bests[129]?.waitMinutes == 70 && bests[129]?.rideCount == 1)
        #expect(bests[999] == nil)
    }

    @Test func aWaitOnlyBeatsTheBestWhenItIsLower() {
        #expect(RideLogStore.standing(currentWait: 15, isOpen: true, best: 20) == .beats(by: 5))
        #expect(RideLogStore.standing(currentWait: 20, isOpen: true, best: 20) == .matches)
        #expect(RideLogStore.standing(currentWait: 25, isOpen: true, best: 20) == nil)
        // Closed, no posted wait, or nothing logged yet: nothing to say.
        #expect(RideLogStore.standing(currentWait: 5, isOpen: false, best: 20) == nil)
        #expect(RideLogStore.standing(currentWait: nil, isOpen: true, best: 20) == nil)
        #expect(RideLogStore.standing(currentWait: 5, isOpen: true, best: nil) == nil)
        // Alerts fire at "threshold or less", so beating 20 means 19 or less.
        #expect(RideLogStore.alertThreshold(forBest: 20) == 19)
        #expect(RideLogStore.alertThreshold(forBest: 0) == nil)
    }

    @MainActor @Test func rideLogSavesAndReportsNewBests() throws {
        let suite = "qb.tests.rideLog.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = RideLogStore(defaults: defaults)
        let first = store.log(attractionId: 138, attractionName: "Space Mountain", waitMinutes: 30)
        #expect(first.isFirstRide && !first.isNewBest)
        let slower = store.log(attractionId: 138, attractionName: "Space Mountain", waitMinutes: 45)
        #expect(!slower.isFirstRide && !slower.isNewBest && slower.previousBest == 30)
        let faster = store.log(attractionId: 138, attractionName: "Space Mountain", waitMinutes: 10)
        #expect(faster.isNewBest && faster.previousBest == 30)
        #expect(store.best(for: 138)?.waitMinutes == 10)

        // A second store on the same defaults reads the same log back.
        let reloaded = RideLogStore(defaults: defaults)
        #expect(reloaded.entries.count == 3)
        #expect(reloaded.best(for: 138)?.waitMinutes == 10)

        // Correcting or deleting a ride moves the best with it.
        reloaded.update(id: faster.entry.id, waitMinutes: 35)
        #expect(reloaded.best(for: 138)?.waitMinutes == 30)
        reloaded.remove(id: first.entry.id)
        #expect(reloaded.best(for: 138)?.waitMinutes == 35)
        reloaded.removeAll()
        #expect(reloaded.best(for: 138) == nil)
        #expect(RideLogStore(defaults: defaults).entries.isEmpty)
    }

    @Test @MainActor func oldTimedWaitsCarryOverOnce() throws {
        let suite = "qb.tests.rideLog.oldTimes"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        // What the old ride timer left behind: seconds per ride, no dates.
        // 2.3 s is a mis-tap and 25,701 s is a timer left running.
        let old: [Int: [TimeInterval]] = [
            8721: [1800.00005, 2334.95],
            5992: [370.9, 2.3],
            138: [25701.4],
        ]
        defaults.set(try JSONEncoder().encode(old), forKey: RideLogStore.oldTimesKey)
        let names = [8721: "VelociCoaster", 5992: "Forbidden Journey"]

        let store = RideLogStore(defaults: defaults, rideName: { names[$0] })
        #expect(store.entries.map(\.waitMinutes).sorted() == [6, 30, 39])
        #expect(store.entries.allSatisfy { $0.carriedOver == true })
        #expect(store.best(for: 8721)?.waitMinutes == 30)
        #expect(store.best(for: 8721)?.rideCount == 2)
        #expect(store.best(for: 8721)?.carriedOver == true)
        #expect(store.best(for: 8721)?.attractionName == "VelociCoaster")
        #expect(store.best(for: 138) == nil)

        // A ride logged now that beats an old time takes over as the best.
        store.log(attractionId: 8721, attractionName: "VelociCoaster", waitMinutes: 20)
        #expect(store.best(for: 8721)?.waitMinutes == 20)
        #expect(store.best(for: 8721)?.carriedOver == false)

        // Deleting a carried-over wait sticks: the old data is not read twice.
        let six = try #require(store.entries.first { $0.waitMinutes == 6 })
        store.remove(id: six.id)
        let reloaded = RideLogStore(defaults: defaults, rideName: { names[$0] })
        #expect(reloaded.entries.map(\.waitMinutes).sorted() == [20, 30, 39])
        #expect(defaults.data(forKey: RideLogStore.oldTimesKey) != nil)
    }

    @Test func alertsThatFollowTheBestMoveWithIt() {
        let prefs = [
            NotificationPreference(id: 138, attractionName: "Space Mountain", thresholdMinutes: 29, followsPersonalBest: true),
            NotificationPreference(id: 129, attractionName: "Seven Dwarfs Mine Train", thresholdMinutes: 45),
            NotificationPreference(id: 140, attractionName: "Haunted Mansion", thresholdMinutes: 14, followsPersonalBest: true),
        ]
        let bests = [138: 20, 129: 10]
        let updated = WaitTimeViewModel.followingPersonalBests(prefs) { bests[$0] }
        // New best of 20: the alert now means 19 or less.
        #expect(updated[0].thresholdMinutes == 19 && updated[0].followsPersonalBest == true)
        // A fixed alert is never touched, even when a best exists.
        #expect(updated[1] == prefs[1])
        // Its rides were deleted: keeps its number, stops following.
        #expect(updated[2].thresholdMinutes == 14 && updated[2].followsPersonalBest == nil)
    }

    @Test func alertsSavedBeforePersonalBestsStillLoad() throws {
        let old = #"[{"id":138,"attractionName":"Space Mountain","thresholdMinutes":30}]"#
        let decoded = try JSONDecoder().decode([NotificationPreference].self, from: Data(old.utf8))
        #expect(decoded == [NotificationPreference(id: 138, attractionName: "Space Mountain", thresholdMinutes: 30)])
        #expect(decoded.first?.followsPersonalBest == nil)
    }

    @Test func singlePassRidesDecodeWithTheirPrice() throws {
        // Three rides in the shape the live feed sends: a Single Pass ride
        // on sale, one sold out (copied from 2026-12-30), and a Multi Pass ride.
        let json = #"""
        {"liveData":[
          {"id":"a","name":"TRON Lightcycle / Run","entityType":"ATTRACTION","status":"OPERATING",
           "queue":{"STANDBY":{"waitTime":70},"PAID_RETURN_TIME":{"price":{"amount":2500,"currency":"USD","formatted":"$25.00"},"state":"AVAILABLE","returnStart":"2026-12-30T15:35:00-05:00","returnEnd":"2026-12-30T16:35:00-05:00"}}},
          {"id":"b","name":"Seven Dwarfs Mine Train","entityType":"ATTRACTION","status":"OPERATING",
           "queue":{"STANDBY":{"waitTime":85},"PAID_RETURN_TIME":{"price":{"amount":1800,"currency":"USD","formatted":"$18.00"},"state":"FINISHED","returnEnd":null,"returnStart":null}}},
          {"id":"c","name":"Space Mountain","entityType":"ATTRACTION","status":"OPERATING",
           "queue":{"STANDBY":{"waitTime":45},"RETURN_TIME":{"state":"AVAILABLE","returnStart":"2026-12-30T11:30:00-05:00","returnEnd":"2026-12-30T12:30:00-05:00"}}}
        ]}
        """#
        let rides = try ThemeParksWikiClient.shared.attractions(fromLiveResponse: Data(json.utf8))
        let byName = Dictionary(uniqueKeysWithValues: rides.map { ($0.name, $0) })

        let tron = try #require(byName["TRON Lightcycle / Run"]?.returnTime)
        #expect(tron.isSinglePass && tron.state == .available && tron.priceFormatted == "$25.00")
        #expect(tron.returnStart == ISO8601DateFormatter().date(from: "2026-12-30T15:35:00-05:00"))

        let dwarfs = try #require(byName["Seven Dwarfs Mine Train"]?.returnTime)
        #expect(dwarfs.isSinglePass && dwarfs.state == .finished && dwarfs.returnStart == nil)

        let space = try #require(byName["Space Mountain"]?.returnTime)
        #expect(!space.isSinglePass && space.state == .available && space.priceFormatted == nil)
        #expect(byName["Space Mountain"]?.wait_time == 45)
    }

    @Test func lightningLaneTextNamesSinglePassAndItsPrice() {
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.timeZone = TimeZone(identifier: "America/New_York")
        time.dateFormat = "h:mm a"
        let start = ISO8601DateFormatter().date(from: "2026-12-30T15:35:00-05:00")

        let paid = ReturnTimeState(state: .available, returnStart: start, returnEnd: nil, isSinglePass: true, priceFormatted: "$25.00")
        #expect(paid.chipLabel(compact: false, time: time) == "Single Pass $25 · return 3:35 pm")
        #expect(paid.chipLabel(compact: true, time: time) == "Single Pass $25 · 3:35 pm")
        let paidAlert = paid.alertText(rideName: "TRON Lightcycle / Run", time: time)
        #expect(paidAlert.title == "Lightning Lane Single Pass")
        #expect(paidAlert.body == "TRON Lightcycle / Run is available for $25 · return at 3:35 PM.")

        let soldOut = ReturnTimeState(state: .finished, returnStart: nil, returnEnd: nil, isSinglePass: true, priceFormatted: "$18.00")
        #expect(soldOut.chipLabel(compact: false, time: time) == "Single Pass sold out")
        // A price that isn't whole dollars is shown as posted; no price, no gap.
        let odd = ReturnTimeState(state: .available, returnStart: nil, returnEnd: nil, isSinglePass: true, priceFormatted: "$22.50")
        #expect(odd.chipLabel(compact: true, time: time) == "Single Pass $22.50 · available")
        let unpriced = ReturnTimeState(state: .available, returnStart: start, returnEnd: nil, isSinglePass: true)
        #expect(unpriced.chipLabel(compact: true, time: time) == "Single Pass · 3:35 pm")
        #expect(unpriced.alertText(rideName: "TRON", time: time).body == "TRON is available · return at 3:35 PM.")

        // Multi Pass rides read exactly as they did before.
        let multi = ReturnTimeState(state: .available, returnStart: start, returnEnd: nil)
        #expect(multi.chipLabel(compact: false, time: time) == "LL available · return 3:35 pm")
        #expect(multi.chipLabel(compact: true, time: time) == "LL · return 3:35 pm")
        #expect(multi.alertText(rideName: "Space Mountain", time: time).title == "Lightning Lane")
        #expect(multi.alertText(rideName: "Space Mountain", time: time).body == "Space Mountain is available · return at 3:35 PM.")
        let open = ReturnTimeState(state: .available, returnStart: nil, returnEnd: nil)
        #expect(open.chipLabel(compact: false, time: time) == "LL available")
        #expect(open.alertText(rideName: "Space Mountain", time: time).body == "Space Mountain is available now.")
        #expect(ReturnTimeState(state: .finished, returnStart: nil, returnEnd: nil).chipLabel(compact: true, time: time) == "LL sold out")
    }

    @Test func tipsSkipRidesClosedForRefurbishment() {
        let tips = [
            "Pirates of the Caribbean and Haunted Mansion drop hardest right at open and during fireworks.",
            "Carousel of Progress is fully air-conditioned and a quiet 21-minute break midday.",
            "PeopleMover is the easiest reset in the park — 10 min, AC-cooled, almost never a wait.",
        ]
        #expect(ParkTipFilter.tips(tips, skippingRides: []) == tips)
        #expect(ParkTipFilter.tips(tips, skippingRides: ["Space Mountain"]) == tips)
        // The feed's full names, as the park page passes them in.
        let closed = ["Pirates of the Caribbean", "Walt Disney's Carousel of Progress"]
        #expect(ParkTipFilter.tips(tips, skippingRides: closed) == [tips[2]])
    }
}
