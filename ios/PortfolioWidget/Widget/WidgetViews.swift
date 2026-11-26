import SwiftUI
import WidgetKit

// The widget has two presentations, and both are first-class:
//
// - Full colour (Default / Dark Home Screen): `WidgetBackdrop`, a deep graphite slab with a soft
//   catch-light, under light content (the scheme is pinned dark in `PortfolioWidgetView`). It sits
//   on any wallpaper instead of reading as a white box.
// - Accented (Clear / Tinted Home Screen): the system removes the backdrop, draws its own Liquid
//   Glass, and flattens every colour to one tint, keeping only alpha. So direction is never
//   colour-only (every number is signed), and fills are translucent, so the text on a pill
//   survives the flattening instead of vanishing into it.

private let kCol: CGFloat = 74   // fixed width for the two trailing columns (keeps them aligned)

private func tone(_ v: Double?) -> Color {
    guard let v else { return .secondary }
    return v >= 0 ? .green : .red
}

/// Signed percentage, tinted by direction.
struct PctText: View {
    let pct: Double?
    var size: CGFloat = 12
    var weight: Font.Weight = .semibold
    var body: some View {
        Text(Style.pct(pct))
            .font(.system(size: size, weight: weight, design: .rounded))
            .foregroundStyle(tone(pct))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.6)   // shrink rather than wrap large returns like +636.92%
            .contentTransition(.numericText(value: pct ?? 0))
    }
}

/// The widget's one capsule: a signed % on a translucent wash of its own colour.
struct PctPill: View {
    let pct: Double?
    var suffix = ""
    var size: CGFloat = 12
    var body: some View {
        Text(Style.pct(pct) + suffix)
            .font(.system(size: size, weight: .bold, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .foregroundStyle(tone(pct))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tone(pct).opacity(0.2), in: Capsule())
            .contentTransition(.numericText(value: pct ?? 0))
    }
}

/// Recommendation under the symbol. "Hold" stays quiet; anything asking for a look (Trim / Watch /
/// Exit / Accumulate) gets a tinted tag, so the exceptions stand out instead of a column of HOLDs.
/// Shape, not just colour, marks them, so they still read in Clear mode.
struct RecommendationTag: View {
    let h: Holding
    var quietHold = true   // false: say nothing for Hold (the medium row has no line to spare)
    var body: some View {
        let label = Style.shortLabel(h.classification)
        if !quietHold, label.isEmpty || h.classification == "Hold" {
            EmptyView()
        } else if label.isEmpty || h.classification == "Hold" {
            Text(label.isEmpty ? (h.name ?? "") : "Hold")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            let c = Style.color(classification: h.classification, flag: h.flag)
            Text(label)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(c)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(c.opacity(0.22), in: Capsule())
                .widgetAccentable()
        }
    }
}

struct HoldingRow: View {
    let h: Holding
    let period: Period
    var dense = false   // medium: one line per holding, no price / ₹-gain sublines
    var body: some View {
        if dense {
            HStack(spacing: 5) {
                Text(h.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                RecommendationTag(h: h, quietHold: false)
                Spacer(minLength: 4)
                PctText(pct: period.value(h)).frame(width: kCol, alignment: .trailing)
                PctPill(pct: h.returnPct, size: 11).frame(width: kCol, alignment: .trailing)
            }
        } else {
            fullRow
        }
    }

    private var fullRow: some View {
        HStack(spacing: 6) {
            // Column 1: stock + recommendation
            VStack(alignment: .leading, spacing: 2) {
                Text(h.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                RecommendationTag(h: h)
            }
            Spacer(minLength: 4)
            // Column 2: selected period return, with the current price beneath it
            VStack(alignment: .trailing, spacing: 2) {
                PctText(pct: period.value(h))
                Text("₹\(Style.price(h.ltp))")
                    .font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary).monospacedDigit()
            }
            .frame(width: kCol, alignment: .trailing)
            // Column 3: since-purchase return (the headline for a long-term investor), ₹ gain beneath
            VStack(alignment: .trailing, spacing: 2) {
                PctPill(pct: h.returnPct)
                Text(Style.rupeeShort(h.pnl))
                    .font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(width: kCol, alignment: .trailing)
        }
    }
}

/// Column labels; the period label is a tappable capsule that cycles Today → 1M → 1Y.
struct ColumnHeader: View {
    let period: Period
    var body: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 4)
            Button(intent: CyclePeriodIntent()) {
                HStack(spacing: 3) {
                    Text(period.label)
                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 7, weight: .bold))
                }
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.12), in: Capsule())
                .invalidatableContent()   // shimmers while the intent re-renders the column
            }
            .buttonStyle(.plain)
            .frame(width: kCol, alignment: .trailing)
            Text("Return")
                .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.trailing, 6)   // centre over the pill, not its edge
                .frame(width: kCol, alignment: .trailing)
        }
    }
}

