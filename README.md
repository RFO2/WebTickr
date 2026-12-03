# WebTickr

WebTickr is a macOS desktop ticker for website traffic. The tile shows Today and All Time in a row for each site. Move it by the header and resize it from its edges and corners. Settings lets you adjust Liquid Glass, opacity, type, colors, and the movement and resize locks.

## Install

Download the DMG from [Releases](https://github.com/RFO2/WebTickr/releases), open it, and drag WebTickr into Applications. The universal build supports Apple silicon and supported Intel Macs on macOS 26 or later.

Preview builds are locally signed for testing. A downloadable build that opens under standard Gatekeeper settings requires Developer ID signing and Apple notarization.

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
