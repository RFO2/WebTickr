import AppKit
import SwiftUI

struct AddWebsiteSheet: View {
    @ObservedObject var store: SiteStore
    @ObservedObject var model: VisitsModel
    @Environment(\.dismiss) private var dismiss

    @State private var urlInput = ""
    @State private var inspecting = false
    @State private var detection: SiteDetectionResult?
    @State private var selectedPlatform: DetectedPlatform = .cloudflare

    // Cloudflare OAuth & connector state
    @State private var cfConnected = Analytics.hasCloudflareToken()
    @State private var cfClientID = Analytics.cloudflareClientID()
    @State private var cfToken = ""
    @State private var showCFSetupOptions = false
    @State private var cfLoading = false
    @State private var cfError: String?
    @State private var discoveredCFSites: [DiscoveredCloudflareSite] = []
    @State private var selectedCFSiteIDs: Set<String> = []
    @State private var fallbackAccountId: String?
    @State private var cloudflareAuth = CloudflareSignInCoordinator()

    // Google Analytics (Google Sites / GoDaddy) connector state
    @State private var gaConnected = Analytics.hasGoogleToken()
    @State private var gaClientID = Analytics.googleClientID()
    @State private var gaToken = ""
    @State private var showGASetupOptions = false
    @State private var gaPropertyId = ""
    @State private var gaLoading = false
    @State private var gaError: String?
    @State private var discoveredGAProps: [DiscoveredGA4Property] = []
    @State private var selectedGAPropId: String?
    @State private var googleAuth = GoogleSignInCoordinator()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Add Website")
                        .font(.title3.weight(.semibold))
                    Text("Paste any URL you own. WebTickr detects how it's tracked and connects your account.")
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

