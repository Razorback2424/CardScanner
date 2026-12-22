import type { QueryPair } from "../src/routes.ts";
import { verifyAppCheck } from "./appCheck.ts";
import type { Env } from "./coordinator.ts";

export { PricingCoordinator } from "./coordinator.ts";

// Cloudflare Worker entry. It only decides whether a request may proceed, which
// keeps it inside the Free plan's 10 ms of CPU; the Durable Object does the rest.

const PREFIX = "/v1/justtcg/";
const INSTALL_ID = /^[A-Za-z0-9-]{16,64}$/;
/** A full batch of 100 maximum-length identifiers is about 30 KB. */
const MAX_BODY_BYTES = 64 * 1024;

function json(status: number, error: string, headers: Record<string, string> = {}): Response {
  return Response.json({ error }, { status, headers: { "Cache-Control": "no-store", ...headers } });
}

function busy(): Response {
  return json(503, "Pricing is temporarily unavailable.", { "Retry-After": "60", "X-ScanStash-Unavailable": "busy" });
}

function isLocalDevelopment(url: URL, env: Env): boolean {
  return env.ALLOW_UNATTESTED_LOCAL === "true" && (url.hostname === "localhost" || url.hostname === "127.0.0.1");
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);

    // App Check proves the caller is the genuine app on a real device
    // (App Attest). Without it this would be a free public JustTCG mirror,
    // which the provider's terms forbid.
    const token = request.headers.get("X-Firebase-AppCheck");
    if (token || !isLocalDevelopment(url, env)) {
      const verdict = token ? await verifyAppCheck(token, env.APP_CHECK_APP_ID) : "invalid";
      if (verdict === "invalid") return json(401, "unauthorized");
      if (verdict === "unavailable") return busy();
    }

    const installID = request.headers.get("X-ScanStash-Install") ?? "";
    if (!INSTALL_ID.test(installID)) return json(400, "missing install identifier");
    if (!url.pathname.startsWith(PREFIX)) return json(404, "unsupported path");

    let body: string | null = null;
    if (request.method === "POST") {
      const bytes = await request.arrayBuffer();
      if (bytes.byteLength > MAX_BODY_BYTES) return json(413, "batch too large");
      body = new TextDecoder().decode(bytes);
    }

    const query: QueryPair[] = [];
    for (const [name, value] of url.searchParams) query.push({ name, value });

    try {
      const response = await env.COORDINATOR.getByName("global").handle({
        method: request.method,
        path: url.pathname.slice(PREFIX.length),
        query,
        body,
        // Kept in memory for throttling and never stored, so it needs no hashing.
        installHash: installID,
        lane: request.headers.get("X-ScanStash-Lane") === "background" ? "background" : "interactive",
      });
      return new Response(response.body, { status: response.status, headers: response.headers });
    } catch (error) {
      // Includes the Free plan's daily storage limit, which resets at 00:00 UTC.
      console.error("coordinator failed", error instanceof Error ? error.name : "unknown");
      return busy();
    }
  },
} satisfies ExportedHandler<Env>;
