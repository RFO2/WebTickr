// RFO2: Host, cache, rollup, credential-mode, rollback, and multi-provider error checks. No network and no Keychain.
import Foundation

// RFO2: In-memory CredentialStore with injectable write/delete failures for offline testing.
final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    var secrets: [CredentialSecretKey: String] = [:]
    var doubles: [String: Double] = [:]
    var strings: [String: String] = [:]
    var failSaveKeys: Set<CredentialSecretKey> = []
    var failDeleteKeys: Set<CredentialSecretKey> = []

    func readSecret(for key: CredentialSecretKey) -> String? {
        secrets[key]
    }

    func saveSecret(_ value: String, for key: CredentialSecretKey) -> Bool {
        if failSaveKeys.contains(key) { return false }
        secrets[key] = value
        return true
    }

    func deleteSecret(for key: CredentialSecretKey) -> Bool {
        if failDeleteKeys.contains(key) { return false }
        secrets.removeValue(forKey: key)
        return true
    }

    func readDouble(for key: String) -> Double {
        doubles[key] ?? 0
    }

    func setDouble(_ value: Double, for key: String) {
        doubles[key] = value
    }

    func readString(for key: String) -> String? {
        strings[key]
    }

    func setString(_ value: String, for key: String) {
        strings[key] = value
    }

    func removeValue(for key: String) {
        doubles.removeValue(forKey: key)
        strings.removeValue(forKey: key)
    }
}

// RFO2: Sendable boolean latch for Swift 6 async closure assertions.
final class BoolLatch: @unchecked Sendable {
    var value = false
}

@main struct ParsingChecks {
    static func main() async {
        await runChecks()
    }

    nonisolated static func runChecks() async {
        var count = 0
        func check(_ condition: Bool, _ label: String) {
            precondition(condition, "Failed check: \(label)")
            count += 1
        }

        // Host normalization & cache migration checks
        check(TrackedSite.normalizeHost("https://www.Example.com/path") == "example.com", "www and scheme stripped")
        check(TrackedSite.normalizeHost("example.com.") == "example.com", "trailing dot stripped")
        check(TrackedSite.normalizeHost("  Example.COM  ") == "example.com", "case and space trimmed")
        check(TrackedSite.normalizeHost("not a host").isEmpty, "junk host rejected")
        check(TrackedSite.normalizeHost("www.").isEmpty, "bare www rejected")
        check(TrackedSite.normalizeHost("https://user:pass@evil.example/a") == "evil.example", "userinfo dropped")
        check(TrackedSite.normalizeHost("https://exämple.com") == "xn--exmple-cua.com", "idn becomes punycode")
        check(SiteDetector.prettyName(for: "deep-value.example") == "Deep Value", "display name from the first label")

        let cfSite = TrackedSite(
            host: "example.com",
            displayName: "Example",
            source: .cloudflare(accountId: "abc", host: "example.com")
        )
        let gaSite = TrackedSite(
            host: "ga.example",
            displayName: "GA Example",
            source: .googleAnalytics(propertyId: "123456", measurementId: nil)
        )
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        let legacy = Snapshot(
            day: day, fetched: day, readings: [:],
            visits: ["example.com": 4], historyFrom: day, priorVisits: ["example.com": 10]
        )
        let migrated = legacy.reading(for: cfSite)
        check(migrated?.today == 4 && migrated?.allTime == 14, "legacy cache becomes today plus prior")

        let direct = SiteReading(today: 2, allTime: 9, historyFrom: day, fetched: day, sourceLabel: "Cloudflare", error: nil)
        let current = Snapshot(
            day: day, fetched: day, readings: [cfSite.id.uuidString: direct],
            visits: ["example.com": 99], historyFrom: nil, priorVisits: nil
        )
        check(current.reading(for: cfSite)?.allTime == 9, "current reading wins over legacy fields")
        let roundTrip = try! JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(current))
        check(roundTrip.reading(for: cfSite) == direct, "snapshot cache round trip")
        check(legacy.reading(for: TrackedSite(host: "WWW.Example.com", displayName: "Example", source: .cloudflare(accountId: "abc", host: "x")))?.today == 4, "legacy lookup uses the normalized host")

