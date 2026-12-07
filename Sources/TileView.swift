import SwiftUI

struct TileView: View {
    @ObservedObject var model: VisitsModel
    @ObservedObject var siteStore: SiteStore
    let settings: TileSettings
    var showHandle = true

    @State private var isHoveringTile = false
    @State private var hoveredSiteID: UUID?

    private var isLightBg: Bool { settings.background.luminance > 0.55 }
    private var ink: Color { settings.foreground.color }
    private var accent: Color {
        if settings.font == .terminal {
            return Color(red: 0.37, green: 0.96, blue: 0.78)
        }
        return isLightBg ? Color(red: 0.0, green: 0.44, blue: 0.89) : Color(red: 0.32, green: 0.85, blue: 0.62)
    }

    var body: some View {
        let sites = siteStore.enabledSites
        let readings: [(site: TrackedSite, reading: SiteReading?)] = sites.map { ($0, model.snapshot?.reading(for: $0)) }
        let totalToday = readings.reduce(0) { $0 + ($1.reading?.today ?? 0) }
        let maxToday = max(1, readings.map { $0.reading?.today ?? 0 }.max() ?? 1)

        GeometryReader { geometry in
            let scale = min(2.0, max(0.88, min(geometry.size.width / 360, geometry.size.height / 196)))
            let todayWidth = 52 * scale
            let historyWidth = 60 * scale

            VStack(alignment: .leading, spacing: 8 * scale) {
                // Header: App Icon + Title + Rolling Total Today Pill + Hover Quick Actions
                HStack(spacing: 8 * scale) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 22 * scale, height: 22 * scale)
                        .clipShape(RoundedRectangle(cornerRadius: 6 * scale, style: .continuous))
                        .accessibilityHidden(true)

                    Text("WebTickr")
                        .font(font(13 * scale, .bold))
                        .tracking(-0.2)

                    if !sites.isEmpty {
                        Text("\(totalToday.formatted()) today")
                            .font(font(10 * scale, .semibold))
                            .monospacedDigit()
                            .contentTransition(.numericText(value: Double(totalToday)))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 8 * scale)
                            .padding(.vertical, 3 * scale)
                            .background(accent.opacity(isLightBg ? 0.12 : 0.16), in: Capsule())
                    }

                    Spacer(minLength: 2)

                    if isHoveringTile {
                        HStack(spacing: 4 * scale) {
                            hoverIconButton(systemName: "arrow.clockwise", label: "Refresh", scale: scale) {
                                model.refresh()
                            }
                            hoverIconButton(systemName: "slider.horizontal.3", label: "Settings", scale: scale) {
                                NSApp.sendAction(Selector(("showSettings")), to: NSApp.delegate, from: nil)
                            }
                        }
                        .transition(.opacity)
                    } else {
                        column("TODAY", width: todayWidth, scale: scale)
                        column("ALL TIME", width: historyWidth, scale: scale)
                            .help(historyDescription)
                    }
                }

                Rectangle().fill(ink.opacity(0.12)).frame(height: 1)

