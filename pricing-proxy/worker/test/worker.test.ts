import assert from "node:assert/strict";
import { after, before, test } from "node:test";
import { StubResponse, bundle, start, token } from "./runtime.ts";
import type { Runtime, UpstreamCall } from "./runtime.ts";

// The production Worker end to end. Each test gets its own object and storage.

let built: ReturnType<typeof bundle>;
before(() => { built = bundle(); });
after(() => built.remove());

function scenario(name: string, bindings: Record<string, string>, body: (r: Runtime) => Promise<void>): void {
  test(name, async () => {
    const runtime = await start(built.script, bindings);
    try {
      await body(runtime);
      assert.deepEqual(runtime.strayHosts, [], "contacted an unexpected host");
    } finally {
      await runtime.stop();
    }
  });
}

const SETS = "/v1/justtcg/v1/sets";
const CARDS = "/v1/justtcg/v1/cards";
const cards = (call: UpstreamCall) =>
  StubResponse.json({ data: call.body.map((item: any) => ({ uuid: `c-${item.tcgplayerId}`, tcgplayerId: item.tcgplayerId, variants: [] })) });
const batch = (from: number, count: number) => JSON.stringify(Array.from({ length: count }, (_, i) => ({ tcgplayerId: String(from + i) })));

scenario("only a genuine, current token for this app is accepted", {}, async (r) => {
  const now = Math.floor(Date.now() / 1000);
  const unsigned = `${Buffer.from('{"alg":"none","typ":"JWT"}').toString("base64url")}.${(await token()).split(".")[1]}.`;
  const rejected: Record<string, string | null> = {
    missing: null,
    garbage: "not-a-token",
    unsigned,
    forged: await token({ forged: true }),
    expired: await token({ expires: now - 60 }),
    "no expiry": await token({ expires: null }),
    "other project issuer": await token({ issuer: "https://firebaseappcheck.googleapis.com/999" }),
    "other audience": await token({ audience: ["projects/999"] }),
    "other app": await token({ subject: "1:123456789:ios:ffffffffffffffff" }),
    "wrong type": await token({ type: "at+jwt" }),
  };
  for (const [name, value] of Object.entries(rejected)) assert.equal((await r.get(SETS, { token: value })).status, 401, name);
  assert.equal(r.calls.length, 0);
  assert.equal((await r.get(SETS)).status, 200);
  assert.equal(r.keyDownloads, 1, "Google's keys are cached");
});

scenario("a Google key outage is a retryable 503, not a rejected token", {}, async (r) => {
  r.keysDown = true;
  const response = await r.get(SETS);
  assert.equal(response.status, 503);
  assert.equal(response.headers.get("retry-after"), "60");
  assert.equal(r.calls.length, 0);
});

scenario("an unset app ID refuses everything", { APP_CHECK_APP_ID: "" }, async (r) => {
  assert.equal((await r.get(SETS)).status, 503);
  assert.equal(r.calls.length, 0);
});

scenario("the local-development bypass works only on localhost", { ALLOW_UNATTESTED_LOCAL: "true" }, async (r) => {
  assert.equal((await r.get(SETS, { token: null })).status, 401);
  assert.equal((await r.get(SETS, { token: null, host: "localhost" })).status, 200);
  assert.equal((await r.get(SETS, { token: "bad", host: "localhost" })).status, 401);
});

scenario("nothing is served until the paid plan is switched on", { JUSTTCG_SUBSCRIPTION_ACTIVE: "false" }, async (r) => {
  const response = await r.get(SETS);
  assert.equal(response.status, 503);
  assert.equal(response.headers.get("x-scanstash-unavailable"), "subscription");
  assert.equal(r.calls.length, 0);
});

scenario("malformed requests never reach JustTCG", {}, async (r) => {
  assert.equal((await r.get(SETS, { headers: { "X-ScanStash-Install": "short" } })).status, 400);
  assert.equal((await r.get("/v2/other")).status, 404);
  assert.equal((await r.get("/v1/justtcg/v1/games")).status, 404);
  assert.equal((await r.get(CARDS, { method: "POST", body: "{not json" })).status, 400);
  assert.equal((await r.get(CARDS, { method: "POST", body: batch(1, 101) })).status, 413);
  assert.equal((await r.get(CARDS, { method: "POST", body: "x".repeat(70_000) })).status, 413);
  assert.equal((await r.get(CARDS, { method: "DELETE" })).status, 405);
  assert.equal(r.calls.length, 0);
});

