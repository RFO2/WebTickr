import AppKit
import Combine
import Foundation
import SwiftUI

// MARK: - Multi-Provider Tracked Websites & Store

enum AnalyticsSource: Codable, Equatable, Hashable, Sendable {
    case cloudflare(accountId: String, host: String)
    case googleAnalytics(propertyId: String, measurementId: String?)

    var displayName: String {
        switch self {
        case .cloudflare: "Cloudflare"
        case .googleAnalytics: "Google Analytics"
        }
    }

    var shortBadge: String {
        switch self {
        case .cloudflare: "CF"
        case .googleAnalytics: "GA4"
        }
    }

    var metricLabel: String {
        switch self {
        case .cloudflare: "Visits"
        case .googleAnalytics: "Sessions"
        }
    }
}

struct TrackedSite: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var host: String
    var displayName: String
    var source: AnalyticsSource
    var isEnabled: Bool
    var ownershipVerified: Bool
    var addedAt: Date

    init(
        id: UUID = UUID(),
        host: String,
        displayName: String,
        source: AnalyticsSource,
        isEnabled: Bool = true,
        ownershipVerified: Bool = true,
        addedAt: Date = .now
    ) {
        self.id = id
        self.host = Self.normalizeHost(host)
        self.displayName = displayName.isEmpty ? self.host : displayName
        self.source = source
        self.isEnabled = isEnabled
        self.ownershipVerified = ownershipVerified
        self.addedAt = addedAt
    }

    static func normalizeHost(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return "" }
        if s.hasPrefix("//") { s = "https:" + s }
        let candidate = s.contains("://") ? s : "https://\(s)"
        guard var host = URL(string: candidate)?.host, !host.isEmpty else { return "" }
        while host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, host == "localhost" || host.contains(".") else { return "" }
        guard !host.contains(where: { $0.isWhitespace || $0 == "/" || $0 == "\\" || $0 == "\"" }) else { return "" }
        return host
    }


}

@MainActor final class SiteStore: ObservableObject {
    private static let storageKey = "WebTickrTrackedSites_v1"

    @Published var sites: [TrackedSite] {
        didSet { save() }
    }

    var enabledSites: [TrackedSite] {
        sites.filter(\.isEnabled)
    }

