import Foundation
import Security

struct SiteReading: Codable, Equatable, Sendable {
    let today: Int
    let allTime: Int
    let historyFrom: Date?
    let fetched: Date
    let sourceLabel: String
    let error: String?
}

struct Snapshot: Codable, Sendable {
    let day: Date
    let fetched: Date
    let readings: [String: SiteReading]
    // Legacy fields preserved for smooth cache migration
    let visits: [String: Int]?
    let historyFrom: Date?
    let priorVisits: [String: Int]?

    func reading(for site: TrackedSite) -> SiteReading? {
        if let direct = readings[site.id.uuidString] { return direct }
        if let byHost = readings[site.host] { return byHost }
        if let today = visits?[site.host] {
            let prior = priorVisits?[site.host] ?? 0
            return SiteReading(today: today, allTime: prior + today, historyFrom: historyFrom,
                               fetched: fetched, sourceLabel: site.source.displayName, error: nil)
        }
        return nil
    }

    var earliestHistory: Date? {
        let dates = readings.values.compactMap(\.historyFrom)
        return dates.min() ?? historyFrom
    }
}

struct DiscoveredCloudflareSite: Identifiable, Hashable, Sendable {
    let id: String
    let accountId: String
    let accountName: String
    let host: String
}

struct DiscoveredGA4Property: Identifiable, Hashable, Sendable {
    let id: String // numeric property ID
    let displayName: String
    let accountName: String
}

enum AnalyticsError: LocalizedError {
    case noCredentials
    case rejected
    case invalidData
    case noSitesFound

    var errorDescription: String? {
        switch self {
        case .noCredentials: "No analytics token saved yet."
        case .rejected: "Token was rejected. Double-check read-only analytics permissions."
        case .invalidData: "Received an unexpected response from the analytics server."
        case .noSitesFound: "Connected successfully, but no Web Analytics sites were found on this account."
        }
    }
}