/// "+0.78% today": the portfolio's own move. Leads the market line, so "me vs the market" reads
/// left to right.
struct DayChange: View {
    let pct: Double?
    var size: CGFloat = 10
    var body: some View {
        if let pct {
            Text("\(Style.pct(pct)) today")
                .font(.system(size: size, weight: .semibold, design: .rounded))
                .foregroundStyle(tone(pct))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

struct PortfolioHeader: View {
    let data: WidgetData
    var valueSize: CGFloat = 24
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center) {
                Text("₹\(Int(data.portfolio.value).formatted())")
                    .font(.system(size: valueSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .contentTransition(.numericText(value: data.portfolio.value))
                    .widgetAccentable()
                Spacer(minLength: 6)
                if let tr = data.portfolio.totalReturnPct {
                    PctPill(pct: tr, suffix: " total", size: 11)
                }
            }
            HStack(spacing: 4) {
                DayChange(pct: data.portfolio.dayChangePct)
                if data.portfolio.dayChangePct != nil, data.market != nil {
                    Text("·").font(.system(size: 9)).foregroundStyle(.secondary)
                }
                // Is everything red, or just my stocks? Answered without leaving the home screen.
                MarketLine(market: data.market)
                Spacer(minLength: 4)
                if let a = data.portfolio.attentionCount, a > 0 {
                    Text("\(a) to review")
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(.orange)
                        .lineLimit(1)
                        .widgetAccentable()
                }
            }
        }
    }
}

/// "Prices as of 15:20", or the dated stale line when the refresh failed.
struct Footer: View {
    let data: WidgetData
    let stale: Bool
    var body: some View {
        if stale {
            StaleLine(data: data)
        } else {
            let t = MarketClock.shortTime(data.pricesAsOf)
            if !t.isEmpty {
                Text("Prices as of \(t)")
                    .font(.system(size: 8, weight: .medium)).foregroundStyle(.tertiary)
            }
        }
    }
}

struct ListView: View {
    let data: WidgetData
    let period: Period
    let maxRows: Int
    var compact = false   // medium: smaller hero, no footer, so three rows fit
    var stale = false
    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            PortfolioHeader(data: data, valueSize: compact ? 19 : 24)
            ColumnHeader(period: period)
            // Rows share the height (capped), so a short list doesn't leave a hole at the bottom
            // and a long one compresses rather than clipping.
            VStack(spacing: 0) {
                ForEach(data.holdings.prefix(maxRows)) { h in
                    HoldingRow(h: h, period: period, dense: compact)
                        .frame(maxHeight: compact ? 24 : 40)
                }
            }
            if !compact || stale {
                Spacer(minLength: 0)
                Footer(data: data, stale: stale)
            }
        }
    }
}

struct SmallView: View {
    let data: WidgetData
    var stale = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("₹\(Int(data.portfolio.value).formatted())")
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
                .contentTransition(.numericText(value: data.portfolio.value))
                .widgetAccentable()
            if let tr = data.portfolio.totalReturnPct {
                PctPill(pct: tr, suffix: " total", size: 11)
            }
            DayChange(pct: data.portfolio.dayChangePct, size: 11)
            MarketLine(market: data.market, size: 10, compact: true)
            Spacer(minLength: 2)
            if let a = data.portfolio.attentionCount {
                Text(a > 0 ? "\(a) need attention" : "All clear")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(a > 0 ? .orange : .green)
                    .widgetAccentable()
            }
            // Stale takes the last line's slot, so the small widget's height doesn't grow.
            if stale {
                StaleLine(data: data, compact: true)
            } else if let first = data.holdings.first(where: { $0.classification == "Trim Candidate" || $0.classification == "Exit Candidate" }) {
                Text("\(first.symbol): \(first.classification ?? "")")
                    .font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Replaces the "Prices as of" footer when the refresh failed and the widget is showing its last
/// cached payload. Dated, so days-old numbers can't pass for today's.
struct StaleLine: View {
    let data: WidgetData
    var compact = false
    var body: some View {
        let t = MarketClock.shortStamp(data.pricesAsOf ?? data.asOf)
        let lead = compact ? "Stale" : "Couldn't refresh"
        Label(t.isEmpty ? lead : "\(lead) · data from \(t)", systemImage: "wifi.exclamationmark")
            .font(.system(size: 8, weight: .semibold))
            .foregroundStyle(.orange)
            .lineLimit(1).minimumScaleFactor(0.7)
            .widgetAccentable()
    }
}

struct ErrorView: View {
    let message: String
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 18)).foregroundStyle(.orange)
                .widgetAccentable()
            Text(message)
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Full-colour backdrop: a deep graphite gradient with a soft top-leading catch-light, a dark
/// "glass slab" that holds up on any wallpaper. In Clear / Tinted Home Screen modes the system
/// removes it and draws its own Liquid Glass, so this only shows in Default / Dark.
struct WidgetBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.15, green: 0.19, blue: 0.26), Color(red: 0.05, green: 0.06, blue: 0.09)],
                startPoint: .top, endPoint: .bottom)
            RadialGradient(
                colors: [Color.white.opacity(0.13), .clear],
                center: UnitPoint(x: 0.12, y: 0), startRadius: 0, endRadius: 260)
        }
    }
}
