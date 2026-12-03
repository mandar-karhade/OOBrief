// Zero-dependency Cloudflare Worker for YapLite 3-Tier Licensing:
// - Collects verified emails for the Free 1-hr × 50/mo tier in Cloudflare D1
// - Mints Ed25519-signed YAP1-… keys via WebCrypto (compatible with LicenseManager.swift)
// - Creates one-time Stripe Checkout sessions & renders instant Lifetime Pro keys on /success

const PKCS8_ED25519_PREFIX = new Uint8Array([
  0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06,
  0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20,
]);

function toBase64URL(bytes) {
  let binary = "";
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function fromBase64(b64) {
  const bin = atob(b64.trim());
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) {
    out[i] = bin.charCodeAt(i);
  }
  return out;
}

async function mintYapLiteKey(privateKeyBase64, subject, tier) {
  const rawSeed = fromBase64(privateKeyBase64);
  const pkcs8 = new Uint8Array(PKCS8_ED25519_PREFIX.length + rawSeed.length);
  pkcs8.set(PKCS8_ED25519_PREFIX, 0);
  pkcs8.set(rawSeed, PKCS8_ED25519_PREFIX.length);

  const cryptoKey = await crypto.subtle.importKey(
    "pkcs8",
    pkcs8.buffer,
    { name: "Ed25519" },
    false,
    ["sign"]
  );

  const payloadObj = {
    iat: Math.floor(Date.now() / 1000),
    sub: subject,
    tier,
    v: 1,
  };
  const payloadB64 = toBase64URL(new TextEncoder().encode(JSON.stringify(payloadObj)));
  const sigBuf = await crypto.subtle.sign(
    "Ed25519",
    cryptoKey,
    new TextEncoder().encode(payloadB64)
  );
  const sigB64 = toBase64URL(new Uint8Array(sigBuf));
  const serialKey = `YAP1-${payloadB64}.${sigB64}`;
  const magicLink = `yaplite://activate?key=${encodeURIComponent(serialKey)}`;
  return { serialKey, magicLink };
}

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
      "Access-Control-Allow-Headers": "Content-Type",
    },
  });
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (request.method === "OPTIONS") {
      return jsonResponse({ ok: true });
    }

    // 1. Free 1-hr × 50/mo Email Magic-Link Endpoint (called from inside YapLite or landing page)
    if (url.pathname === "/api/free-pass" && request.method === "POST") {
      let body;
      try {
        body = await request.json();
      } catch {
        return jsonResponse({ error: "Invalid JSON body." }, 400);
      }

      const email = String(body?.email || "").trim().toLowerCase();
      if (!email.includes("@") || !email.includes(".") || email.length < 5) {
        return jsonResponse({ error: "Please enter a valid email address." }, 400);
      }

      const nowISO = new Date().toISOString();
      const country = request.cf?.country || null;

      if (env.DB) {
        await env.DB.prepare(
          `INSERT INTO users (email, tier, country, created_at, updated_at)
           VALUES (?1, 'free', ?2, ?3, ?3)
           ON CONFLICT(email) DO UPDATE SET updated_at = ?3`
        )
          .bind(email, country, nowISO)
          .run();
      }

      const { serialKey, magicLink } = await mintYapLiteKey(
        env.YAPLITE_SIGNING_PRIVATE_KEY,
        email,
        "free"
      );

      const subjectLine = "Your YapLite Free Pass (1-hr × 50 meetings/mo)";
      const htmlBody = `
        <div style="font-family:-apple-system,BlinkMacSystemFont,sans-serif;max-width:520px;color:#1c1917;line-height:1.5">
          <h2 style="margin-bottom:8px">Activate your YapLite Free Pass</h2>
          <p>Click below on your Mac to unlock <strong>1-hour recordings &times; 50 meetings/month</strong>:</p>
          <p style="margin:24px 0">
            <a href="${magicLink}" style="background:#e06336;color:#fff;text-decoration:none;padding:11px 18px;border-radius:8px;font-weight:600;display:inline-block">
              Activate in YapLite
            </a>
          </p>
          <p style="font-size:13px;color:#57534e">Or copy &amp; paste this serial into <strong>YapLite &rarr; Preferences &rarr; License</strong>:</p>
          <pre style="background:#f5f5f4;padding:10px;border-radius:6px;font-size:12px;overflow-x:auto">${serialKey}</pre>
        </div>
      `;
      const textBody = `Activate your YapLite Free Pass (1-hr x 50 meetings/mo):\n\n${magicLink}\n\nOr paste this serial into YapLite -> Preferences -> License:\n${serialKey}`;

      // Native Cloudflare Email Sending REST API (`CLOUDFLARE_EMAIL_API_TOKEN`) or Worker `env.EMAIL` binding
      if (env.CLOUDFLARE_EMAIL_API_TOKEN && env.CLOUDFLARE_ACCOUNT_ID) {
        const senderEmail = (env.AUTH_EMAIL_FROM || env.FROM_EMAIL || "noreply@onlyoffline.org").replace(/^.*<([^>]+)>.*$/, "$1");
        const emailRes = await fetch(
          `https://api.cloudflare.com/client/v4/accounts/${encodeURIComponent(env.CLOUDFLARE_ACCOUNT_ID.trim())}/email/sending/send`,
          {
            method: "POST",
            headers: {
              Authorization: `Bearer ${env.CLOUDFLARE_EMAIL_API_TOKEN.trim()}`,
              "Content-Type": "application/json",
            },
            body: JSON.stringify({
              to: { address: email },
              from: { address: senderEmail.trim(), name: "OnlyOffline" },
              subject: subjectLine,
              text: textBody,
              html: htmlBody,
            }),
            redirect: "error",
            signal: AbortSignal.timeout(15000),
          }
        );
        const cfBody = await emailRes.json().catch(() => null);
        const r = cfBody?.result;
        const hasRecip = (v) => Array.isArray(v) && v.includes(email);
        if (!emailRes.ok || cfBody?.success !== true || hasRecip(r?.permanent_bounces) || !(hasRecip(r?.delivered) || hasRecip(r?.queued))) {
          return jsonResponse({ error: "Cloudflare Email Sending did not accept the email." }, 502);
        }
      } else if (env.EMAIL && typeof env.EMAIL.send === "function") {
        try {
          const senderEmail = (env.FROM_EMAIL || "noreply@onlyoffline.org").replace(/^.*<([^>]+)>.*$/, "$1");
          await env.EMAIL.send({
            from: { email: senderEmail, name: "OnlyOffline" },
            to: email,
            subject: subjectLine,
            html: htmlBody,
            text: textBody,
          });
        } catch (e) {
          return jsonResponse({ error: `Cloudflare Email failed: ${e.message || "send error"}` }, 502);
        }
      } else {
        return jsonResponse({ error: "Email delivery (CLOUDFLARE_EMAIL_API_TOKEN or Cloudflare EMAIL binding) is not configured yet." }, 500);
      }

      return jsonResponse({
        ok: true,
        message: `Sent your 1-click activation link to ${email}! Check your inbox.`,
      });
    }

    // 2. One-Time Stripe Checkout Redirect (no forced account; instant key on /success)
    if (url.pathname === "/buy" || (url.pathname === "/api/checkout" && request.method === "POST")) {
      if (!env.STRIPE_SECRET_KEY || !env.STRIPE_PRICE_ID) {
        return new Response("Stripe checkout is not configured yet.", { status: 500 });
      }

      const params = new URLSearchParams();
      params.set("mode", "payment");
      params.set("line_items[0][price]", env.STRIPE_PRICE_ID);
      params.set("line_items[0][quantity]", "1");
      params.set("success_url", `${url.origin}/success?session_id={CHECKOUT_SESSION_ID}`);
      params.set("cancel_url", `${url.origin}/#pro`);

      const stripeRes = await fetch("https://api.stripe.com/v1/checkout/sessions", {
        method: "POST",
        headers: {
          Authorization: `Bearer ${env.STRIPE_SECRET_KEY}`,
          "Content-Type": "application/x-www-form-urlencoded",
        },
        body: params.toString(),
      });

      const session = await stripeRes.json();
      if (!stripeRes.ok || !session.url) {
        return new Response("Unable to start checkout.", { status: 502 });
      }
      return Response.redirect(session.url, 303);
    }

    // 3. Instant Post-Payment Key Delivery Page (no email wait required)
    if (url.pathname === "/success") {
      const sessionId = url.searchParams.get("session_id") || "";
      if (!sessionId.startsWith("cs_")) {
        return new Response("Missing checkout session_id.", { status: 400 });
      }

      // Check D1 idempotency cache first so page refreshes return the exact same serial
      let existingSerial = null;
      if (env.DB) {
        const row = await env.DB.prepare("SELECT serial_key FROM purchases WHERE session_id = ?1")
          .bind(sessionId)
          .first();
        if (row?.serial_key) {
          existingSerial = row.serial_key;
        }
      }

      let serialKey = existingSerial;
      if (!serialKey) {
        const stripeRes = await fetch(`https://api.stripe.com/v1/checkout/sessions/${encodeURIComponent(sessionId)}`, {
          headers: { Authorization: `Bearer ${env.STRIPE_SECRET_KEY}` },
        });
        const session = await stripeRes.json();
        if (!stripeRes.ok || session.payment_status !== "paid") {
          return new Response("Payment not confirmed yet. Refresh in a few seconds.", { status: 402 });
        }

        const buyerEmail = session.customer_details?.email || "Lifetime Pro License";
        const minted = await mintYapLiteKey(env.YAPLITE_SIGNING_PRIVATE_KEY, buyerEmail, "lifetime");
        serialKey = minted.serialKey;

        const nowISO = new Date().toISOString();
        if (env.DB) {
          await env.DB.prepare(
            "INSERT OR IGNORE INTO purchases (session_id, serial_key, email, created_at) VALUES (?1, ?2, ?3, ?4)"
          )
            .bind(sessionId, serialKey, session.customer_details?.email || null, nowISO)
            .run();

          if (session.customer_details?.email) {
            const cleanEmail = session.customer_details.email.toLowerCase();
            await env.DB.prepare(
              `INSERT INTO users (email, tier, country, created_at, updated_at)
               VALUES (?1, 'lifetime', ?2, ?3, ?3)
               ON CONFLICT(email) DO UPDATE SET tier = 'lifetime', updated_at = ?3`
            )
              .bind(cleanEmail, request.cf?.country || null, nowISO)
              .run();
          }
        }
      }

      const magicLink = `yaplite://activate?key=${encodeURIComponent(serialKey)}`;
      return new Response(renderSuccessHTML(serialKey, magicLink), {
        headers: { "Content-Type": "text/html; charset=utf-8" },
      });
    }

    // 4. Landing & Tier Comparison Page
    return new Response(renderLandingHTML(env), {
      headers: { "Content-Type": "text/html; charset=utf-8" },
    });
  },
};