    var activeProvidersSummary: String {
        let sources = Set(enabledSites.map { $0.source.displayName })
        if sources.isEmpty { return "NO SITES" }
        if sources.count == 1, let only = sources.first { return only.uppercased() }
        return "CF + GA4"
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([TrackedSite].self, from: data) {
            self.sites = decoded
        } else {
            self.sites = []
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(sites) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    func upsert(_ site: TrackedSite) {
        if let idx = sites.firstIndex(where: { $0.host == site.host && $0.source.displayName == site.source.displayName }) {
            sites[idx] = TrackedSite(
                id: sites[idx].id,
                host: site.host,
                displayName: site.displayName,
                source: site.source,
                isEnabled: site.isEnabled,
                ownershipVerified: site.ownershipVerified,
                addedAt: sites[idx].addedAt
            )
        } else {
            sites.append(site)
        }
    }

    func remove(id: UUID) { sites.removeAll { $0.id == id } }

    func moveUp(id: UUID) {
        guard let idx = sites.firstIndex(where: { $0.id == id }), idx > 0 else { return }
        sites.swapAt(idx, idx - 1)
    }

    func moveDown(id: UUID) {
        guard let idx = sites.firstIndex(where: { $0.id == id }), idx + 1 < sites.count else { return }
        sites.swapAt(idx, idx + 1)
    }
}

// MARK: - Smart URL Auto-Detection (DNS-over-HTTPS NS lookup)

enum DetectedPlatform: String, CaseIterable, Identifiable, Sendable {
    case cloudflare = "Cloudflare"
    case googleSites = "Google Sites"
    case godaddy = "GoDaddy"

    var id: String { rawValue }

    var setupHelpURL: URL {
        switch self {
        case .cloudflare: Analytics.settingsPage
        case .googleSites: Analytics.ga4Dashboard
        case .godaddy: Analytics.ga4Dashboard
        }
    }
}

struct SiteDetectionResult: Sendable {
    let normalizedHost: String
    let suggestedName: String
    let detectedPlatform: DetectedPlatform?
    let hasCloudflareBeacon: Bool
    let hasCloudflareProxy: Bool
    let ga4MeasurementID: String?
    let isGoogleSite: Bool
    let isGoDaddySite: Bool
    let reachable: Bool

    var summaryMessage: String {
        if hasCloudflareProxy || hasCloudflareBeacon {
            return "\(normalizedHost) is routed through Cloudflare. Click Connect Cloudflare below to verify ownership and auto-load your sites."
        }
        if isGoogleSite {
            return "Google Site detected (\(normalizedHost)). Enable Google Analytics 4 in Google Sites Settings, then Sign in with Google below."
        }
        if isGoDaddySite {
            return "GoDaddy domain detected (\(normalizedHost)). Turn on Google Analytics in GoDaddy (or route DNS through Cloudflare), then connect below."
        }
        return "Ready to connect \(normalizedHost). Pick your provider below to sign in and verify ownership automatically."
    }
}

enum SiteDetector {
    private struct DoHResponse: Decodable {
        struct Answer: Decodable { let data: String }
        let Answer: [Answer]?
    }

    static func inspect(rawInput: String) async -> SiteDetectionResult {
        let host = TrackedSite.normalizeHost(rawInput)
        let suggested = prettyName(for: host)
        let lowerInput = rawInput.lowercased()
        let isGoogleSiteHost = lowerInput.contains("sites.google.com")

        guard !host.isEmpty else {
            return SiteDetectionResult(
                normalizedHost: host, suggestedName: suggested, detectedPlatform: nil,
                hasCloudflareBeacon: false, hasCloudflareProxy: false, ga4MeasurementID: nil,
                isGoogleSite: false, isGoDaddySite: false, reachable: false
            )
        }

        var isCF = false
        var isGD = false
        var reachable = false

        if let dohURL = URL(string: "https://cloudflare-dns.com/dns-query?name=\(host)&type=NS") {
            var req = URLRequest(url: dohURL, timeoutInterval: 4)
            req.setValue("application/dns-json", forHTTPHeaderField: "Accept")
            if let (data, resp) = try? await Analytics.secureSession.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let decoded = try? JSONDecoder().decode(DoHResponse.self, from: data) {
                reachable = true
                let nsList = (decoded.Answer ?? []).map { $0.data.lowercased() }
                isCF = nsList.contains { $0.contains("cloudflare.com") }
                isGD = nsList.contains { $0.contains("domaincontrol.com") || $0.contains("godaddy") }
            }
        }

        let detected: DetectedPlatform? = if isCF {
            .cloudflare
        } else if isGoogleSiteHost {
            .googleSites
        } else if isGD {
            .godaddy
        } else {
            nil
        }

        return SiteDetectionResult(
            normalizedHost: host, suggestedName: suggested, detectedPlatform: detected,
            hasCloudflareBeacon: isCF, hasCloudflareProxy: isCF, ga4MeasurementID: nil,
            isGoogleSite: isGoogleSiteHost, isGoDaddySite: isGD, reachable: reachable
        )
    }

    static func prettyName(for host: String) -> String {
        let stem = host.split(separator: ".").first.map(String.init) ?? host
        return stem.replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .capitalized
    }
}

// MARK: - Live Visits Model

@MainActor final class VisitsModel: ObservableObject {
    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var status = "Connecting"
    // RFO2: Live refresh state and newly arrived per-site visit deltas for micro-celebration animations.
    @Published private(set) var isRefreshing = false
    @Published private(set) var recentDeltas: [UUID: Int] = [:]
    let siteStore: SiteStore

    private var lastFetched: Snapshot?
    private var refreshInterval: TimeInterval = 300
    private var timer: Timer?
    private var deltaClearTask: Task<Void, Never>?
    private var sitesObserver: AnyCancellable?
    private var wakeObserver: NSObjectProtocol?
    private var dayObserver: NSObjectProtocol?

    private static var cache: URL {
        URL.applicationSupportDirectory.appendingPathComponent("WebTickr/snapshot.json")
    }

    private static var legacyCache: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Website Visits/snapshot.json")
    }

    var totalToday: Int {
        siteStore.enabledSites.reduce(0) { $0 + (snapshot?.reading(for: $1)?.today ?? 0) }
    }

    // RFO2: Aggregate all-time total across all enabled sites.
    var totalAllTime: Int {
        siteStore.enabledSites.reduce(0) { $0 + (snapshot?.reading(for: $1)?.allTime ?? 0) }
    }

    // RFO2: Aggregate yesterday total across enabled sites that have 7-day history.
    var totalYesterday: Int? {
        let values = siteStore.enabledSites.compactMap { snapshot?.reading(for: $0)?.yesterday }
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +)
    }

    // RFO2: Portfolio-wide day-over-day percent change comparing today vs yesterday.
    var portfolioDeltaPercent: Int? {
        guard let yesterday = totalYesterday, yesterday > 0 else { return nil }
        let pct = (Double(totalToday - yesterday) / Double(yesterday)) * 100.0
        return Int(pct.rounded())
    }

