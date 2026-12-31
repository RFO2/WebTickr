# WebTickr

WebTickr is a macOS desktop ticker for website traffic. The tile shows Today and All Time in a row for each site. Move it by the header and resize it from its edges and corners. Settings lets you adjust Liquid Glass, opacity, type, colors, and the movement and resize locks.

[**Download WebTickr for Mac (DMG)**](https://github.com/RFO2/WebTickr/releases/download/v1.0.0-preview.3/WebTickr-1.0-build-3-Preview.dmg)

## Screenshots

The desktop tile and website settings show fictional `.example` websites with sample visit counts.

![WebTickr desktop tile with Today and All Time visits for five sample websites](docs/images/desktop-tile.png)

![WebTickr settings for adding, enabling, and reordering websites](docs/images/website-settings.png)

## Install

Open the downloaded DMG and drag WebTickr into Applications. See [Releases](https://github.com/RFO2/WebTickr/releases) for release notes and checksums. The universal build supports Apple silicon and supported Intel Macs on macOS 26 or later.

This preview is ad hoc signed and has yet to be notarized by Apple. macOS Gatekeeper may block the first launch.

## Connect analytics

1. Open WebTickr and choose **Websites -> Add Website** (or **Sign In** in Settings).
2. Enter your website address and choose its analytics provider.
3. **Cloudflare:** Click **Connect Cloudflare** to sign in via Cloudflare OAuth 2.0 + PKCE (read-only analytics access, auto-refreshing in macOS Keychain). You can also connect via a read-only API token (**Account Analytics: Read** and **Account Settings: Read**) under **Client ID / Token...**.
4. **Google Sites & GoDaddy (GA4):** Install a GA4 measurement ID on your site, then click **Sign in with Google** (OAuth 2.0 + PKCE with Keychain refresh-token auto-refresh) to verify ownership and pick your GA4 property.

### Public OAuth Release Setup (Developer)

To enable 1-click sign-in out of the box for every user who downloads WebTickr, add your public Client IDs to `Resources/Info.plist` before building:
- `WebTickrCloudflareOAuthClientID`: Public Cloudflare OAuth Client ID (Authorization Code + PKCE, redirect URI `webtickr://oauth/cloudflare`, scopes including `offline_access`).
- `WebTickrCloudflareOAuthScopes`: Space-separated scope IDs matching your Cloudflare OAuth client registration.
- `WebTickrGoogleOAuthClientID`: Public Google Cloud Desktop OAuth Client ID (`analytics.readonly` scope).

Cloudflare visits and GA4 sessions are different metrics. Cloudflare history is limited by the provider's retention window. The tile refreshes about every five minutes while the app runs, and the provider can take longer to report new activity.

## Build with Xcode

Open `WebTickr.xcodeproj` and run the shared **WebTickr** scheme. Building requires an Xcode version with the macOS 26 SDK or later.

To make a universal drag-to-Applications preview DMG, run:

```sh
./Scripts/package.sh
```

For a public release, set `WEBTICKR_SIGNING_IDENTITY` to the name of an installed Developer ID Application identity and `WEBTICKR_NOTARY_PROFILE` to a configured `notarytool` Keychain profile before running the same script. The script submits the DMG to Apple and staples the ticket once Apple accepts it. See the [Notarization Checklist](docs/NOTARIZATION_CHECKLIST.md) for the full pre-release verification steps.
