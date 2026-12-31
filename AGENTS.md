# SaneBooks Agent Instructions

Follow `~/AGENTS.md` first (cross-LLM policy source of truth). This file carries SaneBooks-specific facts.

Philosophy: `~/SaneApps/meta/Brand/NORTH_STAR.md`

## Customer Copy Rule (permanent)

Default to words an ordinary person (and a CPA) already knows. Product jargon is allowed only after a plain definition on first use on that page.

| Prefer | Avoid bare use of |
|--------|-------------------|
| bookkeeping, books, ledger, tax package, file for your accountant | proof pack (define once: “a locked file of selected rows — we call it a proof pack”) |
| view-only key (can see transactions, cannot spend) | UFVK / UIVK without expansion |
| recovery words / seed phrase | unexplained “seed” |
| your books on this Mac | vault (or define: “local books file”) |
| open the file in ZecBooks | Reader (or “Reader mode”) |

Never leave design/dev notes on the public site (“warm ink”, “same format as SaneCite”, etc.).

## What Is This

Mac bookkeeping for shielded Zcash: import a view-only key → classify income/change/expense → send your accountant a locked tax package of selected rows. Not a wallet.


## Source Of Truth

- Product overview: `README.md`
- Development: `DEVELOPMENT.md`
- Architecture: `ARCHITECTURE.md`
- Privacy / security: `PRIVACY.md`, `SECURITY.md`
- Session resume: `SESSION_HANDOFF.md`
- Shared UI: `~/SaneApps/infra/SaneUI/`
- Tooling: `~/SaneApps/infra/SaneProcess/`

## Project Structure

| Path | Purpose |
|------|---------|
| `SaneBooks/` | Thin `@main` app shell, Info.plist, entitlements, assets |
| `SaneBooksPackage/Sources/SaneBooksCore` | Models, key validation, classification, ledger store |
| `SaneBooksPackage/Sources/SaneBooksSync` | SyncFacade, MockSyncFacade, capability gates |
| `SaneBooksPackage/Sources/SaneBooksExport` | Proof pack AEAD, CSV, PackBuilder/Reader |
| `SaneBooksPackage/Sources/SaneBooksFeature` | SwiftUI screens + AppModel |
| `project.yml` | XcodeGen thin app |

## Critical Notes

1. **Cannot spend** — no seed/spend key acceptance; Sync facade is view-only.
2. **UFVK preferred** — UIVK is degraded receivables mode with a permanent banner.
3. **No UVK in packs** — packs carry fingerprint + classified rows only.
4. **Ironwood** — live sync uses linked ZcashLightClientKit `2.7.0-rc.4` (UFVK view-only). Demo still available via `SANEBOOKS_FORCE_MOCK=1`.
5. **Visual** — SaneBooks uses **ZEC gold** (`#F4B728`) + warm ink locally via `SaneBooksTheme` / `.saneBooksBrand()`. Global SaneUI teal `#0DA3C7` stays for other apps. Settings text white ≥14pt; no gray `.secondary` in settings. Do **not** put the trademarked Zcash Z in the app icon.
6. **Site / Sparkle / brand** — Customer name is **ZecBooks** (`PRODUCT_NAME` / display name). Repo/module/bundle id stay `SaneBooks` / `com.saneapps.SaneBooks` for continuity; public zip/dist artifact is `ZecBooks-X.Y.Z.zip` via `release.product_name`. Site: **https://zecbooks.app** (Pages `sanebooks-site`). Appcast: `https://zecbooks.app/appcast.xml`. Dist: `dist.zecbooks.app` (attach before first Sparkle `release.sh` ship).
7. **Builds and tests** follow SaneProcess `docs/AI_RESOURCES.md`. From this checkout, before a Mini build: `./scripts/SaneMaster.rb github_mac --app SaneBooks --commit SHA`. Do not prefix ruby. Exit 75 means the Mini job may start. Do not build on the Air.
8. **Institutional CLI** — `rust/` is the Windows, Linux, and macOS view-only binary. The Mac app stays the retail product. Do not add spend, send, seed import, or a hosted lightwalletd.

## Build and test

```bash
cd ~/SaneApps/apps/SaneBooks
./scripts/SaneMaster.rb github_mac --app SaneBooks --commit SHA
```

Do not prefix ruby. The order is in SaneProcess `docs/AI_RESOURCES.md`. Exit 75, or an app that is not proven yet, may run `./scripts/SaneMaster.rb verify` on the Mini. Release is never refused.

Direct `swift test`, raw `xcodebuild`, and manual `.app` launch are diagnostics only and never final proof. The canonical Xcode action includes package, app-model, and UI-test targets; the wrapper must report a nonzero selected-test count. `scripts/prepare-zcash-framework.sh` repairs only the embedded destination framework after Xcode's copy phase; never mutate a package cache checkout.

Pack format v2 deliberately rejects legacy v1 because v1 exposed unauthenticated private metadata and used a fast passphrase derivation. CSV/PDF are plaintext and non-expiring. Do not weaken or blur those UI warnings.
