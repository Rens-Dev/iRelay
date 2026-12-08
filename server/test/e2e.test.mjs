// End-to-end test against `npm run dev` (http://localhost:8787).
// Plays both sides: a fake Mac on the relay WebSocket, and Claude as the OAuth + MCP client.
// Run: npm run dev (in one terminal), then: npm test
import assert from "node:assert/strict";
import { createHash, randomBytes } from "node:crypto";
import { test } from "node:test";
import WebSocket from "ws";

const BASE = process.env.BASE_URL ?? "http://localhost:8787";
const REDIRECT = "http://localhost:9999/callback";

const b64url = (buf) => buf.toString("base64").replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

/** A pretend iCloud Drive the fake Mac serves. */
const FILES = {
  "Documents/plan.md": { content: "# Plan\nShip v1.", modified: "2026-12-01T10:00:00Z" },
};

function fakeMac(device) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(`${BASE.replace(/^http/, "ws")}/device/connect`, {
      headers: { Authorization: `Device ${device.deviceId}.${device.deviceSecret}` },
    });
    ws.on("open", () => {
      ws.send(JSON.stringify({ type: "hello", protocol: 1, agentVersion: "test", macName: "Test Mac" }));
      setTimeout(() => resolve(ws), 300);
    });
    ws.on("error", reject);
    ws.on("message", (raw) => {
      if (String(raw) === "pong") return;
      const req = JSON.parse(String(raw));
      const reply = (result) => ws.send(JSON.stringify({ type: "res", id: req.id, ok: true, result }));
      const fail = (code, message) => ws.send(JSON.stringify({ type: "res", id: req.id, ok: false, error: { code, message } }));
      const entry = (path) => ({
        name: path.split("/").pop(), path, kind: "file", size: FILES[path].content.length,
        modified: FILES[path].modified, downloaded: true,
      });
      if (req.op === "list") {
        const entries = Object.keys(FILES).filter((p) => p.startsWith(req.args.path)).map(entry);
        return reply({ entries, total: entries.length });
      }
      if (req.op === "read") {
        const f = FILES[req.args.path];
        if (!f) return fail("not_found", `No file at ${req.args.path}`);
        return reply({ entry: entry(req.args.path), mimeType: "text/markdown", encoding: "utf8", data: f.content, truncated: false });
      }
      if (req.op === "write") {
        const f = FILES[req.args.path];
        if (f && req.args.ifModified && req.args.ifModified !== f.modified) return fail("conflict", "File changed");
        FILES[req.args.path] = { content: req.args.content, modified: "2026-12-08T12:00:00Z" };
        return reply(entry(req.args.path));
      }
      fail("bad_request", `Fake Mac does not handle ${req.op}`);
    });
  });
}

async function json(res) {
  const text = await res.text();
  try { return JSON.parse(text); } catch { return text; }
}

/** Parse an MCP response that may be JSON or a single SSE event. */
async function mcpBody(res) {
  const text = await res.text();
  if (res.headers.get("content-type")?.includes("text/event-stream")) {
    const data = text.split("\n").filter((l) => l.startsWith("data: ")).map((l) => l.slice(6)).join("");
    return JSON.parse(data);
  }
  return JSON.parse(text);
}

