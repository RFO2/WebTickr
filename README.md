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

1. Open WebTickr and choose **Websites → Add Website**.
2. Enter your website address and choose its analytics provider.
3. For Cloudflare, enable Web Analytics on the site and use an API token limited to your account with **Account Analytics: Read** and **Account Settings: Read**. The app stores the token in macOS Keychain. [Cloudflare token guide](https://developers.cloudflare.com/analytics/graphql-api/getting-started/authentication/api-token-auth/)
4. Google Analytics is an advanced preview. For a Google Sites or GoDaddy website, install a GA4 measurement ID on the site first. The app currently requires user-supplied Google OAuth configuration or a read-only access token. Public Google sign-in still needs a configured app and end-to-end testing.

Cloudflare visits and GA4 sessions are different metrics. Cloudflare history is limited by the provider's retention window. The tile refreshes about every five minutes while the app runs, and the provider can take longer to report new activity.

## Build with Xcode

Open `WebTickr.xcodeproj` and run the shared **WebTickr** scheme. Building requires an Xcode version with the macOS 26 SDK or later.

To make a universal drag-to-Applications preview DMG, run:

```sh
./Scripts/package.sh
```

For a public release, set `WEBTICKR_SIGNING_IDENTITY` to the name of an installed Developer ID Application identity and `WEBTICKR_NOTARY_PROFILE` to a configured `notarytool` Keychain profile before running the same script. The script submits the DMG to Apple and staples the ticket once Apple accepts it.
