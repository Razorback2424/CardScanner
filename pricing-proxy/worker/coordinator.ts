import { DurableObject } from "cloudflare:workers";
import { defaultConfig } from "../src/config.ts";
import { handle } from "../src/proxy.ts";
import type { ProxyRequest, ProxyResponse } from "../src/proxy.ts";
import { JustTCGUpstream } from "../src/upstream.ts";
import { SqliteStore } from "./sqliteStore.ts";

export interface Env {
  readonly COORDINATOR: DurableObjectNamespace<PricingCoordinator>;
  /** Firebase iOS app ID, `1:<project number>:ios:<hex>`. Empty refuses every request. */
  readonly APP_CHECK_APP_ID: string;
  readonly JUSTTCG_TIER: string;
  /** Exactly "true" while the paid JustTCG plan is active; anything else serves nothing. */
  readonly JUSTTCG_SUBSCRIPTION_ACTIVE: string;
  readonly JUSTTCG_API_KEY: string;
  /** Local development only; honoured only on localhost. */
  readonly ALLOW_UNATTESTED_LOCAL?: string;
}

/** The request as the Worker forwards it; the body is still JSON text. */
export type ForwardedRequest = Omit<ProxyRequest, "body"> & { readonly body: string | null };

const DAY = 86_400_000;

function parseBody(text: string | null): unknown {
  if (text === null) return undefined;
  try {
    return JSON.parse(text);
  } catch {
    return undefined; // classify() answers 400 for a missing batch body.
  }
}

/**
 * The one place that caches, counts quota and calls JustTCG. A single instance
 * serves every user, which is what makes the quota global.
 */
export class PricingCoordinator extends DurableObject<Env> {
  private readonly store: SqliteStore;
  private cleanupScheduled = false;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.store = new SqliteStore(ctx.storage, env.JUSTTCG_SUBSCRIPTION_ACTIVE === "true");
  }

  async handle(request: ForwardedRequest): Promise<ProxyResponse> {
    if (!this.cleanupScheduled) {
      if ((await this.ctx.storage.getAlarm()) === null) await this.ctx.storage.setAlarm(Date.now() + DAY);
      this.cleanupScheduled = true;
    }
    const config = defaultConfig(this.env.JUSTTCG_TIER);
    return handle(
      { ...request, body: parseBody(request.body) },
      {
        config,
        store: this.store,
        upstream: new JustTCGUpstream(config.upstreamBaseURL, () => this.env.JUSTTCG_API_KEY, config.upstreamTimeoutMs),
        now: () => Date.now(),
        sleep: (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
        newOwner: () => crypto.randomUUID(),
      },
    );
  }

  override async alarm(): Promise<void> {
    // Scheduled first: Cloudflare stops retrying a failing alarm after 6 tries.
    await this.ctx.storage.setAlarm(Date.now() + DAY);
    this.store.purge(Date.now());
  }
}
