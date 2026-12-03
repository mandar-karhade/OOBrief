# OO Brief — 3-Tier Licensing & OnlyOffline Portal Guide

`OO Brief` (`org.onlyoffline.oobrief`) uses **Ed25519 asymmetric signatures** (`OOB1-<payload>.<sig>`, backward-compatible with `YAP1-`) paired with the **OnlyOffline Cloudflare Pages Worker + D1** backend (`website/design-1-vault/_worker.js` in the `OnlyOffline` repo, plus standalone reference in [`../cloudflare-licensing/`](../cloudflare-licensing/)):

| Tier | Token `tier` | Max Duration | Meeting Quota | AI CLI & Custom Prompts |
| :--- | :--- | :--- | :--- | :--- |
| **Starter (`$0`, No Email)** | *(none)* | **30 min** | **2 / week** (`10 / month`) | Locked |
| **Free Account (`$0`, Email)** | `"free"` | **60 min (1 hr)** | **50 / month** | Locked |
| **Lifetime Pro (`$12 + tax` Early Supporter)** | `"lifetime"` | **Unlimited (10+ hrs)** | **Unlimited** | **Unlocked** |

---

## 1. Deploy OnlyOffline Website + `/api/oobrief/*` Endpoints (`OnlyOffline/website/`)

```bash
cd /Volumes/work2T/workspaces/OnlyOffline

# 1. Authenticate Wrangler with Cloudflare
wrangler login

# 2. Create the shared OnlyOffline D1 SQLite database & apply schema
wrangler d1 create onlyoffline-db
wrangler d1 execute onlyoffline-db --remote --file=./website/schema.sql

# 3. Upload Ed25519 signing key + Stripe secret to the `onlyoffline` Pages project
cat /Volumes/work2T/workspaces/myyap/.yaplite-signing-key.secret | wrangler pages secret put YAPLITE_SIGNING_PRIVATE_KEY --project-name=onlyoffline
wrangler pages secret put STRIPE_SECRET_KEY --project-name=onlyoffline
# Optional fallback if not using Cloudflare Email Service binding (`env.EMAIL`):
# wrangler pages secret put RESEND_API_KEY --project-name=onlyoffline

# 4. Bind D1 (`DB` -> `onlyoffline-db`) in Cloudflare Dashboard -> Workers & Pages -> onlyoffline -> Settings -> Bindings, then deploy:
./website/deploy.sh
```

Endpoints served on `https://onlyoffline.org`:
- `POST /api/oobrief/free-pass` & `GET /api/oobrief/free-pass?token=…` — Verified email magic link (`oobrief://activate?key=OOB1-…`)
- `GET /api/oobrief/checkout` — Stripe Checkout (`$12.00` + `automatic_tax: { enabled: true }`)
- `GET /api/oobrief/claim?session_id=…` — Post-purchase instant `OOB1-…` Lifetime Pro key claim (`https://onlyoffline.org/oobrief/success`)

---

## 2. Minting Keys Offline via CLI

```bash
# Issue a Free Account key (1-hr × 50/mo)
swift scripts/license_tool.swift issue "friend@example.com" free

# Issue a Lifetime Pro key (Unlimited length + Unlimited meetings + AI CLI)
swift scripts/license_tool.swift issue "buyer@example.com" lifetime
```

---

## 3. Building & Notarizing Releases (`UpdateChecker` Ready)

Automatic background update checks default to **OFF** (`oobrief.autoCheckUpdates = false`) so `OO Brief` makes zero unexpected network requests on launch. Users can check manually anytime via **Preferences → License → Check for updates** (or opt in to automatic checks), which queries `https://api.github.com/repos/mandar-karhade/YapLite/releases/latest` against `CFBundleShortVersionString` in [`Resources/Info.plist`](../Resources/Info.plist).

For every new version:
1. Bump `CFBundleShortVersionString` (e.g. `0.2.0`) in `Resources/Info.plist`.
2. Run `make notarize` to build, Developer ID–sign, notarize, and staple `dist/OOBrief-0.2.0-arm64.dmg`.
3. Update `sha256` and `version` in [`packaging/oobrief.rb`](../packaging/oobrief.rb).
4. Create a GitHub Release tagged `v0.2.0` and attach `dist/OOBrief-0.2.0-arm64.dmg`.
