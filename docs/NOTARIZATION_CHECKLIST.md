# WebTickr Notarization & Release Readiness Checklist

> No signing identities, Apple Developer accounts, certificates, notarization profiles, or OAuth client secrets were modified or invoked during the 2026-12-30 portfolio repair pass.

## 1. Release Build Guarantees (Code-Verified)
- Local Wrangler CLI fallback (`wranglerToken()`, `refreshWrangler()`, and `WebTickrUseLocalWrangler` lookups) is wrapped strictly in `#if DEBUG` and excluded from Release builds.
- Static API tokens and OAuth sessions are tracked separately via `CredentialAuthMode`; saving a static token clears any stale OAuth refresh token and expiry.
- Keychain persistence validates every write/delete and rolls back partial updates on failure, surfacing `AnalyticsError.tokenPersistenceFailed`.
- Expired/invalid OAuth refreshes surface `AnalyticsError.reauthRequired`, and multi-provider fetches attach per-site errors instead of silently swallowing a failed provider when another succeeds.

## 2. OAuth Client ID Configuration (`Resources/Info.plist`)
Before building a public release for 1-click sign-in, confirm these keys are populated in `Resources/Info.plist`:
- `WebTickrCloudflareOAuthClientID`: Public Cloudflare OAuth Client ID (Authorization Code + PKCE, redirect URI `webtickr://oauth/cloudflare`, including `offline_access`).
- `WebTickrCloudflareOAuthScopes`: Space-separated scopes matching the Cloudflare OAuth client registration (default: `account.read analytics.read offline_access`).
- `WebTickrGoogleOAuthClientID`: Public Google Cloud Desktop OAuth Client ID (`analytics.readonly` scope).

## 3. Signing, Hardened Runtime & Notarization
Run `Scripts/package.sh` on a Mac with your signing identity and `notarytool` profile configured:
1. Verify an installed **Developer ID Application** identity is available (`security find-identity -v -p codesigning`).
2. Store credentials in a `notarytool` Keychain profile (never commit credentials or app-specific passwords).
3. Export both environment variables and run the packager:
   ```sh
   export WEBTICKR_SIGNING_IDENTITY="Developer ID Application: <Your Name> (<TEAMID>)"
   export WEBTICKR_NOTARY_PROFILE="<your-notarytool-profile>"
   ./Scripts/package.sh
   ```
4. Confirm `Scripts/package.sh` performs and passes:
   - Universal Release build (`arm64` + `x86_64`)
   - Hardened Runtime code signing (`codesign --force --options runtime --timestamp`)
   - Strict signature verification (`codesign --verify --strict`)
   - DMG signing (`codesign --timestamp`)
   - Apple notarization (`xcrun notarytool submit ... --wait`)
   - Ticket stapling and validation (`xcrun stapler staple` + `xcrun stapler validate`)

## 4. Post-Notarization Verification
- Run `spctl --assess --type open --context context:primary-signature --verbose Releases/<dmg>` (and `--type execute` on the extracted `.app`).
- Launch the extracted app on a clean user account or test Mac to confirm Gatekeeper opens it without warnings and that Keychain / OAuth sign-in prompts behave as expected.
- Publish the final DMG checksum alongside release notes.
