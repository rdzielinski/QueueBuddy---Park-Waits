import SwiftUI
import PhotosUI

// MARK: - Draft

/// A window being added or changed, before it is saved.
struct LightningLaneDraft: Identifiable, Hashable {
    let id: UUID
    var attractionId: Int?
    var attractionName: String?
    var parkId: Int?
    var start: Date
    var end: Date
    /// What the screenshot said, for windows read from one.
    var sourceText: String?
    /// True while the times are the park's current offer for this ride
    /// rather than anything the user entered. The sheet says so, because
    /// a window booked earlier will differ.
    var timesAreTheCurrentOffer = false

    init(id: UUID = UUID(), attractionId: Int? = nil, attractionName: String? = nil, parkId: Int? = nil,
         start: Date, end: Date, sourceText: String? = nil, timesAreTheCurrentOffer: Bool = false) {
        self.id = id
        self.attractionId = attractionId
        self.attractionName = attractionName
        self.parkId = parkId
        self.start = start
        self.end = end
        self.sourceText = sourceText
        self.timesAreTheCurrentOffer = timesAreTheCurrentOffer
    }

    init(_ booking: LightningLaneBooking) {
        self.init(id: booking.id, attractionId: booking.attractionId, attractionName: booking.attractionName,
                  parkId: booking.parkId, start: booking.start, end: booking.end)
    }

    /// A new window for a ride. Starts at the return time the park is
    /// handing out right now when there is one, since that is most likely
    /// the one just booked; otherwise at the next five-minute mark.
    static func new(for attraction: Attraction? = nil, parkId: Int? = nil, now: Date = Date()) -> LightningLaneDraft {
        let offered = attraction?.returnTime?.returnStart.flatMap { $0 > now ? $0 : nil }
        let start = offered ?? nextFiveMinutes(after: now)
        return LightningLaneDraft(
            attractionId: attraction?.id, attractionName: attraction?.name, parkId: parkId,
            start: start, end: start.addingTimeInterval(LightningLaneBooking.standardWindow),
            timesAreTheCurrentOffer: offered != nil
        )
    }

    static func nextFiveMinutes(after date: Date) -> Date {
        let step: TimeInterval = 5 * 60
        return Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / step).rounded(.up) * step)
    }

    /// Nil until a ride is chosen.
    var booking: LightningLaneBooking? {
        guard let attractionId, let attractionName, let parkId, end > start else { return nil }
        return LightningLaneBooking(id: id, attractionId: attractionId, attractionName: attractionName,
                                    parkId: parkId, start: start, end: end)
    }

    var windowText: String {
        let time = LightningLaneBooking.parkTimeFormatter()
        return "\(time.string(from: start)) – \(time.string(from: end))"
    }
}

// MARK: - Board (Plan tab)

/// "My Lightning Lanes" on the Plan tab: the windows the user saved, with
/// a live countdown, and the two ways to add one.
struct MyLightningLanesBoard: View {
    let accent: Color

    @EnvironmentObject private var viewModel: WaitTimeViewModel
    @ObservedObject private var store = LightningLaneStore.shared

    @State private var sheet: BoardSheet?
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var isReading = false
    @State private var readError: String?

