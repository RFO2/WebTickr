import AuthenticationServices
import CryptoKit
import SwiftUI

// MARK: - Native macOS Google PKCE Sign-In Helper

@MainActor final class GoogleSignInCoordinator: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }

    func signIn(clientID: String) async throws -> String {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "WebTickrAuth", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Enter your Google OAuth Client ID first (or paste an access token below)."])
        }

        // Build PKCE verifier + SHA-256 challenge
        var randomBytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        let verifier = Data(randomBytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let challengeData = Data(SHA256.hash(data: Data(verifier.utf8)))
        let challenge = challengeData.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        // Reversed client ID scheme (standard Google iOS/macOS Desktop OAuth redirect)
        let scheme = trimmed.split(separator: ".").reversed().joined(separator: ".")
        let redirectURI = "\(scheme):/oauth2redirect"

        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: trimmed),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/analytics.readonly"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]

        guard let authURL = comps.url else {
            throw NSError(domain: "WebTickrAuth", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid Google OAuth URL."])
        }

        let callbackURL: URL = try await withCheckedThrowingContinuation { cont in
            let webSession = ASWebAuthenticationSession(url: authURL, callbackURLScheme: scheme) { url, error in
                if let error {
                    cont.resume(throwing: error)
                } else if let url {
                    cont.resume(returning: url)
                } else {
                    cont.resume(throwing: NSError(domain: "WebTickrAuth", code: 3, userInfo: [NSLocalizedDescriptionKey: "Sign-in was cancelled."]))
                }
            }
            webSession.presentationContextProvider = self
            webSession.prefersEphemeralWebBrowserSession = false
            self.session = webSession
            webSession.start()
        }

        guard let code = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value else {
            throw NSError(domain: "WebTickrAuth", code: 4, userInfo: [NSLocalizedDescriptionKey: "Google did not return an authorization code."])
        }

        // Exchange PKCE code for access token
        var tokenReq = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 12)
        tokenReq.httpMethod = "POST"
        tokenReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var bodyComps = URLComponents()
        bodyComps.queryItems = [
            URLQueryItem(name: "client_id", value: trimmed),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "code_verifier", value: verifier),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI)
        ]
        tokenReq.httpBody = bodyComps.percentEncodedQuery?.data(using: .utf8)

        let (data, resp) = try await URLSession.shared.data(for: tokenReq)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw NSError(domain: "WebTickrAuth", code: 5, userInfo: [NSLocalizedDescriptionKey: "Token exchange failed. Verify your Google OAuth Client ID."])
        }
        struct TokenResponse: Decodable { let access_token: String }
        let decoded = try JSONDecoder().decode(TokenResponse.self, from: data)
        return decoded.access_token
    }
}

// MARK: - Settings Window

struct SettingsView: View {
    @ObservedObject var preferences: TilePreferences
    @ObservedObject var model: VisitsModel
    @ObservedObject var siteStore: SiteStore
    let resetPosition: () -> Void

    @State var selectedTab: SettingsTab = .websites
    @State private var showingAddWebsite = false

    // Connections tab state
    @State private var cfConnected = Analytics.hasCloudflareToken()
    @State private var cfTokenInput = ""
    @State private var cfBusy = false
    @State private var cfMessage: String?

    @State private var gaConnected = Analytics.hasGoogleToken()
    @State private var gaClientID = Analytics.googleClientID()
    @State private var gaTokenInput = ""
    @State private var gaBusy = false
    @State private var gaMessage: String?
    @State private var showAdvancedGA = false
    @State private var googleAuth = GoogleSignInCoordinator()

    enum SettingsTab: Hashable {
        case websites, connections, appearance
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            websitesTab
                .tabItem { Label("Websites", systemImage: "globe") }
                .tag(SettingsTab.websites)

            connectionsTab
                .tabItem { Label("Sign In", systemImage: "person.badge.key") }
                .tag(SettingsTab.connections)

