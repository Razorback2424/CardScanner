import { quotaVerdict, windowIDs } from "../src/store.ts";
import type { CacheEntry, Control, QuotaDecision, QuotaRequest, Store } from "../src/store.ts";

// Coordination state for the single PricingCoordinator Durable Object.
//
// One object serves every request, so a synchronous SQLite call is already
// atomic across users: no other request runs until it returns. Two kinds of
// state stay in memory on purpose:
// - Leases protect a fetch that is in flight inside this same object. If the
//   object restarts, the fetch is gone too.
// - Per-install counts. Cloudflare keeps 30 days of point-in-time recovery, so
//   a stored install hash could not be deleted on schedule. A restart forgives
//   an install's count; the global quota below is durable and still holds.
//
// Workers Free allows 100,000 rows written per day, and going over stops ALL
// writes, including the quota counters. The limits below keep the cache inside
// a fixed share. WITHOUT ROWID keeps each upsert to one billed row.

const DAY = 86_400_000;
/** SQLite in Durable Objects accepts at most 100 bound parameters. */
const CHUNK = 100;

export interface StoreLimits {
  readonly cacheRowsPerDay: number;
  readonly purgeRowsPerDay: number;
  /** Free objects stop accepting writes at 1 GB. */
  readonly cacheBytes: number;
  readonly counterFlushMs: number;
}

export const FREE_PLAN_LIMITS: StoreLimits = {
  cacheRowsPerDay: 50_000,
  purgeRowsPerDay: 30_000,
  cacheBytes: 600_000_000,
  counterFlushMs: 15_000,
};

interface Usage {
  bytes: number;
  day: string;
  rows: number;
}

interface Circuit {
  blockedUntil: number;
  failures: number;
}

const encoder = new TextEncoder();

function chunks<T>(items: readonly T[]): T[][] {
  const out: T[][] = [];
  for (let i = 0; i < items.length; i += CHUNK) out.push(items.slice(i, i + CHUNK));
  return out;
}

export class SqliteStore implements Store {
  private readonly storage: DurableObjectStorage;
  private readonly sql: SqlStorage;
  private readonly subscriptionActive: boolean;
  private readonly limits: StoreLimits;
  private readonly leases = new Map<string, { owner: string; expiresAt: number }>();
  private installs = new Map<string, { day: number; minute: number; minuteID: string }>();
  private installDay = "";
  private pending = new Map<string, number>();
  private flushScheduled = false;

