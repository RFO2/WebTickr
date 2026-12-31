import Foundation
import Security

// RFO2: SiteReading now carries optional yesterday and 7-day daily history for sparklines and deltas.
struct SiteReading: Codable, Equatable, Sendable {
    let today: Int
    let allTime: Int
    let historyFrom: Date?
    let fetched: Date
    let sourceLabel: String
    let error: String?
    let yesterday: Int?
    let dailyHistory: [Int]?

    init(
        today: Int,
        allTime: Int,
        historyFrom: Date?,
        fetched: Date,
        sourceLabel: String,
        error: String?,
        yesterday: Int? = nil,
        dailyHistory: [Int]? = nil
    ) {
        self.today = today
        self.allTime = allTime
        self.historyFrom = historyFrom
        self.fetched = fetched
        self.sourceLabel = sourceLabel
        self.error = error
        self.yesterday = yesterday
        self.dailyHistory = dailyHistory
    }

    // RFO2: Day-over-day percent change comparing today against yesterday when available.
    var dayOverDayDeltaPercent: Int? {
        guard let yesterday, yesterday > 0 else { return nil }
        let pct = (Double(today - yesterday) / Double(yesterday)) * 100.0
        return Int(pct.rounded())
    }

    // RFO2: Rolling 7-day sum from dailyHistory when available.
    var sevenDayTotal: Int? {
        guard let dailyHistory, !dailyHistory.isEmpty else { return nil }
        return dailyHistory.reduce(0, +)
    }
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

    // RFO2: Distinct non-empty per-site errors recorded during the most recent fetch.
    var siteErrors: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for reading in readings.values {
            guard let err = reading.error?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !err.isEmpty, seen.insert(err).inserted else { continue }
            result.append(err)
        }
        return result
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

// RFO2: Distinguishes static API tokens from OAuth sessions so static tokens never trigger OAuth refresh.
enum CredentialAuthMode: String, Codable, Equatable, Sendable {
    case staticToken
    case oauth
}

// RFO2: Identifies which analytics provider owns a credential slot.
enum AnalyticsProvider: String, Equatable, Sendable {
    case cloudflare
    case google

