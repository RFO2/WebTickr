import SwiftUI

// RFO2: UI-layer sorting helper kept in TileView so VisitsModel stays decoupled from TilePreferences.
extension VisitsModel {
    func sortedEnabledSites(by order: TileSortOrder) -> [(site: TrackedSite, reading: SiteReading?)] {
        let base = siteStore.enabledSites.map { (site: $0, reading: snapshot?.reading(for: $0)) }
        switch order {
        case .manual:
            return base
        case .today:
            return base.sorted { ($0.reading?.today ?? -1) > ($1.reading?.today ?? -1) }
        case .allTime:
            return base.sorted { ($0.reading?.allTime ?? -1) > ($1.reading?.allTime ?? -1) }
        }
    }
}

// RFO2: Reusable smooth 7-day sparkline with gradient area fill and glowing live endpoint.
struct SparklineView: View {
    let values: [Int]
    let color: Color
    var highlighted: Bool = false
    var showEndpoint: Bool = true

    var body: some View {
        GeometryReader { geo in
            let points = normalizedPoints(in: geo.size)
            if points.count >= 2 {
                ZStack {
                    // RFO2: Soft vertical area wash beneath the sparkline curve.
                    areaPath(points: points, height: geo.size.height)
                        .fill(
                            LinearGradient(
                                colors: [
                                    color.opacity(highlighted ? 0.34 : 0.20),
                                    color.opacity(0.01)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                    // RFO2: Smooth cubic/quad stroke with subtle bloom when hovered.
                    linePath(points: points)
                        .stroke(
                            color.opacity(highlighted ? 1.0 : 0.85),
                            style: StrokeStyle(lineWidth: highlighted ? 1.8 : 1.35, lineCap: .round, lineJoin: .round)
                        )
                        .shadow(color: color.opacity(highlighted ? 0.45 : 0.18), radius: highlighted ? 4 : 2)

                    if showEndpoint, let last = points.last {
                        Circle()
                            .fill(color)
                            .frame(width: highlighted ? 4.5 : 3.5, height: highlighted ? 4.5 : 3.5)
                            .shadow(color: color.opacity(0.75), radius: 3)
                            .position(last)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func normalizedPoints(in size: CGSize) -> [CGPoint] {
        guard values.count >= 2, size.width > 2, size.height > 2 else { return [] }
        let minVal = Double(values.min() ?? 0)
        let maxVal = Double(values.max() ?? 0)
        let span = max(1.0, maxVal - minVal)
        let padY = max(2.0, size.height * 0.16)
        let usableH = max(1.0, size.height - padY * 2)
        let stepX = size.width / CGFloat(values.count - 1)

        return values.enumerated().map { idx, val in
            let normalized = maxVal == minVal ? 0.5 : (Double(val) - minVal) / span
            let x = CGFloat(idx) * stepX
            let y = size.height - padY - (CGFloat(normalized) * usableH)
            return CGPoint(x: x, y: y)
        }
    }

    private func linePath(points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for i in 1..<points.count {
            let prev = points[i - 1]
            let curr = points[i]
            let mid = CGPoint(x: (prev.x + curr.x) / 2, y: (prev.y + curr.y) / 2)
            if i == 1 {
                path.addLine(to: mid)
            } else {
                path.addQuadCurve(to: mid, control: prev)
            }
        }
        if let last = points.last {
            path.addLine(to: last)
        }
        return path
    }

    private func areaPath(points: [CGPoint], height: CGFloat) -> Path {
        var path = linePath(points: points)
        guard let first = points.first, let last = points.last else { return path }
        path.addLine(to: CGPoint(x: last.x, y: height))
        path.addLine(to: CGPoint(x: first.x, y: height))
        path.closeSubpath()
        return path
    }
}

// RFO2: Live telemetry beacon with gentle breathing halo when active or syncing.
struct LivePulseDot: View {
    let color: Color
    let active: Bool
    var size: CGFloat = 6

    @State private var pulse = false

    var body: some View {
        ZStack {
            if active {
                Circle()
                    .fill(color.opacity(pulse ? 0.0 : 0.45))
                    .frame(width: size * (pulse ? 2.5 : 1.0), height: size * (pulse ? 2.5 : 1.0))
                    .animation(.easeOut(duration: 1.9).repeatForever(autoreverses: false), value: pulse)
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size * 2.5, height: size * 2.5)
        .onAppear { pulse = true }
        .accessibilityHidden(true)
    }
}

struct TileView: View {
    @ObservedObject var model: VisitsModel
    @ObservedObject var siteStore: SiteStore
    let settings: TileSettings
    var showHandle = true
    // RFO2: Optional preference bindings so users can sort/switch layout/float directly from the tile.
    var onToggleSort: ((TileSortOrder) -> Void)? = nil
    var onSelectLayout: ((TileLayoutStyle) -> Void)? = nil
    var onToggleFloat: (() -> Void)? = nil

    @State private var isHoveringTile = false
    @State private var hoveredSiteID: UUID?

    private var isLightBg: Bool { settings.background.luminance > 0.55 }
    private var ink: Color { settings.foreground.color }
    private var accent: Color { settings.accent.color }

    var body: some View {
        let readings = model.sortedEnabledSites(by: settings.sortOrder)
        let totalToday = model.totalToday
        let totalAllTime = model.totalAllTime
        let maxToday = max(1, readings.map { $0.reading?.today ?? 0 }.max() ?? 1)
        let hoveredEntry = readings.first(where: { $0.site.id == hoveredSiteID })

        GeometryReader { geometry in
            let scale = min(1.9, max(0.84, min(geometry.size.width / 380, geometry.size.height / 218)))
            let isWideEnoughForSpark = settings.showSparklines && geometry.size.width >= 340
            let isCompact = settings.layoutStyle == .compact
            let isStudio = settings.layoutStyle == .studio && geometry.size.height >= 195 && !readings.isEmpty
            let sparkWidth: CGFloat = isWideEnoughForSpark ? (isCompact ? 34 : 46) * scale : 0
            let todayWidth: CGFloat = (isCompact ? 46 : 54) * scale
            let historyWidth: CGFloat = (isCompact ? 54 : 62) * scale

            VStack(alignment: .leading, spacing: (isCompact ? 5 : 7) * scale) {
                // RFO2: Header with App Icon, Brand, Live Status Pill, and Hover Quick Actions.
                HStack(spacing: 7 * scale) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 21 * scale, height: 21 * scale)
                        .clipShape(RoundedRectangle(cornerRadius: 6 * scale, style: .continuous))
                        .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
                        .accessibilityHidden(true)

                    Text("WebTickr")
                        .font(font(13 * scale, .bold))
                        .tracking(-0.25)

                    if !readings.isEmpty && !isStudio {
                        HStack(spacing: 4 * scale) {
                            Text("\(totalToday.formatted()) today")
                                .font(font(10 * scale, .semibold))
                                .monospacedDigit()
                                .contentTransition(.numericText(value: Double(totalToday)))
                            if settings.showDeltas, let delta = model.portfolioDeltaPercent {
                                deltaTag(delta, scale: scale * 0.92)
                            }
                        }
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8 * scale)
                        .padding(.vertical, 3 * scale)
                        .background(accent.opacity(isLightBg ? 0.12 : 0.17), in: Capsule())
                    }

                    if settings.floatAboveWindows {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8.5 * scale, weight: .bold))
                            .foregroundStyle(accent.opacity(0.85))
                            .help("Pinned above windows")
                    }

                    Spacer(minLength: 2)

                    if isHoveringTile {
                        HStack(spacing: 4 * scale) {
                            hoverIconButton(
                                systemName: "arrow.clockwise",
                                label: "Refresh Counts",
                                scale: scale,
                                spinning: model.isRefreshing
                            ) {
                                model.refresh()
                            }
                            if let onToggleFloat {
                                hoverIconButton(
                                    systemName: settings.floatAboveWindows ? "pin.slash" : "pin",
                                    label: settings.floatAboveWindows ? "Return to Desktop" : "Pin Above Windows",
                                    scale: scale,
                                    active: settings.floatAboveWindows
                                ) {
                                    onToggleFloat()
                                }
                            }
                            hoverIconButton(systemName: "slider.horizontal.3", label: "Settings", scale: scale) {
                                NSApp.sendAction(Selector(("showSettings")), to: NSApp.delegate, from: nil)
                            }
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    } else if !isStudio {
                        columnHeaders(
                            showSpark: isWideEnoughForSpark,
                            sparkWidth: sparkWidth,
                            todayWidth: todayWidth,
                            historyWidth: historyWidth,
                            scale: scale
                        )
                    }
                }

                // RFO2: Studio Hero Pulse Banner with aggregate KPI, delta pill, all-time total, and 7-day sparkline.
                if isStudio {
                    studioHeroBanner(
                        totalToday: totalToday,
                        totalAllTime: totalAllTime,
                        siteCount: readings.count,
                        scale: scale
                    )

                    HStack(spacing: 6 * scale) {
                        Text("TRACKED SITES")
                            .font(font(8 * scale, .bold))
                            .tracking(0.6)
                            .foregroundStyle(ink.opacity(0.45))
                        Spacer(minLength: 2)
                        columnHeaders(
                            showSpark: isWideEnoughForSpark,
                            sparkWidth: sparkWidth,
                            todayWidth: todayWidth,
                            historyWidth: historyWidth,
                            scale: scale
                        )
                    }
                    .padding(.horizontal, 6 * scale)
                    .padding(.top, 1 * scale)
                } else {
                    Rectangle().fill(ink.opacity(0.11)).frame(height: 1)
                }

                if readings.isEmpty {
                    Spacer(minLength: 4)
                    VStack(spacing: 6 * scale) {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 18 * scale, weight: .semibold))
                            .foregroundStyle(accent.opacity(0.85))
                        Text("No websites enabled")
                            .font(font(11.5 * scale, .semibold))
                        Text("Open Settings → Websites to connect your domains.")
                            .font(font(9.5 * scale, .regular))
                            .foregroundStyle(ink.opacity(0.65))
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    Spacer(minLength: 4)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: (isCompact ? 2 : 3.5) * scale) {
                            ForEach(readings, id: \.site.id) { entry in
                                siteRow(
                                    site: entry.site,
                                    reading: entry.reading,
                                    maxToday: maxToday,
                                    sparkWidth: sparkWidth,
                                    todayWidth: todayWidth,
                                    historyWidth: historyWidth,
                                    isCompact: isCompact,
                                    scale: scale
                                )
                            }
                        }
                    }
                }

                // RFO2: Dynamic Footer — transforms into a micro-inspector when hovering a site row.
                footerBar(hoveredEntry: hoveredEntry, totalToday: totalToday, scale: scale)
                    .padding(.trailing, showHandle && !settings.resizingLocked ? 14 : 0)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 15 * scale)
            .padding(.vertical, 12 * scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { surface }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isLightBg ? 0.88 : 0.30),
                            accent.opacity(isHoveringTile ? 0.28 : 0.10),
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
                    .foregroundStyle(ink.opacity(isHoveringTile ? 0.58 : 0.24))
                    .padding(10)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.16)) {
                isHoveringTile = hovering
                if !hovering { hoveredSiteID = nil }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Website visits")
        .contextMenu {
            Button("Websites, Sign In & Settings…") {
                NSApp.sendAction(Selector(("showSettings")), to: NSApp.delegate, from: nil)
            }
            Button("Refresh Counts", action: model.refresh)
            Divider()
            if let onSelectLayout {
                Menu("Layout Style") {
                    ForEach(TileLayoutStyle.allCases) { style in
                        Button {
                            onSelectLayout(style)
                        } label: {
                            if settings.layoutStyle == style {
                                Label(style.rawValue, systemImage: "checkmark")
                            } else {
                                Text(style.rawValue)
                            }
                        }
                    }
                }
            }
            if let onToggleSort {
                Menu("Sort Websites") {
                    ForEach(TileSortOrder.allCases) { order in
                        Button {
                            onToggleSort(order)
                        } label: {
                            if settings.sortOrder == order {
                                Label(order.rawValue, systemImage: "checkmark")
                            } else {
                                Text(order.rawValue)
                            }
                        }
                    }
                }
            }
            if let onToggleFloat {
                Button(settings.floatAboveWindows ? "Unpin from Top" : "Pin Above Windows") {
                    onToggleFloat()
                }
            }
            Divider()
            Button("Open Cloudflare Analytics") { NSWorkspace.shared.open(Analytics.dashboard) }
            Button("Open Google Analytics") { NSWorkspace.shared.open(Analytics.ga4Dashboard) }
        }
    }

    // RFO2: Studio Hero KPI Banner showing rolling Total Today, delta, Total All Time, and 7-day sparkline.
    private func studioHeroBanner(totalToday: Int, totalAllTime: Int, siteCount: Int, scale: CGFloat) -> some View {
        HStack(spacing: 10 * scale) {
            VStack(alignment: .leading, spacing: 2 * scale) {
                HStack(alignment: .firstTextBaseline, spacing: 6 * scale) {
                    Text(totalToday.formatted())
                        .font(font(22 * scale, .bold))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(totalToday)))
                        .foregroundStyle(accent)

                    if settings.showDeltas, let delta = model.portfolioDeltaPercent {
                        deltaTag(delta, scale: scale)
                    }
                }
                HStack(spacing: 6 * scale) {
                    Text("today across \(siteCount) \(siteCount == 1 ? "site" : "sites")")
                        .foregroundStyle(ink.opacity(0.62))
                    Text("·")
                        .foregroundStyle(ink.opacity(0.35))
                    Text("\(totalAllTime.formatted()) all time")
                        .monospacedDigit()
                        .foregroundStyle(ink.opacity(0.80))
                }
                .font(font(8.8 * scale, .medium))
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            if settings.showSparklines && model.portfolioDailyHistory.count >= 2 {
                VStack(alignment: .trailing, spacing: 2 * scale) {
                    SparklineView(
                        values: model.portfolioDailyHistory,
                        color: accent,
                        highlighted: isHoveringTile
                    )
                    .frame(width: 68 * scale, height: 24 * scale)

                    Text("7D TREND")
                        .font(font(7.2 * scale, .bold))
                        .tracking(0.6)
                        .foregroundStyle(ink.opacity(0.42))
                }
            }
        }
        .padding(.horizontal, 10 * scale)
        .padding(.vertical, 8 * scale)
        .background(
            RoundedRectangle(cornerRadius: 13 * scale, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            accent.opacity(isLightBg ? 0.10 : 0.14),
                            ink.opacity(isLightBg ? 0.03 : 0.05)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13 * scale, style: .continuous)
                        .strokeBorder(accent.opacity(isLightBg ? 0.18 : 0.22), lineWidth: 0.75)
                )
        )
    }