    private enum BoardSheet: Identifiable {
        case add
        case edit(LightningLaneBooking)
        case review(LightningLaneImportResult)

        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let booking): return booking.id.uuidString
            case .review(let result): return result.id.uuidString
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let readError {
                Text(readError)
                    .font(.system(size: 12))
                    .foregroundStyle(DB.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let rows = store.board(at: context.date)
                if rows.isEmpty {
                    emptyCard
                } else {
                    list(rows, now: context.date)
                }
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .add:
                LightningLaneEditSheet(title: "ADD A LIGHTNING LANE", draft: .new(parkId: defaultParkId)) { draft in
                    save(draft)
                }
                .environmentObject(viewModel)
            case .edit(let booking):
                LightningLaneEditSheet(title: "YOUR LIGHTNING LANE", draft: LightningLaneDraft(booking), onDelete: {
                    store.remove(id: booking.id)
                }) { draft in
                    if let changed = draft.booking {
                        var updated = changed
                        updated.usedAt = booking.usedAt
                        store.update(updated)
                    }
                }
                .environmentObject(viewModel)
            case .review(let result):
                LightningLaneImportReview(result: result) { bookings in
                    for booking in bookings { store.add(booking) }
                    if !bookings.isEmpty { LightningLaneReminders.requestPermissionIfNeeded() }
                }
                .environmentObject(viewModel)
            }
        }
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            read(item)
        }
        .onChange(of: store.bookings) { _, _ in
            // The Lock Screen card lists the next window too.
            ParkDayActivityController.refresh(attractionsByPark: viewModel.attractionsByPark)
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            MonoLabel(text: "MY LIGHTNING LANES", color: DB.muted, tracking: 1.5, size: 10)
            Spacer()
            if isReading {
                ProgressView().controlSize(.small).tint(accent)
            } else {
                PhotosPicker(selection: $pickedPhoto, matching: .images) {
                    Label("Screenshot", systemImage: "photo")
                        .font(DB.mono(11, weight: .semibold))
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add Lightning Lanes from a screenshot")
                .accessibilityIdentifier("myLL.screenshot")
            }
            Button {
                sheet = .add
            } label: {
                Label("Add", systemImage: "plus")
                    .font(DB.mono(11, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add a Lightning Lane")
            .accessibilityIdentifier("myLL.add")
        }
    }

    private var emptyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Booked a Lightning Lane in the park's app? Add its return window here, or pick a screenshot of it, and QueueBuddy will count it down and remind you.")
                .font(.system(size: 13))
                .foregroundStyle(DB.muted)
                .fixedSize(horizontal: false, vertical: true)
            Text("This is a note for you. QueueBuddy can't book or change a Lightning Lane, and a screenshot is read on this phone only.")
                .font(.system(size: 12))
                .foregroundStyle(DB.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(DB.card))
    }

    private func list(_ rows: [LightningLaneBooking], now: Date) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, booking in
                LightningLaneRow(
                    booking: booking, now: now, accent: accent,
                    live: liveRide(for: booking),
                    onOpen: { sheet = .edit(booking) },
                    onToggleUsed: { store.setUsed(booking.usedAt == nil, id: booking.id) }
                )
                if index < rows.count - 1 {
                    Rectangle().fill(DB.line).frame(height: 1)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(DB.card)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.white.opacity(0.05), lineWidth: 1)
                )
        )
    }

    private func liveRide(for booking: LightningLaneBooking) -> Attraction? {
        viewModel.attractionsByPark[booking.parkId]?.first { $0.id == booking.attractionId }
    }

    /// The park a new window most likely belongs to: the one you are in,
    /// else the one your next window is in, else Magic Kingdom.
    private var defaultParkId: Int {
        if let here = LocationManager.shared.nearestPark?.id, LightningLaneBooking.parkIds.contains(here),
           LocationManager.shared.isInsidePark {
            return here
        }
        return store.active().first?.parkId ?? LightningLaneBooking.parkIds[0]
    }

    private func save(_ draft: LightningLaneDraft) {
        guard let booking = draft.booking else { return }
        store.add(booking)
        LightningLaneReminders.requestPermissionIfNeeded()
    }

    private func read(_ item: PhotosPickerItem) {
        isReading = true
        readError = nil
        Task {
            defer { isReading = false }
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let picked = UIImage(data: data), let image = picked.cgImage else {
                    readError = "That image couldn't be opened. Try another, or add the window by hand."
                    return
                }
                // A photo of a screen can be stored sideways; a screenshot
                // never is.
                let result = try await LightningLaneImportResult.read(
                    image, orientation: CGImagePropertyOrientation(picked.imageOrientation)
                )
                sheet = .review(result)
            } catch {
                readError = "That image couldn't be read. Try another, or add the window by hand."
            }
        }
    }
}

