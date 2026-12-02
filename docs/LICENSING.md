# Direct Distribution & Offline Ed25519 Licensing Guide

`YapLite` uses **zero-phone-home Ed25519 asymmetric cryptography** for serial keys and 1-click magic links:

- **Private Signing Key (`.yaplite-signing-key.secret`):** Stored locally (gitignored) or as an environment variable (`YAPLITE_SIGNING_PRIVATE_KEY`) on your payment webhook (Cloudflare Worker / Vercel / Stripe / Polar).
- **Public Verification Key (`LicenseManager.publicKeyBase64`):** Embedded in [LicenseManager.swift](../Sources/YapLite/System/LicenseManager.swift). Even in a 100% public open-source repo, nobody can forge a valid `YAP1-…` signature without your private key.

---

## 1. Minting Serial Keys & Magic Links Locally

```bash
# Generate or inspect your Ed25519 signing keypair
swift scripts/license_tool.swift init

# Issue a lifetime serial + 1-click activation link for a buyer
swift scripts/license_tool.swift issue "customer@example.com"
```

This prints:
1. **Serial Key:** `YAP1-<base64url-payload>.<base64url-ed25519-signature>`
2. **1-Click Magic Link:** `yaplite://activate?key=YAP1-...`

When a customer clicks `yaplite://activate?key=...` on your checkout success page or receipt email, macOS opens `YapLite` and activates their lifetime license offline in under 1 ms.

---

## 2. Minting Keys Automatically from Your Website Payment Webhook (Node.js / Edge)

Store the contents of `.yaplite-signing-key.secret` in your server's `YAPLITE_SIGNING_PRIVATE_KEY` secret, and call this in your Stripe / Lemon Squeezy / Polar webhook:

```js
import crypto from "node:crypto";

export function issueYapLiteLicense(email) {
  const rawPriv = Buffer.from(process.env.YAPLITE_SIGNING_PRIVATE_KEY, "base64");
  // PKCS#8 DER prefix for a raw 32-byte Ed25519 seed
  const pkcs8Prefix = Buffer.from("302e020100300506032b657004220420", "hex");
  const privateKey = crypto.createPrivateKey({
    key: Buffer.concat([pkcs8Prefix, rawPriv]),
    format: "der",
    type: "pkcs8",
  });

  const payload = JSON.stringify({
    iat: Math.floor(Date.now() / 1000),
    sub: email,
    tier: "lifetime",
    v: 1,
  });
  const payloadB64 = Buffer.from(payload).toString("base64url");
  const sigB64 = crypto.sign(null, Buffer.from(payloadB64), privateKey).toString("base64url");

  const serialKey = `YAP1-${payloadB64}.${sigB64}`;
  const magicLink = `yaplite://activate?key=${encodeURIComponent(serialKey)}`;
  return { serialKey, magicLink };
}
```

---

## 3. Building & Notarizing `YapLite.dmg` for Public Release

```bash
# Build release YapLite.app + compressed drag-to-Applications DMG
make dmg
```

*(Optional, once you have an Apple Developer ID certificate so Gatekeeper shows zero prompts on new Macs):*
```bash
codesign --force --deep --options runtime --sign "Developer ID Application: Your Name (TEAMID)" dist/YapLite.app
bash scripts/package_dmg.sh
xcrun notarytool submit dist/YapLite-0.1.0-arm64.dmg --keychain-profile "notary-profile" --wait
xcrun stapler staple dist/YapLite-0.1.0-arm64.dmg
```