            appearanceTab
                .tabItem { Label("Appearance", systemImage: "paintbrush") }
                .tag(SettingsTab.appearance)
        }
        .frame(width: 750, height: 500)
        .sheet(isPresented: $showingAddWebsite) {
            AddWebsiteSheet(store: siteStore, model: model)
        }
        .onAppear {
            cfConnected = Analytics.hasCloudflareToken()
            gaConnected = Analytics.hasGoogleToken()
        }
    }

    // MARK: - Tab 1: Websites

    private var websitesTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tracked Websites")
                        .font(.title3.weight(.semibold))
                    Text("Every enabled site appears live on your desktop tile.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    showingAddWebsite = true
                } label: {
                    Label("Add Website", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }

            if siteStore.sites.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "globe")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("No websites added yet")
                        .font(.headline)
                    Text("Click Add Website and paste any URL you own to connect live counts.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach($siteStore.sites) { $site in
                        let reading = model.snapshot?.reading(for: site)
                        HStack(spacing: 12) {
                            Toggle("", isOn: $site.isEnabled)
                                .toggleStyle(.switch)
                                .labelsHidden()

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(site.host)
                                        .font(.body.weight(.medium))
                                    Text(site.source.shortBadge)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(site.source.shortBadge == "CF" ? Color.orange.opacity(0.18) : Color.blue.opacity(0.18),
                                                    in: Capsule())
                                        .foregroundStyle(site.source.shortBadge == "CF" ? .orange : .blue)
                                }
                                HStack(spacing: 8) {
                                    Text(site.source.displayName)
                                    if let date = reading?.historyFrom {
                                        Text("· History since \(date.formatted(date: .abbreviated, time: .omitted))")
                                    } else if let err = reading?.error {
                                        Text("· \(err)").foregroundStyle(.orange)
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if let reading {
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text("\(reading.today.formatted()) today")
                                        .font(.callout.weight(.semibold))
                                        .monospacedDigit()
                                    Text("\(reading.allTime.formatted()) \(site.source.metricLabel.lowercased())")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }

                            HStack(spacing: 2) {
                                Button { siteStore.moveUp(id: site.id) } label: { Image(systemName: "chevron.up") }
                                    .buttonStyle(.borderless)
                                    .help("Move up")
                                Button { siteStore.moveDown(id: site.id) } label: { Image(systemName: "chevron.down") }
                                    .buttonStyle(.borderless)
                                    .help("Move down")
                                Button(role: .destructive) { siteStore.remove(id: site.id) } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless)
                                    .help("Remove website")
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }

            HStack {
                Label(model.status, systemImage: model.status.hasPrefix("Updated") ? "checkmark.circle.fill" : "clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Auto-refresh", selection: $model.refreshInterval) {
                    ForEach(RefreshInterval.allCases, id: \.self) { interval in
                        Text(interval.label).tag(interval)
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()
                Button("Refresh Now") { model.refresh() }
            }
        }
        .padding(20)
    }

    // MARK: - Tab 2: Sign In & Connections

    private var connectionsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sign In & Connections")
                        .font(.title3.weight(.semibold))
                    Text("Connect your analytics accounts once in Keychain. WebTickr verifies ownership automatically and reads live counts in the background.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                // Cloudflare Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Cloudflare Web Analytics", systemImage: "cloud.fill")
                            .font(.headline)
                            .foregroundStyle(.orange)
                        Spacer()
                        statusBadge(connected: cfConnected)
                    }
                    Text("Use a read-only Cloudflare API token (**Account Analytics: Read** + **Account Settings: Read**). Signing in automatically finds your Account ID and verifies every site you own.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        SecureField(cfConnected ? "Saved in Keychain — paste to replace token" : "Paste Cloudflare read-only API token", text: $cfTokenInput)
                            .textFieldStyle(.roundedBorder)
                        Button {
                            connectCloudflare()
                        } label: {
                            if cfBusy {
                                ProgressView().controlSize(.small).frame(width: 112)
                            } else {
                                Text(cfConnected ? "Update & Verify" : "Sign In & Verify").frame(width: 112)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(cfBusy || cfTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    HStack {
                        Button("Create Read-Only Token ↗") {
                            NSWorkspace.shared.open(Analytics.settingsPage)
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                        Spacer()
                        if cfConnected {
                            Button("Sign Out", role: .destructive) {
                                Analytics.clearCloudflareToken()
                                cfConnected = false
                                cfMessage = "Signed out of Cloudflare."
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                    }

                    if let cfMessage {
                        Text(cfMessage)
                            .font(.caption)
                            .foregroundStyle(cfMessage.hasPrefix("Connected") ? .green : .orange)
                    }
                }
                .padding(14)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))

                // Google Analytics (Google Sites & GoDaddy) Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Google Analytics (Google Sites & GoDaddy)", systemImage: "chart.line.uptrend.xyaxis")
                            .font(.headline)
                            .foregroundStyle(.blue)
                        Spacer()
                        statusBadge(connected: gaConnected)
                    }
                    Text("Covers both **Google Sites** and **GoDaddy** websites using Google Analytics 4. Sign in with Google to verify ownership and pull live Today & All-Time sessions.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        Button {
                            signInWithGoogle()
                        } label: {
                            if gaBusy {
                                ProgressView().controlSize(.small).frame(width: 150)
                            } else {
                                Label(gaConnected ? "Reconnect Google" : "Sign in with Google", systemImage: "person.crop.circle.badge.checkmark")
                                    .frame(width: 150)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(gaBusy)

                        Button(showAdvancedGA ? "Hide Setup Options" : "Client ID / Token…") {
                            withAnimation(.easeInOut(duration: 0.18)) { showAdvancedGA.toggle() }
                        }
                        .buttonStyle(.bordered)

                        Spacer()
                        if gaConnected {
                            Button("Sign Out", role: .destructive) {
                                Analytics.clearGoogleToken()
                                gaConnected = false
                                gaMessage = "Signed out of Google Analytics."
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                    }

                    if showAdvancedGA {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("Google OAuth Client ID (for one-click Sign in with Google)", text: $gaClientID)
                                .textFieldStyle(.roundedBorder)
                                .onChange(of: gaClientID) { _, val in Analytics.saveGoogleClientID(val) }

                            HStack(spacing: 8) {
                                SecureField("Or paste a GA4 read-only OAuth access token directly", text: $gaTokenInput)
                                    .textFieldStyle(.roundedBorder)
                                Button("Save Token") {
                                    saveDirectGAToken()
                                }
                                .disabled(gaBusy || gaTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        .padding(.top, 4)
                    }

                    if let gaMessage {
                        Text(gaMessage)
                            .font(.caption)
                            .foregroundStyle(gaMessage.hasPrefix("Connected") ? .green : .orange)
                    }
                }
                .padding(14)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))

                // GoDaddy Clarification Note
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.secondary)
                    Text("**Using GoDaddy?** GoDaddy domains don't provide a standalone visitor-count API. Enable Google Analytics in GoDaddy Websites + Marketing (then sign in with Google above) or route DNS through Cloudflare (then sign in with Cloudflare above).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
            }
            .padding(20)
        }
    }

    private func statusBadge(connected: Bool) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(connected ? Color.green : Color.secondary.opacity(0.5))
                .frame(width: 7, height: 7)
            Text(connected ? "Connected" : "Not Connected")
                .font(.caption.weight(.medium))
                .foregroundStyle(connected ? .green : .secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background((connected ? Color.green : Color.secondary).opacity(0.14), in: Capsule())
    }

    private func connectCloudflare() {
        let token = cfTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        cfBusy = true
        cfMessage = nil
        Task {
            defer { cfBusy = false }
            do {
                let sites = try await Analytics.discoverCloudflareSites(token: token)
                guard Analytics.saveToken(token) else {
                    cfMessage = "Couldn't save token to Keychain."
                    return
                }
                cfConnected = true
                cfTokenInput = ""
                let namedSites = sites.filter { !$0.host.isEmpty }
                cfMessage = "Connected — verified \(namedSites.count) Cloudflare site\(namedSites.count == 1 ? "" : "s")."
                model.refresh()
            } catch {
                cfMessage = error.localizedDescription
            }
        }
    }

    private func signInWithGoogle() {
        gaBusy = true
        gaMessage = nil
        if gaClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            showAdvancedGA = true
        }
        Task {
            defer { gaBusy = false }
            do {
                let token = try await googleAuth.signIn(clientID: gaClientID)
                let props = try await Analytics.discoverGA4Properties(accessToken: token)
                guard Analytics.saveGoogleToken(token) else {
                    gaMessage = "Couldn't save Google token to Keychain."
                    return
                }
                gaConnected = true
                gaMessage = "Connected — verified \(props.count) Google Analytics propert\(props.count == 1 ? "y" : "ies")."
                model.refresh()
            } catch {
                gaMessage = error.localizedDescription
            }
        }
    }

    private func saveDirectGAToken() {
        let token = gaTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        gaBusy = true
        gaMessage = nil
        Task {
            defer { gaBusy = false }
            do {
                let props = try await Analytics.discoverGA4Properties(accessToken: token)
                guard Analytics.saveGoogleToken(token) else {
                    gaMessage = "Couldn't save Google token to Keychain."
                    return
                }
                gaConnected = true
                gaTokenInput = ""
                gaMessage = "Connected — verified \(props.count) Google Analytics propert\(props.count == 1 ? "y" : "ies")."
                model.refresh()
            } catch {
                gaMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Tab 3: Appearance

    private var appearanceTab: some View {
        HStack(alignment: .top, spacing: 0) {
            Form {
                Section("Appearance") {
                    Toggle("Liquid Glass", isOn: $preferences.settings.glass)
                        .toggleStyle(.switch)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Glass Opacity")
                            Spacer()
                            Text(preferences.settings.glassOpacity.formatted(.percent.precision(.fractionLength(0))))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        Slider(value: $preferences.settings.glassOpacity, in: 0...1) {
                            Text("Glass Opacity")
                        }
                        .labelsHidden()
                    }
                    .disabled(!preferences.settings.glass)
                    Picker("Font", selection: $preferences.settings.font) {
                        ForEach(TileFont.allCases) { font in Text(font.rawValue).tag(font) }
                    }
                    ColorPicker("Background color", selection: color(\.background), supportsOpacity: false)
                    ColorPicker("Text color", selection: color(\.foreground), supportsOpacity: false)
                }
                Section("Desktop Tile") {
                    Toggle("Lock position", isOn: $preferences.settings.locked)
                        .toggleStyle(.switch)
                    Toggle("Lock resizing", isOn: $preferences.settings.resizingLocked)
                        .toggleStyle(.switch)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .frame(width: 340)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                Label("Desktop Preview", systemImage: "rectangle.on.rectangle")
                    .font(.headline)
                preview
                Text(preferences.settings.resizingLocked
                     ? "Resizing is locked. Unlock it to drag any edge or corner on the desktop."
                     : "Drag an edge or corner of the desktop tile to resize it.")
                .foregroundStyle(.secondary)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                Spacer()
                HStack {
                    Button("Reset Appearance") {
                        let original = TileSettings()
                        var settings = preferences.settings
                        settings.glass = original.glass
                        settings.glassOpacity = original.glassOpacity
                        settings.font = original.font
                        settings.background = original.background
                        settings.foreground = original.foreground
                        preferences.settings = settings
                    }
                    Spacer()
                    Button("Reset Position", action: resetPosition)
                        .disabled(preferences.settings.locked)
                }
            }
            .padding(22)
            .frame(width: 390, alignment: .leading)
        }
    }

    private var preview: some View {
        GeometryReader { geometry in
            let size = preferences.settings.size
            let scale = min(1, geometry.size.width / size.width, geometry.size.height / size.height)
            ZStack {
                LinearGradient(colors: [Color.indigo.opacity(0.46), Color.teal.opacity(0.38), Color.cyan.opacity(0.25)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .clipShape(.rect(cornerRadius: 16))
                TileView(model: model, siteStore: siteStore, settings: preferences.settings, showHandle: false)
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(scale)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
            .allowsHitTesting(false)
        }
        .frame(height: 205)
    }

    private func color(_ path: WritableKeyPath<TileSettings, RGBColor>) -> Binding<Color> {
        Binding(get: { preferences.settings[keyPath: path].color },
                set: { preferences.setColor($0, at: path) })
    }
}
