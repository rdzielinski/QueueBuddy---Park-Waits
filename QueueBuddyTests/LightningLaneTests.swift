import Foundation
import Testing
import UIKit
@testable import QueueBuddy___Park_Waits

struct LightningLaneTests {

    /// A park-time moment on 30 Dec 2026.
    private func parkTime(_ hour: Int, _ minute: Int = 0, day: Int = 30) -> Date {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = day
        parts.hour = hour; parts.minute = minute
        return LightningLaneBooking.parkCalendar.date(from: parts)!
    }

    private func booking(_ name: String = "Space Mountain", id: Int = 138,
                         from start: Date, minutes: Int = 60) -> LightningLaneBooking {
        LightningLaneBooking(attractionId: id, attractionName: name, parkId: 6,
                             start: start, end: start.addingTimeInterval(TimeInterval(minutes * 60)))
    }

    private func twelveHour() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = LightningLaneBooking.parkTimeZone
        formatter.dateFormat = "h:mm a"
        return formatter
    }

    // MARK: Window status

    @Test func aWindowCountsDownOpensAndEnds() {
        let window = booking(from: parkTime(13, 10))
        #expect(window.phase(at: parkTime(12, 28)) == .upcoming)
        #expect(window.statusText(now: parkTime(12, 28)) == "OPENS IN 42 MIN")
        #expect(window.statusText(now: parkTime(11, 5)) == "OPENS IN 2 H 5 MIN")
        #expect(window.phase(at: parkTime(13, 10)) == .open)
        #expect(window.statusText(now: parkTime(13, 52)) == "OPEN NOW · 18 MIN LEFT")
        #expect(window.phase(at: parkTime(14, 10)) == .ended)
        #expect(window.statusText(now: parkTime(14, 30)) == "WINDOW ENDED")
        #expect(window.windowText(time: twelveHour()) == "1:10 PM – 2:10 PM")

        var used = window
        used.usedAt = parkTime(13, 20)
        #expect(used.statusText(now: parkTime(13, 30)) == "USED")
        #expect(!used.isActive(at: parkTime(13, 30)))

        // A window on another day names the day instead of counting hours.
        #expect(window.statusText(now: parkTime(20, 0, day: 29)) == "TOMORROW")
        #expect(window.dayText(now: parkTime(9)) == "TODAY")
        #expect(window.dayText(now: parkTime(9, 0, day: 27)) == "WED DEC 30")
    }

    @Test func theDayIsTheParksDayNotThePhones() {
        // 11:30 PM Eastern on the 30th is already the 31st in UTC.
        let late = booking(from: parkTime(23, 30))
        #expect(late.dayText(now: parkTime(9)) == "TODAY")
    }

    // MARK: Reminders

    @Test func remindersComeTenMinutesBeforeAndFifteenBeforeTheEnd() {
        let window = booking(from: parkTime(13, 10))
        let time = twelveHour()

        let early = LightningLaneReminders.reminders(for: window, now: parkTime(9), time: time)
        #expect(early.map(\.fireDate) == [parkTime(13, 0), parkTime(13, 55)])
        #expect(early[0].title == "Lightning Lane in 10 minutes")
        #expect(early[0].body == "Space Mountain opens for you at 1:10 PM.")
        #expect(early[1].title == "Lightning Lane ends in 15 minutes")
        #expect(early[1].body == "Your window for Space Mountain ends at 2:10 PM.")
        #expect(early.allSatisfy { $0.identifier.hasPrefix(LightningLaneReminders.identifierPrefix) })

        // Added five minutes before it opens: the heads-up moves to opening.
        let close = LightningLaneReminders.reminders(for: window, now: parkTime(13, 5), time: time)
        #expect(close.map(\.fireDate) == [parkTime(13, 10), parkTime(13, 55)])
        #expect(close[0].body == "Your window for Space Mountain is open until 2:10 PM.")

        // Already open: only the last call is left. Then nothing.
        #expect(LightningLaneReminders.reminders(for: window, now: parkTime(13, 30), time: time).map(\.fireDate) == [parkTime(13, 55)])
        #expect(LightningLaneReminders.reminders(for: window, now: parkTime(14, 0), time: time).isEmpty)
        #expect(LightningLaneReminders.reminders(for: window, now: parkTime(15, 0), time: time).isEmpty)

        var used = window
        used.usedAt = parkTime(13, 15)
        #expect(LightningLaneReminders.reminders(for: used, now: parkTime(13, 20), time: time).isEmpty)

        // A ten-minute window gets no "15 minutes left" before it opens.
        let short = booking(from: parkTime(13, 10), minutes: 10)
        #expect(LightningLaneReminders.reminders(for: short, now: parkTime(9), time: time).map(\.fireDate) == [parkTime(13, 0)])

        let notice = LightningLaneReminders.downNotice(for: window, time: time)
        #expect(notice.body == "Space Mountain is temporarily closed. Your window is 1:10 PM – 2:10 PM. Check the park's app for your options.")
    }

    @Test func aRideGoingDownMattersOnlyNearTheWindow() {
        let window = booking(from: parkTime(13, 10))
        let later = booking("TRON Lightcycle / Run", id: 11527, from: parkTime(17, 0))
        func parks(_ status: String) -> [Int: [Attraction]] {
            [6: [Attraction(id: 138, name: "Space Mountain", wait_time: nil, status: status, is_open: false),
                 Attraction(id: 11527, name: "TRON Lightcycle / Run", wait_time: nil, status: status, is_open: false)]]
        }
        func down(_ status: String, at now: Date) -> [Int] {
            LightningLaneReminders.windowsWithRideDown([window, later], attractionsByPark: parks(status), now: now)
                .map(\.attractionId)
        }
        // 12:30: Space Mountain's window is 40 minutes off, TRON's is hours away.
        #expect(down("DOWN", at: parkTime(12, 30)) == [138])
        #expect(down("Down", at: parkTime(13, 40)) == [138])
        #expect(down("DOWN", at: parkTime(16, 5)) == [11527])
        // Too early, already over, or not actually down.
        #expect(down("DOWN", at: parkTime(11, 0)).isEmpty)
        #expect(down("OPERATING", at: parkTime(12, 30)).isEmpty)
        #expect(down("REFURBISHMENT", at: parkTime(12, 30)).isEmpty)
        #expect(down("CLOSED", at: parkTime(12, 30)).isEmpty)
        #expect(LightningLaneReminders.windowsWithRideDown([window], attractionsByPark: [:], now: parkTime(12, 30)).isEmpty)
    }

    @Test func siriSaysTheNextWindow() {
        let time = twelveHour()
        let window = booking(from: parkTime(13, 10))
        let later = booking("TRON Lightcycle / Run", id: 11527, from: parkTime(17, 0))
        func say(_ windows: [LightningLaneBooking], at now: Date) -> String {
            LightningLaneBooking.spokenSummary(windows, now: now, time: time)
        }
        #expect(say([], at: parkTime(12)) == "You have no Lightning Lanes saved in QueueBuddy.")
        #expect(say([window], at: parkTime(12, 28))
                == "Your next Lightning Lane is Space Mountain, 1:10 PM to 2:10 PM. It opens in 42 minutes.")
        #expect(say([window, later], at: parkTime(12, 5))
                == "Your next Lightning Lane is Space Mountain, 1:10 PM to 2:10 PM. It opens in 1 hour 5 minutes. You have 1 more after that.")
        #expect(say([window], at: parkTime(13, 52))
                == "Your Lightning Lane for Space Mountain is open now until 2:10 PM, 18 minutes left.")
        #expect(say([window], at: parkTime(21, 0, day: 29))
                == "Your next Lightning Lane is Space Mountain tomorrow, 1:10 PM to 2:10 PM.")
        #expect(say([window], at: parkTime(9, 0, day: 27))
                == "Your next Lightning Lane is Space Mountain on Wed Dec 30, 1:10 PM to 2:10 PM.")
    }

    // MARK: Store

    @Test @MainActor func theStoreSavesSortsAndForgetsOldWindows() throws {
        let suite = "qb.tests.myLightningLanes"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        var synced: [[LightningLaneBooking]] = []
        let now = parkTime(12)
        let store = LightningLaneStore(defaults: defaults, now: now) { synced.append($0) }
        #expect(store.bookings.isEmpty)

        let later = store.add(booking("TRON Lightcycle / Run", id: 11527, from: parkTime(15, 30)))
        let sooner = store.add(booking(from: parkTime(13, 10)))
        #expect(store.bookings.map(\.attractionId) == [138, 11527])
        #expect(synced.count == 2)

        // The same ride at the same time again replaces, keeping its id.
        let again = store.add(booking(from: parkTime(13, 10), minutes: 45))
        #expect(again.id == sooner.id)
        #expect(store.bookings.count == 2)
        #expect(store.bookings[0].end == parkTime(13, 55))

        #expect(store.booking(forAttraction: 138, at: now)?.id == sooner.id)
        #expect(store.booking(forAttraction: 999, at: now) == nil)

        store.setUsed(true, id: sooner.id, at: parkTime(13, 20))
        #expect(store.active(at: parkTime(13, 30)).map(\.id) == [later.id])
        // Used windows stay on today's board, and on the ride's page.
        #expect(store.board(at: parkTime(13, 30)).count == 2)
        #expect(store.booking(forAttraction: 138, at: parkTime(13, 30))?.usedAt != nil)
        store.setUsed(false, id: sooner.id)
        #expect(store.active(at: parkTime(13, 30)).count == 2)

        var moved = later
        moved.start = parkTime(12, 30)
        moved.end = parkTime(13, 30)
        store.update(moved)
        #expect(store.bookings.map(\.attractionId) == [11527, 138])

        // A fresh launch reads the same windows back.
        let reopened = LightningLaneStore(defaults: defaults, now: now) { _ in }
        #expect(reopened.bookings == store.bookings)

        // Two days on, both are forgotten. The next morning they are not
        // on the board but are still kept for a day.
        let nextDay = LightningLaneStore(defaults: defaults, now: parkTime(9, 0, day: 31)) { _ in }
        #expect(nextDay.bookings.count == 2)
        #expect(nextDay.board(at: parkTime(9, 0, day: 31)).isEmpty)
        var parts = DateComponents()
        parts.year = 2027; parts.month = 1; parts.day = 1; parts.hour = 9
        let newYear = LightningLaneBooking.parkCalendar.date(from: parts)!
        #expect(LightningLaneStore(defaults: defaults, now: newYear) { _ in }.bookings.isEmpty)

        store.remove(id: sooner.id)
        store.remove(id: later.id)
        #expect(store.bookings.isEmpty)
    }

    // MARK: Reading times

    @Test func timeRangesAreReadInEveryCommonForm() {
        func minutes(_ text: String) -> [Int]? {
            LightningLaneImportParser.timeRange(in: text).map { [$0.start, $0.end] }
        }
        let afternoon = [13 * 60 + 10, 14 * 60 + 10]
        #expect(minutes("1:10 PM - 2:10 PM") == afternoon)
        #expect(minutes("1:10 PM – 2:10 PM") == afternoon)
        #expect(minutes("1:10PM-2:10PM") == afternoon)
        #expect(minutes("Arrive between 1:10 pm and 2:10 pm") == afternoon)
        #expect(minutes("1:10 p.m. to 2:10 p.m.") == afternoon)
        #expect(minutes("1:10 - 2:10 PM") == afternoon)
        #expect(minutes("1:10 PM - 2:10") == afternoon)
        #expect(minutes("13:10 - 14:10") == afternoon)
        #expect(minutes("1:10 - 2:10") == afternoon)
        #expect(minutes("Redeem 1.10 PM - 2.10 PM today") == afternoon)

        #expect(minutes("11:30 AM - 12:30 PM") == [690, 750])
        #expect(minutes("11:30 - 12:30 PM") == [690, 750])
        #expect(minutes("11:30 AM - 12:30") == [690, 750])
        #expect(minutes("12:40 PM - 1:40 PM") == [760, 820])
        #expect(minutes("9:15 - 10:15") == [555, 615])
        #expect(minutes("9:05 AM - 10:05 AM") == [545, 605])
        // Over midnight: the end is on the next day.
        #expect(minutes("11:45 PM - 12:45 AM") == [1425, 1485])

        // Not return windows: park hours, a lone time, prices, a phone clock.
        #expect(minutes("9:00 AM to 11:00 PM") == nil)
        #expect(minutes("Park opens 9:00 AM") == nil)
        #expect(minutes("$25.00 - $29.00 per person") == nil)
        #expect(minutes("9:41") == nil)
        #expect(minutes("2:10 PM - 2:10 PM") == nil)
        #expect(minutes("25:10 - 26:10") == nil)
    }

    // MARK: Reading screens

    private var rides: [LightningLaneImportParser.Ride] { LightningLaneImportResult.catalog() }

    private func name(_ id: Int) -> String { StaticData.catalogName(forAttractionId: id) ?? "?" }

    @Test func aScreenWithTheRideAboveItsWindowIsRead() {
        let lines = [
            "9:41", "My Day", "Wed, Dec 30",
            "Lightning Lane Multi Pass",
            "Space Mountain",
            "Arrive between",
            "1:10 PM - 2:10 PM",
            "Party of 4", "Redeem",
            "Lightning Lane Single Pass",
            "TRON Lightcycle / Run",
            "Arrive between",
            "3:35 PM - 4:35 PM",
            "Party of 4",
            "Park Hours 9:00 AM to 11:00 PM",
        ]
        let found = LightningLaneImportParser.candidates(fromLines: lines, rides: rides)
        #expect(found.map(\.attractionId) == [138, 11527])
        #expect(found.map(\.parkId) == [6, 6])
        #expect(found.map(\.startMinutes) == [790, 935])
        #expect(found.map(\.endMinutes) == [850, 995])
        #expect(found[0].sourceText == "1:10 PM - 2:10 PM")
    }

    @Test func aScreenWithTheWindowAboveTheRideIsRead() {
        let lines = [
            "Today",
            "1:10 PM - 2:10 PM",
            "Space Mountain",
            "Lightning Lane Multi Pass · Magic Kingdom Park",
            "3:35 PM - 4:35 PM",
            "Seven Dwarfs Mine Train",
            "Lightning Lane Single Pass",
            "6:00 PM - 7:00 PM",
            "Pirates of the Caribbean",
        ]
        let found = LightningLaneImportParser.candidates(fromLines: lines, rides: rides)
        #expect(found.map(\.attractionId) == [138, 129, 137])
        #expect(found.map(\.startMinutes) == [790, 935, 1080])
    }

    @Test func rideAndWindowOnOneLineAndWrappedNamesAreRead() {
        let lines = [
            "Space Mountain 1:10 PM - 2:10 PM",
            "Guardians of the Galaxy:",
            "Cosmic Rewind",
            "4:00 PM –",
            "5:00 PM",
        ]
        let found = LightningLaneImportParser.candidates(fromLines: lines, rides: rides)
        #expect(found.map(\.attractionId) == [138, 10916])
        #expect(found.map(\.startMinutes) == [790, 960])
        #expect(found.map(\.endMinutes) == [850, 1020])
        #expect(found[1].parkId == 5)
    }

    @Test func aWindowWithNoKnownRideIsKeptForTheUserToFill() {
        // The middle ride is not one QueueBuddy knows. Its window must not
        // borrow a neighbour's name.
        let lines = [
            "Space Mountain", "1:10 PM - 2:10 PM",
            "Some Brand New Ride", "2:30 PM - 3:30 PM",
            "Pirates of the Caribbean", "5:00 PM - 6:00 PM",
        ]
        let found = LightningLaneImportParser.candidates(fromLines: lines, rides: rides)
        #expect(found.map(\.attractionId) == [138, nil, 137])

        let flipped = [
            "1:10 PM - 2:10 PM", "Space Mountain",
            "2:30 PM - 3:30 PM", "Some Brand New Ride",
            "5:00 PM - 6:00 PM", "Pirates of the Caribbean",
        ]
        #expect(LightningLaneImportParser.candidates(fromLines: flipped, rides: rides).map(\.attractionId) == [138, nil, 137])

        #expect(LightningLaneImportParser.candidates(fromLines: ["Nothing here", "Park opens 9:00 AM"], rides: rides).isEmpty)
    }

    @Test func rideNamesMatchHoweverTheScreenWritesThem() {
        func id(_ line: String) -> Int? {
            LightningLaneImportParser.candidates(fromLines: [line, "1:10 PM - 2:10 PM"], rides: rides).first?.attractionId
        }
        #expect(id("TRON Lightcycle / Run") == 11527)
        #expect(id("TRON LIGHTCYCLE RUN") == 11527)
        #expect(id("Star Wars: Rise of the Resistance") == 6369)
        #expect(id("Avatar Flight of Passage") == 4439)
        #expect(id("“it’s a small world”®") == StaticData.internalAttractionId(forName: "it's a small world"))
        // Every Lightning Lane park's rides resolve to themselves.
        for ride in rides.prefix(400) {
            let found = LightningLaneImportParser.candidates(fromLines: [ride.name, "1:10 PM - 2:10 PM"], rides: rides).first
            #expect(found?.attractionName != nil, "no match for \(ride.name)")
        }
    }

    @Test func theDayOnTheScreenIsUsedElseToday() {
        let now = parkTime(20)
        let calendar = LightningLaneBooking.parkCalendar
        func day(_ lines: [String]) -> DateComponents? {
            LightningLaneImportParser.day(in: lines, today: now).map { calendar.dateComponents([.year, .month, .day], from: $0) }
        }
        #expect(day(["Wed, Dec 30"]) == DateComponents(year: 2026, month: 12, day: 30))
        #expect(day(["Thursday, December 31, 2026"]) == DateComponents(year: 2026, month: 12, day: 31))
        // No year: the next time that date comes round.
        #expect(day(["Sat, Jan 2"]) == DateComponents(year: 2027, month: 1, day: 2))
        #expect(day(["Dec. 29"]) == DateComponents(year: 2026, month: 12, day: 29))
        #expect(day(["My Day", "Space Mountain"]) == nil)
        #expect(day(["Marching band 12"]) == nil)

        let result = LightningLaneImportResult.from(
            lines: ["Sat, Jan 2", "Space Mountain", "1:10 PM - 2:10 PM"], rides: rides, now: now
        )
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: result.drafts[0].start)
        #expect(parts == DateComponents(year: 2027, month: 1, day: 2, hour: 13, minute: 10))
        #expect(result.drafts[0].booking?.attractionId == 138)

        let today = LightningLaneImportResult.from(lines: ["Space Mountain", "11:45 PM - 12:45 AM"], rides: rides, now: now)
        #expect(today.drafts[0].start == parkTime(23, 45))
        #expect(today.drafts[0].end == parkTime(0, 45, day: 31))
    }

    // MARK: Reading a picture

    /// Draws text the way a phone screen shows it and reads it back with
    /// the on-device recogniser, so the whole import path is exercised.
    @Test func aDrawnScreenshotIsReadEndToEnd() async throws {
        let rows: [(String, CGFloat, UIFont.Weight)] = [
            ("My Day", 44, .bold),
            ("Wed, Dec 30", 30, .regular),
            ("Lightning Lane Multi Pass", 26, .regular),
            ("Space Mountain", 40, .semibold),
            ("Arrive between", 26, .regular),
            ("1:10 PM - 2:10 PM", 36, .semibold),
            ("Party of 4", 26, .regular),
            ("Lightning Lane Single Pass", 26, .regular),
            ("TRON Lightcycle / Run", 40, .semibold),
            ("Arrive between", 26, .regular),
            ("3:35 PM - 4:35 PM", 36, .semibold),
            ("Party of 4", 26, .regular),
        ]
        let size = CGSize(width: 900, height: 1400)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            var y: CGFloat = 60
            for (text, points, weight) in rows {
                (text as NSString).draw(at: CGPoint(x: 60, y: y), withAttributes: [
                    .font: UIFont.systemFont(ofSize: points, weight: weight),
                    .foregroundColor: UIColor.black,
                ])
                y += points + 56
            }
        }
        let result = try await LightningLaneImportResult.read(try #require(image.cgImage))
        #expect(result.drafts.map(\.attractionId) == [138, 11527])
        let calendar = LightningLaneBooking.parkCalendar
        #expect(result.drafts.map { calendar.component(.hour, from: $0.start) * 60 + calendar.component(.minute, from: $0.start) } == [790, 935])
        #expect(calendar.component(.day, from: result.day) == 30)
    }

    // MARK: Sheets

    @Test func theEndPickerStaysAfterTheStart() {
        let start = parkTime(23, 30)
        // Picking 12:15 AM on the end picker means tomorrow.
        #expect(LightningLaneEditSheet.end(parkTime(0, 15), after: start) == parkTime(0, 15, day: 31))
        #expect(LightningLaneEditSheet.end(parkTime(23, 50, day: 12), after: start) == parkTime(23, 50))
    }

    @Test func aNewWindowStartsFromTheReturnTimeOnOffer() {
        let now = parkTime(12, 2)
        let offered = Attraction(
            id: 138, name: "Space Mountain", wait_time: 45, status: "OPERATING", is_open: true,
            returnTime: ReturnTimeState(state: .available, returnStart: parkTime(13, 10), returnEnd: parkTime(14, 10))
        )
        let draft = LightningLaneDraft.new(for: offered, parkId: 6, now: now)
        #expect(draft.start == parkTime(13, 10))
        #expect(draft.end == parkTime(14, 10))
        #expect(draft.booking?.attractionName == "Space Mountain")
        // The sheet has to say these times were not the user's own.
        #expect(draft.timesAreTheCurrentOffer)

        // Nothing on offer: the next five-minute mark, for an hour.
        let plain = LightningLaneDraft.new(parkId: 6, now: now)
        #expect(plain.start == parkTime(12, 5))
        #expect(plain.end == parkTime(13, 5))
        #expect(plain.booking == nil)
        #expect(!plain.timesAreTheCurrentOffer)

        // An offer already in the past is not used.
        let stale = LightningLaneDraft.new(for: offered, parkId: 6, now: parkTime(13, 30))
        #expect(stale.start == parkTime(13, 30))
        #expect(!stale.timesAreTheCurrentOffer)
    }

    @Test func thePickerPutsLightningLaneRidesFirst() {
        let rides = [
            Attraction(id: 1, name: "Zebra Walk", wait_time: 5, status: "OPERATING", is_open: true),
            Attraction(id: 138, name: "Space Mountain", wait_time: 45, status: "OPERATING", is_open: true,
                       returnTime: ReturnTimeState(state: .available, returnStart: nil, returnEnd: nil)),
            Attraction(id: 2, name: "Astro Orbiter", wait_time: 20, status: "OPERATING", is_open: true),
        ]
        #expect(LightningLaneRidePicker.rides(in: rides, matching: "").map(\.id) == [138, 2, 1])
        #expect(LightningLaneRidePicker.rides(in: rides, matching: "ORB").map(\.id) == [2])
    }
}