        let totals = VisitRollup.totals(
            hosts: ["example.com"],
            groups: [("Example.com", 1.2), ("www.example.com", 2.4), ("other.com", 9), ("example.com", .nan)]
        )
        check(totals["example.com"] == 3, "apex and www visits add, other hosts and NaN do not")
        check(GraphQLText.string("a\"b\\c\n\r") == "a\\\"b\\\\c", "graphql quotes, slashes, and line breaks")

        // RFO2: Static token save clears OAuth refresh state and never triggers OAuth refresh.
        let store = InMemoryCredentialStore()
        try! Analytics.saveProviderTokens(
            provider: .cloudflare,
            accessToken: "oauth-access-1",
            refreshToken: "oauth-refresh-1",
            expiresIn: 3600,
            authMode: .oauth,
            now: day,
            store: store
        )
        check(Analytics.canRefreshOAuth(provider: .cloudflare, store: store), "oauth session can refresh")
        check(store.readString(for: Analytics.cfAuthModeKey) == CredentialAuthMode.oauth.rawValue, "oauth mode recorded")

        try! Analytics.saveProviderTokens(
            provider: .cloudflare,
            accessToken: "static-api-token",
            refreshToken: nil,
            expiresIn: nil,
            authMode: .staticToken,
            now: day,
            store: store
        )
        check(store.readSecret(for: .cloudflareAccess) == "static-api-token", "static token saved")
        check(store.readSecret(for: .cloudflareRefresh) == nil, "static token clears stale oauth refresh token")
        check(store.readDouble(for: "WebTickrCloudflareTokenExpiresAt") == 0, "static token clears expiry")
        check(store.readString(for: Analytics.cfAuthModeKey) == CredentialAuthMode.staticToken.rawValue, "static mode recorded")
        check(!Analytics.canRefreshOAuth(provider: .cloudflare, store: store), "static token disables oauth refresh")

        // Force an expired timestamp and stale refresh token; static mode must still refuse refresh.
        store.secrets[.cloudflareRefresh] = "stale-refresh"
        store.setDouble(day.addingTimeInterval(-600).timeIntervalSince1970, for: "WebTickrCloudflareTokenExpiresAt")
        let refreshCalled = BoolLatch()
        let resolvedStatic = try! await Analytics.validAccessToken(provider: .cloudflare, store: store, now: day) {
            refreshCalled.value = true
            return "should-not-happen"
        }
        check(resolvedStatic == "static-api-token" && !refreshCalled.value, "static mode never invokes oauth refresh")

        // RFO2: Google static token also clears prior Google OAuth refresh state.
        try! Analytics.saveProviderTokens(
            provider: .google,
            accessToken: "ga-oauth",
            refreshToken: "ga-refresh",
            expiresIn: 3600,
            authMode: .oauth,
            now: day,
            store: store
        )
        try! Analytics.saveProviderTokens(
            provider: .google,
            accessToken: "ga-static",
            refreshToken: nil,
            expiresIn: nil,
            authMode: .staticToken,
            now: day,
            store: store
        )
        check(store.readSecret(for: .googleRefresh) == nil, "google static token clears refresh token")
        check(!Analytics.canRefreshOAuth(provider: .google, store: store), "google static token disables refresh")

        // RFO2: Static token persistence rolls back when deleting stale refresh token fails.
        let rollbackStore = InMemoryCredentialStore()
        try! Analytics.saveProviderTokens(
            provider: .cloudflare,
            accessToken: "old-oauth-access",
            refreshToken: "old-oauth-refresh",
            expiresIn: 3600,
            authMode: .oauth,
            now: day,
            store: rollbackStore
        )
        let savedExpiry = rollbackStore.readDouble(for: "WebTickrCloudflareTokenExpiresAt")
        rollbackStore.failDeleteKeys = [.cloudflareRefresh]
        var threwPersistence = false
        do {
            try Analytics.saveProviderTokens(
                provider: .cloudflare,
                accessToken: "new-static",
                refreshToken: nil,
                expiresIn: nil,
                authMode: .staticToken,
                now: day,
                store: rollbackStore
            )
        } catch AnalyticsError.tokenPersistenceFailed("Cloudflare") {
            threwPersistence = true
        } catch {
            check(false, "unexpected error on static rollback: \(error)")
        }
        check(threwPersistence, "failed refresh delete throws tokenPersistenceFailed")
        check(rollbackStore.readSecret(for: .cloudflareAccess) == "old-oauth-access", "rollback restores prior access token")
        check(rollbackStore.readSecret(for: .cloudflareRefresh) == "old-oauth-refresh", "rollback restores prior refresh token")
        check(rollbackStore.readDouble(for: "WebTickrCloudflareTokenExpiresAt") == savedExpiry, "rollback restores prior expiry")
        check(rollbackStore.readString(for: Analytics.cfAuthModeKey) == CredentialAuthMode.oauth.rawValue, "rollback restores prior auth mode")