scenario("answers are cached, stripped of account usage, and survive a restart", {}, async (r) => {
  const first = await r.get(`${SETS}?game=magic`);
  assert.equal(first.headers.get("x-scanstash-cache"), "miss");
  assert.deepEqual(first.body, { data: [{ id: "set" }] });
  assert.equal(r.calls[0]!.key, "stub-key");
  assert.equal(r.calls[0]!.url.search, "?game=magic");
  assert.equal((await r.get(`${SETS}?game=magic`)).headers.get("x-scanstash-cache"), "hit");
  await r.restart();
  const later = await r.get(`${SETS}?game=magic`);
  assert.equal(later.headers.get("x-scanstash-cache"), "hit");
  assert.equal(later.headers.get("x-scanstash-data-as-of"), first.headers.get("x-scanstash-data-as-of"));
  assert.equal(r.calls.length, 1);
});

scenario("a batch fetches only what is not already cached", {}, async (r) => {
  r.respond = cards;
  assert.equal((await r.get(CARDS, { method: "POST", body: batch(1, 60) })).body.data.length, 60);
  const second = await r.get(CARDS, { method: "POST", body: batch(1, 100) });
  assert.equal(second.body.data.length, 100);
  assert.deepEqual(r.calls.map((call) => call.body.length), [60, 40]);
});

scenario("50 simultaneous requests for one uncached key make one JustTCG call", {}, async (r) => {
  r.respond = async () => {
    await new Promise((resolve) => setTimeout(resolve, 400));
    return StubResponse.json({ data: [{ id: "set" }] });
  };
  const responses = await Promise.all(Array.from({ length: 50 }, (_, i) =>
    r.get(SETS, { headers: { "X-ScanStash-Install": `install-${String(i).padStart(16, "0")}` } })));
  assert.deepEqual([...new Set(responses.map((response) => response.status))], [200]);
  assert.equal(r.calls.length, 1);
});

scenario("the global quota is shared by all installs and survives a restart", { JUSTTCG_TIER: "free" }, async (r) => {
  // Start clear of a minute boundary so the 8-per-minute window cannot roll over mid-test.
  const second = new Date().getUTCSeconds();
  if (second > 45) await new Promise((resolve) => setTimeout(resolve, (61 - second) * 1000));
  const ask = (i: number) => r.get(`${SETS}?game=g${i}`, { headers: { "X-ScanStash-Install": `install-${String(i).padStart(16, "0")}` } });
  for (let i = 0; i < 8; i++) assert.equal((await ask(i)).status, 200);
  assert.equal((await ask(8)).status, 429);
  await r.restart({ JUSTTCG_TIER: "free" });
  const denied = await ask(9);
  assert.equal(denied.status, 429);
  assert.equal(denied.headers.get("x-scanstash-unavailable"), "quota");
  assert.ok(Number(denied.headers.get("retry-after")) <= 60);
  assert.equal(r.calls.length, 8);
});

scenario("the key is never sent on through a redirect", {}, async (r) => {
  r.respond = () => new StubResponse(null, { status: 302, headers: { Location: "https://elsewhere.example/v1/sets" } });
  const response = await r.get(SETS);
  assert.equal(response.status, 503);
  assert.equal(response.headers.get("x-scanstash-unavailable"), "provider");
  assert.equal(r.calls.length, 1);
});

scenario("a provider 429 opens the circuit for everyone, across restarts", {}, async (r) => {
  r.respond = () => new StubResponse("{}", { status: 429, headers: { "Retry-After": "120" } });
  assert.equal((await r.get(SETS)).status, 429);
  await r.restart();
  const blocked = await r.get(`${SETS}?game=other`);
  assert.equal(blocked.headers.get("x-scanstash-unavailable"), "circuit");
  assert.equal(r.calls.length, 1);
});

scenario("daily cleanup is scheduled by the first request, purges, and reschedules itself", {}, async (r) => {
  const { scheduled, rescheduled, left } = await r.alarm();
  const tomorrow = Date.now() + 86_400_000;
  assert.ok(Math.abs(scheduled! - tomorrow) < 60_000);
  assert.ok(Math.abs(rescheduled! - tomorrow) < 60_000);
  assert.equal(left, 0);
});
