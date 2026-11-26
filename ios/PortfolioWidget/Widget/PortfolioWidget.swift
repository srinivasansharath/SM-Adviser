import SwiftUI
import WidgetKit

struct PortfolioEntry: TimelineEntry {
    let date: Date
    let data: WidgetData?
    let error: String?
    let period: Period
    /// True when the live fetch failed and `data` is the last cached payload.
    var stale = false
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> PortfolioEntry {
        PortfolioEntry(date: Date(), data: .sample, error: nil, period: PeriodStore.current)
    }

    func getSnapshot(in context: Context, completion: @escaping (PortfolioEntry) -> Void) {
        // Previews/gallery use sample data to render instantly.
        completion(PortfolioEntry(date: Date(), data: .sample, error: nil, period: PeriodStore.current))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PortfolioEntry>) -> Void) {
        Task {
            let result = await PortfolioService.fetch()
            let entry: PortfolioEntry
            if result.data == nil, let cached = PortfolioService.cached() {
                // Server unreachable (VPN dropped after an iOS update, offline, server down): keep
                // the last good payload on screen, marked stale and dated, instead of blanking the
                // widget. Same stale-while-revalidate the app does.
                entry = PortfolioEntry(date: Date(), data: cached, error: result.error,
                                       period: PeriodStore.current, stale: true)
            } else {
                entry = PortfolioEntry(date: Date(), data: result.data, error: result.error, period: PeriodStore.current)
            }
            // Brisk (~15 min) while the market is open so "today" stays near-live; relaxed otherwise.
            completion(Timeline(entries: [entry], policy: .after(MarketClock.nextRefresh())))
        }
    }
}

struct PortfolioWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PortfolioEntry

    var body: some View {
        Group {
            if let data = entry.data {
                switch family {
                case .systemSmall: SmallView(data: data, stale: entry.stale)
                case .systemLarge: ListView(data: data, period: entry.period, maxRows: 8, stale: entry.stale)
                default: ListView(data: data, period: entry.period, maxRows: 3, compact: true, stale: entry.stale)
                }
            } else {
                ErrorView(message: entry.error ?? "No data")
            }
        }
        // Light-on-dark in every Home Screen mode: the full-colour backdrop is a fixed dark slab,
        // and Clear / Tinted keep only alpha, where the dark scheme's secondary/tertiary give the
        // right hierarchy on glass.
        .environment(\.colorScheme, .dark)
    }
}

struct PortfolioWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PortfolioWidget", provider: Provider()) { entry in
            PortfolioWidgetView(entry: entry)
                .containerBackground(for: .widget) { WidgetBackdrop() }
        }
        .configurationDisplayName("SM Adviser")
        .description("Your portfolio with Hold / Watch / Trim / Exit signals.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct PortfolioWidgetBundle: WidgetBundle {
    var body: some Widget {
        PortfolioWidget()
    }
}