        // RFO2: Static saveToken / saveGoogleToken wrappers return false on persistence failure and preserve prior state.
        let cfWrapperStore = InMemoryCredentialStore()
        check(
            Analytics.saveCloudflareTokens(
                accessToken: "cf-prior-access",
                refreshToken: "cf-prior-refresh",
                expiresIn: 3600,
                authMode: .oauth,
                store: cfWrapperStore
            ),
            "saveCloudflareTokens seeds prior OAuth state"
        )
        let cfPriorExpiry = cfWrapperStore.readDouble(for: "WebTickrCloudflareTokenExpiresAt")
        cfWrapperStore.failSaveKeys = [.cloudflareAccess]
        check(!Analytics.saveToken("cf-new-static", store: cfWrapperStore), "saveToken returns false when access write fails")
        check(cfWrapperStore.readSecret(for: .cloudflareAccess) == "cf-prior-access", "saveToken preserves prior access token on write failure")
        check(cfWrapperStore.readSecret(for: .cloudflareRefresh) == "cf-prior-refresh", "saveToken preserves prior refresh token on write failure")
        check(cfWrapperStore.readDouble(for: "WebTickrCloudflareTokenExpiresAt") == cfPriorExpiry, "saveToken preserves prior expiry on write failure")
        check(cfWrapperStore.readString(for: Analytics.cfAuthModeKey) == CredentialAuthMode.oauth.rawValue, "saveToken preserves prior auth mode on write failure")
        cfWrapperStore.failSaveKeys = []
        cfWrapperStore.failDeleteKeys = [.cloudflareRefresh]
        check(!Analytics.saveToken("cf-new-static", store: cfWrapperStore), "saveToken returns false when stale refresh delete fails")
        check(cfWrapperStore.readSecret(for: .cloudflareAccess) == "cf-prior-access", "saveToken rolls back access token on refresh delete failure")
        check(cfWrapperStore.readSecret(for: .cloudflareRefresh) == "cf-prior-refresh", "saveToken preserves prior refresh token on refresh delete failure")
        check(cfWrapperStore.readDouble(for: "WebTickrCloudflareTokenExpiresAt") == cfPriorExpiry, "saveToken rolls back expiry on refresh delete failure")
        check(cfWrapperStore.readString(for: Analytics.cfAuthModeKey) == CredentialAuthMode.oauth.rawValue, "saveToken rolls back auth mode on refresh delete failure")

        let gaWrapperStore = InMemoryCredentialStore()
        check(
            Analytics.saveGoogleTokens(
                accessToken: "ga-prior-access",
                refreshToken: "ga-prior-refresh",
                expiresIn: 3600,
                authMode: .oauth,
                store: gaWrapperStore
            ),
            "saveGoogleTokens seeds prior OAuth state"
        )
        let gaPriorExpiry = gaWrapperStore.readDouble(for: "WebTickrGoogleTokenExpiresAt")
        gaWrapperStore.failSaveKeys = [.googleAccess]
        check(!Analytics.saveGoogleToken("ga-new-static", store: gaWrapperStore), "saveGoogleToken returns false when access write fails")
        check(gaWrapperStore.readSecret(for: .googleAccess) == "ga-prior-access", "saveGoogleToken preserves prior access token on write failure")
        check(gaWrapperStore.readSecret(for: .googleRefresh) == "ga-prior-refresh", "saveGoogleToken preserves prior refresh token on write failure")
        check(gaWrapperStore.readDouble(for: "WebTickrGoogleTokenExpiresAt") == gaPriorExpiry, "saveGoogleToken preserves prior expiry on write failure")
        check(gaWrapperStore.readString(for: Analytics.gaAuthModeKey) == CredentialAuthMode.oauth.rawValue, "saveGoogleToken preserves prior auth mode on write failure")
        gaWrapperStore.failSaveKeys = []
        gaWrapperStore.failDeleteKeys = [.googleRefresh]
        check(!Analytics.saveGoogleToken("ga-new-static", store: gaWrapperStore), "saveGoogleToken returns false when stale refresh delete fails")
        check(gaWrapperStore.readSecret(for: .googleAccess) == "ga-prior-access", "saveGoogleToken rolls back access token on refresh delete failure")
        check(gaWrapperStore.readSecret(for: .googleRefresh) == "ga-prior-refresh", "saveGoogleToken preserves prior refresh token on refresh delete failure")
        check(gaWrapperStore.readDouble(for: "WebTickrGoogleTokenExpiresAt") == gaPriorExpiry, "saveGoogleToken rolls back expiry on refresh delete failure")
        check(gaWrapperStore.readString(for: Analytics.gaAuthModeKey) == CredentialAuthMode.oauth.rawValue, "saveGoogleToken rolls back auth mode on refresh delete failure")

