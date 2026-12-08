import OAuthProvider, { AuthorizationError, CimdFetchError } from "@cloudflare/workers-oauth-provider";
import type { ConsentDescription } from "@cloudflare/workers-oauth-provider";
import { env as moduleEnv } from "cloudflare:workers";
import { authenticateDevice, createPairingCode, redeemPairingCode, registerDevice, unlinkDevice } from "./devices";
import type { Env, Props } from "./env";
import { ICloudMCP } from "./mcp";
import { allowed, clientIp, tooManyJson } from "./limits";
import { FAVICON_SVG, consentPage, homePage, messagePage } from "./pages";

export { ICloudMCP } from "./mcp";
export { DeviceRelay } from "./relay";

// Lower-cased: the OAuth library rejects an origin with capitals in it.
const PUBLIC_URL = (moduleEnv as unknown as Env).PUBLIC_URL.replace(/\/+$/, "").toLowerCase();
const MAX_CODE_ATTEMPTS = 5;

/** Kept server-side between showing the consent page and its form coming back. */
interface ConsentState {
  details: ConsentDescription;
  attempts: number;
}

const json = (value: unknown, status = 200) =>
  new Response(JSON.stringify(value), { status, headers: { "Content-Type": "application/json" } });

async function showConsent(request: Request, env: Env): Promise<Response> {
  const oauth = env.OAUTH_PROVIDER;
  const authRequest = await oauth.parseAuthRequest(request);
  const details = await oauth.describeConsent(authRequest); // first: a failed lookup leaves nothing behind
  const consent = await oauth.beginConsent(authRequest);
  const state: ConsentState = { details, attempts: 0 };
  await env.APP_KV.put(`consent:${consent.handle}`, JSON.stringify(state), { expirationTtl: 600 });
  consent.headers.set("Content-Type", "text/html; charset=utf-8");
  return new Response(consentPage(details, consent.handle), { headers: consent.headers });
}

async function answerConsent(request: Request, env: Env): Promise<Response> {
  const oauth = env.OAUTH_PROVIDER;
  const form = await request.formData();
  const handle = String(form.get("handle") ?? "");

  if (form.get("decision") !== "approve") {
    const denied = await oauth.denyConsent(request, handle);
    await env.APP_KV.delete(`consent:${handle}`);
    return new Response(null, { status: 302, headers: denied.headers });
  }

  const state = await env.APP_KV.get<ConsentState>(`consent:${handle}`, "json");
  if (!state) return messagePage("Link expired", "This page expired. Start linking again from Claude.");

  if (!(await allowed(env, "CODE_LIMIT", clientIp(request)))) {
    const page = consentPage(state.details, handle, "Too many attempts from your network. Wait a minute, then try again.");
    return new Response(page, { status: 429, headers: { "Content-Type": "text/html; charset=utf-8", "Retry-After": "60" } });
  }

  // Check the pairing code before approving: approving uses the page up.
  const deviceId = await redeemPairingCode(env, String(form.get("code") ?? ""));
  if (!deviceId) {
    state.attempts++;
    if (state.attempts >= MAX_CODE_ATTEMPTS) {
      await env.APP_KV.delete(`consent:${handle}`);
      const denied = await oauth.denyConsent(request, handle, { description: "Too many wrong pairing codes" });
      return new Response(null, { status: 302, headers: denied.headers });
    }
    await env.APP_KV.put(`consent:${handle}`, JSON.stringify(state), { expirationTtl: 600 });
    const left = MAX_CODE_ATTEMPTS - state.attempts;
    const page = consentPage(
      state.details,
      handle,
      `That code didn't work. Codes last 10 minutes and work once. ${left} ${left === 1 ? "try" : "tries"} left.`,
    );
    return new Response(page, { status: 400, headers: { "Content-Type": "text/html; charset=utf-8" } });
  }

  const approved = await oauth.approveConsent(request, handle);
  await env.APP_KV.delete(`consent:${handle}`);
  const props: Props = { deviceId };
  const { redirectTo } = await oauth.completeAuthorization({
    request: approved.request, // from storage, not from the form
    userId: deviceId,
    metadata: { linkedAt: new Date().toISOString() },
    scope: approved.request.scope,
    props,
  });
  approved.headers.set("Location", redirectTo);
  return new Response(null, { status: 302, headers: approved.headers });
}

