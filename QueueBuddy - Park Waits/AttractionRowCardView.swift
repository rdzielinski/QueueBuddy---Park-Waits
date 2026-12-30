import SwiftUI

/// Departure-board attraction row. Name + land/type metadata on the left,
/// wait chip on the right. Uses the land's route color when provided.
struct AttractionRowCardView: View {
    let attraction: Attraction
    var routeColor: Color? = nil
    var showMetaLine: Bool = true
    @EnvironmentObject var viewModel: WaitTimeViewModel
    @ObservedObject private var rideLog = RideLogStore.shared
    @ObservedObject private var lightningLanes = LightningLaneStore.shared

    private var isClosed: Bool {
        attraction.is_open == false ||
        attraction.status?.lowercased() == "closed" ||
        attraction.status?.lowercased() == "down"
    }

    private var metaLine: String {
        var parts: [String] = []
        if let type = attraction.type, !type.isEmpty {
            parts.append(type.uppercased())
        }
        if let minHeight = attraction.min_height_inches, minHeight > 0 {
            parts.append("\(minHeight)\"+")
        }
        return parts.joined(separator: " · ")
    }

    private var isHot: Bool {
        guard let wait = attraction.wait_time, attraction.is_open == true else { return false }
        return wait >= 60
    }

    /// Single-rider lanes are returned by the API as their own "… Single
    /// Rider" rows. Match on the name so this works for both live data and
    /// any single-rider entry not yet in StaticData.
    private var isSingleRider: Bool {
        attraction.name.localizedCaseInsensitiveContains("single rider")
    }

    /// Minutes under the user's personal best, when the current wait beats it.
    private var underPersonalBest: Int? {
        guard !isClosed, case .beats(let minutes) = rideLog.standing(for: attraction) else { return nil }
        return minutes
    }

    /// The user's own Lightning Lane window for this ride, while it is
    /// today and still to come or open.
    private var myLightningLane: LightningLaneBooking? {
        let now = Date()
        guard let booking = lightningLanes.booking(forAttraction: attraction.id, at: now),
              booking.isActive(at: now),
              LightningLaneBooking.parkCalendar.isDate(booking.start, inSameDayAs: now) else { return nil }
        return booking
    }

    private var trendDelta: Int? {
        WaitHistoryStore.shared.recentTrend(for: attraction.id)
    }

    private var trendArrow: (symbol: String, color: Color)? {
        guard attraction.is_open == true, !isClosed else { return nil }
        guard let delta = trendDelta else { return nil }
        if delta >= 5 { return ("arrow.up.right", DB.red) }
        if delta <= -5 { return ("arrow.down.right", DB.green) }
        return nil
    }

    private var sparklineSamples: [WaitHistoryStore.Sample] {
        WaitHistoryStore.shared.history(for: attraction.id)
    }

    private var sparklineTone: Color {
        guard !isClosed else { return DB.muted }
        return DB.waitTone(for: attraction.wait_time)
    }

    /// Row width, for dropping the sparkline in narrow panes (Duo
    /// two-pane, cover screen) so the ride name gets the room.
    @State private var rowWidth: CGFloat = .infinity

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let routeColor {
                RouteStripe(color: routeColor, width: 14)
            }

            AttractionGlyph(
                attractionId: attraction.id,
                attractionType: attraction.type,
                tint: routeColor ?? DB.amber,
                size: 26
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if isHot {
                        Text("▲")
                            .font(DB.mono(13, weight: .bold))
                            .foregroundStyle(DB.red)
                    }
                    if isSingleRider {
                        SingleRiderBadge()
                    }
                    Text(attraction.name)
                        .font(DB.heading(15, weight: .medium))
                        .foregroundStyle(DB.text)
                        .tracking(-0.2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                // The personal-best flag sits on this second line so the
                // ride name keeps its room on narrow screens.
                if underPersonalBest != nil || myLightningLane != nil || (showMetaLine && !metaLine.isEmpty) {
                    HStack(spacing: 6) {
                        if let myLightningLane {
                            LightningLaneBadge(booking: myLightningLane)
                        }
                        if underPersonalBest != nil {
                            PersonalBestBadge()
                        }
                        if showMetaLine && !metaLine.isEmpty {
                            Text(metaLine)
                                .font(DB.mono(10))
                                .tracking(1.5)
                                .foregroundStyle(DB.muted)
                                .lineLimit(1)
                        }
                    }
                }
            }

            Spacer(minLength: 8)

            if let trend = trendArrow {
                Image(systemName: trend.symbol)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(trend.color)
                    .accessibilityLabel(trend.symbol.contains("up") ? "Wait rising" : "Wait dropping")
            }

            if sparklineSamples.count >= 3, rowWidth >= 360 {
                MiniSparkline(samples: sparklineSamples, tone: sparklineTone)
                    .frame(width: 44, height: 18)
            }

            WaitChip(
                wait: attraction.wait_time,
                isOpen: attraction.is_open ?? true,
                status: attraction.status
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { rowWidth = $0 }
        .opacity(isClosed ? 0.55 : 1)
        // Make the whole row tappable. With `.buttonStyle(.plain)` a
        // NavigationLink only hit-tests its opaque content, so a tap on the
        // empty middle of a wide (iPad) row fell through to the ScrollView.
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rowAccessibilityLabel)
        .accessibilityIdentifier("attraction.\(attraction.id)")
    }

    private var rowAccessibilityLabel: String {
        var parts = [attraction.name]
        if isClosed {
            parts.append("Closed")
        } else if let wait = attraction.wait_time {
            parts.append(wait == 0 ? "Walk-on" : "\(wait) minute wait")
        }
        if let under = underPersonalBest {
            parts.append("\(under) minutes under your personal best")
        }
        if let type = attraction.type { parts.append(type) }
        if let trend = trendArrow {
            parts.append(trend.symbol.contains("up") ? "wait rising" : "wait dropping")
        }
        if let minH = attraction.min_height_inches, minH > 0 {
            parts.append("minimum height \(minH) inches")
        }
        return parts.joined(separator: ", ")
    }
}

/// Compact "at a glance" marker for single-rider lanes. Sits next to the
/// ride name so a single-rider row is distinguishable even when the long
/// "… Single Rider" name truncates.
private struct SingleRiderBadge: View {
    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "person.fill")
            Text("SOLO")
        }
        .font(DB.mono(9, weight: .bold))
        .foregroundStyle(DB.solo)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(Capsule().fill(DB.solo.opacity(0.16)))
        .overlay(Capsule().stroke(DB.solo.opacity(0.45), lineWidth: 1))
        .fixedSize()
        .accessibilityLabel("Single rider line")
    }
}
