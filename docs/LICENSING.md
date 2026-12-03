# 3-Tier Licensing & Cloudflare Worker Deployment Guide

`YapLite` uses **Ed25519 asymmetric signatures** (`YAP1-<payload>.<sig>`) paired with a zero-dependency **Cloudflare Worker + D1** portal in [`../cloudflare-licensing/`](../cloudflare-licensing/):

| Tier | Token `tier` | Max Duration | Meeting Quota | AI CLI & Custom Prompts |
| :--- | :--- | :--- | :--- | :--- |
| **Starter (No Email)** | *(none)* | **30 min** | **2 / week** (`10 / month`) | Locked |
| **Free Account (Email)** | `"free"` | **60 min (1 hr)** | **50 / month** | Locked |
| **Lifetime Pro (One-Time)** | `"lifetime"` | **Unlimited (10+ hrs)** | **Unlimited** | **Unlocked** |

---

## 1. Deploy the Cloudflare Worker (`cloudflare-licensing/`)

```bash
cd cloudflare-licensing

# 1. Create the D1 SQLite database for verified emails & purchase idempotency
npx wrangler d1 create yaplite-users
# Paste the returned database_id into wrangler.toml, then apply schema:
npx wrangler d1 execute yaplite-users --remote --file=./schema.sql

# 2. Upload your Ed25519 signing key + Resend & Stripe secrets
cat ../.yaplite-signing-key.secret | npx wrangler secret put YAPLITE_SIGNING_PRIVATE_KEY
npx wrangler secret put RESEND_API_KEY
npx wrangler secret put STRIPE_SECRET_KEY
npx wrangler secret put STRIPE_PRICE_ID

# 3. Deploy
npx wrangler deploy
```

Once deployed (e.g. to `https://license.yaplite.app` or `https://yaplite-licensing.<subdomain>.workers.dev`), update `licensingPortalBaseURL` and `purchasePortalURL` in [`LicenseManager.swift`](../Sources/YapLite/System/LicenseManager.swift) if your domain differs from `https://license.yaplite.app`.

---

## 2. Minting Keys Manually via CLI

```bash
# Issue a Free Account key (1-hr × 50/mo)
swift scripts/license_tool.swift issue "friend@example.com" free

# Issue a Lifetime Pro key (Unlimited length + Unlimited meetings + AI CLI)
swift scripts/license_tool.swift issue "buyer@example.com" lifetime
```

---

## 3. Building & Notarizing Releases (`UpdateChecker` Ready)

`YapLite` automatically checks `https://api.github.com/repos/mandar-karhade/YapLite/releases/latest` every 12 hours (and via **Preferences → License → Check for updates**) against `CFBundleShortVersionString` in [`Resources/Info.plist`](../Resources/Info.plist).

For every new version:
1. Bump `CFBundleShortVersionString` (e.g. `0.2.0`) in `Resources/Info.plist`.
2. Run `make notarize` to build, Developer ID–sign, notarize, and staple `dist/YapLite-0.2.0-arm64.dmg`.
3. Create a GitHub Release tagged `v0.2.0` and attach `dist/YapLite-0.2.0-arm64.dmg`—existing installs will surface an **`Update v0.2.0`** button automatically.
