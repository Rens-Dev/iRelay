import { DurableObject } from "cloudflare:workers";
import type { Env } from "./env";
import type { ErrorCode, MacMessage, Op, RequestMessage } from "./protocol";
import { PROTOCOL_VERSION } from "./protocol";

/** What the Mac told us when it connected; kept on the socket so it survives hibernation. */
interface Hello {
  agentVersion: string;
  macName: string;
  protocol: number;
  connectedAt: string;
}

export type CallResult =
  | { ok: true; result: unknown }
  | { ok: false; error: { code: ErrorCode | "mac_offline" | "timeout" | "revoked"; message: string } };

interface Pending {
  resolve: (value: CallResult) => void;
  timer: ReturnType<typeof setTimeout>;
}

/**
 * One instance per linked Mac (named by device ID). The Mac keeps a WebSocket open to it;
 * MCP tool calls reach it over RPC (`call`) and are forwarded down that socket.
 */
export class DeviceRelay extends DurableObject<Env> {
  private pending = new Map<string, Pending>();

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    // Keepalive pings from the Mac are answered without waking the object.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  /** WebSocket upgrade from the Mac. The Worker has already checked the device's secret. */
  async fetch(request: Request): Promise<Response> {
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return new Response("Expected a WebSocket upgrade", { status: 426 });
    }
    if (await this.ctx.storage.get<boolean>("revoked")) {
      return new Response("This Mac was unlinked", { status: 403 });
    }
    // One live connection per Mac: a new one replaces the old.
    for (const old of this.ctx.getWebSockets()) {
      old.close(4000, "Replaced by a newer connection");
    }
    const pair = new WebSocketPair();
    this.ctx.acceptWebSocket(pair[1]);
    return new Response(null, { status: 101, webSocket: pair[0] });
  }

  async webSocketMessage(ws: WebSocket, raw: string | ArrayBuffer): Promise<void> {
    let message: MacMessage;
    try {
      message = JSON.parse(typeof raw === "string" ? raw : new TextDecoder().decode(raw));
    } catch {
      return; // Ignore anything that isn't JSON.
    }
    if (message.type === "hello") {
      if (message.protocol !== PROTOCOL_VERSION) {
        ws.close(4001, `Update the Mac app: server speaks protocol ${PROTOCOL_VERSION}`);
        return;
      }
      const hello: Hello = {
        agentVersion: String(message.agentVersion).slice(0, 32),
        macName: String(message.macName).slice(0, 64),
        protocol: message.protocol,
        connectedAt: new Date().toISOString(),
      };
      ws.serializeAttachment(hello);
      return;
    }
    if (message.type === "res") {
      const waiting = this.pending.get(message.id);
      if (!waiting) return; // Too late: the call already timed out.
      clearTimeout(waiting.timer);
      this.pending.delete(message.id);
      waiting.resolve(message.ok ? { ok: true, result: message.result } : { ok: false, error: message.error });
    }
  }

  async webSocketClose(): Promise<void> {
    this.failAll("The Mac disconnected before answering.");
  }

  async webSocketError(): Promise<void> {
    this.failAll("The connection to the Mac failed.");
  }

  /** Forward one operation to the Mac and wait for its answer. Called by the MCP agent over RPC. */
  async call(request: Op, timeoutMs = 30_000): Promise<CallResult> {
    if (await this.ctx.storage.get<boolean>("revoked")) {
      return { ok: false, error: { code: "revoked", message: "This Mac was unlinked. Link it again from the Mac app." } };
    }
    const socket = this.liveSocket();
    if (!socket) {
      return {
        ok: false,
        error: {
          code: "mac_offline",
          message: "The Mac is not connected. It needs to be on, online, and running the iRelay app.",
        },
      };
    }
    const id = crypto.randomUUID();
    const outgoing: RequestMessage = { type: "req", id, op: request.op, args: request.args };
    return new Promise<CallResult>((resolve) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        resolve({ ok: false, error: { code: "timeout", message: `The Mac did not answer within ${timeoutMs / 1000} s.` } });
      }, timeoutMs);
      this.pending.set(id, { resolve, timer });
      try {
        socket.send(JSON.stringify(outgoing));
      } catch {
        clearTimeout(timer);
        this.pending.delete(id);
        resolve({ ok: false, error: { code: "mac_offline", message: "Could not reach the Mac." } });
      }
    });
  }

  /** Whether the Mac is connected, and what it reported. */
  async status(): Promise<{ online: boolean; macName?: string; agentVersion?: string; connectedAt?: string }> {
    const socket = this.liveSocket();
    if (!socket) return { online: false };
    const hello = socket.deserializeAttachment() as Hello | null;
    return { online: true, macName: hello?.macName, agentVersion: hello?.agentVersion, connectedAt: hello?.connectedAt };
  }

  /** Unlink: refuse all future calls and drop the connection. */
  async revoke(): Promise<void> {
    await this.ctx.storage.put("revoked", true);
    for (const socket of this.ctx.getWebSockets()) socket.close(4003, "Unlinked");
    this.failAll("The Mac was unlinked.");
  }

  /** A socket counts as live only after the Mac said hello with a matching protocol. */
  private liveSocket(): WebSocket | undefined {
    return this.ctx.getWebSockets().find((ws) => ws.readyState === WebSocket.OPEN && ws.deserializeAttachment());
  }

  private failAll(message: string): void {
    for (const [id, waiting] of this.pending) {
      clearTimeout(waiting.timer);
      waiting.resolve({ ok: false, error: { code: "mac_offline", message } });
      this.pending.delete(id);
    }
  }
}
