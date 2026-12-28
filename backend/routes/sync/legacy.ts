import { v } from "convex/values";
import type { Doc } from "../../_generated/dataModel";
import { internalMutation, type MutationCtx } from "../../_generated/server";
import type { SyncAggregateType } from "./core";
import { makePushStore } from "./store";

const lift = (slug: string) =>
  slug.startsWith("custom:") ? slug : `builtin:${slug}`;
const millis = (time: number) => Math.trunc(time);
const ordered = <T extends { orderIndex: number }>(a: T, b: T) =>
  a.orderIndex - b.orderIndex;

// The authenticated issuer + subject owns the native namespace even if the
// email changes. Never reassign an existing link or merge two native accounts.
export const importPage = internalMutation({
  args: { identity: v.string(), subject: v.string(), email: v.string() },
  handler: async (ctx, { identity, subject, email }) => {
    const pinned = await ctx.db
      .query("nativeIdentities")
      .withIndex("by_tokenIdentifier", (q) => q.eq("tokenIdentifier", identity))
      .unique();
    let link = await ctx.db
      .query("nativeAccountLinks")
      .withIndex("by_identity", (q) => q.eq("identity", identity))
      .unique();
    if (!link) {
      const matches = await ctx.db
        .query("users")
        .withIndex("by_email", (q) => q.eq("email", email))
        .take(2);
      if (!matches.length) return { status: "no_match" };
      const user = matches[0]!;
      if (matches.length !== 1 || !user.emailVerifiedAt || !user.workosId)
        return { status: "needs_review" };
      if (pinned?.legacyUserId && pinned.legacyUserId !== user._id)
        return { status: "needs_review" };
      const claimed = await ctx.db
        .query("nativeAccountLinks")
        .withIndex("by_user", (q) => q.eq("userId", user._id))
        .unique();
      if (claimed) return { status: "needs_review" };
      const id = await ctx.db.insert("nativeAccountLinks", {
        identity,
        userId: user._id,
        stage: "places",
        cursor: null,
      });
      link = await ctx.db.get(id);
    }
    if (!link) throw new Error("Account link unavailable");
    if (pinned?.legacyUserId && pinned.legacyUserId !== link.userId)
      return { status: "needs_review" };
    if (link.stage === "done") return { status: "ready" };
    const user = await ctx.db.get(link.userId);
    if (!user) return { status: "needs_review" };
    await copyPage(ctx, link, user, subject, pinned?.ownerId ?? identity);
    return { status: "more" };
  },
});

