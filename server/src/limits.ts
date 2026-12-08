import type { Env } from "./env";

/**
 * Rate limits, one Cloudflare rate-limit binding each (see "ratelimits" in wrangler.jsonc).
 * Counts are per Cloudflare location and approximate: they stop floods and brute force,
 * not every single extra request.
 */
export type LimitName =
  | "REGISTER_LIMIT" // new Mac registrations, per IP
  | "OAUTH_REGISTER_LIMIT" // new OAuth clients (DCR), per IP
  | "CODE_LIMIT" // pairing-code attempts on the linking page, per IP
  | "PAIR_LIMIT" // pairing codes generated, per Mac
  | "CONNECT_LIMIT" // WebSocket (re)connections, per Mac
  | "TOOL_LIMIT"; // MCP tool calls, per Mac

/** True when the request may go ahead. Fails open if the binding is missing or errors, so a limiter outage never takes the service down. */
export async function allowed(env: Env, name: LimitName, key: string): Promise<boolean> {
  const binding = env[name];
  if (!binding) return true;
  try {
    return (await binding.limit({ key })).success;
  } catch {
    return true;
  }
}

/** The caller's IP, for endpoints that have no other identity. */
export function clientIp(request: Request): string {
  return request.headers.get("CF-Connecting-IP") ?? "unknown";
}

export function tooManyJson(): Response {
  return new Response(JSON.stringify({ error: "rate_limited", retryAfter: 60 }), {
    status: 429,
    headers: { "Content-Type": "application/json", "Retry-After": "60" },
  });
}