                if sites.isEmpty {
                    Spacer(minLength: 4)
                    VStack(spacing: 6 * scale) {
                        Text("No websites enabled")
                            .font(font(11.5 * scale, .semibold))
                        Text("Open Settings -> Websites to add your first domain.")
                            .font(font(10 * scale, .regular))
                            .foregroundStyle(ink.opacity(0.65))
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    Spacer(minLength: 4)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 3 * scale) {
                            ForEach(readings, id: \.site.id) { entry in
                                siteRow(
                                    site: entry.site,
                                    reading: entry.reading,
                                    maxToday: maxToday,
                                    todayWidth: todayWidth,
                                    historyWidth: historyWidth,
                                    scale: scale
                                )
                            }
                        }
                    }
                }

                // Subtle Footer Status Bar
                HStack(spacing: 5 * scale) {
                    Circle()
                        .fill(model.status.hasPrefix("Updated") ? accent : Color.orange)
                        .frame(width: 5 * scale, height: 5 * scale)
                        .accessibilityHidden(true)
                    Text(model.status)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(siteStore.activeProvidersSummary)
                        .lineLimit(1)
                }
                .font(font(8.5 * scale, .medium))
                .foregroundStyle(ink.opacity(0.58))
                .padding(.trailing, showHandle && !settings.resizingLocked ? 14 : 0)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 16 * scale)
            .padding(.vertical, 13 * scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { surface }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isLightBg ? 0.85 : 0.26),
                            ink.opacity(0.08)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottomTrailing) {
            if showHandle && !settings.resizingLocked {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(ink.opacity(isHoveringTile ? 0.55 : 0.25))
                    .padding(10)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.16)) {
                isHoveringTile = hovering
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

    private func siteRow(
        site: TrackedSite,
        reading: SiteReading?,
        maxToday: Int,
        todayWidth: CGFloat,
        historyWidth: CGFloat,
        scale: CGFloat
    ) -> some View {
        let isHovered = hoveredSiteID == site.id
        let todayVal = reading?.today ?? 0
        let share = todayVal > 0 ? max(0.06, Double(todayVal) / Double(maxToday)) : 0
        let dotColor: Color = site.source.shortBadge == "CF" ? .orange : .blue

        return Button {
            if let url = URL(string: "https://\(site.host)") {
                NSWorkspace.shared.open(url)
            }
        } label: {
            ZStack(alignment: .leading) {
                if share > 0 {
                    GeometryReader { g in
                        RoundedRectangle(cornerRadius: 7 * scale, style: .continuous)
                            .fill(accent.opacity(isLightBg ? 0.08 : 0.11))
                            .frame(width: g.size.width * share)
                    }
                }

                HStack(spacing: 7 * scale) {
                    Circle()
                        .fill(dotColor.opacity(0.85))
                        .frame(width: 5.5 * scale, height: 5.5 * scale)
                        .accessibilityHidden(true)

                    Text(site.host)
                        .font(font(11.5 * scale, .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    Spacer(minLength: 4)

                    count(reading?.today, label: "Today", width: todayWidth, scale: scale, color: accent)
                    count(reading?.allTime, label: "All Time", width: historyWidth, scale: scale, color: ink.opacity(0.88))
                }
                .padding(.horizontal, 7 * scale)
                .frame(height: 24 * scale)
            }
            .background(
                RoundedRectangle(cornerRadius: 8 * scale, style: .continuous)
                    .fill(ink.opacity(isHovered ? (isLightBg ? 0.07 : 0.10) : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in
            hoveredSiteID = over ? site.id : (hoveredSiteID == site.id ? nil : hoveredSiteID)
        }
        .help("Click to open https://\(site.host)")
        .accessibilityElement(children: .combine)
    }

    private func hoverIconButton(systemName: String, label: String, scale: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10 * scale, weight: .semibold))
                .foregroundStyle(ink.opacity(0.85))
                .frame(width: 22 * scale, height: 22 * scale)
                .background(ink.opacity(0.10), in: Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var surface: some View {
        if settings.glass {
            if #available(macOS 26.0, *) {
                Color.clear
                    .glassEffect(.regular.tint(settings.background.color), in: .rect(cornerRadius: 24))
                    .overlay {
                        settings.background.color.opacity(settings.glassOpacity)
                    }
            } else {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay {
                        settings.background.color.opacity(settings.glassOpacity)
                    }
            }
        } else {
            LinearGradient(
                colors: [settings.background.color.opacity(0.95), settings.background.color],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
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
            .font(font(8.5 * scale, .bold))
            .tracking(0.5)
            .foregroundStyle(ink.opacity(0.55))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: width, alignment: .trailing)
            .accessibilityHidden(true)
    }

    private func count(_ value: Int?, label: String, width: CGFloat, scale: CGFloat, color: Color) -> some View {
        Text(value?.formatted() ?? "-")
            .font(font(12 * scale, .semibold))
            .monospacedDigit()
            .contentTransition(.numericText(value: Double(value ?? 0)))
            .foregroundStyle((value ?? 0) > 0 ? color : ink.opacity(0.45))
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
