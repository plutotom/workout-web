import type { UserIdentity } from "convex/server";
import type { QueryCtx } from "../../_generated/server";
import { isClerkIssuer, pilotAccounts } from "../../lib/auth_issuers";

export function approvedAccount(identity: UserIdentity) {
  if (
    !isClerkIssuer(identity.issuer) ||
    identity.emailVerified !== true ||
    !identity.subject.trim() ||
    !identity.tokenIdentifier.trim()
  )
    return null;
  const email = identity.email?.trim().toLowerCase();
  const account = pilotAccounts()?.find(
    (candidate) => candidate.email === email,
  );
  return (
    account && {
      identity: identity.tokenIdentifier,
      subject: identity.subject,
      email: account.email,
      legacyUserId: account.legacyUserId,
    }
  );
}

// Resolve ownership inside each data transaction. Both index reads participate
// in Convex conflict detection, including when neither link exists yet.
export async function pilotBinding({ auth, db }: QueryCtx) {
  const claims = await auth.getUserIdentity();
  const account = claims && approvedAccount(claims);
  if (!account) return null;
  const { identity, subject, email, legacyUserId } = account;
  const expected = db.normalizeId("users", legacyUserId);
  if (!expected) return null;

  // Older rows may predate normalized writes. Check case variants as well as
  // exact matches while this deployment has a small legacy population.
  let match = null;
  for await (const row of db.query("users")) {
    if (row.email.trim().toLowerCase() !== email) continue;
    if (match || row._id !== expected) return null;
    match = row;
  }
  if (!match?.workosId.trim() || match.emailVerifiedAt === undefined)
    return null;
  const user = match;
  const owners = await db
    .query("users")
    .withIndex("by_workosId", (q) => q.eq("workosId", user.workosId))
    .take(2);
  if (owners.length !== 1) return null;
  const links = await db
    .query("nativeAccountLinks")
    .withIndex("by_identity", (q) => q.eq("identity", identity))
    .take(2);
  const claimsForUser = await db
    .query("nativeAccountLinks")
    .withIndex("by_user", (q) => q.eq("userId", user._id))
    .take(2);
  const [link] = links;
  if (
    links.length > 1 ||
    claimsForUser.length > 1 ||
    link?._id !== claimsForUser[0]?._id ||
    (link &&
      (link.subject !== subject ||
        link.email !== email ||
        link.workosId !== user.workosId))
  )
    return null;
  return { user, link, identity, subject, email };
}
