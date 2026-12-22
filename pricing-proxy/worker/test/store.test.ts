import assert from "node:assert/strict";
import { after, before, test } from "node:test";
import { MemoryStore } from "../../src/memoryStore.ts";
import { bundle, start } from "./runtime.ts";
import type { Runtime } from "./runtime.ts";

const NOW = Date.now();
const DAY = 86_400_000;
let built: ReturnType<typeof bundle>;
let runtime: Runtime;
before(async () => {
  built = bundle();
  runtime = await start(built.script);
});
after(async () => {
  await runtime.stop();
  built.remove();
});

const entry = (text: string, expiresAt = NOW + 1000) => ({ kind: "item", cards: [{ text }], fetchedAt: NOW, expiresAt, negative: false });
const entries = (from: number, count: number, text = "x", expiresAt?: number) =>
  Array.from({ length: count }, (_, i) => [`k${String(from + i).padStart(6, "0")}`, entry(text, expiresAt)]);

test("behaves exactly like the store the 35 core tests use", async () => {
  // Deterministic pseudo-random operations over a few colliding keys.
  let seed = 7;
  const pick = (n: number) => (seed = (seed * 48271) % 2147483647) % n;
  const ops: unknown[][] = [];
  for (let i = 0; i < 1500; i++) {
    const now = NOW + i * 700;
    const key = `k${pick(4)}`;
    const owner = `o${pick(3)}`;
    const quota = { lane: pick(2) ? "background" : "interactive", now, limits: { perMinute: 9, perDay: 120, perMonth: 400 }, backgroundShare: 0.6 };
    ops.push([
      ["getEntries", [key, "k9"]],
      ["putEntries", [[key, entry(`v${i}`)]], DAY],
      ["acquireLease", key, owner, now, 5_000],
      ["releaseLease", key, owner],
      ["reserveQuota", quota],
      ["admitInstall", `i${pick(3)}`, now, 6, 60],
      ["recordUpstreamFailure"],
      ["recordUpstreamSuccess"],
      ["openCircuit", now + pick(9000)],
      ["getControl"],
    ][pick(10)]!);
  }
  const memory = new MemoryStore();
  const expected: unknown[] = [];
  for (const [method, ...args] of structuredClone(ops) as [string, ...any[]][]) {
    if (method === "putEntries") args[0] = new Map(args[0]);
    const value = await (memory as any)[method](...args);
    expected.push(value instanceof Map ? [...value].sort() : (value ?? null));
  }
  const { results } = await runtime.store("parity", { ops });
  assert.equal(results.length, 1500);
  assert.deepEqual(results, JSON.parse(JSON.stringify(expected)));
});

test("billed rows stay at one per cached item, one refresh, and none for a hit", async () => {
  const quota = { lane: "interactive", now: NOW, limits: { perMinute: 9, perDay: 99, perMonth: 99 }, backgroundShare: 1 };
  const cost = async (...ops: unknown[][]) => (await runtime.store("rows", { ops })).rowsWritten;
  assert.equal(await cost(["putEntries", entries(0, 100), DAY]), 101);
  assert.equal(await cost(["putEntries", entries(0, 100, "y"), DAY]), 101);
  assert.equal(await cost(["reserveQuota", quota]), 3);
  assert.equal(await cost(["getEntries", ["k000001"]], ["getControl"], ["admitInstall", "i", NOW, 9, 9], ["recordUpstreamSuccess"], ["count", "hit"]), 0);
  assert.equal(await cost(["count", "hit"], ["count", "miss"], ["count", "hit"], ["flushCounters", NOW]), 1);
});

test("a full cache stops storing but keeps answering; refreshes do not double-count size", async () => {
  const size = Buffer.byteLength(JSON.stringify(entry("x")));
  const limits = { cacheRowsPerDay: 25, cacheBytes: size * 10 };
  const { results } = await runtime.store("full", { limits, ops: [
    ["putEntries", entries(0, 10), DAY],
    ["putEntries", entries(0, 10), DAY],
    ["putEntries", entries(10, 1), DAY],
    ["getEntries", ["k000009", "k000010"]],
    ["putEntries", entries(0, 6), DAY],
    ["flushCounters", NOW],
    ["table", "state"],
    ["table", "counters"],
  ] });
  assert.equal(results[3].length, 1);
  const usage = JSON.parse(results[6].find((row: any) => row.name === "cache").value);
  assert.equal(usage.bytes, size * 10);
  assert.equal(usage.rows, 20);
  assert.deepEqual(JSON.parse(results[7][0].counts), { cache_full: 2 });
});

test("when writes stop, cached prices still serve but no uncounted JustTCG call is allowed", async () => {
  const quota = { lane: "interactive", now: NOW, limits: { perMinute: 9, perDay: 99, perMonth: 99 }, backgroundShare: 1 };
  const { results } = await runtime.store("stopped", { ops: [
    ["putEntries", entries(0, 1), DAY],
    ["failWrites", true],
    ["putEntries", entries(1, 1), DAY],
    ["getEntries", ["k000000", "k000001"]],
    ["reserveQuota", quota],
  ] });
  assert.equal(results[1], null);
  assert.equal(results[2].length, 1);
  assert.match(results[3].threw, /simulated/);
});

test("cleanup drops expired entries first, then the oldest, within its row limit", async () => {
  const size = Buffer.byteLength(JSON.stringify(entry("x")));
  const expired = await runtime.store("expired", { limits: { purgeRowsPerDay: 150 }, ops: [
    ["putEntries", entries(0, 200, "x", NOW - 2 * DAY), DAY],
    ["putEntries", entries(500, 5, "x", NOW), DAY],
    ["purge", NOW], ["purge", NOW], ["purge", NOW],
    ["table", "cache"],
  ] });
  assert.deepEqual(expired.results.slice(2, 5), [150, 50, 0]);
  assert.equal(expired.results[5].length, 5);

  const crowded = await runtime.store("crowded", { limits: { cacheBytes: size * 100 }, ops: [
    ...Array.from({ length: 90 }, (_, i) => ["putEntries", entries(i, 1, "x", NOW + i), DAY]),
    ["purge", NOW],
    ["getEntries", ["k000000", "k000089"]],
  ] });
  assert.equal(crowded.results[90], 30);
  assert.deepEqual(crowded.results[91].map(([key]: [string]) => key), ["k000089"]);
});

test("no install identifier is ever written to storage", async () => {
  await runtime.get("/v1/justtcg/v1/sets", { headers: { "X-ScanStash-Install": "install-SENTINEL-12345" } });
  const { results } = await runtime.store("private", { ops: [
    ["admitInstall", "install-SENTINEL-12345", NOW, 9, 9],
    ["flushCounters", NOW],
    ...["cache", "quota", "counters", "state"].map((name) => ["table", name]),
  ] });
  assert.ok(!JSON.stringify(results).includes("SENTINEL"));
});