/// One saved window: ride, window, countdown, and a "used" tick.
private struct LightningLaneRow: View {
    let booking: LightningLaneBooking
    let now: Date
    let accent: Color
    let live: Attraction?
    let onOpen: () -> Void
    let onToggleUsed: () -> Void

    private var phase: LightningLaneBooking.Phase { booking.phase(at: now) }

    private var tone: Color {
        switch phase {
        case .open: return DB.green
        case .upcoming: return accent
        case .ended, .used: return DB.muted
        }
    }

    private var isDown: Bool {
        (live?.status ?? "").uppercased() == "DOWN" && (phase == .open || phase == .upcoming)
    }

    /// What the standby line is doing meanwhile, for a window still to
    /// come or open.
    private var standbyNote: String? {
        guard phase == .open || phase == .upcoming else { return nil }
        if isDown { return "RIDE IS DOWN" }
        if let wait = live?.wait_time, live?.is_open == true { return "STANDBY \(wait) MIN" }
        return nil
    }

    /// The countdown and the standby note, as read out by VoiceOver.
    private var statusLine: String {
        [booking.statusText(now: now), standbyNote].compactMap { $0 }.joined(separator: " · ")
    }

    private func statusText(_ text: String) -> some View {
        Text(text)
            .font(DB.mono(9, weight: .semibold))
            .tracking(1.2)
            .foregroundStyle(isDown ? DB.red : tone)
            .lineLimit(1)
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    Image(systemName: phase == .ended ? "bolt.slash" : "bolt.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tone)
                        .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(booking.attractionName)
                            .font(DB.heading(14, weight: .medium))
                            .foregroundStyle(phase == .used || phase == .ended ? DB.muted : DB.text)
                            .lineLimit(1)
                        Text(booking.windowText())
                            .font(DB.mono(12, weight: .semibold))
                            .foregroundStyle(phase == .used || phase == .ended ? DB.muted : DB.text)
                        // One line where it fits; on the narrow cover
                        // screen the standby note drops to its own line
                        // rather than breaking mid-phrase.
                        ViewThatFits(in: .horizontal) {
                            statusText(statusLine)
                            VStack(alignment: .leading, spacing: 2) {
                                statusText(booking.statusText(now: now))
                                if let standbyNote { statusText(standbyNote) }
                            }
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(booking.attractionName), \(booking.windowText()), \(statusLine.lowercased())")
            .accessibilityHint("Change or delete this Lightning Lane")
            .accessibilityIdentifier("myLL.row")

            Button(action: onToggleUsed) {
                Image(systemName: booking.usedAt == nil ? "circle" : "checkmark.circle.fill")
                    .foregroundStyle(booking.usedAt == nil ? DB.muted : DB.green)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(booking.usedAt == nil
                                ? "Mark \(booking.attractionName) as used"
                                : "Mark \(booking.attractionName) as not used")
            .accessibilityIdentifier("myLL.used")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

/// Flag on a ride's row for a ride the user holds a window for: a bolt
/// and when the window opens, or "NOW" once it has.
struct LightningLaneBadge: View {
    let booking: LightningLaneBooking

    private var isOpen: Bool { booking.phase(at: Date()) == .open }

    private var text: String {
        isOpen ? "NOW" : LightningLaneBooking.parkTimeFormatter().string(from: booking.start)
    }

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "bolt.fill")
            Text(text)
        }
        .font(DB.mono(9, weight: .bold))
        .foregroundStyle(isOpen ? DB.green : DB.amber)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(Capsule().fill((isOpen ? DB.green : DB.amber).opacity(0.16)))
        .overlay(Capsule().stroke((isOpen ? DB.green : DB.amber).opacity(0.45), lineWidth: 1))
        .fixedSize()
        .accessibilityLabel(isOpen
                            ? "Your Lightning Lane is open now"
                            : "Your Lightning Lane opens at \(text)")
        .accessibilityIdentifier("rowLL.badge")
    }
}

// MARK: - Ride page card

/// On a ride's page: the saved window for this ride, or a way to add one.
/// Only shown for rides that have a Lightning Lane.
struct LightningLaneRideCard: View {
    let attraction: Attraction
    let parkId: Int
    let accent: Color

    @EnvironmentObject private var viewModel: WaitTimeViewModel
    @ObservedObject private var store = LightningLaneStore.shared
    @State private var editing: LightningLaneDraft?

    private var applies: Bool {
        LightningLaneBooking.parkIds.contains(parkId)
            && (attraction.returnTime != nil || store.booking(forAttraction: attraction.id) != nil)
    }

    var body: some View {
        if applies {
            VStack(alignment: .leading, spacing: 10) {
                MonoLabel(text: "→ YOUR LIGHTNING LANE", color: DB.muted)
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    card(now: context.date)
                }
            }
            .sheet(item: $editing) { draft in
                let existing = store.bookings.first { $0.id == draft.id }
                LightningLaneEditSheet(
                    title: existing == nil ? "ADD A LIGHTNING LANE" : "YOUR LIGHTNING LANE",
                    draft: draft, lockRide: true,
                    onDelete: existing.map { booking in { store.remove(id: booking.id) } }
                ) { saved in
                    guard var booking = saved.booking else { return }
                    if let existing {
                        booking.usedAt = existing.usedAt
                        store.update(booking)
                    } else {
                        store.add(booking)
                        LightningLaneReminders.requestPermissionIfNeeded()
                    }
                }
                .environmentObject(viewModel)
            }
        }
    }

    @ViewBuilder
    private func card(now: Date) -> some View {
        let booking = store.booking(forAttraction: attraction.id, at: now)
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if let booking {
                    Text(booking.windowText())
                        .font(DB.monoNumeral(20))
                        .foregroundStyle(DB.text)
                        .accessibilityIdentifier("rideLL.window")
                    Text(booking.statusText(now: now))
                        .font(DB.mono(10, weight: .semibold))
                        .tracking(1.2)
                        .foregroundStyle(booking.phase(at: now) == .open ? DB.green : DB.muted)
                        .accessibilityIdentifier("rideLL.status")
                } else {
                    Text("Booked this one?")
                        .font(DB.heading(15, weight: .medium))
                        .foregroundStyle(DB.text)
                    Text("Add your return window for a countdown and reminders.")
                        .font(.system(size: 12))
                        .foregroundStyle(DB.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Button {
                editing = booking.map(LightningLaneDraft.init) ?? .new(for: attraction, parkId: parkId, now: now)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: booking == nil ? "plus" : "pencil")
                        .font(.system(size: 12, weight: .bold))
                    Text(booking == nil ? "Add" : "Change")
                        .font(DB.heading(14, weight: .semibold))
                }
                .foregroundStyle(Color(hex: 0x0A0B0D))
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(accent))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(booking == nil
                                ? "Add my Lightning Lane for \(attraction.name)"
                                : "Change my Lightning Lane for \(attraction.name)")
            .accessibilityIdentifier("rideLL.button")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(DB.card)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.white.opacity(0.05), lineWidth: 1)
                )
        )
    }
}

