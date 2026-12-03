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
        if let url = URL(string: s.contains("://") ? s : "https://\(s)"), let host = url.host, !host.isEmpty {
            s = host
        } else {
            s = s.replacingOccurrences(of: "https://", with: "")
                .replacingOccurrences(of: "http://", with: "")
                .split(separator: "/").first.map(String.init) ?? s
        }
        if s.hasPrefix("www.") { s = String(s.dropFirst(4)) }
        return s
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
            return "\(normalizedHost) is routed through Cloudflare. Paste a read-only Cloudflare token below to verify ownership and auto-load your sites."
        }
        if isGoogleSite {
            return "Google Site detected (\(normalizedHost)). Enable Google Analytics 4 in Google Sites Settings, then connect below to verify ownership."
        }
        if isGoDaddySite {
            return "GoDaddy domain detected (\(normalizedHost)). Turn on Google Analytics in GoDaddy (or move DNS to Cloudflare), then connect below."
        }
        return "Ready to connect \(normalizedHost). Pick your provider below — verifying your read-only token automatically proves ownership."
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
            if let (data, resp) = try? await URLSession.shared.data(for: req),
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

enum RefreshInterval: Int, CaseIterable {
    case oneMinute = 60
    case fiveMinutes = 300
    case fifteenMinutes = 900
    case thirtyMinutes = 1800
    case hourly = 3600
    case daily = 86400
    case weekly = 604800

    var label: String {
        switch self {
        case .oneMinute: "1 minute"
        case .fiveMinutes: "5 minutes"
        case .fifteenMinutes: "15 minutes"
        case .thirtyMinutes: "30 minutes"
        case .hourly: "Hourly"
        case .daily: "24 hours"
        case .weekly: "Weekly"
        }
    }
}

@MainActor final class VisitsModel: ObservableObject {
    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var status = "Connecting"
    @Published var refreshInterval: RefreshInterval {
        didSet {
            UserDefaults.standard.set(refreshInterval.rawValue, forKey: Self.refreshIntervalKey)
            scheduleRefresh()
        }
    }
    let siteStore: SiteStore

    private static let refreshIntervalKey = "WebTickrRefreshInterval"
    private var lastFetched: Snapshot?
    private var refreshing = false
    private var timer: Timer?
    private var sitesObserver: AnyCancellable?

    private static var cache: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Website Visits/snapshot.json")
    }

    init(siteStore: SiteStore) {
        self.siteStore = siteStore
        refreshInterval = RefreshInterval(rawValue: UserDefaults.standard.integer(forKey: Self.refreshIntervalKey))
            ?? .fiveMinutes
        self.sitesObserver = siteStore.$sites.dropFirst().sink { [weak self] _ in
            self?.refresh()
        }
    }

    func start() {
        if let data = try? Data(contentsOf: Self.cache),
           let cached = try? JSONDecoder().decode(Snapshot.self, from: data) {
            lastFetched = cached
            if Analytics.calendar.isDateInToday(cached.day) {
                snapshot = cached
                status = "Refreshing"
            }
        }
        refresh()
        scheduleRefresh()
    }

    private func scheduleRefresh() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(refreshInterval.rawValue), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        guard !refreshing else { return }
        let activeSites = siteStore.enabledSites
        if activeSites.isEmpty {
            status = "Add a website in Settings"
            return
        }
        refreshing = true
        if let snapshot, !Analytics.calendar.isDateInToday(snapshot.day) { self.snapshot = nil }
        Task {
            defer { refreshing = false }
            do {
                let fresh = try await Analytics.fetch(sites: activeSites, previous: lastFetched)
                lastFetched = fresh
                withAnimation(.easeOut(duration: 0.28)) {
                    snapshot = fresh
                    status = "Updated " + fresh.fetched.formatted(.dateTime.hour().minute())
                }
                try? FileManager.default.createDirectory(at: Self.cache.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let bytes = try? JSONEncoder().encode(fresh) { try? bytes.write(to: Self.cache, options: .atomic) }
            } catch AnalyticsError.noCredentials {
                status = snapshot == nil ? "Connect analytics in Settings" : "Last check failed"
            } catch AnalyticsError.rejected {
                status = snapshot == nil ? "Check analytics token" : "Last check failed"
            } catch {
                status = snapshot == nil ? "Counts unavailable" : "Last check failed"
            }
        }
    }
}
