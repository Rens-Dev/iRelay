# iRelay

Use your iCloud Drive in Claude, on any device, through your Mac.

![iRelay](docs/screenshot.png)

A menu-bar app on your Mac serves your iCloud Drive. A small Cloudflare Worker links it to Claude as an MCP connector. No Apple ID password needed.

## Setup

**Server**
```sh
cd server && npm install
npx wrangler kv namespace create OAUTH_KV
npx wrangler kv namespace create APP_KV
# add both ids and your PUBLIC_URL to wrangler.jsonc
npx wrangler deploy
```

**Mac app** (macOS 13+)
```sh
cd mac && scripts/build-app.sh https://<your-worker>.workers.dev
open build/iRelay.app
```

**Claude:** Settings → Connectors → Add custom connector → `https://<your-worker>.workers.dev/mcp`, then enter the code from **Link Claude…** in the menu bar.

## Limits

- Your Mac has to be on.
- iCloud Drive only, not Photos, Notes or Mail.

---

[MIT](LICENSE) · [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md) · Not affiliated with Apple. iCloud is a trademark of Apple Inc.
