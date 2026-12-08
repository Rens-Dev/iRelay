# Contributing

Thanks for helping. Bug reports, fixes and small features are all welcome.

## Before you start

- For anything bigger than a small fix, open an issue first so we can agree on the approach.
- Security problems go through [SECURITY.md](SECURITY.md), not issues.

## Making a change

1. Run the server locally: `cd server && npm install && cp .dev.vars.example .dev.vars && npm run dev`, and point a Mac build at it with `mac/scripts/build-app.sh http://localhost:8787`.
2. Keep the wire protocol in sync: `server/src/protocol.ts` and `mac/Sources/RelayCore` must agree. If you change it, bump `PROTOCOL_VERSION` and `relayProtocolVersion` together.
3. Add a test for what you changed:
   - Server: `server/test/` (runs against `npm run dev`)
   - Mac: `mac/Checks/main.swift` (a plain program; add a method and list it in `checks`)
4. Check that everything passes:
   ```sh
   cd server && npm run typecheck && npm test
   cd ../mac && swift build && swift run RelayCoreChecks
   ```
5. Open a pull request saying what changed and why.

## Ground rules for tools

- Read and write operations stay in separate tools, and write tools carry `destructiveHint: true`.
- Nothing deletes permanently; removing means moving to the Trash.
- Every path goes through `PathGuard`.

## Deploying your own copy

Keep your real settings (KV ids, `PUBLIC_URL`, worker name) in `server/wrangler.local.jsonc`, which git ignores, and deploy with `npx wrangler deploy -c wrangler.local.jsonc`. That way `git pull` never touches them.
