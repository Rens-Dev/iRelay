import type { Env } from "./env";

/** Pairing codes avoid look-alike characters (0/O, 1/I/L). 32^8 ≈ 10^12 combinations. */
const CODE_ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ";
const CODE_TTL_SECONDS = 600;

interface DeviceRecord {
  secretHash: string;
  macName: string;
  createdAt: string;
}

interface PairingRecord {
  deviceId: string;
}

function base64url(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function sha256(text: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return base64url(new Uint8Array(digest));
}

/** Constant-time comparison of two equal-length strings. */
function sameString(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

export function randomCode(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(8));
  // 256 is a multiple of 32, so `% 32` is unbiased; index 31 is out of the 31-char alphabet → re-roll.
  let code = "";
  for (const b of bytes) {
    let i = b % 32;
    while (i >= CODE_ALPHABET.length) i = crypto.getRandomValues(new Uint8Array(1))[0] % 32;
    code += CODE_ALPHABET[i];
  }
  return code;
}

/** Normalise what a person typed: drop spaces and dashes, upper-case. */
export function normaliseCode(input: string): string {
  return input.toUpperCase().replace(/[\s-]/g, "");
}

export async function registerDevice(env: Env, macName: string): Promise<{ deviceId: string; deviceSecret: string }> {
  const deviceId = crypto.randomUUID();
  const deviceSecret = base64url(crypto.getRandomValues(new Uint8Array(32)));
  const record: DeviceRecord = {
    secretHash: await sha256(deviceSecret),
    macName: macName.slice(0, 64),
    createdAt: new Date().toISOString(),
  };
  await env.APP_KV.put(`device:${deviceId}`, JSON.stringify(record));
  return { deviceId, deviceSecret };
}

/** Check `Authorization: Device <id>.<secret>`. Returns the device ID, or null. */
export async function authenticateDevice(env: Env, request: Request): Promise<string | null> {
  const header = request.headers.get("Authorization") ?? "";
  const match = /^Device ([0-9a-f-]{36})\.([A-Za-z0-9_-]{43})$/.exec(header);
  if (!match) return null;
  const [, deviceId, secret] = match;
  const record = await env.APP_KV.get<DeviceRecord>(`device:${deviceId}`, "json");
  if (!record) return null;
  return sameString(record.secretHash, await sha256(secret)) ? deviceId : null;
}

export async function createPairingCode(env: Env, deviceId: string): Promise<{ code: string; expiresIn: number }> {
  const code = randomCode();
  const record: PairingRecord = { deviceId };
  await env.APP_KV.put(`pair:${code}`, JSON.stringify(record), { expirationTtl: CODE_TTL_SECONDS });
  return { code, expiresIn: CODE_TTL_SECONDS };
}

/** Use a pairing code once. Returns the device it belongs to, or null. */
export async function redeemPairingCode(env: Env, typed: string): Promise<string | null> {
  const code = normaliseCode(typed);
  if (!/^[2-9A-HJKMNP-Z]{8}$/.test(code)) return null;
  const record = await env.APP_KV.get<PairingRecord>(`pair:${code}`, "json");
  if (!record) return null;
  await env.APP_KV.delete(`pair:${code}`);
  const device = await env.APP_KV.get(`device:${record.deviceId}`);
  return device ? record.deviceId : null;
}

/** Unlink a Mac: revoke every Claude grant tied to it, stop its relay, forget the device. */
export async function unlinkDevice(env: Env, deviceId: string): Promise<number> {
  let revoked = 0;
  let cursor: string | undefined;
  do {
    const page = await env.OAUTH_PROVIDER.listUserGrants(deviceId, { cursor });
    for (const grant of page.items) {
      await env.OAUTH_PROVIDER.revokeGrant(grant.id, deviceId);
      revoked++;
    }
    cursor = page.cursor;
  } while (cursor);
  await env.DEVICE_RELAY.get(env.DEVICE_RELAY.idFromName(deviceId)).revoke();
  await env.APP_KV.delete(`device:${deviceId}`);
  return revoked;
}
