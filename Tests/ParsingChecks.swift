// RFO2: Host, cache, and visit-rollup checks. No network and no Keychain.
import Foundation

@main struct ParsingChecks {
    static func main() {
        var count = 0
        func check(_ condition: Bool, _ label: String) {
            precondition(condition, "Failed check: \(label)")
            count += 1
        }

        check(TrackedSite.normalizeHost("https://www.Example.com/path") == "example.com", "www and scheme stripped")
        check(TrackedSite.normalizeHost("example.com.") == "example.com", "trailing dot stripped")
        check(TrackedSite.normalizeHost("  Example.COM  ") == "example.com", "case and space trimmed")
        check(TrackedSite.normalizeHost("not a host").isEmpty, "junk host rejected")
        check(TrackedSite.normalizeHost("www.").isEmpty, "bare www rejected")
        check(TrackedSite.normalizeHost("https://user:pass@evil.example/a") == "evil.example", "userinfo dropped")
        check(TrackedSite.normalizeHost("https://exämple.com") == "xn--exmple-cua.com", "idn becomes punycode")
        check(SiteDetector.prettyName(for: "deep-value.example") == "Deep Value", "display name from the first label")

        let site = TrackedSite(
            host: "example.com",
            displayName: "Example",
            source: .cloudflare(accountId: "abc", host: "example.com")
        )
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        let legacy = Snapshot(
            day: day, fetched: day, readings: [:],
            visits: ["example.com": 4], historyFrom: day, priorVisits: ["example.com": 10]
        )
        let migrated = legacy.reading(for: site)
        check(migrated?.today == 4 && migrated?.allTime == 14, "legacy cache becomes today plus prior")

        let direct = SiteReading(today: 2, allTime: 9, historyFrom: day, fetched: day, sourceLabel: "Cloudflare", error: nil)
        let current = Snapshot(
            day: day, fetched: day, readings: [site.id.uuidString: direct],
            visits: ["example.com": 99], historyFrom: nil, priorVisits: nil
        )
        check(current.reading(for: site)?.allTime == 9, "current reading wins over legacy fields")
        let roundTrip = try! JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(current))
        check(roundTrip.reading(for: site) == direct, "snapshot cache round trip")
        check(legacy.reading(for: TrackedSite(host: "WWW.Example.com", displayName: "Example", source: .cloudflare(accountId: "abc", host: "x")))?.today == 4, "legacy lookup uses the normalized host")

        let totals = VisitRollup.totals(
            hosts: ["example.com"],
            groups: [("Example.com", 1.2), ("www.example.com", 2.4), ("other.com", 9), ("example.com", .nan)]
        )
        check(totals["example.com"] == 3, "apex and www visits add, other hosts and NaN do not")
        check(GraphQLText.string("a\"b\\c\n\r") == "a\\\"b\\\\c", "graphql quotes, slashes, and line breaks")

        print("PASS: \(count) WebTickr parsing checks; no network or Keychain.")
    }
}
