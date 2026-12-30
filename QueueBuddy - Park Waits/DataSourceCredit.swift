import SwiftUI

/// The two wait-time sources. Both ask for a visible "Powered by" credit
/// that links to their site: themeparks.wiki/terms and
/// queue-times.com/pages/api. The wording is theirs, so it keeps their
/// capitals where the rest of the board is uppercase.
enum WaitDataSource: CaseIterable, Identifiable {
    case themeParksWiki
    case queueTimes

    var id: Self { self }

    var credit: String {
        switch self {
        case .themeParksWiki: return "Powered by ThemeParks.wiki"
        case .queueTimes:     return "Powered by Queue-Times.com"
        }
    }

    var url: URL {
        switch self {
        case .themeParksWiki: return URL(string: "https://themeparks.wiki")!
        case .queueTimes:     return URL(string: "https://queue-times.com/")!
        }
    }
}

/// Tappable credits for the screens that show wait times. Every park
/// reads ThemeParks.wiki first and falls back to Queue-Times, so both are
/// always credited.
struct DataSourceCredits: View {
    var alignment: HorizontalAlignment = .center

    @Environment(\.openURL) private var openURL

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { links }
            VStack(alignment: alignment, spacing: 8) { links }
        }
    }

    private var links: some View {
        ForEach(WaitDataSource.allCases) { source in
            // A borderless Button, not a Link: two links in one Settings
            // row would otherwise both fire on a tap anywhere in the row.
            Button {
                openURL(source.url)
            } label: {
                HStack(spacing: 4) {
                    Text(source.credit)
                        .underline()
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 9, weight: .semibold))
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(DB.muted)
                .lineLimit(1)
                .fixedSize()
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(source.credit)
            .accessibilityHint("Opens the website")
            .accessibilityAddTraits(.isLink)
        }
    }
}