// MARK: - Add / change sheet

struct LightningLaneEditSheet: View {
    let title: String
    /// True when opened from a ride's page: the ride is not up for change.
    var lockRide = false
    var onDelete: (() -> Void)?
    let onSave: (LightningLaneDraft) -> Void

    @State private var draft: LightningLaneDraft
    /// Until the user sets the end themselves it follows the start.
    @State private var endTouched: Bool
    /// Once the user has set either time, picking a ride leaves them be.
    @State private var timesTouched = false
    @State private var pickingRide = false

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var viewModel: WaitTimeViewModel

    init(title: String, draft: LightningLaneDraft, lockRide: Bool = false,
         onDelete: (() -> Void)? = nil, onSave: @escaping (LightningLaneDraft) -> Void) {
        self.title = title
        self.lockRide = lockRide
        self.onDelete = onDelete
        self.onSave = onSave
        _draft = State(initialValue: draft)
        _endTouched = State(initialValue:
            abs(draft.end.timeIntervalSince(draft.start) - LightningLaneBooking.standardWindow) > 1)
    }

    private var accent: Color { DB.accent(for: draft.parkId ?? LightningLaneBooking.parkIds[0]) }
    private var parkZone: TimeZone { LightningLaneBooking.parkTimeZone }

    var body: some View {
        NavigationStack {
            ZStack {
                DB.bg.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        MonoLabel(text: title, color: DB.amber)
                        rideRow
                        windowCard
                        if TimeZone.current.secondsFromGMT() != parkZone.secondsFromGMT() {
                            Text("Times are park time (Eastern), the same as the park's app shows them.")
                                .font(.system(size: 12))
                                .foregroundStyle(DB.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        saveButton
                        if let onDelete {
                            Button(role: .destructive) {
                                onDelete()
                                dismiss()
                            } label: {
                                Text("Delete this Lightning Lane")
                                    .font(DB.heading(15, weight: .medium))
                                    .foregroundStyle(DB.red)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("llEdit.delete")
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 24)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(DB.muted)
                }
            }
            .navigationDestination(isPresented: $pickingRide) {
                LightningLaneRidePicker(parkId: draft.parkId ?? LightningLaneBooking.parkIds[0]) { ride, parkId in
                    draft.attractionId = ride.id
                    draft.attractionName = ride.name
                    draft.parkId = parkId
                    // Take the return time on offer for the ride just
                    // chosen, unless the user already set their own.
                    if !timesTouched, let offered = ride.returnTime?.returnStart, offered > Date() {
                        draft.start = offered
                        draft.end = offered.addingTimeInterval(LightningLaneBooking.standardWindow)
                        draft.timesAreTheCurrentOffer = true
                    }
                    pickingRide = false
                }
                .environmentObject(viewModel)
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var rideRow: some View {
        if lockRide, let name = draft.attractionName {
            Text(name)
                .font(DB.displayTitle(24))
                .foregroundStyle(DB.text)
                .tracking(-0.4)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Button {
                pickingRide = true
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        MonoLabel(text: "RIDE", color: DB.muted, tracking: 1.5, size: 10)
                        Text(draft.attractionName ?? "Choose a ride")
                            .font(DB.heading(17, weight: .semibold))
                            .foregroundStyle(draft.attractionName == nil ? DB.amber : DB.text)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DB.muted)
                }
                .padding(16)
                .background(cardBackground)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(draft.attractionName.map { "Ride: \($0). Change" } ?? "Choose a ride")
            .accessibilityIdentifier("llEdit.ride")
        }
    }

    private var windowCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            MonoLabel(text: "RETURN WINDOW", color: DB.muted, tracking: 1.5, size: 10)
            DatePicker("Opens", selection: Binding(
                get: { draft.start },
                set: { newStart in
                    let length = endTouched ? draft.end.timeIntervalSince(draft.start) : LightningLaneBooking.standardWindow
                    timesTouched = true
                    draft.timesAreTheCurrentOffer = false
                    draft.start = newStart
                    draft.end = newStart.addingTimeInterval(max(60, length))
                }
            ))
            .accessibilityIdentifier("llEdit.start")
            DatePicker("Ends", selection: Binding(
                get: { draft.end },
                set: { newEnd in
                    endTouched = true
                    timesTouched = true
                    draft.timesAreTheCurrentOffer = false
                    draft.end = Self.end(newEnd, after: draft.start)
                }
            ), displayedComponents: .hourAndMinute)
            .accessibilityIdentifier("llEdit.end")
            if draft.timesAreTheCurrentOffer {
                Text("Filled in with the return time on offer right now. Set your own if you booked earlier.")
                    .font(.system(size: 12))
                    .foregroundStyle(DB.amber)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("llEdit.offerNote")
            }
        }
        .font(DB.heading(15, weight: .medium))
        .foregroundStyle(DB.text)
        .tint(accent)
        .environment(\.timeZone, parkZone)
        .padding(16)
        .background(cardBackground)
    }

    /// The end picker only sets a time of day. Put it on the start's day,
    /// or the day after when the window runs past midnight.
    static func end(_ picked: Date, after start: Date,
                    calendar: Calendar = LightningLaneBooking.parkCalendar) -> Date {
        let time = calendar.dateComponents([.hour, .minute], from: picked)
        let sameDay = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: start) ?? picked
        return sameDay > start ? sameDay : (calendar.date(byAdding: .day, value: 1, to: sameDay) ?? sameDay)
    }

    private var saveButton: some View {
        Button {
            onSave(draft)
            dismiss()
        } label: {
            Text(draft.attractionId == nil ? "Choose a ride first" : "Save")
                .font(DB.heading(16, weight: .semibold))
                .foregroundStyle(Color(hex: 0x0A0B0D))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(draft.attractionId == nil ? DB.muted : DB.amber)
                )
        }
        .buttonStyle(.plain)
        .disabled(draft.attractionId == nil)
        .accessibilityIdentifier("llEdit.save")
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(DB.card)
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.05), lineWidth: 1)
            )
    }
}

