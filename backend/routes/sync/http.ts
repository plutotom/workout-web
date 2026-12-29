import { makeFunctionReference } from "convex/server";

import { httpAction, type ActionCtx } from "../../_generated/server";
import {
  parsePullCursorParam,
  parsePushRequestBody,
  type SyncPullResponse,
  type SyncPushOp,
  type SyncPushResponse,
} from "./core";
import { approvedAccount } from "./pilot";

async function authorizeSync(ctx: ActionCtx) {
  const identity = await ctx.auth.getUserIdentity();
  if (!identity) return { error: "Unauthorized", status: 401 } as const;
  const account = approvedAccount(identity);
  if (!account)
    return { error: "Pilot account required", status: 403 } as const;
  return account;
}

const applyPushRef = makeFunctionReference<
  "mutation",
  { ops: SyncPushOp[] },
  SyncPushResponse | null
>("routes/sync/store:applyPush");

const readPullRef = makeFunctionReference<
  "query",
  { cursor: number; limit?: number },
  SyncPullResponse | null
>("routes/sync/store:readPull");

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json",
      "Cache-Control": "private, no-store",
    },
  });
}

const importRef = makeFunctionReference<
  "mutation",
  Record<string, never>,
  { status: string }
>("routes/sync/legacy:importPage");

export const bootstrap = httpAction(async (ctx) => {
  const authorization = await authorizeSync(ctx);
  if ("error" in authorization) {
    return jsonResponse({ error: authorization.error }, authorization.status);
  }
  return jsonResponse(await ctx.runMutation(importRef, {}));
});

export const push = httpAction(async (ctx, request) => {
  const authorization = await authorizeSync(ctx);
  if ("error" in authorization) {
    return jsonResponse({ error: authorization.error }, authorization.status);
  }

  let body: unknown;
  try {
    body = await request.json();
  } catch {
    return jsonResponse({ error: "Invalid JSON body" }, 400);
  }

  const parsed = parsePushRequestBody(body);
  if (!parsed.ok) {
    return jsonResponse({ error: parsed.error }, 400);
  }

  if (!parsed.value.every((op) => belongsToSubject(op, authorization.subject)))
    return jsonResponse({ error: "Invalid aggregate ownership" }, 403);
  const result = await ctx.runMutation(applyPushRef, {
    ops: parsed.value,
  });

  return result
    ? jsonResponse(result)
    : jsonResponse({ error: "Account import required" }, 403);
});

export const pull = httpAction(async (ctx, request) => {
  const authorization = await authorizeSync(ctx);
  if ("error" in authorization) {
    return jsonResponse({ error: authorization.error }, authorization.status);
  }

  const url = new URL(request.url);
  const parsedCursor = parsePullCursorParam(url.searchParams.get("cursor"));
  if (!parsedCursor.ok) {
    return jsonResponse({ error: parsedCursor.error }, 400);
  }

  const rawLimit = url.searchParams.get("limit");
  let limit: number | undefined;
  if (rawLimit !== null && rawLimit.trim() !== "") {
    const parsedLimit = Number(rawLimit);
    if (!Number.isInteger(parsedLimit) || parsedLimit <= 0) {
      return jsonResponse({ error: "limit must be a positive integer" }, 400);
    }
    limit = parsedLimit;
  }

  const result = await ctx.runQuery(readPullRef, {
    cursor: parsedCursor.value,
    ...(limit !== undefined ? { limit } : {}),
  });

  return result
    ? jsonResponse(result)
    : jsonResponse({ error: "Account import required" }, 403);
});

// Mirror the identifiers checked by the Swift pull applier. An outbox from a
// different signed-in account must never be acknowledged or poison a pull.
function belongsToSubject(op: SyncPushOp, subject: string) {
  function record(value: unknown): value is Record<string, unknown> {
    return !!value && typeof value === "object" && !Array.isArray(value);
  }
  function owned(value: unknown): value is Record<string, unknown> {
    return record(value) && value.ownerId === subject;
  }
  const { doc, aggregateType, aggregateId } = op;
  if (!record(doc)) return false;
  if (aggregateType === "settings")
    return owned(doc) && aggregateId === subject;
  if (aggregateType === "template" || aggregateType === "workout") {
    const root = doc[aggregateType];
    if (
      !owned(root) ||
      root.id !== aggregateId ||
      !Array.isArray(doc.exercises)
    )
      return false;
    return aggregateType === "template"
      ? doc.exercises.every(owned)
      : doc.exercises.every(
          (row) =>
            record(row) &&
            owned(row.exercise) &&
            Array.isArray(row.sets) &&
            row.sets.every(owned),
        );
  }
  return owned(doc) && doc.id === aggregateId;
}