test("pair a Mac, link Claude, call tools, unlink", async () => {
  // 1. The Mac app registers and connects.
  const device = await json(await fetch(`${BASE}/device/register`, {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ macName: "Test Mac" }),
  }));
  assert.match(device.deviceId, /^[0-9a-f-]{36}$/);
  const mac = await fakeMac(device);
  const deviceAuth = { Authorization: `Device ${device.deviceId}.${device.deviceSecret}` };

  // A wrong device secret is refused.
  const bad = await fetch(`${BASE}/device/pair`, {
    method: "POST", headers: { Authorization: `Device ${device.deviceId}.${"A".repeat(43)}` },
  });
  assert.equal(bad.status, 401);

  // 2. The Mac app shows a pairing code.
  const { code } = await json(await fetch(`${BASE}/device/pair`, { method: "POST", headers: deviceAuth }));
  assert.match(code, /^[2-9A-HJKMNP-Z]{8}$/);

  // 3. Claude registers itself (DCR) and starts OAuth with PKCE.
  const client = await json(await fetch(`${BASE}/register`, {
    method: "POST", headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ client_name: "Test Claude", redirect_uris: [REDIRECT], token_endpoint_auth_method: "none" }),
  }));
  const verifier = b64url(randomBytes(32));
  const challenge = b64url(createHash("sha256").update(verifier).digest());
  const authUrl = new URL(`${BASE}/authorize`);
  for (const [k, v] of Object.entries({
    response_type: "code", client_id: client.client_id, redirect_uri: REDIRECT, state: "xyz",
    code_challenge: challenge, code_challenge_method: "S256", resource: `${BASE}/mcp`, scope: "files",
  })) authUrl.searchParams.set(k, v);

  const page = await fetch(authUrl);
  assert.equal(page.status, 200);
  const html = await page.text();
  assert.match(html, /Test Claude/);
  const handle = /name="handle" value="([^"]+)"/.exec(html)[1];
  const cookie = page.headers.getSetCookie().map((c) => c.split(";")[0]).join("; ");

  const submit = (typedCode) => fetch(authUrl, {
    method: "POST", redirect: "manual",
    headers: { "Content-Type": "application/x-www-form-urlencoded", Cookie: cookie },
    body: new URLSearchParams({ handle, code: typedCode, decision: "approve" }),
  });

  // 4. A wrong code re-shows the page with an error; the right one (typed loosely) links.
  const wrong = await submit("2222-2222");
  assert.equal(wrong.status, 400);
  assert.match(await wrong.text(), /4 tries left/);
  const ok = await submit(`${code.slice(0, 4).toLowerCase()}-${code.slice(4)}`);
  assert.equal(ok.status, 302);
  const back = new URL(ok.headers.get("location"));
  assert.equal(back.searchParams.get("state"), "xyz");

  // The code works once.
  const reuse = await json(await fetch(`${BASE}/device/pair`, { method: "POST", headers: deviceAuth }));
  assert.notEqual(reuse.code, code);

  // 5. Exchange the authorization code for a token.
  const token = await json(await fetch(`${BASE}/token`, {
    method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "authorization_code", code: back.searchParams.get("code"), redirect_uri: REDIRECT,
      client_id: client.client_id, code_verifier: verifier, resource: `${BASE}/mcp`,
    }),
  }));
  assert.ok(token.access_token, JSON.stringify(token));

  // 6. Talk MCP.
  let session;
  let nextId = 1;
  const rpc = async (method, params) => {
    const res = await fetch(`${BASE}/mcp`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${token.access_token}`, "Content-Type": "application/json",
        Accept: "application/json, text/event-stream",
        ...(session ? { "mcp-session-id": session, "mcp-protocol-version": "2025-06-18" } : {}),
      },
      body: JSON.stringify({ jsonrpc: "2.0", id: nextId++, method, params }),
    });
    session ??= res.headers.get("mcp-session-id");
    assert.equal(res.status, 200, `${method} → ${res.status}`);
    return mcpBody(res);
  };
  await rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "test", version: "1" } });
  await fetch(`${BASE}/mcp`, {
    method: "POST",
    headers: { Authorization: `Bearer ${token.access_token}`, "Content-Type": "application/json",
      Accept: "application/json, text/event-stream", "mcp-session-id": session, "mcp-protocol-version": "2025-06-18" },
    body: JSON.stringify({ jsonrpc: "2.0", method: "notifications/initialized" }),
  });

  const tools = (await rpc("tools/list", {})).result.tools;
  const names = tools.map((t) => t.name).sort();
  assert.deepEqual(names, ["create_folder", "get_file_info", "get_status", "list_folder", "move_item",
    "read_file", "search_files", "trash_item", "write_file"]);
  for (const t of tools) {
    assert.ok(t.annotations?.title ?? t.title, `${t.name} has a title`);
    assert.equal(typeof t.annotations.readOnlyHint, "boolean", `${t.name} readOnlyHint`);
    assert.equal(typeof t.annotations.destructiveHint, "boolean", `${t.name} destructiveHint`);
  }

  const call = async (name, args) => (await rpc("tools/call", { name, arguments: args })).result;

  const status = await call("get_status", {});
  assert.match(status.content[0].text, /"online": true/);

  const listed = await call("list_folder", { path: "Documents" });
  assert.match(listed.content[1].text, /plan\.md/);

  const read = await call("read_file", { path: "Documents/plan.md" });
  assert.match(read.content[0].text, /Ship v1/);

  const missing = await call("read_file", { path: "Documents/nope.md" });
  assert.equal(missing.isError, true);
  assert.match(missing.content[0].text, /not_found/);

  const conflict = await call("write_file", { path: "Documents/plan.md", content: "x", if_modified: "2020-01-01T00:00:00Z" });
  assert.equal(conflict.isError, true);
  assert.match(conflict.content[0].text, /conflict/);

  const written = await call("write_file", { path: "Documents/plan.md", content: "# Plan\nShip v2.", if_modified: "2026-12-01T10:00:00Z" });
  assert.notEqual(written.isError, true);

  // 7. Mac offline → a clear error.
  mac.close();
  await new Promise((r) => setTimeout(r, 500));
  const offline = await call("list_folder", { path: "" });
  assert.equal(offline.isError, true);
  assert.match(offline.content[0].text, /mac_offline/);

  // 8. Unlink revokes Claude's access.
  const unlinked = await json(await fetch(`${BASE}/device/unlink`, { method: "POST", headers: deviceAuth }));
  assert.equal(unlinked.revokedGrants, 1);
  const after = await fetch(`${BASE}/mcp`, {
    method: "POST",
    headers: { Authorization: `Bearer ${token.access_token}`, "Content-Type": "application/json", Accept: "application/json, text/event-stream" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 99, method: "tools/list" }),
  });
  assert.equal(after.status, 401);
  const gone = await fetch(`${BASE}/device/pair`, { method: "POST", headers: deviceAuth });
  assert.equal(gone.status, 401);
});