    var displayName: String {
        switch self {
        case .cloudflare: "Cloudflare"
        case .google: "Google Analytics"
        }
    }
}

// RFO2: Logical credential slots used by Keychain and in-memory test stores.
enum CredentialSecretKey: String, Equatable, CaseIterable, Sendable {
    case cloudflareAccess
    case cloudflareRefresh
    case googleAccess
    case googleRefresh
}

// RFO2: Abstracts secret and auth-metadata persistence so credential flows are unit-testable without live Keychain.
protocol CredentialStore {
    func readSecret(for key: CredentialSecretKey) -> String?
    func saveSecret(_ value: String, for key: CredentialSecretKey) -> Bool
    func deleteSecret(for key: CredentialSecretKey) -> Bool
    func readDouble(for key: String) -> Double
    func setDouble(_ value: Double, for key: String)
    func readString(for key: String) -> String?
    func setString(_ value: String, for key: String)
    func removeValue(for key: String)
}

// RFO2: Production Keychain and UserDefaults backing store for analytics credentials.
struct KeychainCredentialStore: CredentialStore, Sendable {
    private static func query(for key: CredentialSecretKey) -> [String: Any] {
        switch key {
        case .cloudflareAccess:
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "Website Visits Cloudflare",
                kSecAttrAccount as String: "analytics"
            ]
        case .cloudflareRefresh:
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "Website Visits Cloudflare",
                kSecAttrAccount as String: "analytics_refresh_token"
            ]
        case .googleAccess:
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "WebTickr Google Analytics",
                kSecAttrAccount as String: "ga4_access_token"
            ]
        case .googleRefresh:
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "WebTickr Google Analytics",
                kSecAttrAccount as String: "ga4_refresh_token"
            ]
        }
    }

    func readSecret(for key: CredentialSecretKey) -> String? {
        var q = Self.query(for: key)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func saveSecret(_ value: String, for key: CredentialSecretKey) -> Bool {
        let query = Self.query(for: key)
        let data = Data(value.utf8)
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    func deleteSecret(for key: CredentialSecretKey) -> Bool {
        let status = SecItemDelete(Self.query(for: key) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    func readDouble(for key: String) -> Double {
        UserDefaults.standard.double(forKey: key)
    }

    func setDouble(_ value: Double, for key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }

    func readString(for key: String) -> String? {
        UserDefaults.standard.string(forKey: key)
    }

    func setString(_ value: String, for key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }

    func removeValue(for key: String) {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

enum AnalyticsError: LocalizedError, Equatable, Sendable {
    case noCredentials
    case rejected
    // RFO2: Distinct error for expired/invalid OAuth refresh sessions requiring interactive sign-in.
    case reauthRequired(String)
    // RFO2: Distinct error when Keychain fails to persist refreshed or saved tokens atomically.
    case tokenPersistenceFailed(String)
    case invalidData
    case noSitesFound

    var errorDescription: String? {
        switch self {
        case .noCredentials:
            "No analytics token saved yet."
        case .rejected:
            "Token was rejected. Double-check read-only analytics permissions."
        case let .reauthRequired(provider):
            "\(provider) session expired. Please sign in again in Settings."
        case let .tokenPersistenceFailed(provider):
            "Couldn't save \(provider) credentials to Keychain."
        case .invalidData:
            "Received an unexpected response from the analytics server."
        case .noSitesFound:
            "Connected successfully, but no Web Analytics sites were found on this account."
        }
    }
}

struct Analytics {
    static let settingsPage = URL(string: "https://dash.cloudflare.com/profile/api-tokens")!
    static let cloudflareQuickTokenURL: URL = {
        var comps = URLComponents(string: "https://dash.cloudflare.com/profile/api-tokens")!
        let permissions = #"[{"key":"account_analytics","type":"read"},{"key":"account_settings","type":"read"}]"#
        comps.queryItems = [
            URLQueryItem(name: "permissionGroupKeys", value: permissions),
            URLQueryItem(name: "accountId", value: "*"),
            URLQueryItem(name: "name", value: "WebTickr Read-Only")
        ]
        return comps.url ?? settingsPage
    }()
    static let dashboard = URL(string: "https://dash.cloudflare.com/?to=/:account/web-analytics")!
    static let ga4Dashboard = URL(string: "https://analytics.google.com/")!

    /// Ephemeral URLSession so authenticated Cloudflare/GA4 responses and Bearer headers are never written to disk URLCache.
    static let secureSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        return URLSession(configuration: config)
    }()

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

    private static var cfRefreshCredential: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "Website Visits Cloudflare",
        kSecAttrAccount as String: "analytics_refresh_token"
    ] }

    private static var gaCredential: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "WebTickr Google Analytics",
        kSecAttrAccount as String: "ga4_access_token"
    ] }

    private static var gaRefreshCredential: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "WebTickr Google Analytics",
        kSecAttrAccount as String: "ga4_refresh_token"
    ] }

    private static let cfExpiresAtKey = "WebTickrCloudflareTokenExpiresAt"
    // RFO2: Tracks whether stored Cloudflare credentials came from a static token or an OAuth session.
    static let cfAuthModeKey = "WebTickrCloudflareAuthMode"
    private static let gaExpiresAtKey = "WebTickrGoogleTokenExpiresAt"
    // RFO2: Tracks whether stored Google credentials came from a static token or an OAuth session.
    static let gaAuthModeKey = "WebTickrGoogleAuthMode"

    private static func keys(for provider: AnalyticsProvider) -> (
        access: CredentialSecretKey,
        refresh: CredentialSecretKey,
        expiresAt: String,
        authMode: String
    ) {
        switch provider {
        case .cloudflare: (.cloudflareAccess, .cloudflareRefresh, cfExpiresAtKey, cfAuthModeKey)
        case .google: (.googleAccess, .googleRefresh, gaExpiresAtKey, gaAuthModeKey)
        }
    }

    // RFO2: Saves access/refresh tokens and auth mode atomically, rolling back to prior values on any write/delete failure.
    static func saveProviderTokens(
        provider: AnalyticsProvider,
        accessToken: String,
        refreshToken: String?,
        expiresIn: Int?,
        authMode: CredentialAuthMode,
        now: Date = .now,
        store: any CredentialStore = KeychainCredentialStore()
    ) throws {
        let slot = keys(for: provider)
        let previousAccess = store.readSecret(for: slot.access)
        let previousRefresh = store.readSecret(for: slot.refresh)
        let previousExpiresAt = store.readDouble(for: slot.expiresAt)
        let previousMode = store.readString(for: slot.authMode)

        func rollback() {
            if let previousAccess {
                _ = store.saveSecret(previousAccess, for: slot.access)
            } else {
                _ = store.deleteSecret(for: slot.access)
            }
            if let previousRefresh {
                _ = store.saveSecret(previousRefresh, for: slot.refresh)
            } else {
                _ = store.deleteSecret(for: slot.refresh)
            }
            if previousExpiresAt > 0 {
                store.setDouble(previousExpiresAt, for: slot.expiresAt)
            } else {
                store.removeValue(for: slot.expiresAt)
            }
            if let previousMode {
                store.setString(previousMode, for: slot.authMode)
            } else {
                store.removeValue(for: slot.authMode)
            }
        }

        guard store.saveSecret(accessToken, for: slot.access) else {
            throw AnalyticsError.tokenPersistenceFailed(provider.displayName)
        }

        switch authMode {
        case .staticToken:
            guard store.deleteSecret(for: slot.refresh) else {
                rollback()
                throw AnalyticsError.tokenPersistenceFailed(provider.displayName)
            }
            store.removeValue(for: slot.expiresAt)
            store.setString(CredentialAuthMode.staticToken.rawValue, for: slot.authMode)

        case .oauth:
            if let refreshToken, !refreshToken.isEmpty {
                guard store.saveSecret(refreshToken, for: slot.refresh) else {
                    rollback()
                    throw AnalyticsError.tokenPersistenceFailed(provider.displayName)
                }
            }
            if let expiresIn, expiresIn > 0 {
                let expiry = now.addingTimeInterval(TimeInterval(max(60, expiresIn - 120)))
                store.setDouble(expiry.timeIntervalSince1970, for: slot.expiresAt)
            } else {
                store.removeValue(for: slot.expiresAt)
            }
            store.setString(CredentialAuthMode.oauth.rawValue, for: slot.authMode)
        }
    }

    // RFO2: Only OAuth sessions with a stored refresh token are eligible for token refresh.
    static func canRefreshOAuth(
        provider: AnalyticsProvider,
        store: any CredentialStore = KeychainCredentialStore()
    ) -> Bool {
        let slot = keys(for: provider)
        if let raw = store.readString(for: slot.authMode),
           let mode = CredentialAuthMode(rawValue: raw) {
            guard mode == .oauth else { return false }
        }
        guard let refresh = store.readSecret(for: slot.refresh), !refresh.isEmpty else {
            return false
        }
        return true
    }

    // RFO2: Shared OAuth refresh flow testable offline via injected credential store and HTTP sender.
    static func refreshProviderAccessToken(
        provider: AnalyticsProvider,
        clientID: String,
        tokenURL: URL,
        store: any CredentialStore = KeychainCredentialStore(),
        now: Date = .now,
        send: (URLRequest) async throws -> (Data, HTTPURLResponse)
    ) async throws -> String {
        let slot = keys(for: provider)
        if let raw = store.readString(for: slot.authMode),
           let mode = CredentialAuthMode(rawValue: raw), mode != .oauth {
            throw AnalyticsError.reauthRequired(provider.displayName)
        }
        guard let refreshToken = store.readSecret(for: slot.refresh), !refreshToken.isEmpty else {
            throw AnalyticsError.reauthRequired(provider.displayName)
        }
        let trimmedClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty else {
            throw AnalyticsError.reauthRequired(provider.displayName)
        }

        var req = URLRequest(url: tokenURL, timeoutInterval: 12)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var comps = URLComponents()
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: trimmedClientID),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "grant_type", value: "refresh_token")
        ]
        req.httpBody = comps.percentEncodedQuery?.data(using: .utf8)

        let (data, http) = try await send(req)
        guard http.statusCode == 200 else {
            throw AnalyticsError.reauthRequired(provider.displayName)
        }
        struct RefreshResponse: Decodable {
            let access_token: String
            let refresh_token: String?
            let expires_in: Int?
        }
        let decoded: RefreshResponse
        do {
            decoded = try JSONDecoder().decode(RefreshResponse.self, from: data)
        } catch {
            throw AnalyticsError.invalidData
        }
        try saveProviderTokens(
            provider: provider,
            accessToken: decoded.access_token,
            refreshToken: decoded.refresh_token,
            expiresIn: decoded.expires_in,
            authMode: .oauth,
            now: now,
            store: store
        )
        return decoded.access_token
    }

    // RFO2: Shared token resolver that never triggers OAuth refresh for static API tokens.
    static func validAccessToken(
        provider: AnalyticsProvider,
        store: any CredentialStore = KeychainCredentialStore(),
        now: Date = .now,
        refresh: () async throws -> String
    ) async throws -> String {
        let slot = keys(for: provider)
        let expiresAt = store.readDouble(for: slot.expiresAt)
        let isExpired = expiresAt > 0 && now.timeIntervalSince1970 >= expiresAt
        if !isExpired, let saved = store.readSecret(for: slot.access), !saved.isEmpty {
            return saved
        }
        if canRefreshOAuth(provider: provider, store: store) {
            return try await refresh()
        }
        if let saved = store.readSecret(for: slot.access), !saved.isEmpty {
            return saved
        }
        throw AnalyticsError.noCredentials
    }

    // RFO2: Defaulted store parameter keeps Keychain behavior while enabling offline failure tests.
    static func saveToken(_ token: String, store: any CredentialStore = KeychainCredentialStore()) -> Bool {
        saveCloudflareTokens(accessToken: token, refreshToken: nil, expiresIn: nil, authMode: .staticToken, store: store)
    }

    static func saveCloudflareTokens(
        accessToken: String,
        refreshToken: String?,
        expiresIn: Int?,
        authMode: CredentialAuthMode = .oauth,
        store: any CredentialStore = KeychainCredentialStore()
    ) -> Bool {
        do {
            try saveProviderTokens(
                provider: .cloudflare,
                accessToken: accessToken,
                refreshToken: refreshToken,
                expiresIn: expiresIn,
                authMode: authMode,
                store: store
            )
            return true
        } catch {
            return false
        }
    }

    static func hasCloudflareToken() -> Bool {
        let store = KeychainCredentialStore()
        if let access = store.readSecret(for: .cloudflareAccess), !access.isEmpty { return true }
        return canRefreshOAuth(provider: .cloudflare, store: store)
    }

    static func hasCloudflareRefreshToken() -> Bool {
        canRefreshOAuth(provider: .cloudflare)
    }

    static func clearCloudflareToken() {
        let store = KeychainCredentialStore()
        _ = store.deleteSecret(for: .cloudflareAccess)
        _ = store.deleteSecret(for: .cloudflareRefresh)
        store.removeValue(for: cfExpiresAtKey)
        store.removeValue(for: cfAuthModeKey)
    }

    static func saveCloudflareClientID(_ clientID: String) {
        UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "WebTickrCloudflareOAuthClientID")
    }

    static func cloudflareClientID() -> String {
        let stored = (UserDefaults.standard.string(forKey: "WebTickrCloudflareOAuthClientID") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !stored.isEmpty { return stored }
        return (Bundle.main.object(forInfoDictionaryKey: "WebTickrCloudflareOAuthClientID") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func saveCloudflareScopes(_ scopes: String) {
        UserDefaults.standard.set(scopes.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "WebTickrCloudflareOAuthScopes")
    }

    static func cloudflareScopes() -> String {
        let stored = (UserDefaults.standard.string(forKey: "WebTickrCloudflareOAuthScopes") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !stored.isEmpty { return stored }
        let bundled = (Bundle.main.object(forInfoDictionaryKey: "WebTickrCloudflareOAuthScopes") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return bundled.isEmpty ? "account.read analytics.read offline_access" : bundled
    }

    static func refreshCloudflareAccessToken() async throws -> String {
        try await refreshProviderAccessToken(
            provider: .cloudflare,
            clientID: cloudflareClientID(),
            tokenURL: URL(string: "https://dash.cloudflare.com/oauth2/token")!
        ) { req in
            let (data, resp) = try await secureSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw AnalyticsError.invalidData }
            return (data, http)
        }
    }

    static func validCloudflareAccessToken() async throws -> String {
        try await validAccessToken(provider: .cloudflare) {
            try await refreshCloudflareAccessToken()
        }
    }

    // RFO2: Defaulted store parameter keeps Keychain behavior while enabling offline failure tests.
    static func saveGoogleToken(_ token: String, store: any CredentialStore = KeychainCredentialStore()) -> Bool {
        saveGoogleTokens(accessToken: token, refreshToken: nil, expiresIn: nil, authMode: .staticToken, store: store)
    }

    static func saveGoogleTokens(
        accessToken: String,
        refreshToken: String?,
        expiresIn: Int?,
        authMode: CredentialAuthMode = .oauth,
        store: any CredentialStore = KeychainCredentialStore()
    ) -> Bool {
        do {
            try saveProviderTokens(
                provider: .google,
                accessToken: accessToken,
                refreshToken: refreshToken,
                expiresIn: expiresIn,
                authMode: authMode,
                store: store
            )
            return true
        } catch {
            return false
        }
    }

    static func hasGoogleToken() -> Bool {
        let store = KeychainCredentialStore()
        if let access = store.readSecret(for: .googleAccess), !access.isEmpty { return true }
        return canRefreshOAuth(provider: .google, store: store)
    }

    static func hasGoogleRefreshToken() -> Bool {
        canRefreshOAuth(provider: .google)
    }

    static func clearGoogleToken() {
        let store = KeychainCredentialStore()
        _ = store.deleteSecret(for: .googleAccess)
        _ = store.deleteSecret(for: .googleRefresh)
        store.removeValue(for: gaExpiresAtKey)
        store.removeValue(for: gaAuthModeKey)
    }

    static func saveGoogleClientID(_ clientID: String) {
        UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "WebTickrGoogleOAuthClientID")
    }

    static func googleClientID() -> String {
        let stored = (UserDefaults.standard.string(forKey: "WebTickrGoogleOAuthClientID") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !stored.isEmpty { return stored }
        return (Bundle.main.object(forInfoDictionaryKey: "WebTickrGoogleOAuthClientID") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func refreshGoogleAccessToken() async throws -> String {
        try await refreshProviderAccessToken(
            provider: .google,
            clientID: googleClientID(),
            tokenURL: URL(string: "https://oauth2.googleapis.com/token")!
        ) { req in
            let (data, resp) = try await secureSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw AnalyticsError.invalidData }
            return (data, http)
        }
    }

    static func validGoogleAccessToken() async throws -> String {
        try await validAccessToken(provider: .google) {
            try await refreshGoogleAccessToken()
        }
    }

    #if DEBUG
    // MARK: - Local Wrangler Fallback (Debug builds only)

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
    #endif

    // MARK: - Cloudflare Auto-Discovery (Proves Ownership Automatically)

    private struct CFPage: Decodable {
        let total_pages: Int?
    }

    private struct CFAccountsResponse: Decodable {
        struct Account: Decodable { let id: String; let name: String }
        let success: Bool
        let result: [Account]?
        let result_info: CFPage?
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
        let result_info: CFPage?
    }

    private static func cloudflareAccounts(token: String) async throws -> [CFAccountsResponse.Account] {
        var page = 1
        var accounts: [CFAccountsResponse.Account] = []
        var seen = Set<String>()
        while page <= 10 {
            guard let url = URL(string: "https://api.cloudflare.com/client/v4/accounts?per_page=50&page=\(page)") else {
                throw AnalyticsError.invalidData
            }
            var req = URLRequest(url: url, timeoutInterval: 12)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, resp) = try await secureSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw AnalyticsError.invalidData }
            if [401, 403].contains(http.statusCode) { throw AnalyticsError.rejected }
            guard http.statusCode == 200 else { throw AnalyticsError.invalidData }
            let decoded = try JSONDecoder().decode(CFAccountsResponse.self, from: data)
            guard decoded.success, let batch = decoded.result else { throw AnalyticsError.rejected }
            if batch.isEmpty || batch.contains(where: { seen.contains($0.id) }) { break }
            for account in batch where seen.insert(account.id).inserted { accounts.append(account) }
            let total = decoded.result_info?.total_pages ?? page
            if page >= total || batch.count < 50 { break }
            page += 1
        }
        if accounts.isEmpty { throw AnalyticsError.rejected }
        return accounts
    }

    private static func cloudflareRumSites(token: String, accountID: String) async -> [CFRumSitesResponse.Site] {
        guard let encoded = accountID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return [] }
        var page = 1
        var sites: [CFRumSitesResponse.Site] = []
        var seen = Set<String>()
        while page <= 10 {
            guard let rumURL = URL(string: "https://api.cloudflare.com/client/v4/accounts/\(encoded)/rum/site_info/list?per_page=50&page=\(page)") else { break }
            var rumReq = URLRequest(url: rumURL, timeoutInterval: 12)
            rumReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            guard let (rumData, rumResp) = try? await secureSession.data(for: rumReq),
                  let rumHttp = rumResp as? HTTPURLResponse, rumHttp.statusCode == 200,
                  let rumDecoded = try? JSONDecoder().decode(CFRumSitesResponse.self, from: rumData),
                  let batch = rumDecoded.result else { break }
            if batch.isEmpty { break }
            let fresh = batch.filter { seen.insert($0.site_tag).inserted }
            if fresh.isEmpty { break }
            sites.append(contentsOf: fresh)
            let total = rumDecoded.result_info?.total_pages ?? page
            if page >= total || batch.count < 50 { break }
            page += 1
        }
        return sites
    }

    static func discoverCloudflareSites(token: String) async throws -> [DiscoveredCloudflareSite] {
        let accounts = try await cloudflareAccounts(token: token)

        var discovered: [DiscoveredCloudflareSite] = []
        for account in accounts {
            for s in await cloudflareRumSites(token: token, accountID: account.id) {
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

    static func discoverCloudflareSitesUsingSavedToken() async throws -> [DiscoveredCloudflareSite] {
        if hasCloudflareToken() {
            let token = try await validCloudflareAccessToken()
            do {
                return try await discoverCloudflareSites(token: token)
            } catch AnalyticsError.rejected where hasCloudflareRefreshToken() {
                let refreshed = try await refreshCloudflareAccessToken()
                return try await discoverCloudflareSites(token: refreshed)
            }
        }
        #if DEBUG
        // RFO2: Local Wrangler fallback is strictly Debug-only so Release builds never inspect dev CLI credentials.
        if UserDefaults.standard.bool(forKey: "WebTickrUseLocalWrangler"), let local = wranglerToken(), !local.isEmpty {
            return try await discoverCloudflareSites(token: local)
        }
        #endif
        throw AnalyticsError.noCredentials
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
        let nextPageToken: String?
    }

    static func discoverGA4Properties(accessToken: String) async throws -> [DiscoveredGA4Property] {
        var pageToken: String?
        var props: [DiscoveredGA4Property] = []
        var pages = 0
        repeat {
            pages += 1
            var comps = URLComponents(string: "https://analyticsadmin.googleapis.com/v1beta/accountSummaries")!
            var items = [URLQueryItem(name: "pageSize", value: "200")]
            if let pageToken, !pageToken.isEmpty {
                items.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            comps.queryItems = items
            guard let url = comps.url else { throw AnalyticsError.invalidData }
            var req = URLRequest(url: url, timeoutInterval: 12)
            req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            let (data, resp) = try await secureSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw AnalyticsError.invalidData }
            if [401, 403].contains(http.statusCode) { throw AnalyticsError.rejected }
            guard http.statusCode == 200 else { throw AnalyticsError.invalidData }

            let decoded = try JSONDecoder().decode(GA4AccountSummariesResponse.self, from: data)
            for summary in decoded.accountSummaries ?? [] {
                for p in summary.propertySummaries ?? [] {
                    let numID = p.property.replacingOccurrences(of: "properties/", with: "")
                    guard !numID.isEmpty, numID.allSatisfy(\.isNumber) else { continue }
                    props.append(DiscoveredGA4Property(id: numID, displayName: p.displayName, accountName: summary.displayName))
                }
            }
            pageToken = decoded.nextPageToken
        } while pageToken?.isEmpty == false && pages < 10
        return props
    }

    static func discoverGA4PropertiesUsingSavedToken() async throws -> [DiscoveredGA4Property] {
        let token = try await validGoogleAccessToken()
        do {
            return try await discoverGA4Properties(accessToken: token)
        } catch AnalyticsError.rejected where hasGoogleRefreshToken() {
            let refreshed = try await refreshGoogleAccessToken()
            return try await discoverGA4Properties(accessToken: refreshed)
        }
    }

    private struct GA4ReportResponse: Decodable {
        struct Row: Decodable {
            struct DimensionValue: Decodable { let value: String }
            struct MetricValue: Decodable { let value: String }
            let dimensionValues: [DimensionValue]?
            let metricValues: [MetricValue]?
        }
        let rows: [Row]?
    }

    private static func fetchGA4Reading(accessToken: String, propertyId: String, now: Date) async throws -> SiteReading {
        let cleanID = propertyId.replacingOccurrences(of: "properties/", with: "")
        guard !cleanID.isEmpty, cleanID.allSatisfy(\.isNumber),
              let url = URL(string: "https://analyticsdata.googleapis.com/v1beta/properties/\(cleanID):runReport") else {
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
            let (data, resp) = try await secureSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw AnalyticsError.invalidData }
            if [401, 403].contains(http.statusCode) { throw AnalyticsError.rejected }
            guard http.statusCode == 200 else { throw AnalyticsError.invalidData }
            let decoded = try JSONDecoder().decode(GA4ReportResponse.self, from: data)
            let raw = decoded.rows?.first?.metricValues?.first?.value ?? "0"
            return Int(Double(raw) ?? 0)
        }

        // RFO2: Fetch 7-day daily session series for sparklines and yesterday delta; degrades safely to nil.
        func runSevenDaySeries() async -> [Int]? {
            let body: [String: Any] = [
                "dateRanges": [["startDate": "6daysAgo", "endDate": "today"]],
                "dimensions": [["name": "date"]],
                "metrics": [["name": "sessions"]]
            ]
            var req = URLRequest(url: url, timeoutInterval: 12)
            req.httpMethod = "POST"
            req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            guard let encoded = try? JSONSerialization.data(withJSONObject: body) else { return nil }
            req.httpBody = encoded
            guard let (data, resp) = try? await secureSession.data(for: req),
                  let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let decoded = try? JSONDecoder().decode(GA4ReportResponse.self, from: data) else { return nil }
            var byDayKey: [String: Int] = [:]
            for row in decoded.rows ?? [] {
                guard let key = row.dimensionValues?.first?.value,
                      let raw = row.metricValues?.first?.value else { continue }
                byDayKey[key] = max(0, Int(Double(raw) ?? 0))
            }
            let fmt = DateFormatter()
            fmt.calendar = calendar
            fmt.timeZone = calendar.timeZone
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "yyyyMMdd"
            let todayStart = calendar.startOfDay(for: now)
            return (0..<7).map { offset in
                let d = calendar.date(byAdding: .day, value: offset - 6, to: todayStart)!
                return byDayKey[fmt.string(from: d)] ?? 0
            }
        }

        async let todayCount = runRange(startDate: "today", endDate: "today")
        // GA4 Data API rejects any start date before 2015-08-14.
        async let allTimeCount = runRange(startDate: "2015-08-14", endDate: "today")
        async let series = runSevenDaySeries()
        let (today, allTime, daily) = try await (todayCount, allTimeCount, series)
        var normalizedSeries = daily
        if var s = normalizedSeries, s.count == 7 {
            s[6] = today
            normalizedSeries = s
        }
        let yesterday = normalizedSeries.flatMap { $0.count >= 2 ? $0[$0.count - 2] : nil }
        return SiteReading(today: today, allTime: max(today, allTime), historyFrom: nil,
                           fetched: now, sourceLabel: "Google Analytics", error: nil,
                           yesterday: yesterday, dailyHistory: normalizedSeries)
    }

    // MARK: - Unified Multi-Provider Fetch

    // RFO2: Builds an error-annotated reading preserving same-day cached counts when available.
    private static func errorReading(for site: TrackedSite, error: Error, previous: Snapshot?, now: Date) -> SiteReading {
        let prior = previous.flatMap { calendar.isDate($0.day, inSameDayAs: now) ? $0.reading(for: site) : nil }
        return SiteReading(
            today: prior?.today ?? 0,
            allTime: prior?.allTime ?? 0,
            historyFrom: prior?.historyFrom,
            fetched: now,
            sourceLabel: site.source.displayName,
            error: error.localizedDescription,
            yesterday: prior?.yesterday,
            dailyHistory: prior?.dailyHistory
        )
    }

    // RFO2: Multi-provider fetch orchestrator that never swallows one provider's error when the other succeeds.
    static func fetchMultiProvider(
        sites: [TrackedSite],
        previous: Snapshot?,
        now: Date = .now,
        fetchCloudflare: @Sendable ([TrackedSite], Snapshot?, Date) async throws -> [String: SiteReading],
        fetchGoogle: @Sendable ([TrackedSite], Snapshot?, Date) async throws -> [String: SiteReading]
    ) async throws -> Snapshot {
        let today = calendar.startOfDay(for: now)
        var readings: [String: SiteReading] = [:]
        var firstError: Error?

        let cfSites = sites.filter {
            if case .cloudflare = $0.source { return $0.isEnabled }
            return false
        }
        if !cfSites.isEmpty {
            do {
                let cfResults = try await fetchCloudflare(cfSites, previous, now)
                for (k, v) in cfResults { readings[k] = v }
            } catch {
                firstError = firstError ?? error
                for site in cfSites {
                    readings[site.id.uuidString] = errorReading(for: site, error: error, previous: previous, now: now)
                }
            }
        }

        let gaSites = sites.filter {
            if case .googleAnalytics = $0.source { return $0.isEnabled }
            return false
        }
        if !gaSites.isEmpty {
            do {
                let gaResults = try await fetchGoogle(gaSites, previous, now)
                for (k, v) in gaResults { readings[k] = v }
            } catch {
                firstError = firstError ?? error
                for site in gaSites {
                    readings[site.id.uuidString] = errorReading(for: site, error: error, previous: previous, now: now)
                }
            }
        }

        let anySucceeded = readings.values.contains { $0.error == nil }
        if !anySucceeded, let err = firstError {
            throw err
        }

        return Snapshot(day: today, fetched: now, readings: readings, visits: nil, historyFrom: nil, priorVisits: nil)
    }

    static func fetch(sites: [TrackedSite], previous: Snapshot?, now: Date = .now) async throws -> Snapshot {
        try await fetchMultiProvider(
            sites: sites,
            previous: previous,
            now: now,
            fetchCloudflare: { cfSites, prev, timestamp in
                try await fetchCloudflareGroup(sites: cfSites, previous: prev, now: timestamp)
            },
            fetchGoogle: { gaSites, prev, timestamp in
                var gaToken = try await validGoogleAccessToken()
                var results: [String: SiteReading] = [:]
                var firstGAError: Error?
                var terminalAuthError: Error?
                for site in gaSites {
                    if let terminalAuthError {
                        results[site.id.uuidString] = errorReading(for: site, error: terminalAuthError, previous: prev, now: timestamp)
                        continue
                    }
                    guard case let .googleAnalytics(propertyId, _) = site.source else { continue }
                    do {
                        results[site.id.uuidString] = try await fetchGA4Reading(accessToken: gaToken, propertyId: propertyId, now: timestamp)
                    } catch AnalyticsError.rejected where hasGoogleRefreshToken() {
                        do {
                            gaToken = try await refreshGoogleAccessToken()
                            results[site.id.uuidString] = try await fetchGA4Reading(accessToken: gaToken, propertyId: propertyId, now: timestamp)
                        } catch {
                            firstGAError = firstGAError ?? error
                            if let ae = error as? AnalyticsError {
                                switch ae {
                                case .reauthRequired, .tokenPersistenceFailed:
                                    terminalAuthError = ae
                                default:
                                    break
                                }
                            }
                            results[site.id.uuidString] = errorReading(for: site, error: error, previous: prev, now: timestamp)
                        }
                    } catch {
                        firstGAError = firstGAError ?? error
                        results[site.id.uuidString] = errorReading(for: site, error: error, previous: prev, now: timestamp)
                    }
                }
                if results.values.allSatisfy({ $0.error != nil }), let err = terminalAuthError ?? firstGAError {
                    throw err
                }
                return results
            }
        )
    }

    private static func fetchCloudflareGroup(sites: [TrackedSite], previous: Snapshot?, now: Date) async throws -> [String: SiteReading] {
        if hasCloudflareToken() {
            let token = try await validCloudflareAccessToken()
            do {
                return try await queryCloudflareSites(token: token, sites: sites, previous: previous, now: now)
            } catch AnalyticsError.rejected where hasCloudflareRefreshToken() {
                let refreshed = try await refreshCloudflareAccessToken()
                return try await queryCloudflareSites(token: refreshed, sites: sites, previous: previous, now: now)
            }
        }
        #if DEBUG
        // RFO2: Wrangler CLI fallback is strictly Debug-only and excluded from Release builds.
        guard UserDefaults.standard.bool(forKey: "WebTickrUseLocalWrangler") else {
            throw AnalyticsError.noCredentials
        }
        let token: String
        if let current = wranglerToken() {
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
        #else
        throw AnalyticsError.noCredentials
        #endif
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

            // RFO2: Fetch 7-day daily buckets in one GraphQL call for sparklines and yesterday delta.
            let sevenDaysStart = calendar.date(byAdding: .day, value: -6, to: today)!
            let dailySeriesByHost = await queryCloudflareDailySeries(
                token: token, accountId: accountId, hosts: hosts, from: sevenDaysStart, to: tomorrow, today: today
            )

            for site in accountSites {
                let todayCount = todayMap[site.host] ?? 0
                let prior = priorTotals[site.host] ?? 0
                let historyFrom = canResumeAll
                    ? (previous?.reading(for: site)?.historyFrom ?? oldestFullDay)
                    : oldestFullDay
                var series = dailySeriesByHost?[site.host] ?? previous?.reading(for: site)?.dailyHistory
                if var s = series, s.count == 7 {
                    s[6] = todayCount
                    series = s
                }
                let yesterday = series.flatMap { $0.count >= 2 ? $0[$0.count - 2] : nil }
                output[site.id.uuidString] = SiteReading(
                    today: todayCount,
                    allTime: prior + todayCount,
                    historyFrom: historyFrom,
                    fetched: now,
                    sourceLabel: "Cloudflare",
                    error: nil,
                    yesterday: yesterday,
                    dailyHistory: series
                )
            }
        }
        return output
    }

    // RFO2: GraphQL response shape for 7-day daily sparkline buckets grouped by host and date.
    private struct DailyEnvelope: Decodable {
        struct Viewer: Decodable {
            struct Account: Decodable {
                struct Group: Decodable {
                    struct Dimensions: Decodable {
                        let requestHost: String
                        let date: String
                    }
                    struct Sum: Decodable { let visits: Double }
                    let dimensions: Dimensions
                    let sum: Sum
                }
                let rumPageloadEventsAdaptiveGroups: [Group]
            }
            let accounts: [Account]
        }
        struct ResponseData: Decodable { let viewer: Viewer }
        let data: ResponseData?
    }

    // RFO2: Fetch 7-day daily visit history per host; returns nil on error so primary counts stay resilient.
    private static func queryCloudflareDailySeries(
        token: String, accountId: String, hosts: [String], from: Date, to: Date, today: Date
    ) async -> [String: [Int]]? {
        let dateFormat = ISO8601DateFormatter()
        let safeAccount = GraphQLText.string(accountId)
        let expanded = hosts.flatMap { [$0, "www." + $0] }
        let hostList = expanded.map { "\"\(GraphQLText.string($0))\"" }.joined(separator: ",")
        let query = """
        { viewer { accounts(filter:{accountTag:"\(safeAccount)"}) {
          rumPageloadEventsAdaptiveGroups(limit:500, filter:{
            datetime_geq:"\(dateFormat.string(from: from))",
            datetime_lt:"\(dateFormat.string(from: to))",
            requestHost_in:[\(hostList)]
          }) { dimensions { requestHost date } sum { visits } }
        } } }
        """
        var request = URLRequest(url: URL(string: "https://api.cloudflare.com/client/v4/graphql")!, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let body = try? JSONEncoder().encode(["query": query]) else { return nil }
        request.httpBody = body
        guard let (data, response) = try? await secureSession.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let envelope = try? JSONDecoder().decode(DailyEnvelope.self, from: data),
              let rows = envelope.data?.viewer.accounts.first?.rumPageloadEventsAdaptiveGroups else {
            return nil
        }
        let dayFmt = DateFormatter()
        dayFmt.calendar = calendar
        dayFmt.timeZone = calendar.timeZone
        dayFmt.locale = Locale(identifier: "en_US_POSIX")
        dayFmt.dateFormat = "yyyy-MM-dd"
        let dayKeys = (0..<7).map { offset -> String in
            let d = calendar.date(byAdding: .day, value: offset - 6, to: today)!
            return dayFmt.string(from: d)
        }
        let dayIndex = Dictionary(uniqueKeysWithValues: dayKeys.enumerated().map { ($0.element, $0.offset) })
        var result = Dictionary(uniqueKeysWithValues: hosts.map { ($0, Array(repeating: 0, count: 7)) })
        for row in rows {
            let host = row.dimensions.requestHost.lowercased()
            let canonical = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            guard result[canonical] != nil, let idx = dayIndex[row.dimensions.date] else { continue }
            let rounded = row.sum.visits.rounded()
            guard rounded.isFinite, rounded >= 0, rounded < Double(Int.max) else { continue }
            result[canonical]?[idx] += Int(rounded)
        }
        return result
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
        let safeAccount = GraphQLText.string(accountId)
        let expanded = hosts.flatMap { [$0, "www." + $0] }
        let hostList = expanded.map { "\"\(GraphQLText.string($0))\"" }.joined(separator: ",")
        let query = """
        { viewer { accounts(filter:{accountTag:"\(safeAccount)"}) {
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
        let (data, response) = try await secureSession.data(for: request)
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
        guard let rows = envelope.data?.viewer.accounts.first?.rumPageloadEventsAdaptiveGroups else {
            throw AnalyticsError.rejected
        }
        let groups = rows.map { (host: $0.dimensions.requestHost, visits: $0.sum.visits) }
        return VisitRollup.totals(hosts: hosts, groups: groups)
    }
}

enum GraphQLText {
    static func string(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "\\\\")
           .replacingOccurrences(of: "\"", with: "\\\"")
           .replacingOccurrences(of: "\n", with: "")
           .replacingOccurrences(of: "\r", with: "")
    }
}

enum VisitRollup {
    static func totals(hosts: [String], groups: [(host: String, visits: Double)]) -> [String: Int] {
        var totals = Dictionary(uniqueKeysWithValues: hosts.map { ($0, 0) })
        for group in groups {
            let host = group.host.lowercased()
            let canonical = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            guard totals[canonical] != nil else { continue }
            let rounded = group.visits.rounded()
            guard rounded.isFinite, rounded >= 0, rounded < Double(Int.max) else { continue }
            totals[canonical, default: 0] += Int(rounded)
        }
        return totals
    }
}