async function copyPage(
  ctx: MutationCtx,
  link: Doc<"nativeAccountLinks">,
  user: Doc<"users">,
  ownerId: string,
  syncOwner: string,
) {
  const store = makePushStore(ctx);
  const opts = { cursor: link.cursor, numItems: 8 };
  const advance = (
    page: { isDone: boolean; continueCursor: string },
    next: typeof link.stage,
  ) =>
    ctx.db.patch(
      link._id,
      page.isDone
        ? { stage: next, cursor: null }
        : { cursor: page.continueCursor },
    );
  const stamp = (id: string, created: number, updated = created) => ({
    id,
    ownerId,
    createdAt: millis(created),
    updatedAt: millis(updated),
  });
  const weight = (value: number) => ({
    hundredths: Math.round(value * 100),
    unit: user.unit,
  });
  // Insert only. The cursor and records commit together. Retrying cannot
  // replace a native edit or resurrect a native tombstone.
  async function insert(
    type: SyncAggregateType,
    id: string,
    updatedAt: number,
    doc: unknown,
  ) {
    if (await store.getDoc(syncOwner, type, id)) return;
    await store.upsertDoc(type, {
      id,
      ownerId: syncOwner,
      doc,
      updatedAt: millis(updatedAt),
      version: 1,
      seq: await store.nextSeq(syncOwner),
    });
  }
  switch (link.stage) {
    case "places": {
      if (!link.cursor) {
        const bar =
          user.unit === "kg"
            ? (user.barWeightKg ?? 20)
            : (user.barWeightLb ?? 45);
        await insert("settings", ownerId, user.createdAt, {
          ownerId,
          defaultUnit: user.unit,
          barWeight: weight(bar),
          weeklyGoal: 3,
          preferredView: user.activeWorkoutMode ?? "list",
          createdAt: millis(user.createdAt),
          updatedAt: millis(user.createdAt),
        });
      }
      const page = await ctx.db
        .query("places")
        .withIndex("by_user", (q) => q.eq("userId", user._id))
        .paginate(opts);
      for (const p of page.page)
        await insert("place", p._id, p._creationTime, {
          ...stamp(p._id, p._creationTime),
          name: p.name,
          isDefault: p.starred,
          ...(p.archived && { archivedAt: millis(p._creationTime) }),
        });
      return advance(page, "machines");
    }
    case "machines": {
      const page = await ctx.db
        .query("machines")
        .withIndex("by_user", (q) => q.eq("userId", user._id))
        .paginate(opts);
      for (const m of page.page)
        await insert("machine", m._id, m._creationTime, {
          ...stamp(m._id, m._creationTime),
          placeId: m.placeId,
          exerciseId: lift(m.exerciseSlug),
          name: m.name,
          ...(m.archived && { archivedAt: millis(m._creationTime) }),
        });
      return advance(page, "customExercises");
    }
    case "customExercises": {
      const page = await ctx.db
        .query("customExercises")
        .withIndex("by_user", (q) => q.eq("userId", user._id))
        .paginate(opts);
      for (const e of page.page) {
        const id = `custom:${e._id}`;
        await insert("exercise", id, e._creationTime, {
          ...stamp(id, e._creationTime),
          source: "custom",
          name: e.name,
          muscleGroups: [e.category],
          usesBar: e.usesBar,
          loadType: "weighted",
          ...(e.archived && { archivedAt: millis(e._creationTime) }),
        });
      }
      return advance(page, "workoutTemplates");
    }
    case "workoutTemplates": {
      const page = await ctx.db
        .query("workoutTemplates")
        .withIndex("by_user", (q) => q.eq("userId", user._id))
        .paginate(opts);
      for (const t of page.page) {
        const rows = await ctx.db
          .query("templateExercises")
          .withIndex("by_template", (q) => q.eq("templateId", t._id))
          .collect();
        const exercises = await Promise.all(
          rows.sort(ordered).map(async (e, position) => {
            const note = await ctx.db
              .query("exerciseNotes")
              .withIndex("by_user_slug", (q) =>
                q.eq("userId", user._id).eq("exerciseSlug", e.exerciseSlug),
              )
              .first();
            return {
              ...stamp(e._id, t.createdAt, t.updatedAt),
              templateId: t._id,
              position,
              exerciseId: lift(e.exerciseSlug),
              ...(note?.notes && { stickyNote: note.notes }),
              setCount: Math.max(1, e.sets.length),
              setTargets: e.sets.map((s) => ({
                ...(s.reps > 0 && { reps: s.reps }),
                ...(s.weight !== 0 && { weight: weight(s.weight) }),
              })),
            };
          }),
        );
        await insert("template", t._id, t.updatedAt, {
          template: { ...stamp(t._id, t.createdAt, t.updatedAt), name: t.name },
          exercises,
        });
      }
      return advance(page, "workoutSessions");
    }
    case "workoutSessions": {
      const page = await ctx.db
        .query("workoutSessions")
        .withIndex("by_user_status", (q) =>
          q.eq("userId", user._id).eq("status", "completed"),
        )
        .paginate(opts);
      for (const w of page.page) {
        const end =
          w.completedAt ?? w.startedAt + (w.durationSeconds ?? 0) * 1000;
        const rows = await ctx.db
          .query("sessionExercises")
          .withIndex("by_session", (q) => q.eq("sessionId", w._id))
          .collect();
        const exercises = await Promise.all(
          rows.sort(ordered).map(async (e, position) => {
            const sets = await ctx.db
              .query("sets")
              .withIndex("by_session_exercise", (q) =>
                q.eq("sessionExerciseId", e._id),
              )
              .collect();
            return {
              exercise: {
                ...stamp(e._id, w.startedAt, end),
                workoutId: w._id,
                position,
                exerciseId: lift(e.exerciseSlug),
                ...(e.machineId && { machineId: e.machineId }),
              },
              sets: sets.sort(ordered).map((s, index) => ({
                ...stamp(s._id, w.startedAt, end),
                workoutExerciseId: e._id,
                position: index,
                weight: { ...weight(s.weight), unit: w.noteUnit ?? user.unit },
                reps: s.reps,
                ...(s.completed && {
                  completedAt: millis(s.completedAt ?? end),
                }),
              })),
            };
          }),
        );
        await insert("workout", w._id, end, {
          workout: {
            ...stamp(w._id, w.startedAt, end),
            status: "completed",
            details: {
              ...(w.sessionKind ? { sessionKind: w.sessionKind } : {}),
              ...(w.externalProvider
                ? { externalProvider: w.externalProvider }
                : {}),
              ...(w.externalId ? { externalId: w.externalId } : {}),
              ...(w.activityType ? { activityType: w.activityType } : {}),
              ...(w.sourceName ? { sourceName: w.sourceName } : {}),
              ...(w.sourceBundleId ? { sourceBundleId: w.sourceBundleId } : {}),

              ...(w.templateName || w.activityType || w.inputMode === "note"
                ? {
                    title: w.templateName || w.activityType || "Workout notes",
                  }
                : {}),
              ...(w.noteBody && { notes: w.noteBody }),
              ...(w.countsTowardGoals !== undefined && {
                countsTowardGoals: w.countsTowardGoals,
              }),
              ...(w.distanceMeters !== undefined && {
                distanceMeters: w.distanceMeters,
              }),
              ...(w.energyKcal !== undefined && { energyKcal: w.energyKcal }),
            },
            startedAt: millis(w.startedAt),
            endedAt: millis(end),
            ...(w.placeId && { placeId: w.placeId }),
            ...(w.templateId && { templateId: w.templateId }),
          },
          exercises,
        });
      }
      return advance(page, "done");
    }
  }
}