// MARK: - Ride picker

/// Pick the ride a window is for. Rides handing out Lightning Lane times
/// today come first.
struct LightningLaneRidePicker: View {
    let onPick: (Attraction, Int) -> Void

    @State private var parkId: Int
    @State private var search = ""
    @EnvironmentObject private var viewModel: WaitTimeViewModel

    init(parkId: Int, onPick: @escaping (Attraction, Int) -> Void) {
        _parkId = State(initialValue: parkId)
        self.onPick = onPick
    }

    /// Rides in the chosen park, Lightning Lane rides first, without the
    /// single-rider lines that share a ride's name.
    static func rides(in all: [Attraction], matching search: String) -> [Attraction] {
        let query = StaticData.normalizeAttractionName(search)
        return all
            .filter { StaticData.singleRiderParentId[$0.id] == nil }
            .filter { query.isEmpty || StaticData.normalizeAttractionName($0.name).contains(query) }
            .sorted {
                let left = $0.returnTime != nil, right = $1.returnTime != nil
                return left != right ? left : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
    }

    private var rides: [Attraction] {
        let live = viewModel.attractionsByPark[parkId] ?? []
        return Self.rides(in: live.isEmpty ? StaticData.getStaticAttractions(for: parkId) : live, matching: search)
    }

    var body: some View {
        ZStack {
            DB.bg.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    MonoLabel(text: "CHOOSE A RIDE", color: DB.amber)
                    parkChips
                    TextField("Search rides", text: $search)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 15))
                        .foregroundStyle(DB.text)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DB.card))
                        .accessibilityIdentifier("llPicker.search")
                    LazyVStack(spacing: 0) {
                        ForEach(rides) { ride in
                            Button {
                                onPick(ride, parkId)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: ride.returnTime == nil ? "circle" : "bolt.fill")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(ride.returnTime == nil ? DB.dim : DB.green)
                                        .frame(width: 20)
                                    Text(ride.name)
                                        .font(DB.heading(15, weight: .medium))
                                        .foregroundStyle(DB.text)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 4)
                                }
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("llPicker.ride.\(ride.id)")
                            Rectangle().fill(DB.line).frame(height: 1)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
        }
        .toolbarBackground(DB.bg, for: .navigationBar)
    }

    private var parkChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LightningLaneBooking.parkIds, id: \.self) { id in
                    let selected = id == parkId
                    Button {
                        parkId = id
                    } label: {
                        Text(DB.terminalCode(for: id))
                            .font(DB.mono(12, weight: .semibold))
                            .tracking(1.5)
                            .foregroundStyle(selected ? Color(hex: 0x0A0B0D) : DB.text)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(selected ? DB.accent(for: id) : DB.card))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(StaticData.parkIdToName[id] ?? "Park")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
}

extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .upMirrored: self = .upMirrored
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}

// MARK: - Screenshot review

/// What came out of one screenshot.
struct LightningLaneImportResult: Identifiable {
    let id = UUID()
    var drafts: [LightningLaneDraft]
    /// The park-local day the windows were placed on.
    var day: Date

    /// Rides a screenshot's windows can belong to.
    static func catalog() -> [LightningLaneImportParser.Ride] {
        LightningLaneBooking.parkIds.flatMap { parkId in
            StaticData.getStaticAttractions(for: parkId)
                .filter { StaticData.singleRiderParentId[$0.id] == nil }
                .map { LightningLaneImportParser.Ride(id: $0.id, name: $0.name, parkId: parkId) }
        }
    }

    /// Windows from screen text, placed on the day the screen names, or
    /// today when it names none.
    static func from(lines: [String], rides: [LightningLaneImportParser.Ride], now: Date = Date()) -> LightningLaneImportResult {
        let calendar = LightningLaneBooking.parkCalendar
        let day = LightningLaneImportParser.day(in: lines, today: now) ?? calendar.startOfDay(for: now)
        let drafts = LightningLaneImportParser.candidates(fromLines: lines, rides: rides).map { candidate in
            let window = candidate.window(onDay: day, calendar: calendar)
            return LightningLaneDraft(
                attractionId: candidate.attractionId, attractionName: candidate.attractionName,
                parkId: candidate.parkId, start: window.start, end: window.end, sourceText: candidate.sourceText
            )
        }
        return LightningLaneImportResult(drafts: drafts, day: day)
    }

