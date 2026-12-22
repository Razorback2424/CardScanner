import { DurableObject } from "cloudflare:workers";
import { PricingCoordinator } from "../coordinator.ts";
import { FREE_PLAN_LIMITS, SqliteStore } from "../sqliteStore.ts";
import type { StoreLimits } from "../sqliteStore.ts";

// Test-only entry: the production Worker plus an object that drives SqliteStore
// directly. wrangler.jsonc never points here.
export { default } from "../index.ts";
export { PricingCoordinator };

export type Op = readonly [method: string, ...args: unknown[]];

export class StoreHarness extends DurableObject {
  private store!: SqliteStore;
  private rowsWritten = 0;
  private failWrites = false;

  private open(limits: Partial<StoreLimits>): void {
    const { storage } = this.ctx;
    const sql = new Proxy(storage.sql, {
      get: (target, property) => {
        if (property !== "exec") return Reflect.get(target, property, target);
        return (query: string, ...bindings: unknown[]) => {
          if (this.failWrites && /^\s*(INSERT|DELETE)/.test(query)) throw new Error("simulated daily write limit");
          const cursor = target.exec(query, ...bindings);
          this.rowsWritten += cursor.rowsWritten;
          return cursor;
        };
      },
    });
    const wrapped = { sql, transactionSync: <T>(body: () => T) => storage.transactionSync(body) } as unknown as DurableObjectStorage;
    this.store = new SqliteStore(wrapped, true, { ...FREE_PLAN_LIMITS, ...limits });
  }

  override async fetch(request: Request): Promise<Response> {
    const { limits = {}, ops } = (await request.json()) as { limits?: Partial<StoreLimits>; ops: Op[] };
    this.open(limits);
    this.rowsWritten = 0;
    const results: unknown[] = [];
    for (const [method, ...args] of ops) {
      if (method === "failWrites") this.failWrites = args[0] as boolean;
      else if (method === "table") results.push(this.ctx.storage.sql.exec(`SELECT * FROM ${String(args[0])}`).toArray());
      else {
        if (method === "putEntries") args[0] = new Map(args[0] as [string, never][]);
        try {
          const value = await (this.store as unknown as Record<string, (...a: unknown[]) => unknown>)[method]!(...args);
          results.push(value instanceof Map ? [...value].sort() : (value ?? null));
        } catch (error) {
          results.push({ threw: (error as Error).message });
        }
      }
    }
    return Response.json({ results, rowsWritten: this.rowsWritten });
  }
}

/** The production object, with its alarm run on demand. */
export class AlarmHarness extends PricingCoordinator {
  async fetch(): Promise<Response> {
    const { storage } = this.ctx;
    await this.handle({ method: "GET", path: "v1/sets", query: [], body: null, installHash: null, lane: "interactive" });
    const scheduled = await storage.getAlarm();
    storage.sql.exec("UPDATE cache SET purge_at = 1");
    await storage.deleteAlarm();
    await this.alarm();
    return Response.json({ scheduled, rescheduled: await storage.getAlarm(), left: storage.sql.exec("SELECT key FROM cache").toArray().length });
  }
}