/** Everything that isn't the OAuth protocol or /mcp: the consent page, the Mac app's endpoints, the home page. */
const app = {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    try {
      if (url.pathname === "/authorize") {
        if (request.method === "GET") return await showConsent(request, env);
        if (request.method === "POST") return await answerConsent(request, env);
        return new Response("Method not allowed", { status: 405 });
      }

      // ---- Endpoints for the Mac app ----
      if (url.pathname === "/device/register" && request.method === "POST") {
        if (!(await allowed(env, "REGISTER_LIMIT", clientIp(request)))) return tooManyJson();
        const body = (await request.json().catch(() => ({}))) as { macName?: unknown };
        const macName = typeof body.macName === "string" ? body.macName : "Mac";
        return json(await registerDevice(env, macName), 201);
      }
      if (url.pathname.startsWith("/device/")) {
        const deviceId = await authenticateDevice(env, request);
        if (!deviceId) return json({ error: "unknown_device" }, 401);
        if (url.pathname === "/device/pair" && request.method === "POST") {
          if (!(await allowed(env, "PAIR_LIMIT", deviceId))) return tooManyJson();
          return json(await createPairingCode(env, deviceId));
        }
        if (url.pathname === "/device/connect") {
          if (!(await allowed(env, "CONNECT_LIMIT", deviceId))) return tooManyJson();
          return env.DEVICE_RELAY.get(env.DEVICE_RELAY.idFromName(deviceId)).fetch(request);
        }
        if (url.pathname === "/device/unlink" && request.method === "POST") {
          return json({ revokedGrants: await unlinkDevice(env, deviceId) });
        }
        return json({ error: "not_found" }, 404);
      }

      if (url.pathname === "/") return homePage(PUBLIC_URL);
      if (url.pathname === "/favicon.svg" || url.pathname === "/favicon.ico") {
        return new Response(FAVICON_SVG, {
          headers: { "Content-Type": "image/svg+xml", "Cache-Control": "public, max-age=86400" },
        });
      }
      return new Response("Not found", { status: 404 });
    } catch (error) {
      if (error instanceof AuthorizationError && error.redirectTo) {
        return Response.redirect(error.redirectTo, 302);
      }
      if (error instanceof AuthorizationError) {
        return messagePage("Linking failed", `${error.description} Start linking again from Claude.`);
      }
      if (error instanceof CimdFetchError) {
        return messagePage("Linking failed", "This app could not be verified.");
      }
      throw error;
    }
  },
};

const provider = new OAuthProvider<Env>({
  apiRoute: "/mcp",
  apiHandler: ICloudMCP.serve("/mcp"),
  defaultHandler: app,
  authorizeEndpoint: "/authorize",
  tokenEndpoint: "/token",
  clientRegistrationEndpoint: "/register",
  clientIdMetadataDocumentEnabled: true,
  scopesSupported: ["files"],
  resourceMetadata: {
    resource: `${PUBLIC_URL}/mcp`,
    authorization_servers: [PUBLIC_URL],
    bearer_methods_supported: ["header"],
    resource_name: "iCloud Drive",
  },
});

/** The OAuth library answers /register (dynamic client registration) itself; limit it here first. */
export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const { pathname } = new URL(request.url);
    if (pathname === "/register" && request.method === "POST") {
      if (!(await allowed(env, "OAUTH_REGISTER_LIMIT", clientIp(request)))) return tooManyJson();
    }
    return provider.fetch(request, env, ctx);
  },
} satisfies ExportedHandler<Env>;