function renderSuccessHTML(serialKey, magicLink) {
  return `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>YapLite Lifetime Pro — License Key</title>
  <style>
    body { background:#121110; color:#efece6; font-family:-apple-system,BlinkMacSystemFont,sans-serif; margin:0; padding:48px 20px; }
    .card { max-width:560px; margin:0 auto; background:#1e1c1a; border:1px solid rgba(239,236,230,0.12); border-radius:12px; padding:28px; }
    .btn { display:inline-block; background:#e06336; color:#fff; text-decoration:none; padding:12px 20px; border-radius:8px; font-weight:600; margin:12px 0; }
    pre { background:#121110; padding:12px; border-radius:8px; overflow-x:auto; font-size:12.5px; border:1px solid rgba(239,236,230,0.1); }
    p { color:#a8a298; line-height:1.55; }
  </style>
</head>
<body>
  <div class="card">
    <h1 style="margin-top:0;font-size:22px">Thank you — Lifetime Pro Unlocked</h1>
    <p>Click below to activate unlimited meeting duration, unlimited meetings, and AI CLI notes in YapLite:</p>
    <a class="btn" href="${magicLink}">Activate in YapLite</a>
    <p>Save a copy of your offline serial key (works forever without internet):</p>
    <pre>${serialKey}</pre>
  </div>
</body>
</html>`;
}

