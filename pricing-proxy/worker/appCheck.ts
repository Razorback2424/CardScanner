import { createRemoteJWKSet, errors, jwtVerify } from "jose";
import type { JWTVerifyGetKey } from "jose";

// Verifies a Firebase App Check token without the Firebase Admin SDK, following
// https://firebase.google.com/docs/app-check/custom-resource-backend. App Check
// itself costs nothing and needs no billing account; no other Firebase service
// is used here.

export const JWKS_URL = "https://firebaseappcheck.googleapis.com/v1/jwks";
const KEY_DOWNLOAD_FAILED = new Set(["ERR_JWKS_TIMEOUT", "ERR_JWKS_INVALID", "ERR_JOSE_GENERIC"]);
const APP_ID = /^1:(\d+):ios:[0-9a-f]+$/;

/** `unavailable` means Google's keys could not be fetched: the token was not judged. */
export type Verdict = "valid" | "invalid" | "unavailable";

let remoteKeys: JWTVerifyGetKey | undefined;

function keys(): JWTVerifyGetKey {
  // Google asks for these to be cached for up to 6 hours. An unknown key ID
  // refetches at most once a minute, so bad tokens cannot drive traffic.
  remoteKeys ??= createRemoteJWKSet(new URL(JWKS_URL), {
    cacheMaxAge: 6 * 60 * 60_000,
    cooldownDuration: 60_000,
    timeoutDuration: 5_000,
  });
  return remoteKeys;
}

/** `appID` is the Firebase iOS app ID, `1:<project number>:ios:<hex>`. */
export function projectNumber(appID: string): string | null {
  return APP_ID.exec(appID)?.[1] ?? null;
}

export async function verifyAppCheck(token: string, appID: string, getKey: JWTVerifyGetKey = keys()): Promise<Verdict> {
  const project = projectNumber(appID);
  if (project === null) return "unavailable";
  try {
    await jwtVerify(token, getKey, {
      algorithms: ["RS256"],
      typ: "JWT",
      issuer: `https://firebaseappcheck.googleapis.com/${project}`,
      audience: `projects/${project}`,
      subject: appID,
      requiredClaims: ["exp"],
    });
    return "valid";
  } catch (error) {
    // A failed key download surfaces as one of these codes or as the raw fetch
    // error. Everything else is a verdict on the token.
    const judged = error instanceof errors.JOSEError && !KEY_DOWNLOAD_FAILED.has(error.code);
    return judged ? "invalid" : "unavailable";
  }
}
