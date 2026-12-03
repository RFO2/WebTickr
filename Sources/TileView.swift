import SwiftUI

struct TileView: View {
    @ObservedObject var model: VisitsModel
    @ObservedObject var siteStore: SiteStore
    let settings: TileSettings
    var showHandle = true

    private let mint = Color(red: 0.37, green: 0.96, blue: 0.78)
    private var ink: Color { settings.foreground.color }
    private var highlight: Color { settings.foreground == TileSettings().foreground ? mint : ink }

    var body: some View {
        let sites = siteStore.enabledSites
        GeometryReader { geometry in
            let scale = min(2.2, max(0.88, min(geometry.size.width / 344, geometry.size.height / 164)))
            let todayWidth = 48 * scale
            let historyWidth = 57 * scale
            VStack(alignment: .leading, spacing: 5 * scale) {
                HStack(spacing: 7 * scale) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 23 * scale, height: 23 * scale)
                        .accessibilityHidden(true)
                    Text("WEBTICKR")
                        .tracking(1.4)
                    Spacer(minLength: 1)
                    column("TODAY", width: todayWidth, scale: scale)
                    column("ALL TIME", width: historyWidth, scale: scale)
                        .help(historyDescription)
                }
                .font(font(12 * scale, .bold))

                Rectangle().fill(ink.opacity(0.25)).frame(height: 1)

                if sites.isEmpty {
                    Spacer(minLength: 4)
                    Text("No websites enabled. Open Settings → Websites to add one.")
                        .font(font(10 * scale, .medium))
                        .foregroundStyle(ink.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                    Spacer(minLength: 4)
                } else {
                    VStack(spacing: 0) {
                        ForEach(sites) { site in
                            let reading = model.snapshot?.reading(for: site)
                            HStack(spacing: 7 * scale) {
                                Text("www." + site.host)
                                    .font(font(10.5 * scale, .medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.72)
                                Spacer(minLength: 2)
                                count(reading?.today, label: "Today", width: todayWidth, scale: scale, color: highlight)
                                count(reading?.allTime, label: "All Time",
                                      width: historyWidth, scale: scale, color: ink)
                            }
                            .frame(height: 18 * scale)
                            .accessibilityElement(children: .combine)
                            if site.id != sites.last?.id {
                                Rectangle().fill(ink.opacity(0.12)).frame(height: 0.5)
                            }
                        }
                    }
                }

                HStack(spacing: 5 * scale) {
                    Circle().fill(model.status.hasPrefix("Updated") ? highlight : .orange)
                        .frame(width: 4 * scale, height: 4 * scale)
                        .accessibilityHidden(true)
                    Text(model.status.uppercased())
                        .lineLimit(1)
                    Spacer(minLength: 1)
                    Text(siteStore.activeProvidersSummary)
                        .lineLimit(1)
                }
                .font(font(8 * scale, .medium))
                .tracking(0.55)
                .foregroundStyle(ink.opacity(0.75))
                .padding(.trailing, showHandle && !settings.resizingLocked ? 12 : 0)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 16 * scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { surface }
        .clipShape(.rect(cornerRadius: 25))
        .overlay {
            RoundedRectangle(cornerRadius: 25)
                .strokeBorder(LinearGradient(colors: [highlight.opacity(0.56), ink.opacity(0.13)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottomTrailing) {
            if showHandle && !settings.resizingLocked {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(ink.opacity(0.62))
                    .padding(9)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Website visits")
        .contextMenu {
            Button("Websites, Sign In & Settings…") {
                NSApp.sendAction(Selector(("showSettings")), to: NSApp.delegate, from: nil)
            }
            Divider()
            Button("Refresh Counts", action: model.refresh)
            Button("Open Cloudflare Analytics") { NSWorkspace.shared.open(Analytics.dashboard) }
            Button("Open Google Analytics") { NSWorkspace.shared.open(Analytics.ga4Dashboard) }
        }
    }

    @ViewBuilder private var surface: some View {
        if settings.glass {
            Color.clear
                .glassEffect(.regular.tint(settings.background.color), in: .rect(cornerRadius: 25))
                .overlay {
                    settings.background.color.opacity(settings.glassOpacity)
                }
        } else {
            LinearGradient(colors: [settings.background.color.opacity(0.92), settings.background.color],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private var historyDescription: String {
        guard let date = model.snapshot?.earliestHistory else { return "Waiting for analytics history" }
        return "Visits since " + date.formatted(date: .abbreviated, time: .omitted)
    }

    private func font(_ size: CGFloat, _ weight: Font.Weight) -> Font {
        .system(size: size, weight: weight, design: settings.font.design)
    }

    private func column(_ title: String, width: CGFloat, scale: CGFloat) -> some View {
        Text(title)
            .font(font(8.5 * scale, .semibold))
            .tracking(0.45)
            .foregroundStyle(highlight)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: width, alignment: .trailing)
            .accessibilityHidden(true)
    }

    private func count(_ value: Int?, label: String, width: CGFloat, scale: CGFloat, color: Color) -> some View {
        Text(value?.formatted() ?? "–")
            .font(font(12 * scale, .semibold))
            .monospacedDigit()
            .contentTransition(.numericText(value: Double(value ?? 0)))
            .foregroundStyle((value ?? 0) > 0 ? color : ink.opacity(0.66))
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .frame(width: width, alignment: .trailing)
            .accessibilityLabel(label)
            .accessibilityValue(value?.formatted() ?? "Unavailable")
    }
}

struct DesktopTileView: View {
    @ObservedObject var model: VisitsModel
    @ObservedObject var siteStore: SiteStore
    @ObservedObject var preferences: TilePreferences

    var body: some View {
        TileView(model: model, siteStore: siteStore, settings: preferences.settings)
    }
}
