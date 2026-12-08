import type { OAuthHelpers } from "@cloudflare/workers-oauth-provider";
import type { DeviceRelay } from "./relay";

export interface Env {
  /** Storage the OAuth library owns (clients, grants, tokens). */
  OAUTH_KV: KVNamespace;
  /** Our own storage: devices, pairing codes, consent pages. */
  APP_KV: KVNamespace;
  /** One MCP session per Claude conversation (McpAgent). */
  MCP_OBJECT: DurableObjectNamespace;
  /** One relay per linked Mac; holds the Mac's WebSocket. */
  DEVICE_RELAY: DurableObjectNamespace<DeviceRelay>;
  /** Injected by OAuthProvider into the default handler. */
  OAUTH_PROVIDER: OAuthHelpers;
  /** Rate limits (src/limits.ts). Optional so a missing binding fails open. */
  REGISTER_LIMIT?: RateLimit;
  OAUTH_REGISTER_LIMIT?: RateLimit;
  CODE_LIMIT?: RateLimit;
  PAIR_LIMIT?: RateLimit;
  CONNECT_LIMIT?: RateLimit;
  TOOL_LIMIT?: RateLimit;
  /** Public origin of this Worker, e.g. https://irelay.example.workers.dev (no trailing slash). */
  PUBLIC_URL: string;
}

/** What every MCP request carries after a successful OAuth check. */
export type Props = {
  deviceId: string;
};