    // RFO2: Aggregate 7-day daily sparkline across all enabled sites.
    var portfolioDailyHistory: [Int] {
        var combined = Array(repeating: 0, count: 7)
        var anyData = false
        for site in siteStore.enabledSites {
            if let series = snapshot?.reading(for: site)?.dailyHistory, series.count == 7 {
                anyData = true
                for i in 0..<7 { combined[i] += series[i] }
            }
        }
        return anyData ? combined : []
    }



    init(siteStore: SiteStore) {
        self.siteStore = siteStore
        self.sitesObserver = siteStore.$sites.dropFirst().sink { [weak self] _ in
            self?.refresh()
        }
    }

    isolated deinit {
        timer?.invalidate()
        deltaClearTask?.cancel()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let dayObserver { NotificationCenter.default.removeObserver(dayObserver) }
    }

    func start(refreshIntervalSeconds: Int = 300) {
        let data = (try? Data(contentsOf: Self.cache)) ?? (try? Data(contentsOf: Self.legacyCache))
        if let data, let cached = try? JSONDecoder().decode(Snapshot.self, from: data) {
            lastFetched = cached
            if Analytics.calendar.isDateInToday(cached.day) {
                snapshot = cached
                status = "Refreshing"
            }
        }
        updateRefreshInterval(seconds: refreshIntervalSeconds)
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
        if dayObserver == nil {
            dayObserver = NotificationCenter.default.addObserver(
                forName: .NSCalendarDayChanged, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
        refresh()
    }

    func updateRefreshInterval(seconds: Int) {
        let clamped = TimeInterval(max(60, seconds))
        guard timer == nil || refreshInterval != clamped else { return }
        refreshInterval = clamped
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: clamped, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    // RFO2: Produces actionable status text for fetch failures without collapsing auth/persistence errors.
    nonisolated static func failureStatus(for error: Error, hasCachedSnapshot: Bool) -> String {
        let prefix = hasCachedSnapshot ? "Cached · " : ""
        if let analyticsError = error as? AnalyticsError {
            switch analyticsError {
            case .noCredentials:
                return "\(prefix)Connect analytics in Settings"
            case .rejected:
                return "\(prefix)Check analytics token"
            case let .reauthRequired(provider):
                return "\(prefix)\(provider) sign-in required"
            case let .tokenPersistenceFailed(provider):
                return "\(prefix)Couldn't save \(provider) token"
            case .invalidData:
                return hasCachedSnapshot ? "\(prefix)Invalid analytics response" : "Counts unavailable"
            case .noSitesFound:
                return "\(prefix)No analytics sites found"
            }
        }
        return hasCachedSnapshot ? "\(prefix)Counts unavailable" : "Counts unavailable"
    }

    // RFO2: Surfaces partial provider errors clearly even when another provider succeeds.
    nonisolated static func successStatus(for snapshot: Snapshot) -> String {
        if let partialError = snapshot.siteErrors.first {
            return "Partial: \(partialError)"
        }
        return "Updated " + snapshot.fetched.formatted(.dateTime.hour().minute())
    }

    func refresh() {
        guard !isRefreshing else { return }
        let activeSites = siteStore.enabledSites
        if activeSites.isEmpty {
            status = "Add a website in Settings"
            return
        }
        isRefreshing = true
        let priorSnapshot = snapshot
        if let snapshot, !Analytics.calendar.isDateInToday(snapshot.day) { self.snapshot = nil }
        Task {
            defer { isRefreshing = false }
            do {
                let fresh = try await Analytics.fetch(sites: activeSites, previous: lastFetched)
                lastFetched = fresh

                // RFO2: Detect newly arrived visits since previous snapshot on the same day for live +N badges.
                var incomingDeltas: [UUID: Int] = [:]
                if let priorSnapshot, Analytics.calendar.isDateInToday(priorSnapshot.day) {
                    for site in activeSites {
                        if let oldToday = priorSnapshot.reading(for: site)?.today,
                           let newToday = fresh.reading(for: site)?.today,
                           newToday > oldToday {
                            incomingDeltas[site.id] = newToday - oldToday
                        }
                    }
                }

                withAnimation(.spring(response: 0.42, dampingFraction: 0.84)) {
                    snapshot = fresh
                    status = Self.successStatus(for: fresh)
                    if !incomingDeltas.isEmpty {
                        recentDeltas = incomingDeltas
                    }
                }

                if !incomingDeltas.isEmpty {
                    deltaClearTask?.cancel()
                    deltaClearTask = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(6))
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeOut(duration: 0.45)) {
                            self.recentDeltas = [:]
                        }
                    }
                }

                try? FileManager.default.createDirectory(at: Self.cache.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let bytes = try? JSONEncoder().encode(fresh) { try? bytes.write(to: Self.cache, options: .atomic) }
            } catch {
                status = Self.failureStatus(for: error, hasCachedSnapshot: snapshot != nil)
            }
        }
    }
}