        // RFO2: Failed rotated refresh persistence during OAuth refresh throws tokenPersistenceFailed and rolls back.
        rollbackStore.failDeleteKeys = []
        rollbackStore.failSaveKeys = [.cloudflareRefresh]
        let tokenURL = URL(string: "https://dash.cloudflare.com/oauth2/token")!
        var refreshPersistError = false
        do {
            _ = try await Analytics.refreshProviderAccessToken(
                provider: .cloudflare,
                clientID: "client-id",
                tokenURL: tokenURL,
                store: rollbackStore,
                now: day
            ) { _ in
                let body = #"{"access_token":"rotated-access","refresh_token":"rotated-refresh","expires_in":3600}"#
                let resp = HTTPURLResponse(url: tokenURL, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(body.utf8), resp)
            }
        } catch AnalyticsError.tokenPersistenceFailed("Cloudflare") {
            refreshPersistError = true
        } catch {
            check(false, "unexpected error on refresh persist failure: \(error)")
        }
        check(refreshPersistError, "failed refresh persistence throws tokenPersistenceFailed")
        check(rollbackStore.readSecret(for: .cloudflareAccess) == "old-oauth-access", "refresh failure rolls back access token")
        check(rollbackStore.readSecret(for: .cloudflareRefresh) == "old-oauth-refresh", "refresh failure keeps old refresh token")
        check(rollbackStore.readDouble(for: "WebTickrCloudflareTokenExpiresAt") == savedExpiry, "refresh failure restores old expiry")