    // RFO2: Interactive column headers allowing 1-click sort toggling on TODAY and ALL TIME.
    private func columnHeaders(
        showSpark: Bool,
        sparkWidth: CGFloat,
        todayWidth: CGFloat,
        historyWidth: CGFloat,
        scale: CGFloat
    ) -> some View {
        HStack(spacing: 6 * scale) {
            if showSpark {
                column("7D", width: sparkWidth, scale: scale, sortTarget: nil)
            }
            column("TODAY", width: todayWidth, scale: scale, sortTarget: .today)
            column("ALL TIME", width: historyWidth, scale: scale, sortTarget: .allTime)
                .help(historyDescription)
        }
    }

    private func siteRow(
        site: TrackedSite,
        reading: SiteReading?,
        maxToday: Int,
        sparkWidth: CGFloat,
        todayWidth: CGFloat,
        historyWidth: CGFloat,
        isCompact: Bool,
        scale: CGFloat
    ) -> some View {
        let isHovered = hoveredSiteID == site.id
        let todayVal = reading?.today ?? 0
        let share = todayVal > 0 ? max(0.05, Double(todayVal) / Double(maxToday)) : 0
        let dotColor: Color = site.source.shortBadge == "CF" ? .orange : .blue
        let liveGain = model.recentDeltas[site.id]

        return Button {
            if let url = URL(string: "https://\(site.host)") {
                NSWorkspace.shared.open(url)
            }
        } label: {
            ZStack(alignment: .leading) {
                if settings.showTrafficBars && share > 0 {
                    GeometryReader { g in
                        RoundedRectangle(cornerRadius: 8 * scale, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        accent.opacity(isLightBg ? 0.11 : 0.15),
                                        accent.opacity(isLightBg ? 0.04 : 0.05)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: g.size.width * share)
                    }
                }

                HStack(spacing: 6 * scale) {
                    Circle()
                        .fill(dotColor.opacity(0.9))
                        .frame(width: 5.5 * scale, height: 5.5 * scale)
                        .shadow(color: dotColor.opacity(0.45), radius: 2)
                        .accessibilityHidden(true)

                    Text(site.host)
                        .font(font((isCompact ? 10.8 : 11.4) * scale, .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    if isHovered {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 8.5 * scale, weight: .bold))
                            .foregroundStyle(accent)
                            .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }

                    Spacer(minLength: 4)

                    if let liveGain, liveGain > 0 {
                        Text("+\(liveGain)")
                            .font(font(8.5 * scale, .bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5 * scale)
                            .padding(.vertical, 1.5 * scale)
                            .background(Color.green.gradient, in: Capsule())
                            .transition(.scale.combined(with: .opacity))
                    }

                    if sparkWidth > 0 {
                        if let history = reading?.dailyHistory, history.count >= 2 {
                            SparklineView(values: history, color: accent, highlighted: isHovered)
                                .frame(width: sparkWidth, height: (isCompact ? 13 : 16) * scale)
                        } else {
                            Color.clear.frame(width: sparkWidth, height: 1)
                        }
                    }

                    count(reading?.today, label: "Today", width: todayWidth, scale: scale, color: accent, isCompact: isCompact)
                    count(reading?.allTime, label: "All Time", width: historyWidth, scale: scale, color: ink.opacity(0.88), isCompact: isCompact)
                }
                .padding(.horizontal, 7 * scale)
                .frame(height: (isCompact ? 21 : 25) * scale)
            }
            .background(
                RoundedRectangle(cornerRadius: 8 * scale, style: .continuous)
                    .fill(ink.opacity(isHovered ? (isLightBg ? 0.075 : 0.11) : 0))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8 * scale, style: .continuous)
                    .strokeBorder(accent.opacity(isHovered ? 0.25 : 0), lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in
            withAnimation(.easeInOut(duration: 0.14)) {
                hoveredSiteID = over ? site.id : (hoveredSiteID == site.id ? nil : hoveredSiteID)
            }
        }
        .help(rowTooltip(site: site, reading: reading))
        .accessibilityElement(children: .combine)
    }

    // RFO2: Dynamic footer bar that reveals site-specific micro-telemetry while hovering a row.
    @ViewBuilder
    private func footerBar(hoveredEntry: (site: TrackedSite, reading: SiteReading?)?, totalToday: Int, scale: CGFloat) -> some View {
        HStack(spacing: 5 * scale) {
            if let entry = hoveredEntry, let reading = entry.reading {
                let sharePct = totalToday > 0 ? Int((Double(reading.today) / Double(totalToday) * 100.0).rounded()) : 0
                Circle()
                    .fill(accent)
                    .frame(width: 5 * scale, height: 5 * scale)
                Text("\(sharePct)% of today")
                    .font(font(8.5 * scale, .semibold))
                    .foregroundStyle(accent)
                if let sevenDay = reading.sevenDayTotal {
                    Text("· \(sevenDay.formatted()) last 7d")
                        .lineLimit(1)
                }
                if let yest = reading.yesterday {
                    Text("· \(yest.formatted()) yest.")
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                Text(entry.site.source.shortBadge)
                    .font(font(8 * scale, .bold))
                    .foregroundStyle(ink.opacity(0.65))
            } else {
                LivePulseDot(
                    color: model.isRefreshing ? accent : (model.status.hasPrefix("Updated") ? accent : Color.orange),
                    active: model.isRefreshing || model.status.hasPrefix("Updated"),
                    size: 5 * scale
                )
                .frame(width: 9 * scale, height: 9 * scale)
                Text(model.isRefreshing ? "Syncing analytics…" : model.status)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(siteStore.activeProvidersSummary)
                    .lineLimit(1)
            }
        }
        .font(font(8.5 * scale, .medium))
        .foregroundStyle(ink.opacity(0.58))
    }

    private func deltaTag(_ percent: Int, scale: CGFloat) -> some View {
        let up = percent >= 0
        let color: Color = up ? Color(red: 0.25, green: 0.84, blue: 0.52) : Color.orange
        return Text("\(up ? "▲" : "▼")\(abs(percent))%")
            .font(font(8.2 * scale, .bold))
            .monospacedDigit()
            .foregroundStyle(color)
            .padding(.horizontal, 5 * scale)
            .padding(.vertical, 1.5 * scale)
            .background(color.opacity(0.16), in: Capsule())
    }

    private func rowTooltip(site: TrackedSite, reading: SiteReading?) -> String {
        var parts = ["Click to open https://\(site.host)"]
        if let reading {
            if let y = reading.yesterday { parts.append("Yesterday: \(y.formatted())") }
            if let w = reading.sevenDayTotal { parts.append("7-day total: \(w.formatted())") }
            if let pct = reading.dayOverDayDeltaPercent {
                parts.append("vs. yesterday: \(pct >= 0 ? "+" : "")\(pct)%")
            }
        }
        return parts.joined(separator: "  ·  ")
    }

    private func hoverIconButton(
        systemName: String,
        label: String,
        scale: CGFloat,
        spinning: Bool = false,
        active: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10 * scale, weight: .semibold))
                .foregroundStyle(active ? accent : ink.opacity(0.85))
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .animation(spinning ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default, value: spinning)
                .frame(width: 22 * scale, height: 22 * scale)
                .background((active ? accent.opacity(0.18) : ink.opacity(0.10)), in: Circle())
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
                colors: [settings.background.color.opacity(0.96), settings.background.color],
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

    @ViewBuilder
    private func column(_ title: String, width: CGFloat, scale: CGFloat, sortTarget: TileSortOrder?) -> some View {
        let isSorted = sortTarget != nil && settings.sortOrder == sortTarget
        let label = HStack(spacing: 2 * scale) {
            Text(title)
            if isSorted {
                Image(systemName: "chevron.down")
                    .font(.system(size: 6.5 * scale, weight: .bold))
            }
        }
        .font(font(8.2 * scale, .bold))
        .tracking(0.5)
        .foregroundStyle(isSorted ? accent : ink.opacity(0.55))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(width: width, alignment: .trailing)

        if let sortTarget, let onToggleSort {
            Button {
                onToggleSort(settings.sortOrder == sortTarget ? .manual : sortTarget)
            } label: {
                label
            }
            .buttonStyle(.plain)
            .help("Click to sort by \(title.lowercased())")
        } else {
            label.accessibilityHidden(true)
        }
    }

    private func count(_ value: Int?, label: String, width: CGFloat, scale: CGFloat, color: Color, isCompact: Bool) -> some View {
        Text(value?.formatted() ?? "-")
            .font(font((isCompact ? 11.2 : 12) * scale, .semibold))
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
        TileView(
            model: model,
            siteStore: siteStore,
            settings: preferences.settings,
            onToggleSort: { order in
                withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
                    preferences.settings.sortOrder = order
                }
            },
            onSelectLayout: { style in
                withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
                    preferences.settings.layoutStyle = style
                }
            },
            onToggleFloat: {
                preferences.settings.floatAboveWindows.toggle()
            }
        )
    }
}