  constructor(storage: DurableObjectStorage, subscriptionActive: boolean, limits: StoreLimits = FREE_PLAN_LIMITS) {
    this.storage = storage;
    this.sql = storage.sql;
    this.subscriptionActive = subscriptionActive;
    this.limits = limits;
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS cache (key TEXT PRIMARY KEY, purge_at INTEGER NOT NULL, size INTEGER NOT NULL, entry TEXT NOT NULL) WITHOUT ROWID;
      CREATE TABLE IF NOT EXISTS quota (id TEXT PRIMARY KEY, total INTEGER NOT NULL, background INTEGER NOT NULL, purge_at INTEGER NOT NULL) WITHOUT ROWID;
      CREATE TABLE IF NOT EXISTS counters (day TEXT PRIMARY KEY, counts TEXT NOT NULL) WITHOUT ROWID;
      CREATE TABLE IF NOT EXISTS state (name TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
    `);
  }

  private read<T>(name: string, fallback: T): T {
    const row = this.sql.exec<{ value: string }>("SELECT value FROM state WHERE name = ?", name).toArray()[0];
    return row ? (JSON.parse(row.value) as T) : fallback;
  }

  private write(name: string, value: unknown): void {
    this.sql.exec("INSERT INTO state (name, value) VALUES (?, ?) ON CONFLICT (name) DO UPDATE SET value = excluded.value", name, JSON.stringify(value));
  }

  async getEntries(keys: readonly string[]): Promise<Map<string, CacheEntry>> {
    const found = new Map<string, CacheEntry>();
    for (const chunk of chunks(keys)) {
      const marks = chunk.map(() => "?").join(",");
      for (const row of this.sql.exec<{ key: string; entry: string }>(`SELECT key, entry FROM cache WHERE key IN (${marks})`, ...chunk)) {
        found.set(row.key, JSON.parse(row.entry) as CacheEntry);
      }
    }
    return found;
  }

  /** Caching is best effort: a full cache or a failed write never fails the lookup. */
  async putEntries(entries: ReadonlyMap<string, CacheEntry>, purgeAfterMs: number): Promise<void> {
    const rows = [...entries].map(([key, entry]) => {
      const text = JSON.stringify(entry);
      return { key, text, size: encoder.encode(text).byteLength, purgeAt: entry.expiresAt + purgeAfterMs };
    });
    if (rows.length === 0) return;
    try {
      const stored = this.storage.transactionSync(() => {
        const today = windowIDs(Date.now()).day;
        const usage = this.read<Usage>("cache", { bytes: 0, day: today, rows: 0 });
        const rowsToday = usage.day === today ? usage.rows : 0;
        let delta = rows.reduce((sum, row) => sum + row.size, 0);
        for (const chunk of chunks(rows)) {
          const marks = chunk.map(() => "?").join(",");
          const old = this.sql.exec<{ size: number }>(`SELECT size FROM cache WHERE key IN (${marks})`, ...chunk.map((row) => row.key));
          for (const { size } of old) delta -= size;
        }
        if (rowsToday + rows.length > this.limits.cacheRowsPerDay || usage.bytes + delta > this.limits.cacheBytes) return false;
        for (const row of rows) {
          this.sql.exec(
            `INSERT INTO cache (key, purge_at, size, entry) VALUES (?, ?, ?, ?)
             ON CONFLICT (key) DO UPDATE SET purge_at = excluded.purge_at, size = excluded.size, entry = excluded.entry`,
            row.key, row.purgeAt, row.size, row.text,
          );
        }
        this.write("cache", { bytes: usage.bytes + delta, day: today, rows: rowsToday + rows.length } satisfies Usage);
        return true;
      });
      if (!stored) await this.count("cache_full");
    } catch {
      await this.count("cache_write_failed");
    }
  }

  async acquireLease(key: string, owner: string, now: number, leaseMs: number): Promise<boolean> {
    const current = this.leases.get(key);
    if (current && current.owner !== owner && current.expiresAt > now) return false;
    this.leases.set(key, { owner, expiresAt: now + leaseMs });
    return true;
  }

  async releaseLease(key: string, owner: string): Promise<void> {
    if (this.leases.get(key)?.owner === owner) this.leases.delete(key);
  }

  /** Throws if the reservation cannot be stored, so an uncounted call never goes upstream. */
  async reserveQuota(request: QuotaRequest): Promise<QuotaDecision> {
    const ids = windowIDs(request.now);
    const windows = { minute: `m_${ids.minute}`, day: `d_${ids.day}`, month: `mo_${ids.month}` };
    return this.storage.transactionSync(() => {
      const used = { minute: { total: 0, background: 0 }, day: { total: 0, background: 0 }, month: { total: 0, background: 0 } };
      for (const name of ["minute", "day", "month"] as const) {
        const row = this.sql.exec<{ total: number; background: number }>("SELECT total, background FROM quota WHERE id = ?", windows[name]).toArray()[0];
        if (row) used[name] = row;
      }
      const verdict = quotaVerdict(used, request);
      if (verdict.granted) {
        const background = request.lane === "background" ? 1 : 0;
        for (const id of Object.values(windows)) {
          this.sql.exec(
            `INSERT INTO quota (id, total, background, purge_at) VALUES (?, 1, ?, ?)
             ON CONFLICT (id) DO UPDATE SET total = total + 1, background = background + excluded.background`,
            id, background, request.now + 62 * DAY,
          );
        }
      }
      return verdict;
    });
  }

  async admitInstall(installHash: string, now: number, perMinute: number, perDay: number): Promise<boolean> {
    const ids = windowIDs(now);
    if (this.installDay !== ids.day) {
      this.installs = new Map();
      this.installDay = ids.day;
    }
    const current = this.installs.get(installHash);
    const day = current?.day ?? 0;
    const minute = current?.minuteID === ids.minute ? current.minute : 0;
    if (day >= perDay || minute >= perMinute) return false;
    this.installs.set(installHash, { day: day + 1, minute: minute + 1, minuteID: ids.minute });
    return true;
  }

  private circuit(): Circuit {
    return this.read<Circuit>("circuit", { blockedUntil: 0, failures: 0 });
  }

  async getControl(): Promise<Control> {
    return { subscriptionActive: this.subscriptionActive, blockedUntil: this.circuit().blockedUntil };
  }

  async openCircuit(until: number): Promise<void> {
    const circuit = this.circuit();
    if (until > circuit.blockedUntil) this.write("circuit", { ...circuit, blockedUntil: until });
  }

  async recordUpstreamFailure(): Promise<number> {
    const circuit = this.circuit();
    const failures = circuit.failures + 1;
    this.write("circuit", { ...circuit, failures });
    return failures;
  }

  async recordUpstreamSuccess(): Promise<void> {
    const circuit = this.circuit();
    if (circuit.failures !== 0) this.write("circuit", { ...circuit, failures: 0 });
  }

  /** Buffered, then stored as one row per day. The object outlives the short timer. */
  async count(counter: string, by = 1): Promise<void> {
    this.pending.set(counter, (this.pending.get(counter) ?? 0) + by);
    if (this.flushScheduled) return;
    this.flushScheduled = true;
    setTimeout(() => {
      this.flushScheduled = false;
      try {
        this.flushCounters(Date.now());
      } catch {
        // Metrics only; they stay buffered for the next flush.
      }
    }, this.limits.counterFlushMs);
  }

  flushCounters(now: number): void {
    if (this.pending.size === 0) return;
    const day = windowIDs(now).day;
    const row = this.sql.exec<{ counts: string }>("SELECT counts FROM counters WHERE day = ?", day).toArray()[0];
    const counts = row ? (JSON.parse(row.counts) as Record<string, number>) : {};
    for (const [name, by] of this.pending) counts[name] = (counts[name] ?? 0) + by;
    this.sql.exec("INSERT INTO counters (day, counts) VALUES (?, ?) ON CONFLICT (day) DO UPDATE SET counts = excluded.counts", day, JSON.stringify(counts));
    this.pending = new Map();
  }

  /**
   * Daily cleanup: drops entries past retention, then the oldest ones if the
   * cache is over 80% full. One ordered scan, so rows read stay bounded.
   */
  purge(now: number): number {
    return this.storage.transactionSync(() => {
      this.sql.exec("DELETE FROM quota WHERE purge_at <= ?", now);
      this.sql.exec("DELETE FROM counters WHERE day < ?", windowIDs(now - 90 * DAY).day);
      const usage = this.read<Usage>("cache", { bytes: 0, day: windowIDs(now).day, rows: 0 });
      const target = usage.bytes > this.limits.cacheBytes * 0.8 ? this.limits.cacheBytes * 0.6 : Infinity;
      const doomed: string[] = [];
      let bytes = usage.bytes;
      const oldest = this.sql.exec<{ key: string; size: number; purge_at: number }>(
        "SELECT key, size, purge_at FROM cache ORDER BY purge_at LIMIT ?", this.limits.purgeRowsPerDay,
      );
      for (const row of oldest.toArray()) {
        if (row.purge_at > now && bytes <= target) break;
        doomed.push(row.key);
        bytes -= row.size;
      }
      for (const chunk of chunks(doomed)) this.sql.exec(`DELETE FROM cache WHERE key IN (${chunk.map(() => "?").join(",")})`, ...chunk);
      if (doomed.length > 0) this.write("cache", { ...usage, bytes });
      return doomed.length;
    });
  }
}
