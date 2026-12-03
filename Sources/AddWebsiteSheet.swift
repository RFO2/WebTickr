import SwiftUI

struct AddWebsiteSheet: View {
    @ObservedObject var store: SiteStore
    @ObservedObject var model: VisitsModel
    @Environment(\.dismiss) private var dismiss

    @State private var urlInput = ""
    @State private var inspecting = false
    @State private var detection: SiteDetectionResult?
    @State private var selectedPlatform: DetectedPlatform = .cloudflare

    // Cloudflare connection state
    @State private var cfToken = ""
    @State private var cfLoading = false
    @State private var cfError: String?
    @State private var discoveredCFSites: [DiscoveredCloudflareSite] = []
    @State private var selectedCFSiteIDs: Set<String> = []
    @State private var fallbackAccountId: String?

    // Google Analytics (Google Sites / GoDaddy) state
    @State private var gaToken = ""
    @State private var gaPropertyId = ""
    @State private var gaLoading = false
    @State private var gaError: String?
    @State private var discoveredGAProps: [DiscoveredGA4Property] = []
    @State private var selectedGAPropId: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Add Website")
                        .font(.title3.weight(.semibold))
                    Text("Paste any URL you own — WebTickr detects how it’s tracked and verifies ownership.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            // Step 1: Paste URL
            HStack(spacing: 8) {
                TextField("example.com or https://myshop.com", text: $urlInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { runDetection() }
                Button {
                    runDetection()
                } label: {
                    if inspecting {
                        ProgressView().controlSize(.small).frame(width: 96)
                    } else {
                        Text("Check Website").frame(width: 96)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || inspecting)
            }

            if let detection {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: detection.hasCloudflareBeacon || detection.ga4MeasurementID != nil
                          ? "checkmark.seal.fill" : "sparkles")
                        .foregroundStyle(detection.hasCloudflareBeacon || detection.ga4MeasurementID != nil ? .green : .blue)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(detection.normalizedHost)
                            .font(.headline)
                        Text(detection.summaryMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
            }

            // Provider picker
            Picker("Provider", selection: $selectedPlatform) {
                ForEach(DetectedPlatform.allCases) { platform in
                    Text(platform.rawValue).tag(platform)
                }
            }
            .pickerStyle(.segmented)

            // Step 2: Guided Ownership & Connection
            Group {
                if selectedPlatform == .cloudflare {
                    cloudflareSection
                } else {
                    googleAnalyticsSection
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(22)
        .frame(width: 540, height: 500)
    }

    // MARK: - Cloudflare Flow (Zero Account ID Hunting)

    private var cloudflareSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Prove ownership with a read-only Cloudflare token")
                    .font(.headline)
                Spacer()
                Button("Create Token ↗") {
                    NSWorkspace.shared.open(Analytics.settingsPage)
                }
                .buttonStyle(.link)
            }

            Text("In Cloudflare, create a Custom Token with **Account → Account Analytics: Read** and **Account Settings: Read**. WebTickr automatically finds your Account ID and every website you own.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                SecureField(Analytics.hasCloudflareToken() ? "Paste new token (or leave blank to use saved token)" : "Paste Cloudflare API Token", text: $cfToken)
                    .textFieldStyle(.roundedBorder)
                Button {
                    verifyCloudflare()
                } label: {
                    if cfLoading {
                        ProgressView().controlSize(.small).frame(width: 118)
                    } else {
                        Text("Verify & Find Sites").frame(width: 118)
                    }
                }
                .disabled(cfLoading || (cfToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !Analytics.hasCloudflareToken()))
            }

            if let cfError {
                Label(cfError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if !discoveredCFSites.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Verified websites on your Cloudflare account:")
                        .font(.subheadline.weight(.medium))
                    List(discoveredCFSites) { site in
                        HStack {
                            Toggle(isOn: Binding(
                                get: { selectedCFSiteIDs.contains(site.id) },
                                set: { isOn in
                                    if isOn { selectedCFSiteIDs.insert(site.id) }
                                    else { selectedCFSiteIDs.remove(site.id) }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(site.host).font(.body.weight(.medium))
                                    Text(site.accountName).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Label("Verified", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    }
                    .listStyle(.bordered)
                    .frame(minHeight: 110, maxHeight: 150)

                    HStack {
                        Spacer()
                        Button("Add Selected Websites") {
                            addSelectedCloudflareSites()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(selectedCFSiteIDs.isEmpty)
                    }
                }
            } else if let accountId = fallbackAccountId {
                let host = TrackedSite.normalizeHost(urlInput)
                HStack {
                    Label("Cloudflare ownership verified for account \(accountId.prefix(8))…", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.green)
                    Spacer()
                    Button("Add \(host.isEmpty ? "Website" : host)") {
                        guard !host.isEmpty else { return }
                        store.upsert(TrackedSite(
                            host: host,
                            displayName: SiteDetector.prettyName(for: host),
                            source: .cloudflare(accountId: accountId, host: host)
                        ))
                        model.refresh()
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(host.isEmpty)
                }
                .padding(10)
                .background(.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    // MARK: - Google Sites & GoDaddy Flow (via Google Analytics 4)

    private var googleAnalyticsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(selectedPlatform == .googleSites
                     ? "Connect Google Sites via Google Analytics 4"
                     : "Connect GoDaddy via Google Analytics 4")
                    .font(.headline)
                Spacer()
                Button("Setup Guide ↗") {
                    NSWorkspace.shared.open(selectedPlatform.setupHelpURL)
                }
                .buttonStyle(.link)
            }

            Text(selectedPlatform == .googleSites
                 ? "1. In Google Sites → Settings → Analytics, paste your GA4 Measurement ID (G-XXXX).\n2. Paste your read-only Google Analytics OAuth token below to verify ownership and pick your site."
                 : "1. GoDaddy domains don't provide visit counts on their own — enable Google Analytics in GoDaddy Websites + Marketing (or switch DNS to Cloudflare).\n2. Paste your read-only Google Analytics token below to verify ownership and pick your property.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                SecureField(Analytics.hasGoogleToken() ? "Paste new GA4 token (or leave blank to reuse)" : "Paste Google Analytics OAuth Access Token", text: $gaToken)
                    .textFieldStyle(.roundedBorder)
                Button {
                    verifyGA4()
                } label: {
                    if gaLoading {
                        ProgressView().controlSize(.small).frame(width: 118)
                    } else {
                        Text("Verify & Find Sites").frame(width: 118)
                    }
                }
                .disabled(gaLoading || gaToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let gaError {
                Label(gaError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if !discoveredGAProps.isEmpty {
                List(discoveredGAProps) { prop in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(prop.displayName).font(.body.weight(.medium))
                            Text("\(prop.accountName) · Property \(prop.id)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(selectedGAPropId == prop.id ? "Selected" : "Choose") {
                            selectedGAPropId = prop.id
                            gaPropertyId = prop.id
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .listStyle(.bordered)
                .frame(minHeight: 90, maxHeight: 130)
            } else {
                HStack(spacing: 8) {
                    TextField("Or enter GA4 Property ID (e.g. 412345678)", text: $gaPropertyId)
                        .textFieldStyle(.roundedBorder)
                }
            }

            HStack {
                if let ga4 = detection?.ga4MeasurementID {
                    Label("Detected tag: \(ga4)", systemImage: "tag.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Add Website") {
                    addGoogleAnalyticsSite()
                }
                .buttonStyle(.borderedProminent)
                .disabled(TrackedSite.normalizeHost(urlInput).isEmpty || gaPropertyId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    // MARK: - Actions

    private func runDetection() {
        inspecting = true
        Task {
            let result = await SiteDetector.inspect(rawInput: urlInput)
            detection = result
            if let detected = result.detectedPlatform {
                selectedPlatform = detected
            }
            inspecting = false
        }
    }

    private func verifyCloudflare() {
        cfError = nil
        cfLoading = true
        let rawToken = cfToken.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { cfLoading = false }
            do {
                if !rawToken.isEmpty {
                    guard Analytics.saveToken(rawToken) else {
                        cfError = "Couldn't save token to Keychain."
                        return
                    }
                }
                let tokenToUse = rawToken
                guard !tokenToUse.isEmpty else {
                    cfError = "Paste your Cloudflare read-only token to verify ownership."
                    return
                }
                let sites = try await Analytics.discoverCloudflareSites(token: tokenToUse)
                if sites.count == 1, sites[0].host.isEmpty {
                    fallbackAccountId = sites[0].accountId
                    discoveredCFSites = []
                } else {
                    discoveredCFSites = sites
                    fallbackAccountId = nil
                    let typedHost = TrackedSite.normalizeHost(urlInput)
                    if let match = sites.first(where: { $0.host == typedHost }) {
                        selectedCFSiteIDs = [match.id]
                    } else {
                        selectedCFSiteIDs = Set(sites.map(\.id))
                    }
                }
            } catch {
                cfError = error.localizedDescription
            }
        }
    }

    private func addSelectedCloudflareSites() {
        for site in discoveredCFSites where selectedCFSiteIDs.contains(site.id) {
            store.upsert(TrackedSite(
                host: site.host,
                displayName: SiteDetector.prettyName(for: site.host),
                source: .cloudflare(accountId: site.accountId, host: site.host)
            ))
        }
        model.refresh()
        dismiss()
    }

    private func verifyGA4() {
        gaError = nil
        gaLoading = true
        let token = gaToken.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { gaLoading = false }
            do {
                let props = try await Analytics.discoverGA4Properties(accessToken: token)
                _ = Analytics.saveGoogleToken(token)
                discoveredGAProps = props
                if let first = props.first {
                    selectedGAPropId = first.id
                    gaPropertyId = first.id
                } else {
                    gaError = "Connected, but no GA4 properties were found on this Google account."
                }
            } catch {
                gaError = error.localizedDescription
            }
        }
    }

    private func addGoogleAnalyticsSite() {
        let token = gaToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty { _ = Analytics.saveGoogleToken(token) }
        let host = TrackedSite.normalizeHost(urlInput)
        let propID = gaPropertyId.trimmingCharacters(in: .whitespacesAndNewlines)
        store.upsert(TrackedSite(
            host: host,
            displayName: detection?.suggestedName ?? SiteDetector.prettyName(for: host),
            source: .googleAnalytics(propertyId: propID, measurementId: detection?.ga4MeasurementID)
        ))
        model.refresh()
        dismiss()
    }
}
