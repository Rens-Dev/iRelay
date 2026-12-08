# iRelay

**Your iCloud Drive in Claude, on every device: through your own Mac, without handing over your Apple ID password.**

iRelay is a [Model Context Protocol](https://modelcontextprotocol.io) connector. A small menu-bar app on your Mac serves your iCloud Drive; a hosted server links it to Claude. Once linked, Claude on the web, on the desktop or in the phone app can list, search, read and edit your files.

```
Claude (web, desktop, phone)
   │  MCP over HTTPS, OAuth
   ▼
server/  Cloudflare Worker ── one DeviceRelay per Mac (Durable Object)
   ▲                                │ WebSocket, opened by the Mac
   └────────────────────────────────┘
mac/     iRelay menu-bar app ── ~/Library/Mobile Documents (iCloud Drive and apps' iCloud folders)
```

Why a Mac app? Apple offers no official iCloud Drive API for other services. The unofficial web API needs your real Apple ID password and two-factor codes, and stops working with Advanced Data Protection. iRelay reads the files your Mac already syncs instead.

> Not affiliated with Apple. iCloud and iCloud Drive are trademarks of Apple Inc.

## What Claude can do

| Tool | Kind | What it does |
| --- | --- | --- |
| `get_status` | read | Is the Mac connected? |
| `list_folder` | read | Files and folders in one folder, paged |
| `search_files` | read | Spotlight search by name or content |
| `get_file_info` | read | Size, modified time, downloaded or not |
| `read_file` | read | Text, images (HEIC converted to JPEG), PDFs, Word/RTF as text |
| `write_file` | write | Create or replace a text file, with a conflict check |
| `create_folder` | write | Make a folder (and its parents) |
| `move_item` | write | Move or rename; never overwrites |
| `trash_item` | write | Move to the Mac's Trash; never deletes |

Apps' own iCloud folders appear at the top level, named after the app (an Obsidian vault shows up as `Obsidian/…`). By default iRelay shows the ones Finder shows: apps that keep documents for you. Each user can switch any app folder on or off under **Choose app folders…** in the menu.

## Requirements

- **Server:** a Cloudflare account and Node 20+
- **Mac app:** macOS 13+, with Xcode or just the Command Line Tools (`xcode-select --install`)

## Run it locally

```sh
# Server
cd server
npm install
cp .dev.vars.example .dev.vars
npm run dev                 # http://localhost:8787
npm test                    # in a second terminal: pairing, OAuth, all tools, rate limits

# Mac app, pointed at the local server
cd ../mac
swift build && swift run RelayCoreChecks
scripts/build-app.sh http://localhost:8787
open build/iRelay.app
```

To try it in Claude before deploying, open a tunnel with `cloudflared tunnel --url http://localhost:8787`, then:

```sh
echo 'PUBLIC_URL=https://<tunnel>.trycloudflare.com' > .dev.vars
npx wrangler dev --local-upstream <tunnel>.trycloudflare.com --upstream-protocol https
```

and add `https://<tunnel>.trycloudflare.com/mcp` as a custom connector in Claude.

## Deploy your own

```sh
cd server
npx wrangler login
npx wrangler kv namespace create OAUTH_KV     # binding name: OAUTH_KV
npx wrangler kv namespace create APP_KV       # binding name: APP_KV
# put both ids in wrangler.jsonc (once each), then:
npx wrangler deploy                           # prints https://irelay.<subdomain>.workers.dev
# set PUBLIC_URL in wrangler.jsonc to that URL (lowercase), then deploy again
npx wrangler deploy
```

Build the Mac app against it: `mac/scripts/build-app.sh https://irelay.<subdomain>.workers.dev`.

## Link a Mac to Claude

1. Open iRelay. It registers the Mac and connects; the menu-bar cloud turns solid.
2. In Claude: **Settings → Connectors → Add custom connector**, paste `https://…/mcp`. Add it on the web or desktop; it then works in the phone app too.
3. Claude opens a linking page. In the iRelay menu, click **Link Claude…** and type the 8-character code.

**Unlink this Mac from Claude…** in the menu revokes every Claude link to that Mac at once.

## Security model

- The server never sees an Apple ID password and stores no file contents. It relays requests to the Mac and the answers back.
- Each Mac has its own random 256-bit secret in the login Keychain; the server stores only its SHA-256.
- Claude gets access only after someone types a one-time code shown on that Mac (8 characters, 10 minutes, single use, 5 tries per linking page).
- The Mac app accepts only paths inside iCloud Drive (plus synced Desktop and Documents, and the app folders the user allows). `..`, absolute paths and symlinks pointing outside are refused.
- Nothing is ever deleted: `trash_item` moves to the Trash, `move_item` and `create_only` writes refuse to overwrite, and `write_file` takes `if_modified` to avoid clobbering newer edits.
- Rate limits (per minute): 5 Mac registrations and 10 code attempts per IP; 5 pairing codes, 10 reconnects and 120 tool calls per Mac. See `ratelimits` in `server/wrangler.jsonc`.

Found a vulnerability? See [SECURITY.md](SECURITY.md).

## Known limits

- The Mac must be on, online and running iRelay.
- Only iCloud Drive files (including apps' iCloud folders). Not iCloud Photos, Notes, Reminders, Mail or Contacts.
- `write_file` writes text only. Pages, Numbers and Keynote files can't be read yet.
- One Claude link reaches one Mac.
- Builds from this repo are signed ad hoc, which is enough for your own Mac. To hand the app to others, sign it with a Developer ID and notarize it.

## Project layout

| Path | What |
| --- | --- |
| `server/src/index.ts` | OAuth provider, linking page, `/device/*` endpoints |
| `server/src/mcp.ts` | The MCP tools |
| `server/src/relay.ts` | Durable Object that holds a Mac's WebSocket |
| `server/src/limits.ts` | Rate limits |
| `server/test/` | End-to-end tests with a fake Mac and a fake Claude |
| `mac/Sources/RelayCore/` | `PathGuard` (what may be reached), `FileService` (operations), `RelayClient` (WebSocket), Keychain |
| `mac/Sources/IRelay/` | Menu-bar UI and the app-folder picker |
| `mac/Checks/` | Path-safety, conflict, app-folder, move and trash checks (`swift run RelayCoreChecks`) |

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
