import SwiftUI

struct NotificationSettingView: View {
    @EnvironmentObject private var viewModel: WaitTimeViewModel
    @Environment(\.dismiss) var dismiss

    let attraction: Attraction
    @State private var thresholdMinutes: Double = Double(UserPreferences.defaultThresholdMinutes)
    @ObservedObject private var rideLog = RideLogStore.shared
    /// True while the alert is set to follow the personal best. Picking
    /// any other number turns it back into a fixed alert.
    @State private var followsBest = false

    /// The user's best for this ride and the threshold that beats it.
    private var personalBest: (best: Int, threshold: Int)? {
        guard let best = rideLog.best(for: attraction.id)?.waitMinutes,
              let threshold = RideLogStore.alertThreshold(forBest: best) else { return nil }
        return (best, threshold)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                DB.bg.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 20) {
                    MonoLabel(text: "NEW ALERT", color: DB.amber)
                    Text(attraction.name)
                        .font(DB.displayTitle(24))
                        .foregroundStyle(DB.text)
                        .tracking(-0.4)

                    VStack(alignment: .leading, spacing: 14) {
                        MonoLabel(text: "NOTIFY ME WHEN WAIT IS", color: DB.muted)
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("≤")
                                .font(DB.mono(28, weight: .bold))
                                .foregroundStyle(DB.muted)
                            FlapDigits(value: Int(thresholdMinutes), size: 56, tone: DB.amber, label: "MIN")
                        }
                        #if os(tvOS)
                        Picker("", selection: $thresholdMinutes) {
                            ForEach(Array(stride(from: 5.0, through: 120.0, by: 5.0)), id: \.self) { v in
                                Text("\(Int(v)) min").tag(v)
                            }
                        }
                        #else
                        Slider(value: $thresholdMinutes, in: 1...120, step: 5)
                            .tint(DB.amber)
                        #endif
                        presetRow
                        if let personalBest {
                            personalBestRow(personalBest)
                        }
                        HStack {
                            MonoLabel(text: "1 MIN", color: DB.dim, tracking: 1.5, size: 10)
                            Spacer()
                            MonoLabel(text: "120 MIN", color: DB.dim, tracking: 1.5, size: 10)
                        }
                    }
                    .padding(16)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(DB.card)
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(Color.white.opacity(0.05), lineWidth: 1)
                            )
                    )

                    Button {
                        if followsBest, personalBest != nil {
                            viewModel.addPersonalBestAlert(for: attraction)
                        } else {
                            viewModel.addNotification(for: attraction, threshold: Int(thresholdMinutes))
                        }
                        dismiss()
                    } label: {
                        Text("Save Notification")
                            .font(DB.heading(16, weight: .semibold))
                            .foregroundStyle(Color(hex: 0x0A0B0D))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(DB.amber)
                            )
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(DB.muted)
                }
            }
            .swipeBackEnabled()
            .onAppear {
                if let pref = viewModel.notificationPreferences.first(where: { $0.id == attraction.id }) {
                    thresholdMinutes = Double(pref.thresholdMinutes)
                    followsBest = pref.followsPersonalBest == true && personalBest != nil
                }
            }
            .onChange(of: thresholdMinutes) { _, newValue in
                // Moving the slider or tapping a preset detaches the alert
                // from the personal best.
                if followsBest, Int(newValue) != personalBest?.threshold { followsBest = false }
            }
        }
    }

    private func personalBestRow(_ personalBest: (best: Int, threshold: Int)) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                followsBest = true
                thresholdMinutes = Double(personalBest.threshold)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "medal.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text("BEAT MY BEST · \(personalBest.best) MIN")
                        .font(DB.mono(11, weight: .semibold))
                        .tracking(1.2)
                }
                .foregroundStyle(followsBest ? Color(hex: 0x0A0B0D) : DB.text)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(followsBest ? DB.amber : Color.white.opacity(0.06))
                        .overlay(Capsule().stroke(DB.amber.opacity(0.25), lineWidth: 1))
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("alert.beatMyBest")
            .accessibilityLabel("Alert me when the wait drops below my personal best of \(personalBest.best) minutes")
            if followsBest {
                Text("Follows your personal best. It moves when you log a faster ride.")
                    .font(.system(size: 12))
                    .foregroundStyle(DB.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var presetRow: some View {
        HStack(spacing: 8) {
            ForEach([15, 30, 45, 60], id: \.self) { minutes in
                Button {
                    thresholdMinutes = Double(minutes)
                } label: {
                    Text("\(minutes)m")
                        .font(DB.mono(11, weight: .semibold))
                        .foregroundStyle(Int(thresholdMinutes) == minutes ? Color(hex: 0x0A0B0D) : DB.text)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            Capsule()
                                .fill(Int(thresholdMinutes) == minutes ? DB.amber : Color.white.opacity(0.06))
                                .overlay(Capsule().stroke(DB.amber.opacity(0.25), lineWidth: 1))
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Set alert threshold to \(minutes) minutes")
            }
        }
    }
}