    static func read(_ image: CGImage, orientation: CGImagePropertyOrientation = .up) async throws -> LightningLaneImportResult {
        let rides = catalog()
        let words = Set(rides.flatMap { $0.name.split(separator: " ").map(String.init) }.filter { $0.count >= 4 })
        let lines = try await LightningLaneScreenshotReader.lines(in: image, orientation: orientation, customWords: Array(words))
        return from(lines: lines, rides: rides)
    }
}

/// "Check what we read": every window from the screenshot, each one
/// switchable and editable, before anything is saved.
struct LightningLaneImportReview: View {
    let onSave: ([LightningLaneBooking]) -> Void

    @State private var drafts: [LightningLaneDraft]
    @State private var skipped: Set<UUID> = []
    @State private var day: Date
    @State private var editing: LightningLaneDraft?

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var viewModel: WaitTimeViewModel

    init(result: LightningLaneImportResult, onSave: @escaping ([LightningLaneBooking]) -> Void) {
        _drafts = State(initialValue: result.drafts)
        _day = State(initialValue: result.day)
        self.onSave = onSave
    }

    private var ready: [LightningLaneBooking] {
        drafts.filter { !skipped.contains($0.id) }.compactMap(\.booking)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                DB.bg.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        MonoLabel(text: "CHECK WHAT WE READ", color: DB.amber)
                        if drafts.isEmpty {
                            nothingFound
                        } else {
                            Text("Tap a line to fix the ride or the times. Nothing is saved until you say so.")
                                .font(.system(size: 13))
                                .foregroundStyle(DB.muted)
                                .fixedSize(horizontal: false, vertical: true)
                            dayPicker
                            rows
                            saveButton
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 24)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(DB.muted)
                }
            }
            .sheet(item: $editing) { draft in
                LightningLaneEditSheet(title: "FIX THIS ONE", draft: draft) { fixed in
                    if let index = drafts.firstIndex(where: { $0.id == fixed.id }) {
                        drafts[index] = fixed
                        skipped.remove(fixed.id)
                    }
                }
                .environmentObject(viewModel)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var nothingFound: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("No return windows found in that image.")
                .font(DB.heading(16, weight: .semibold))
                .foregroundStyle(DB.text)
            Text("It works best on a screenshot of your Lightning Lane plans that shows each ride with its time range, like 1:10 PM – 2:10 PM. You can still add a window by hand.")
                .font(.system(size: 13))
                .foregroundStyle(DB.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                let draft = LightningLaneDraft.new(parkId: LightningLaneBooking.parkIds[0])
                drafts = [draft]
                editing = draft
            } label: {
                Text("Add one by hand")
                    .font(DB.heading(15, weight: .semibold))
                    .foregroundStyle(DB.amber)
            }
            .buttonStyle(.plain)
        }
        .accessibilityIdentifier("llReview.empty")
    }

    private var dayPicker: some View {
        DatePicker("Day", selection: Binding(
            get: { day },
            set: { newDay in
                let calendar = LightningLaneBooking.parkCalendar
                let shift = calendar.startOfDay(for: newDay).timeIntervalSince(calendar.startOfDay(for: day))
                day = newDay
                drafts = drafts.map { draft in
                    var moved = draft
                    moved.start = draft.start.addingTimeInterval(shift)
                    moved.end = draft.end.addingTimeInterval(shift)
                    return moved
                }
            }
        ), displayedComponents: .date)
        .font(DB.heading(15, weight: .medium))
        .foregroundStyle(DB.text)
        .tint(DB.amber)
        .environment(\.timeZone, LightningLaneBooking.parkTimeZone)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(DB.card))
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(drafts.enumerated()), id: \.element.id) { index, draft in
                let on = !skipped.contains(draft.id) && draft.attractionId != nil
                HStack(spacing: 10) {
                    Button {
                        if skipped.contains(draft.id) { skipped.remove(draft.id) } else { skipped.insert(draft.id) }
                    } label: {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(on ? DB.green : DB.muted)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .disabled(draft.attractionId == nil)
                    .accessibilityLabel(on ? "Leave this one out" : "Include this one")

                    Button {
                        editing = draft
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(draft.attractionName ?? "Choose a ride")
                                    .font(DB.heading(14, weight: .medium))
                                    .foregroundStyle(draft.attractionName == nil ? DB.amber : DB.text)
                                    .multilineTextAlignment(.leading)
                                Text(draft.windowText)
                                    .font(DB.mono(12, weight: .semibold))
                                    .foregroundStyle(DB.text)
                                if let source = draft.sourceText {
                                    Text("READ: \(source)")
                                        .font(DB.mono(9))
                                        .tracking(0.8)
                                        .foregroundStyle(DB.dim)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "pencil")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(DB.muted)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("llReview.row")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                if index < drafts.count - 1 {
                    Rectangle().fill(DB.line).frame(height: 1)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(DB.card))
    }

    private var saveButton: some View {
        let count = ready.count
        return Button {
            onSave(ready)
            dismiss()
        } label: {
            Text(count == 0 ? "Nothing to save yet" : (count == 1 ? "Save 1 Lightning Lane" : "Save \(count) Lightning Lanes"))
                .font(DB.heading(16, weight: .semibold))
                .foregroundStyle(Color(hex: 0x0A0B0D))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(count == 0 ? DB.muted : DB.amber))
        }
        .buttonStyle(.plain)
        .disabled(count == 0)
        .accessibilityIdentifier("llReview.save")
    }
}
