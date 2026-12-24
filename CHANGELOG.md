# Changelog

All notable changes to ZecBooks (repo and bundle name: SaneBooks) are listed here.
ZecBooks is a Mac bookkeeping app for Zcash: it reads your wallet with a view-only key
and turns your history into books and proof packs. Newest entries first.

Sources: `git log`, the `v0.1.1` tag, `docs/appcast.xml`, and
[docs/ZecBooks-0.1.1-PROVENANCE.md](docs/ZecBooks-0.1.1-PROVENANCE.md).

## Unreleased (in source, not in a Mac app release yet)

- Added a view-only `zecbooks` command-line tool for institutional hosts (Rust,
  `rust/zecbooks-cli`), with golden proof-pack tests and its own CI workflow (1b3a277).
- Change-address notes are marked as change, so they no longer count as income (5ce92e6).
- A wallet that starts syncing late is marked as partial history (62b8fa4).
- Pinned GitHub Actions to full commit SHAs (8604a05).
- Website only: SEO and share-card fixes, a real 404 page, `llms.txt`, and an
  institutions page (September to November 2026).

## 0.1.1 (build 2) — 2026-08-04

First public ZecBooks build on the direct-download update channel.

- Branded desktop app under the ZecBooks name, with the zecbooks.app website.
- Sparkle updates served from `dist.zecbooks.app` (`ZecBooks-0.1.1.zip`).
- Ledger and proof-pack polish; plain-language customer copy.
- Signed with Developer ID, notarized and stapled (see the provenance file above).
- GitHub release `v0.1.1` published 2026-08-05; source relicensed to MIT the same day.

## 0.1.0 — 2026-08-04

First notarized binary, posted as a GitHub release (commit 83403ad). It was not offered
through Sparkle, and it is no longer listed on GitHub releases (checked 2026-12-14).

- Live wallet sync through ZcashLightClientKit.
- Zashi wallet import, gold theme, ledger dock icon.
- Release hardening: proof packs, sync, UI tests, customer UI sweep, upgrade-path test.
- Fixed equal-value note merging during import.