        // RFO2: OAuth refresh success keeps existing refresh token when provider omits refresh_token.
        rollbackStore.failSaveKeys = []
        let refreshedToken = try! await Analytics.refreshProviderAccessToken(
            provider: .cloudflare,
            clientID: "client-id",
            tokenURL: tokenURL,
            store: rollbackStore,
            now: day
        ) { _ in
            let body = #"{"access_token":"refreshed-access","expires_in":3600}"#
            let resp = HTTPURLResponse(url: tokenURL, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), resp)
        }
        check(refreshedToken == "refreshed-access", "refresh returns new access token")
        check(rollbackStore.readSecret(for: .cloudflareAccess) == "refreshed-access", "refresh persists new access token")
        check(rollbackStore.readSecret(for: .cloudflareRefresh) == "old-oauth-refresh", "refresh preserves existing refresh token when omitted")

        // RFO2: OAuth HTTP failure throws reauthRequired instead of generic rejected.
        var reauthThrown = false
        do {
            _ = try await Analytics.refreshProviderAccessToken(
                provider: .cloudflare,
                clientID: "client-id",
                tokenURL: tokenURL,
                store: rollbackStore,
                now: day
            ) { _ in
                let resp = HTTPURLResponse(url: tokenURL, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"error":"invalid_grant"}"#.utf8), resp)
            }
        } catch AnalyticsError.reauthRequired("Cloudflare") {
            reauthThrown = true
        } catch {
            check(false, "unexpected error on invalid_grant: \(error)")
        }
        check(reauthThrown, "oauth refresh 400 throws reauthRequired")

        // RFO2: Multi-provider fetch does not swallow one provider's reauth error when the other succeeds.
        let priorSnapshot = Snapshot(
            day: day,
            fetched: day,
            readings: [
                cfSite.id.uuidString: SiteReading(today: 5, allTime: 25, historyFrom: day, fetched: day, sourceLabel: "Cloudflare", error: nil),
                gaSite.id.uuidString: SiteReading(today: 11, allTime: 40, historyFrom: nil, fetched: day, sourceLabel: "Google Analytics", error: nil)
            ],
            visits: nil,
            historyFrom: nil,
            priorVisits: nil
        )
        let partialCFError = try! await Analytics.fetchMultiProvider(
            sites: [cfSite, gaSite],
            previous: priorSnapshot,
            now: day,
            fetchCloudflare: { _, _, _ in
                throw AnalyticsError.reauthRequired("Cloudflare")
            },
            fetchGoogle: { _, _, timestamp in
                [gaSite.id.uuidString: SiteReading(today: 12, allTime: 41, historyFrom: nil, fetched: timestamp, sourceLabel: "Google Analytics", error: nil)]
            }
        )
        check(partialCFError.reading(for: gaSite)?.today == 12, "healthy GA4 reading returned on CF error")
        check(partialCFError.reading(for: cfSite)?.today == 5, "same-day cached CF count preserved on error")
        check(partialCFError.reading(for: cfSite)?.error == AnalyticsError.reauthRequired("Cloudflare").errorDescription, "CF reauth error attached to site reading")
        check(partialCFError.siteErrors == [AnalyticsError.reauthRequired("Cloudflare").errorDescription!], "snapshot exposes CF partial error")
        check(VisitsModel.successStatus(for: partialCFError).hasPrefix("Partial: Cloudflare session expired"), "VisitsModel surfaces partial CF error")

        // Reverse direction: CF succeeds while GA4 fails with tokenPersistenceFailed.
        let partialGAError = try! await Analytics.fetchMultiProvider(
            sites: [cfSite, gaSite],
            previous: priorSnapshot,
            now: day,
            fetchCloudflare: { _, _, timestamp in
                [cfSite.id.uuidString: SiteReading(today: 8, allTime: 28, historyFrom: day, fetched: timestamp, sourceLabel: "Cloudflare", error: nil)]
            },
            fetchGoogle: { _, _, _ in
                throw AnalyticsError.tokenPersistenceFailed("Google Analytics")
            }
        )
        check(partialGAError.reading(for: cfSite)?.today == 8, "healthy CF reading returned on GA4 error")
        check(partialGAError.reading(for: gaSite)?.today == 11, "same-day cached GA4 count preserved on error")
        check(partialGAError.siteErrors == [AnalyticsError.tokenPersistenceFailed("Google Analytics").errorDescription!], "snapshot exposes GA4 partial error")

        // When all providers fail, typed error propagates cleanly.
        var allFailedThrewReauth = false
        do {
            _ = try await Analytics.fetchMultiProvider(
                sites: [cfSite, gaSite],
                previous: nil,
                now: day,
                fetchCloudflare: { _, _, _ in throw AnalyticsError.reauthRequired("Cloudflare") },
                fetchGoogle: { _, _, _ in throw AnalyticsError.rejected }
            )
        } catch AnalyticsError.reauthRequired("Cloudflare") {
            allFailedThrewReauth = true
        } catch {
            check(false, "unexpected error when all providers fail: \(error)")
        }
        check(allFailedThrewReauth, "all-failed multi-provider fetch preserves typed error")

        // RFO2: VisitsModel status strings never collapse distinct errors to "Last check failed".
        check(VisitsModel.failureStatus(for: AnalyticsError.reauthRequired("Cloudflare"), hasCachedSnapshot: true) == "Cached · Cloudflare sign-in required", "cached reauth status")
        check(VisitsModel.failureStatus(for: AnalyticsError.tokenPersistenceFailed("Google Analytics"), hasCachedSnapshot: true) == "Cached · Couldn't save Google Analytics token", "cached persistence status")
        check(VisitsModel.failureStatus(for: AnalyticsError.noCredentials, hasCachedSnapshot: true) == "Cached · Connect analytics in Settings", "cached noCredentials status")
        check(VisitsModel.failureStatus(for: AnalyticsError.rejected, hasCachedSnapshot: true) == "Cached · Check analytics token", "cached rejected status")
        check(VisitsModel.failureStatus(for: AnalyticsError.reauthRequired("Google Analytics"), hasCachedSnapshot: false) == "Google Analytics sign-in required", "uncached reauth status")

        print("PASS: \(count) WebTickr parsing checks; no network or Keychain.")
    }
}