// RFO2: Rich interactive Menu Bar Command Center popover with portfolio KPIs, 7-day sparklines, and quick controls.
struct MenuBarPopoverView: View {
    @ObservedObject var model: VisitsModel
    @ObservedObject var siteStore: SiteStore
    @ObservedObject var preferences: TilePreferences
    let openSettings: () -> Void
    let toggleMoveMode: () -> Void
    let resetPosition: () -> Void
    let closePopover: () -> Void

    @State private var hoveredID: UUID?

    private var accent: Color { preferences.settings.accent.color }

    var body: some View {
        let entries = model.sortedEnabledSites(by: preferences.settings.sortOrder)
        let maxToday = max(1, entries.map { $0.reading?.today ?? 0 }.max() ?? 1)

        VStack(alignment: .leading, spacing: 12) {
            // RFO2: Popover header with brand, live status dot, and manual refresh button.
            HStack(spacing: 8) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    Text("WebTickr")
                        .font(.headline)
                    HStack(spacing: 4) {
                        LivePulseDot(
                            color: model.status.hasPrefix("Updated") ? accent : .orange,
                            active: model.isRefreshing || model.status.hasPrefix("Updated"),
                            size: 5
                        )
                        .frame(width: 8, height: 8)
                        Text(model.isRefreshing ? "Syncing…" : model.status)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Picker("", selection: $preferences.settings.sortOrder) {
                    Text("Custom").tag(TileSortOrder.manual)
                    Text("Today").tag(TileSortOrder.today)
                    Text("All Time").tag(TileSortOrder.allTime)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 145)
                .controlSize(.small)

                Button {
                    model.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .rotationEffect(.degrees(model.isRefreshing ? 360 : 0))
                        .animation(model.isRefreshing ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default, value: model.isRefreshing)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Refresh Counts")
            }

            // RFO2: Portfolio KPI hero card with 7-day aggregate sparkline.
            if !entries.isEmpty {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("TODAY")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(model.totalToday.formatted())
                                .font(.title2.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(accent)
                            if let delta = model.portfolioDeltaPercent {
                                let up = delta >= 0
                                Text("\(up ? "▲" : "▼")\(abs(delta))%")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(up ? Color.green : Color.orange)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background((up ? Color.green : Color.orange).opacity(0.15), in: Capsule())
                            }
                        }
                    }

                    Divider().frame(height: 30)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("ALL TIME")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                        Text(model.totalAllTime.formatted())
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                    }

                    Spacer()

                    if model.portfolioDailyHistory.count >= 2 {
                        SparklineView(values: model.portfolioDailyHistory, color: accent, highlighted: true)
                            .frame(width: 72, height: 28)
                    }
                }
                .padding(11)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            // RFO2: Site list with inline sparklines, momentum bars, and 1-click open.
            if entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "globe")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("No websites enabled yet")
                        .font(.callout.weight(.medium))
                    Button("Add Website in Settings") {
                        closePopover()
                        openSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(entries, id: \.site.id) { entry in
                            let isHovered = hoveredID == entry.site.id
                            let todayVal = entry.reading?.today ?? 0
                            let share = todayVal > 0 ? max(0.05, Double(todayVal) / Double(maxToday)) : 0
                            let dotColor: Color = entry.site.source.shortBadge == "CF" ? .orange : .blue

                            Button {
                                if let url = URL(string: "https://\(entry.site.host)") {
                                    NSWorkspace.shared.open(url)
                                }
                            } label: {
                                ZStack(alignment: .leading) {
                                    if share > 0 {
                                        GeometryReader { g in
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(accent.opacity(0.11))
                                                .frame(width: g.size.width * share)
                                        }
                                    }

                                    HStack(spacing: 8) {
                                        Circle()
                                            .fill(dotColor)
                                            .frame(width: 6, height: 6)

                                        VStack(alignment: .leading, spacing: 1) {
                                            HStack(spacing: 4) {
                                                Text(entry.site.host)
                                                    .font(.callout.weight(.medium))
                                                    .lineLimit(1)
                                                if isHovered {
                                                    Image(systemName: "arrow.up.right")
                                                        .font(.caption2.weight(.bold))
                                                        .foregroundStyle(accent)
                                                }
                                            }
                                            if let sevenDay = entry.reading?.sevenDayTotal {
                                                Text("\(sevenDay.formatted()) in 7d")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .monospacedDigit()
                                            }
                                        }

                                        Spacer(minLength: 4)

                                        if let history = entry.reading?.dailyHistory, history.count >= 2 {
                                            SparklineView(values: history, color: accent, highlighted: isHovered)
                                                .frame(width: 48, height: 18)
                                        }

                                        VStack(alignment: .trailing, spacing: 1) {
                                            Text((entry.reading?.today).map { $0.formatted() } ?? "-")
                                                .font(.callout.weight(.bold))
                                                .monospacedDigit()
                                                .foregroundStyle(accent)
                                            Text((entry.reading?.allTime).map { $0.formatted() } ?? "-")
                                                .font(.caption2)
                                                .monospacedDigit()
                                                .foregroundStyle(.secondary)
                                        }
                                        .frame(minWidth: 52, alignment: .trailing)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                }
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.primary.opacity(isHovered ? 0.07 : 0))
                                )
                            }
                            .buttonStyle(.plain)
                            .onHover { over in
                                hoveredID = over ? entry.site.id : (hoveredID == entry.site.id ? nil : hoveredID)
                            }
                        }
                    }
                }
                .frame(maxHeight: 230)
            }

            Divider()

            // RFO2: Quick-action footer bar for HUD pin, lock, settings, and quit.
            HStack(spacing: 6) {
                Button {
                    preferences.settings.floatAboveWindows.toggle()
                } label: {
                    Label(preferences.settings.floatAboveWindows ? "Pinned" : "Pin HUD",
                          systemImage: preferences.settings.floatAboveWindows ? "pin.fill" : "pin")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(preferences.settings.floatAboveWindows ? accent : nil)

                Button {
                    let lock = !preferences.settings.locked || !preferences.settings.resizingLocked
                    preferences.settings.locked = lock
                    preferences.settings.resizingLocked = lock
                } label: {
                    let isLocked = preferences.settings.locked && preferences.settings.resizingLocked
                    Label(isLocked ? "Locked" : "Lock", systemImage: isLocked ? "lock.fill" : "lock.open")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button {
                    closePopover()
                    openSettings()
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Quit WebTickr")
            }
        }
        .padding(14)
        .frame(width: 372)
    }
}