struct Analytics {
    static let settingsPage = URL(string: "https://dash.cloudflare.com/profile/api-tokens")!
    static let dashboard = URL(string: "https://dash.cloudflare.com/?to=/:account/web-analytics")!
    static let ga4Dashboard = URL(string: "https://analytics.google.com/")!

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }

    // MARK: - Keychain Credentials (Cloudflare & Google Analytics)

    private static var cfCredential: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "Website Visits Cloudflare",
        kSecAttrAccount as String: "analytics"
    ] }

    private static var gaCredential: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "WebTickr Google Analytics",
        kSecAttrAccount as String: "ga4_access_token"
    ] }

    static func saveToken(_ token: String) -> Bool {
        saveSecret(token, query: cfCredential)
    }

    static func hasCloudflareToken() -> Bool {
        readSecret(query: cfCredential) != nil
    }

    static func clearCloudflareToken() {
        SecItemDelete(cfCredential as CFDictionary)
    }

    static func saveGoogleToken(_ token: String) -> Bool {
        saveSecret(token, query: gaCredential)
    }

    static func hasGoogleToken() -> Bool {
        readSecret(query: gaCredential) != nil
    }

    static func clearGoogleToken() {
        SecItemDelete(gaCredential as CFDictionary)
    }

    static func saveGoogleClientID(_ clientID: String) {
        UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "WebTickrGoogleOAuthClientID")
    }

    static func googleClientID() -> String {
        UserDefaults.standard.string(forKey: "WebTickrGoogleOAuthClientID") ?? ""
    }

    private static func saveSecret(_ value: String, query: [String: Any]) -> Bool {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var item = query
        item[kSecValueData as String] = data
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    private static func readSecret(query: [String: Any]) -> String? {
        var q = query
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Local Wrangler Fallback (Dev convenience)

    private static func wranglerToken() -> String? {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/.wrangler/config/default.toml")
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let match = text.firstMatch(of: /(?m)^oauth_token\s*=\s*"([^"]+)"/) else { return nil }
        return String(match.1)
    }

    private static func refreshWrangler() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let caches = (try? FileManager.default.contentsOfDirectory(at: home.appendingPathComponent(".npm/_npx"), includingPropertiesForKeys: nil)) ?? []
        let candidates = ["/opt/homebrew/bin/wrangler", "/usr/local/bin/wrangler"] +
            caches.map { $0.appendingPathComponent("node_modules/.bin/wrangler").path }
        guard let executable = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw AnalyticsError.noCredentials
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["whoami"]
        process.currentDirectoryURL = home
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["WRANGLER_SEND_METRICS"] = "false"
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw AnalyticsError.noCredentials }
    }

    // MARK: - Cloudflare Auto-Discovery (Proves Ownership Automatically)

    private struct CFAccountsResponse: Decodable {
        struct Account: Decodable { let id: String; let name: String }
        let success: Bool
        let result: [Account]?
    }

    private struct CFRumSitesResponse: Decodable {
        struct Site: Decodable {
            let site_tag: String
            let host: String?
            let ruleset: Ruleset?
            struct Ruleset: Decodable { let zone_name: String? }
        }
        let success: Bool
        let result: [Site]?
    }

    static func discoverCloudflareSites(token: String) async throws -> [DiscoveredCloudflareSite] {
        var req = URLRequest(url: URL(string: "https://api.cloudflare.com/client/v4/accounts?per_page=50")!, timeoutInterval: 12)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw AnalyticsError.invalidData }
        if [401, 403].contains(http.statusCode) { throw AnalyticsError.rejected }
        guard http.statusCode == 200 else { throw AnalyticsError.invalidData }

        let decoded = try JSONDecoder().decode(CFAccountsResponse.self, from: data)
        guard decoded.success, let accounts = decoded.result, !accounts.isEmpty else {
            throw AnalyticsError.rejected
        }

        var discovered: [DiscoveredCloudflareSite] = []
        for account in accounts {
            guard let rumURL = URL(string: "https://api.cloudflare.com/client/v4/accounts/\(account.id)/rum/site_info/list?per_page=50") else { continue }
            var rumReq = URLRequest(url: rumURL, timeoutInterval: 12)
            rumReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let (rumData, rumResp) = try? await URLSession.shared.data(for: rumReq),
               let rumHttp = rumResp as? HTTPURLResponse, rumHttp.statusCode == 200,
               let rumDecoded = try? JSONDecoder().decode(CFRumSitesResponse.self, from: rumData),
               let sites = rumDecoded.result {
                for s in sites {
                    let rawHost = s.host ?? s.ruleset?.zone_name ?? ""
                    let clean = TrackedSite.normalizeHost(rawHost)
                    guard !clean.isEmpty else { continue }
                    discovered.append(DiscoveredCloudflareSite(
                        id: "\(account.id)::\(clean)",
                        accountId: account.id,
                        accountName: account.name,
                        host: clean
                    ))
                }
            }
        }

        // Deduplicate by host while preserving order
        var seen = Set<String>()
        let unique = discovered.filter { seen.insert($0.host).inserted }
        if unique.isEmpty {
            // Even if RUM list permission wasn't granted, return first account so user can still bind their typed host
            if let first = accounts.first {
                return [DiscoveredCloudflareSite(id: "\(first.id)::__account_only__", accountId: first.id, accountName: first.name, host: "")]
            }
            throw AnalyticsError.noSitesFound
        }
        return unique
    }

    // MARK: - Google Analytics 4 Discovery & Live Fetch (Covers Google Sites + GoDaddy)

    private struct GA4AccountSummariesResponse: Decodable {
        struct Summary: Decodable {
            struct PropertySummary: Decodable {
                let property: String // "properties/123456789"
                let displayName: String
            }
            let displayName: String
            let propertySummaries: [PropertySummary]?
        }
        let accountSummaries: [Summary]?
    }

    static func discoverGA4Properties(accessToken: String) async throws -> [DiscoveredGA4Property] {
        var req = URLRequest(url: URL(string: "https://analyticsadmin.googleapis.com/v1beta/accountSummaries?pageSize=50")!, timeoutInterval: 12)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw AnalyticsError.invalidData }
        if [401, 403].contains(http.statusCode) { throw AnalyticsError.rejected }
        guard http.statusCode == 200 else { throw AnalyticsError.invalidData }

        let decoded = try JSONDecoder().decode(GA4AccountSummariesResponse.self, from: data)
        var props: [DiscoveredGA4Property] = []
        for summary in decoded.accountSummaries ?? [] {
            for p in summary.propertySummaries ?? [] {
                let numID = p.property.replacingOccurrences(of: "properties/", with: "")
                props.append(DiscoveredGA4Property(id: numID, displayName: p.displayName, accountName: summary.displayName))
            }
        }
        return props
    }

    private struct GA4ReportResponse: Decodable {
        struct Row: Decodable {
            struct MetricValue: Decodable { let value: String }
            let metricValues: [MetricValue]?
        }
        let rows: [Row]?
    }

    private static func fetchGA4Reading(accessToken: String, propertyId: String, now: Date) async throws -> SiteReading {
        let cleanID = propertyId.replacingOccurrences(of: "properties/", with: "")
        guard let url = URL(string: "https://analyticsdata.googleapis.com/v1beta/properties/\(cleanID):runReport") else {
            throw AnalyticsError.invalidData
        }

        func runRange(startDate: String, endDate: String) async throws -> Int {
            let body: [String: Any] = [
                "dateRanges": [["startDate": startDate, "endDate": endDate]],
                "metrics": [["name": "sessions"]]
            ]
            var req = URLRequest(url: url, timeoutInterval: 12)
            req.httpMethod = "POST"
            req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw AnalyticsError.invalidData }
            if [401, 403].contains(http.statusCode) { throw AnalyticsError.rejected }
            guard http.statusCode == 200 else { throw AnalyticsError.invalidData }
            let decoded = try JSONDecoder().decode(GA4ReportResponse.self, from: data)
            let raw = decoded.rows?.first?.metricValues?.first?.value ?? "0"
            return Int(Double(raw) ?? 0)
        }

        async let todayCount = runRange(startDate: "today", endDate: "today")
        async let allTimeCount = runRange(startDate: "2020-01-01", endDate: "today")
        let (today, allTime) = try await (todayCount, allTimeCount)
        return SiteReading(today: today, allTime: max(today, allTime), historyFrom: nil,
                           fetched: now, sourceLabel: "Google Analytics", error: nil)
    }

    // MARK: - Unified Multi-Provider Fetch

    static func fetch(sites: [TrackedSite], previous: Snapshot?, now: Date = .now) async throws -> Snapshot {
        let today = calendar.startOfDay(for: now)
        var readings: [String: SiteReading] = [:]
        var anySucceeded = false
        var firstError: Error?

        // 1. Group Cloudflare sites by Account ID
        let cfSites = sites.filter {
            if case .cloudflare = $0.source { return $0.isEnabled }
            return false
        }
        if !cfSites.isEmpty {
            do {
                let cfResults = try await fetchCloudflareGroup(sites: cfSites, previous: previous, now: now)
                for (k, v) in cfResults { readings[k] = v }
                anySucceeded = true
            } catch {
                firstError = error
            }
        }

        // 2. Fetch Google Analytics 4 sites
        let gaSites = sites.filter {
            if case .googleAnalytics = $0.source { return $0.isEnabled }
            return false
        }
        if !gaSites.isEmpty {
            if let gaToken = readSecret(query: gaCredential) {
                for site in gaSites {
                    if case let .googleAnalytics(propertyId, _) = site.source {
                        do {
                            let reading = try await fetchGA4Reading(accessToken: gaToken, propertyId: propertyId, now: now)
                            readings[site.id.uuidString] = reading
                            anySucceeded = true
                        } catch {
                            firstError = firstError ?? error
                            readings[site.id.uuidString] = SiteReading(
                                today: 0, allTime: 0, historyFrom: nil, fetched: now,
                                sourceLabel: "Google Analytics", error: error.localizedDescription
                            )
                        }
                    }
                }
            } else {
                firstError = firstError ?? AnalyticsError.noCredentials
            }
        }

        if !anySucceeded, let err = firstError {
            throw err
        }

        return Snapshot(day: today, fetched: now, readings: readings, visits: nil, historyFrom: nil, priorVisits: nil)
    }

    private static func fetchCloudflareGroup(sites: [TrackedSite], previous: Snapshot?, now: Date) async throws -> [String: SiteReading] {
        let token: String
        if let saved = readSecret(query: cfCredential) {
            token = saved
        } else if !UserDefaults.standard.bool(forKey: "WebTickrUseLocalWrangler") {
            throw AnalyticsError.noCredentials
        } else if let current = wranglerToken() {
            do {
                return try await queryCloudflareSites(token: current, sites: sites, previous: previous, now: now)
            } catch AnalyticsError.rejected {
                try refreshWrangler()
                guard let refreshed = wranglerToken() else { throw AnalyticsError.noCredentials }
                token = refreshed
            }
        } else {
            try refreshWrangler()
            guard let refreshed = wranglerToken() else { throw AnalyticsError.noCredentials }
            token = refreshed
        }
        return try await queryCloudflareSites(token: token, sites: sites, previous: previous, now: now)
    }

    private static func queryCloudflareSites(token: String, sites: [TrackedSite], previous: Snapshot?, now: Date) async throws -> [String: SiteReading] {
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        let sixMonthsAgo = calendar.date(byAdding: .month, value: -6, to: now)!
        let oldestFullDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: sixMonthsAgo))!

        // Group by Cloudflare Account ID
        var byAccount: [String: [TrackedSite]] = [:]
        for site in sites {
            if case let .cloudflare(accountId, _) = site.source {
                byAccount[accountId, default: []].append(site)
            }
        }

        var output: [String: SiteReading] = [:]
        for (accountId, accountSites) in byAccount {
            let hosts = accountSites.map(\.host)
            let todayMap = try await queryCloudflareWindow(token: token, accountId: accountId, hosts: hosts, from: today, to: tomorrow)

            // Check if every site in this account can resume from cached prior totals
            let canResumeAll = previous.map { prev in
                prev.day >= oldestFullDay && prev.day <= today &&
                accountSites.allSatisfy { prev.reading(for: $0)?.historyFrom != nil }
            } ?? false

            let historyFrom = canResumeAll ? (previous!.reading(for: accountSites[0])?.historyFrom ?? oldestFullDay) : oldestFullDay
            var priorTotals: [String: Int] = [:]
            for site in accountSites {
                if canResumeAll, let prevReading = previous?.reading(for: site) {
                    priorTotals[site.host] = max(0, prevReading.allTime - prevReading.today)
                } else {
                    priorTotals[site.host] = 0
                }
            }

            var start = canResumeAll ? previous!.day : oldestFullDay
            while start < today {
                let end = min(today, calendar.date(byAdding: .day, value: 84, to: start)!)
                let window = try await queryCloudflareWindow(token: token, accountId: accountId, hosts: hosts, from: start, to: end)
                for (host, count) in window { priorTotals[host, default: 0] += count }
                start = end
            }

            for site in accountSites {
                let todayCount = todayMap[site.host] ?? 0
                let prior = priorTotals[site.host] ?? 0
                output[site.id.uuidString] = SiteReading(
                    today: todayCount,
                    allTime: prior + todayCount,
                    historyFrom: historyFrom,
                    fetched: now,
                    sourceLabel: "Cloudflare",
                    error: nil
                )
            }
        }
        return output
    }

    private struct Envelope: Decodable {
        struct Viewer: Decodable {
            struct Account: Decodable {
                struct Group: Decodable {
                    struct Dimensions: Decodable { let requestHost: String }
                    struct Sum: Decodable { let visits: Double }
                    let dimensions: Dimensions
                    let sum: Sum
                }
                let rumPageloadEventsAdaptiveGroups: [Group]
            }
            let accounts: [Account]
        }
        struct ResponseData: Decodable { let viewer: Viewer }
        struct Issue: Decodable { let message: String }
        let data: ResponseData?
        let errors: [Issue]?
    }

    private static func queryCloudflareWindow(token: String, accountId: String, hosts: [String], from: Date, to: Date) async throws -> [String: Int] {
        let dateFormat = ISO8601DateFormatter()
        let expanded = hosts.flatMap { [$0, "www." + $0] }
        let hostList = expanded.map { "\"\($0)\"" }.joined(separator: ",")
        let query = """
        { viewer { accounts(filter:{accountTag:"\(accountId)"}) {
          rumPageloadEventsAdaptiveGroups(limit:100, filter:{
            datetime_geq:"\(dateFormat.string(from: from))",
            datetime_lt:"\(dateFormat.string(from: to))",
            requestHost_in:[\(hostList)]
          }) { dimensions { requestHost } sum { visits } }
        } } }
        """
        var request = URLRequest(url: URL(string: "https://api.cloudflare.com/client/v4/graphql")!, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["query": query])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AnalyticsError.invalidData }
        if [401, 403].contains(http.statusCode) { throw AnalyticsError.rejected }
        guard http.statusCode == 200 else { throw AnalyticsError.invalidData }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        if let errors = envelope.errors, !errors.isEmpty {
            if errors.contains(where: { $0.message.localizedCaseInsensitiveContains("auth") }) {
                throw AnalyticsError.rejected
            }
            throw AnalyticsError.invalidData
        }
        guard let groups = envelope.data?.viewer.accounts.first?.rumPageloadEventsAdaptiveGroups else {
            throw AnalyticsError.rejected
        }
        var totals = Dictionary(uniqueKeysWithValues: hosts.map { ($0, 0) })
        for group in groups {
            let host = group.dimensions.requestHost.lowercased()
            let canonical = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            if totals[canonical] != nil {
                totals[canonical, default: 0] += Int(group.sum.visits.rounded())
            }
        }
        return totals
    }
}
