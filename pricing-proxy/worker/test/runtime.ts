import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, join } from "node:path";
import { SignJWT, exportJWK, generateKeyPair } from "jose";
import { Miniflare, Response as MiniflareResponse, convertV4MiniflareOptions } from "miniflare";
import type { Request as MiniflareRequest } from "miniflare";

// Runs the bundle wrangler would deploy inside workerd, Cloudflare's own
// runtime. Google and JustTCG are stubs; any other host is a test failure.

export const PROJECT = "123456789";
export const APP_ID = `1:${PROJECT}:ios:abcdef0123456789`;
const root = join(import.meta.dirname, "..", "..");

export function bundle(): { script: string; remove(): void } {
  const dir = mkdtempSync(join(tmpdir(), "pricing-worker-"));
  execFileSync(join(root, "node_modules/.bin/wrangler"), ["deploy", "worker/test/harness.ts", "--dry-run", "--outdir", dir], {
    cwd: root,
    env: { ...process.env, WRANGLER_SEND_METRICS: "false" },
    stdio: "pipe",
  });
  return { script: join(dir, "harness.js"), remove: () => rmSync(dir, { recursive: true, force: true }) };
}

export interface UpstreamCall {
  readonly url: URL;
  readonly method: string;
  readonly key: string | null;
  readonly body: any;
}

const signing = await generateKeyPair("RS256", { extractable: true });
const stranger = await generateKeyPair("RS256", { extractable: true });
const jwk = { ...(await exportJWK(signing.publicKey)), kid: "test-key", alg: "RS256", use: "sig" };

export interface TokenOptions {
  issuer?: string;
  audience?: string[];
  subject?: string;
  expires?: number | null;
  type?: string;
  forged?: boolean;
}

export async function token(options: TokenOptions = {}): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  let jwt = new SignJWT({})
    .setProtectedHeader({ alg: "RS256", kid: "test-key", typ: options.type ?? "JWT" })
    .setIssuer(options.issuer ?? `https://firebaseappcheck.googleapis.com/${PROJECT}`)
    .setAudience(options.audience ?? [`projects/${PROJECT}`, "projects/scanstash-test"])
    .setSubject(options.subject ?? APP_ID)
    .setIssuedAt(now - 60);
  if (options.expires !== null) jwt = jwt.setExpirationTime(options.expires ?? now + 3600);
  return jwt.sign(options.forged ? stranger.privateKey : signing.privateKey);
}

export interface Runtime {
  readonly calls: UpstreamCall[];
  readonly strayHosts: string[];
  respond: (call: UpstreamCall) => MiniflareResponse | Promise<MiniflareResponse>;
  keysDown: boolean;
  keyDownloads: number;
  get(path: string, init?: { method?: string; headers?: Record<string, string>; body?: string; token?: string | null; host?: string }): Promise<{ status: number; headers: Headers; body: any }>;
  store(name: string, request: { limits?: object; ops: unknown[] }): Promise<{ results: any[]; rowsWritten: number }>;
  alarm(): Promise<{ scheduled: number | null; rescheduled: number | null; left: number }>;
  restart(bindings?: Record<string, string>): Promise<void>;
  stop(): Promise<void>;
}

export async function start(script: string, bindings: Record<string, string> = {}): Promise<Runtime> {
  const persist = mkdtempSync(join(tmpdir(), "pricing-state-"));
  const valid = await token();
  const options = (extra: Record<string, string>) => convertV4MiniflareOptions({
    modules: true,
    rootPath: dirname(script),
    scriptPath: basename(script),
    name: "pricing",
    compatibilityDate: "2026-12-01",
    compatibilityFlags: ["nodejs_compat", "fetch_redirect_error"],
    durableObjects: {
      COORDINATOR: { className: "PricingCoordinator", useSQLite: true },
      STORE: { className: "StoreHarness", useSQLite: true },
      ALARM: { className: "AlarmHarness", useSQLite: true },
    },
    resourcePersistencePath: persist,
    bindings: { APP_CHECK_APP_ID: APP_ID, JUSTTCG_TIER: "starter", JUSTTCG_SUBSCRIPTION_ACTIVE: "true", JUSTTCG_API_KEY: "stub-key", ...bindings, ...extra },
    outboundService: async (request: MiniflareRequest) => {
      const url = new URL(request.url);
      if (url.href === "https://firebaseappcheck.googleapis.com/v1/jwks") {
        runtime.keyDownloads += 1;
        return runtime.keysDown ? new MiniflareResponse("down", { status: 500 }) : MiniflareResponse.json({ keys: [jwk] });
      }
      if (url.hostname !== "api.justtcg.com") {
        runtime.strayHosts.push(url.hostname);
        return new MiniflareResponse("unexpected host", { status: 599 });
      }
      const text = await request.text();
      const call = { url, method: request.method, key: request.headers.get("x-api-key"), body: text ? JSON.parse(text) : null };
      runtime.calls.push(call);
      return runtime.respond(call);
    },
  });
  let miniflare = new Miniflare(options({}));
  const runtime: Runtime = {
    calls: [],
    strayHosts: [],
    respond: () => MiniflareResponse.json({ data: [{ id: "set" }], _metadata: { apiDailyRequestsUsed: 1 } }),
    keysDown: false,
    keyDownloads: 0,
    async get(path, init = {}) {
      const headers: Record<string, string> = { "X-ScanStash-Install": "install-0000000000000001", ...init.headers };
      const supplied = init.token === undefined ? valid : init.token;
      if (supplied !== null) headers["X-Firebase-AppCheck"] = supplied;
      const response = await miniflare.dispatchFetch(`https://${init.host ?? "pricing.example.com"}${path}`, { method: init.method ?? "GET", headers, body: init.body });
      const text = await response.text();
      return { status: response.status, headers: response.headers as unknown as Headers, body: text ? JSON.parse(text) : null };
    },
    async store(name, request) {
      const namespace = await miniflare.getDurableObjectNamespace("STORE");
      const response = await namespace.get(namespace.idFromName(name)).fetch("http://store/", { method: "POST", body: JSON.stringify(request) });
      return (await response.json()) as { results: any[]; rowsWritten: number };
    },
    async alarm() {
      const namespace = await miniflare.getDurableObjectNamespace("ALARM");
      return (await (await namespace.get(namespace.idFromName("alarm")).fetch("http://alarm/")).json()) as any;
    },
    async restart(extra = {}) {
      await miniflare.dispose();
      miniflare = new Miniflare(options(extra));
      await miniflare.ready;
    },
    async stop() {
      await miniflare.dispose();
      rmSync(persist, { recursive: true, force: true });
    },
  };
  await miniflare.ready;
  return runtime;
}

export { MiniflareResponse as StubResponse };
