import { defineTable } from "convex/server";
import { v } from "convex/values";

export const syncAggregateTypeValidator = v.union(
  v.literal("workout"),
  v.literal("template"),
  v.literal("exercise"),
  v.literal("place"),
  v.literal("machine"),
  v.literal("settings"),
);

function defineSyncedDocTable() {
  return defineTable({
    id: v.string(),
    ownerId: v.string(),
    version: v.number(),
    seq: v.number(),
    updatedAt: v.number(),
    deletedAt: v.optional(v.number()),
    doc: v.any(),
  })
    .index("by_owner_id", ["ownerId", "id"])
    .index("by_owner_seq", ["ownerId", "seq"]);
}

export const nativeSyncTables = {
  nativeAccountLinks: defineTable({
    identity: v.string(),
    userId: v.id("users"),
    stage: v.union(
      v.literal("places"),
      v.literal("machines"),
      v.literal("customExercises"),
      v.literal("workoutTemplates"),
      v.literal("workoutSessions"),
      v.literal("done"),
    ),
    cursor: v.union(v.string(), v.null()),
  })
    .index("by_identity", ["identity"])
    .index("by_user", ["userId"]),

  nativeWorkouts: defineSyncedDocTable(),
  nativeTemplates: defineSyncedDocTable(),
  nativeExercises: defineSyncedDocTable(),
  nativePlaces: defineSyncedDocTable(),
  nativeMachines: defineSyncedDocTable(),
  nativeSettings: defineSyncedDocTable(),

  appliedOps: defineTable({
    opId: v.string(),
    ownerId: v.string(),
    aggregateType: syncAggregateTypeValidator,
    aggregateId: v.string(),
    version: v.number(),
    seq: v.number(),
    appliedAt: v.number(),
  }).index("by_owner_opId", ["ownerId", "opId"]),

  // One row per signed-in identity; `ownerId` is fixed at first sign-in.
  nativeIdentities: defineTable({
    tokenIdentifier: v.string(),
    ownerId: v.string(),
    legacyUserId: v.optional(v.id("users")),
    createdAt: v.number(),
  }).index("by_tokenIdentifier", ["tokenIdentifier"]),

  userSeq: defineTable({
    ownerId: v.string(),
    seq: v.number(),
  }).index("by_owner", ["ownerId"]),
};
