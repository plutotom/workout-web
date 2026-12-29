import type { Auth } from "convex/server";

export function clerkIssuer(): string | null {
  const configured = process.env.CLERK_JWT_ISSUER_DOMAIN?.trim().replace(
    /\/$/,
    "",
  );
  if (!configured) return null;
  try {
    const url = new URL(configured);
    return url.protocol === "https:" &&
      url.hostname !== "api.workos.com" &&
      configured === url.origin
      ? configured
      : null;
  } catch {
    return null;
  }
}

export function isClerkIssuer(issuer: string): boolean {
  return issuer.replace(/\/$/, "") === clerkIssuer();
}

export async function getLegacyIdentity(auth: Auth) {
  const identity = await auth.getUserIdentity();
  if (!identity) return null;
  const issuer = identity.issuer;
  const clientId = process.env.WORKOS_CLIENT_ID;
  return issuer === "https://api.workos.com/" ||
    (clientId &&
      issuer === `https://api.workos.com/user_management/${clientId}`)
    ? identity
    : null;
}

type PilotAccount = {
  email: string;
  legacyUserId: string;
};

export function pilotAccounts(): PilotAccount[] | null {
  if (process.env.NATIVE_MIGRATION_PILOT !== "true" || !clerkIssuer())
    return null;
  try {
    const entries: unknown = JSON.parse(
      process.env.NATIVE_MIGRATION_ACCOUNTS ?? "",
    );
    if (
      !Array.isArray(entries) ||
      entries.length === 0 ||
      !entries.every(validAccount)
    ) {
      return null;
    }
    if (
      new Set(entries.map(({ email }) => email)).size !== entries.length ||
      new Set(entries.map(({ legacyUserId }) => legacyUserId)).size !==
        entries.length
    )
      return null;
    return entries;
  } catch {
    return null;
  }
}

function validAccount(entry: unknown): entry is PilotAccount {
  if (entry === null || typeof entry !== "object") return false;
  const { email, legacyUserId } = entry as Record<string, unknown>;
  return (
    typeof email === "string" &&
    /^[^\s@]+@[^\s@]+$/.test(email) &&
    email === email.toLowerCase() &&
    typeof legacyUserId === "string" &&
    /^[a-z0-9]+$/.test(legacyUserId)
  );
}