            // Step 2: Connector Flow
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
        .frame(width: 560, height: 530)
        .task {
            autoLoadConnectedProvider()
        }
        .onChange(of: selectedPlatform) { _, _ in
            autoLoadConnectedProvider()
        }
    }

    // MARK: - Cloudflare Public OAuth Connector

    private var cloudflareSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Cloudflare Connector", systemImage: "cloud.fill")
                    .font(.headline)
                    .foregroundStyle(.orange)
                Spacer()
                if cfConnected {
                    connectedBadge(label: "Cloudflare Linked")
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Sign in with Cloudflare to grant read-only analytics access and automatically list every website you own.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button {
                        signInWithCloudflare()
                    } label: {
                        if cfLoading {
                            ProgressView().controlSize(.small).frame(width: 152)
                        } else {
                            Label(cfConnected ? "Reconnect Cloudflare" : "Connect Cloudflare",
                                  systemImage: "cloud.fill")
                                .frame(width: 152)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(cfLoading)

                    if cfConnected {
                        Button {
                            loadSavedCloudflareSites()
                        } label: {
                            Label("Reload", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                        .disabled(cfLoading)
                    }

                    Spacer()

                    Button(showCFSetupOptions ? "Hide Options" : "Client ID / Token…") {
                        withAnimation(.easeInOut(duration: 0.16)) { showCFSetupOptions.toggle() }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }

                if showCFSetupOptions {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Cloudflare OAuth Client ID (bundled in Info.plist for public release)", text: $cfClientID)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: cfClientID) { _, val in Analytics.saveCloudflareClientID(val) }

                        HStack(spacing: 8) {
                            SecureField("Or paste a read-only Cloudflare API token", text: $cfToken)
                                .textFieldStyle(.roundedBorder)
                            Button("Connect") {
                                verifyCloudflare(tokenOverride: cfToken)
                            }
                            .buttonStyle(.bordered)
                            .disabled(cfLoading || cfToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        HStack(spacing: 12) {
                            Button("Pre-Filled Token Page ↗") {
                                NSWorkspace.shared.open(Analytics.cloudflareQuickTokenURL)
                            }
                            .buttonStyle(.link)
                            .font(.caption)

                            Button("Paste from Clipboard") {
                                pasteAndConnectCloudflare()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(cfLoading)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))

            if let cfError {
                Label(cfError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if cfLoading && discoveredCFSites.isEmpty && fallbackAccountId == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Fetching verified websites from Cloudflare…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            } else if !discoveredCFSites.isEmpty {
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
                    .frame(minHeight: 110, maxHeight: 160)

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

    // MARK: - Google Sites & GoDaddy Connector (Google Analytics 4)

    private var googleAnalyticsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(selectedPlatform == .googleSites
                      ? "Google Sites Connector (GA4)"
                      : "GoDaddy Connector (GA4)",
                      systemImage: "chart.line.uptrend.xyaxis")
                    .font(.headline)
                    .foregroundStyle(.blue)
                Spacer()
                if gaConnected {
                    connectedBadge(label: "Google Linked")
                } else {
                    Button("Setup Guide ↗") {
                        NSWorkspace.shared.open(selectedPlatform.setupHelpURL)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text(selectedPlatform == .googleSites
                     ? "Sign in with Google to verify ownership and automatically list your Google Analytics 4 properties."
                     : "GoDaddy domains track visits through Google Analytics 4 (or Cloudflare DNS). Sign in with Google to pick your GA4 property.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button {
                        signInWithGoogle()
                    } label: {
                        if gaLoading {
                            ProgressView().controlSize(.small).frame(width: 146)
                        } else {
                            Label(gaConnected ? "Reconnect Google" : "Sign in with Google",
                                  systemImage: "person.crop.circle.badge.checkmark")
                                .frame(width: 146)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(gaLoading)

                    if gaConnected {
                        Button {
                            loadSavedGA4Properties()
                        } label: {
                            Label("Reload", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                        .disabled(gaLoading)
                    }

                    Spacer()

                    Button(showGASetupOptions ? "Hide Options" : "Client ID / Token…") {
                        withAnimation(.easeInOut(duration: 0.16)) { showGASetupOptions.toggle() }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }

                if showGASetupOptions {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Google OAuth Client ID (bundled in Info.plist for public release)", text: $gaClientID)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: gaClientID) { _, val in Analytics.saveGoogleClientID(val) }

                        HStack(spacing: 8) {
                            SecureField("Or paste a GA4 OAuth access token directly", text: $gaToken)
                                .textFieldStyle(.roundedBorder)
                            Button("Connect") {
                                verifyManualGA4Token()
                            }
                            .buttonStyle(.bordered)
                            .disabled(gaLoading || gaToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))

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
                .frame(minHeight: 86, maxHeight: 130)
            } else {
                TextField("Or enter GA4 Property ID manually (e.g. 412345678)", text: $gaPropertyId)
                    .textFieldStyle(.roundedBorder)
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

    private func connectedBadge(label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(Color.green).frame(width: 7, height: 7)
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.green.opacity(0.14), in: Capsule())
    }

    // MARK: - Actions

    private func autoLoadConnectedProvider() {
        if selectedPlatform == .cloudflare {
            if cfConnected && discoveredCFSites.isEmpty && !cfLoading {
                loadSavedCloudflareSites()
            }
        } else {
            if gaConnected && discoveredGAProps.isEmpty && !gaLoading {
                loadSavedGA4Properties()
            }
        }
    }

    private func runDetection() {
        inspecting = true
        Task {
            let result = await SiteDetector.inspect(rawInput: urlInput)
            detection = result
            if let detected = result.detectedPlatform {
                selectedPlatform = detected
            }
            if !discoveredCFSites.isEmpty {
                selectMatchingCloudflareSite(in: discoveredCFSites)
            }
            inspecting = false
        }
    }

    private func signInWithCloudflare() {
        cfError = nil
        cfLoading = true
        let effectiveClientID = cfClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Analytics.cloudflareClientID()
            : cfClientID
        if effectiveClientID.isEmpty {
            showCFSetupOptions = true
        }
        Task {
            defer { cfLoading = false }
            do {
                let tokens = try await cloudflareAuth.signIn(clientID: effectiveClientID, scopes: Analytics.cloudflareScopes())
                let sites = try await Analytics.discoverCloudflareSites(token: tokens.accessToken)
                guard Analytics.saveCloudflareTokens(accessToken: tokens.accessToken, refreshToken: tokens.refreshToken, expiresIn: tokens.expiresIn) else {
                    cfError = "Couldn't save Cloudflare session to Keychain."
                    return
                }
                cfConnected = true
                showCFSetupOptions = false
                applyDiscoveredCloudflareSites(sites)
            } catch {
                cfError = error.localizedDescription
            }
        }
    }

    private func pasteAndConnectCloudflare() {
        let pasted = (NSPasteboard.general.string(forType: .string) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pasted.isEmpty else {
            cfError = "Clipboard is empty. Copy your Cloudflare token first."
            return
        }
        verifyCloudflare(tokenOverride: pasted)
    }

    private func loadSavedCloudflareSites() {
        cfError = nil
        cfLoading = true
        Task {
            defer { cfLoading = false }
            do {
                let sites = try await Analytics.discoverCloudflareSitesUsingSavedToken()
                applyDiscoveredCloudflareSites(sites)
            } catch {
                cfError = error.localizedDescription
            }
        }
    }

    private func verifyCloudflare(tokenOverride: String) {
        let token = tokenOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            cfError = "Paste your Cloudflare read-only token first."
            return
        }
        cfError = nil
        cfLoading = true
        Task {
            defer { cfLoading = false }
            do {
                let sites = try await Analytics.discoverCloudflareSites(token: token)
                guard Analytics.saveToken(token) else {
                    cfError = "Couldn't save token to Keychain."
                    return
                }
                cfConnected = true
                cfToken = ""
                showCFSetupOptions = false
                applyDiscoveredCloudflareSites(sites)
            } catch {
                cfError = error.localizedDescription
            }
        }
    }

    private func applyDiscoveredCloudflareSites(_ sites: [DiscoveredCloudflareSite]) {
        if sites.count == 1, sites[0].host.isEmpty {
            fallbackAccountId = sites[0].accountId
            discoveredCFSites = []
        } else {
            discoveredCFSites = sites
            fallbackAccountId = nil
            selectMatchingCloudflareSite(in: sites)
        }
    }

    private func selectMatchingCloudflareSite(in sites: [DiscoveredCloudflareSite]) {
        let typedHost = TrackedSite.normalizeHost(urlInput)
        if let match = sites.first(where: { $0.host == typedHost }) {
            selectedCFSiteIDs = [match.id]
        } else {
            selectedCFSiteIDs = Set(sites.map(\.id))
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

    private func signInWithGoogle() {
        gaError = nil
        gaLoading = true
        let effectiveClientID = gaClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Analytics.googleClientID()
            : gaClientID
        if effectiveClientID.isEmpty {
            showGASetupOptions = true
        }
        Task {
            defer { gaLoading = false }
            do {
                let tokens = try await googleAuth.signIn(clientID: effectiveClientID)
                let props = try await Analytics.discoverGA4Properties(accessToken: tokens.accessToken)
                guard Analytics.saveGoogleTokens(accessToken: tokens.accessToken, refreshToken: tokens.refreshToken, expiresIn: tokens.expiresIn) else {
                    gaError = "Couldn't save Google token to Keychain."
                    return
                }
                gaConnected = true
                showGASetupOptions = false
                applyDiscoveredGA4Properties(props)
            } catch {
                gaError = error.localizedDescription
            }
        }
    }

    private func loadSavedGA4Properties() {
        gaError = nil
        gaLoading = true
        Task {
            defer { gaLoading = false }
            do {
                let props = try await Analytics.discoverGA4PropertiesUsingSavedToken()
                applyDiscoveredGA4Properties(props)
            } catch {
                gaError = error.localizedDescription
            }
        }
    }

    private func verifyManualGA4Token() {
        let token = gaToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        gaError = nil
        gaLoading = true
        Task {
            defer { gaLoading = false }
            do {
                let props = try await Analytics.discoverGA4Properties(accessToken: token)
                // RFO2: Abort connection state update if Keychain persistence fails.
                guard Analytics.saveGoogleToken(token) else {
                    gaError = AnalyticsError.tokenPersistenceFailed("Google Analytics").localizedDescription
                    return
                }
                gaConnected = true
                gaToken = ""
                showGASetupOptions = false
                applyDiscoveredGA4Properties(props)
            } catch {
                gaError = error.localizedDescription
            }
        }
    }

    private func applyDiscoveredGA4Properties(_ props: [DiscoveredGA4Property]) {
        discoveredGAProps = props
        if let first = props.first {
            selectedGAPropId = first.id
            gaPropertyId = first.id
        } else {
            gaError = "Connected, but no GA4 properties were found on this Google account."
        }
    }

    private func addGoogleAnalyticsSite() {
        let token = gaToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            // RFO2: Do not upsert site or dismiss sheet if Keychain persistence fails.
            guard Analytics.saveGoogleToken(token) else {
                gaError = AnalyticsError.tokenPersistenceFailed("Google Analytics").localizedDescription
                return
            }
        }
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