function renderLandingHTML(env) {
  const dmg = env.GITHUB_RELEASE_DMG_URL || "https://github.com/mandar-karhade/YapLite/releases/latest";
  const price = env.PRO_PRICE_LABEL || "$19 one-time";
  return `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>YapLite — Local Mac Call Recorder & Speaker Diarizer</title>
  <style>
    body { background:#121110; color:#efece6; font-family:-apple-system,BlinkMacSystemFont,sans-serif; margin:0; padding:56px 20px; }
    .wrap { max-width:920px; margin:0 auto; }
    h1 { font-size:36px; font-weight:500; margin:0 0 12px; letter-spacing:-0.02em; }
    .sub { color:#a8a298; font-size:18px; max-width:640px; line-height:1.5; margin-bottom:28px; }
    .btn { display:inline-block; background:#efece6; color:#121110; text-decoration:none; padding:11px 18px; border-radius:8px; font-weight:600; font-size:14px; }
    .btn-ember { background:#e06336; color:#fff; border:none; cursor:pointer; }
    .grid { display:grid; grid-template-columns:repeat(auto-fit,minmax(260px,1fr)); gap:16px; margin-top:40px; }
    .card { background:#1e1c1a; border:1px solid rgba(239,236,230,0.1); border-radius:12px; padding:24px; }
    .tier { font-size:16px; font-weight:600; margin-bottom:4px; }
    .price { font-size:26px; font-weight:500; margin:8px 0 16px; }
    ul { padding-left:18px; color:#a8a298; font-size:14px; line-height:1.7; }
    input { width:100%; box-sizing:border-box; padding:9px 11px; border-radius:6px; border:1px solid rgba(239,236,230,0.18); background:#121110; color:#efece6; margin-bottom:8px; }
  </style>
</head>
<body>
  <div class="wrap">
    <h1>YapLite</h1>
    <p class="sub">Bot-free, 100% local macOS call recorder &amp; single-pass Apple Silicon speaker diarizer. No virtual audio drivers, no cloud uploads, no subscriptions.</p>
    <a class="btn" href="${dmg}">Download for macOS (Apple Silicon .dmg)</a>

    <div class="grid" id="pro">
      <div class="card">
        <div class="tier">Starter (No Email)</div>
        <div class="price">$0</div>
        <ul>
          <li>Up to <strong>30 minutes</strong> per meeting</li>
          <li><strong>2 meetings / week</strong> (10 / month)</li>
          <li>100% local MOSS speaker diarization</li>
          <li>No account or email needed</li>
        </ul>
      </div>

      <div class="card">
        <div class="tier">Free Account</div>
        <div class="price">$0</div>
        <ul>
          <li>Up to <strong>1 hour</strong> per meeting</li>
          <li><strong>50 meetings / month</strong></li>
          <li>1-click magic link sent to your inbox</li>
        </ul>
        <form onsubmit="sendFree(event)">
          <input id="email" type="email" placeholder="you@example.com" required />
          <button class="btn btn-ember" style="width:100%" type="submit">Email Me Free Pass</button>
          <div id="msg" style="font-size:12.5px;margin-top:8px;color:#a8a298"></div>
        </form>
      </div>

      <div class="card" style="border-color:rgba(224,99,54,0.5)">
        <div class="tier">Lifetime Pro</div>
        <div class="price">${price}</div>
        <ul>
          <li><strong>Unlimited</strong> meeting length (10+ hrs)</li>
          <li><strong>Unlimited</strong> meetings</li>
          <li><strong>AI CLI Notes &amp; Custom Prompts</strong> (Claude, Codex, Gemini, Agy, Ollama)</li>
          <li>Instant offline serial — no account needed</li>
        </ul>
        <a class="btn btn-ember" style="display:block;text-align:center" href="/buy">Buy One-Time License</a>
      </div>
    </div>
  </div>
  <script>
    async function sendFree(e) {
      e.preventDefault();
      const email = document.getElementById('email').value;
      const msg = document.getElementById('msg');
      msg.textContent = 'Sending...';
      const r = await fetch('/api/free-pass', {
        method: 'POST',
        headers: {'Content-Type': 'application/json'},
        body: JSON.stringify({ email })
      });
      const data = await r.json();
      msg.textContent = data.message || data.error;
    }
  </script>
</body>
</html>`;
}
