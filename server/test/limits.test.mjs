// Rate limits, against `npm run dev`. Each run uses a random fake IP so it doesn't eat
// the e2e test's allowance (locally, CF-Connecting-IP is whatever the request sends).
import assert from "node:assert/strict";
import { test } from "node:test";

const BASE = process.env.BASE_URL ?? "http://localhost:8787";
const ip = `203.0.113.${Math.floor(Math.random() * 250) + 1}-${Date.now()}`;

const register = () =>
  fetch(`${BASE}/device/register`, {
    method: "POST",
    headers: { "Content-Type": "application/json", "CF-Connecting-IP": ip },
    body: JSON.stringify({ macName: "Limit test" }),
  });

test("registration and pairing codes are rate limited", async () => {
  const statuses = [];
  let device;
  for (let i = 0; i < 8; i++) {
    const res = await register();
    statuses.push(res.status);
    if (res.status === 201 && !device) device = await res.json();
    if (res.status === 429) {
      assert.equal(res.headers.get("retry-after"), "60");
      break;
    }
  }
  assert.ok(statuses.includes(429), `expected a 429, got ${statuses}`);
  assert.ok(statuses.filter((s) => s === 201).length <= 6, `too many registrations allowed: ${statuses}`);

  const auth = { Authorization: `Device ${device.deviceId}.${device.deviceSecret}` };
  const pairs = [];
  for (let i = 0; i < 8; i++) {
    const res = await fetch(`${BASE}/device/pair`, { method: "POST", headers: auth });
    pairs.push(res.status);
    if (res.status === 429) break;
  }
  assert.ok(pairs.includes(429), `expected a 429 for pairing codes, got ${pairs}`);
});
