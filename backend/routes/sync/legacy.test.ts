import { convexTest } from "convex-test";
import { afterEach, expect, it, vi } from "vitest";
import schema from "../../schema";

const modules = {
  "../../_generated/server.js": () => import("../../_generated/server"),
  "../../http.ts": () => import("../../http"),
  "../../routes/sync/legacy.ts": () => import("./legacy"),
  "../../routes/sync/store.ts": () => import("./store"),
};
const issuer = "https://synthetic.clerk.accounts.dev";
const email = "lift@example.com";
const identity = {
  subject: "user_one",
  issuer,
  email: " Lift@Example.com ",
  emailVerified: true,
};
const bootstrap = { method: "POST" };
afterEach(() => vi.unstubAllEnvs());

function setup() {
  vi.stubEnv("CLERK_JWT_ISSUER_DOMAIN", issuer);
  return convexTest(schema, modules);
}

it("requires the configured issuer and a verified email, and never guesses between owners", async () => {
  const t = setup();
  for (const claims of [
    { emailVerified: false },
    { emailVerified: undefined },
    { email: "" },
    { issuer: "https://other.example" },
  ]) {
    const response = await t
      .withIdentity({ ...identity, ...claims })
      .fetch("/sync/bootstrap", bootstrap);
    expect([401, 403]).toContain(response.status);
  }
  const client = t.withIdentity(identity);
  expect(
    await (await client.fetch("/sync/bootstrap", bootstrap)).json(),
  ).toEqual({ status: "no_match" });
  await t.run(async (ctx) => {
    await ctx.db.insert("users", {
      workosId: "first",
      email,
      unit: "lb",
      createdAt: 1,
    });
  });
  expect(
    await (await client.fetch("/sync/bootstrap", bootstrap)).json(),
  ).toEqual({ status: "needs_review" });
  await t.run(async (ctx) => {
    await ctx.db.insert("users", {
      workosId: "next",
      email,
      emailVerifiedAt: 1,
      unit: "lb",
      createdAt: 1,
    });
  });
  expect(
    await (await client.fetch("/sync/bootstrap", bootstrap)).json(),
  ).toEqual({ status: "needs_review" });
  expect(
    await t.run((ctx) => ctx.db.query("nativeAccountLinks").collect()),
  ).toHaveLength(0);
});

it("copies completed history and per-set targets in resumable pages, pins the identity and preserves edits", async () => {
  const t = setup();
  await t.run(async (ctx) => {
    const userId = await ctx.db.insert("users", {
      workosId: "legacy",
      email,
      emailVerifiedAt: 1,
      unit: "kg",
      createdAt: 1,
    });
    const templateId = await ctx.db.insert("workoutTemplates", {
      userId,
      name: "Push",
      createdAt: 1,
      updatedAt: 2,
    });
    await ctx.db.insert("templateExercises", {
      templateId,
      exerciseSlug: "bench",
      orderIndex: 1,
      sets: [
        { weight: 22.75, reps: 8 },
        { weight: 0, reps: 0 },
      ],
    });
    for (let i = 0; i < 11; i++) {
      const sessionId = await ctx.db.insert("workoutSessions", {
        userId,
        templateId,
        status: i === 10 ? "abandoned" : "completed",
        startedAt: i,
        completedAt: i + 10,
      });
      const sessionExerciseId = await ctx.db.insert("sessionExercises", {
        sessionId,
        exerciseSlug: "bench",
        orderIndex: 2,
      });
      await ctx.db.insert("sets", {
        sessionExerciseId,
        weight: 31.25,
        reps: 5,
        orderIndex: 1,
        completed: true,
      });
    }
  });
  const client = t.withIdentity(identity);
  const run = async () =>
    (await client.fetch("/sync/bootstrap", bootstrap)).json();
  for (let i = 0; i < 6; i++) expect(await run()).toEqual({ status: "more" });
  expect(await run()).toEqual({ status: "ready" });
  const page = await (await client.fetch("/sync/pull?cursor=0")).json();
  expect(page.items).toHaveLength(12);
  const template = page.items[1];
  expect(template.doc.exercises[0]).toMatchObject({
    exerciseId: "builtin:bench",
    setTargets: [{ weight: { hundredths: 2275, unit: "kg" }, reps: 8 }, {}],
  });
  expect(page.items[2].doc.exercises[0].sets[0]).toMatchObject({
    weight: { hundredths: 3125, unit: "kg" },
    reps: 5,
    completedAt: 10,
  });
  template.doc.template.name = "Edited";
  const pushed = await client.fetch("/sync/push", {
    method: "POST",
    body: JSON.stringify({
      ops: [{ ...template, baseVersion: 1, updatedAt: 100, opId: "edit" }],
    }),
  });
  expect(pushed.status).toBe(200);
  expect(await run()).toEqual({ status: "ready" });
  const changes = await (
    await client.fetch("/sync/pull?cursor=" + page.cursor)
  ).json();
  expect(changes.items).toHaveLength(1);
  expect(changes.items[0].doc.template.name).toBe("Edited");
  const other = t.withIdentity({ ...identity, subject: "user_other" });
  expect(
    await (await other.fetch("/sync/bootstrap", bootstrap)).json(),
  ).toEqual({ status: "needs_review" });
  expect((await (await other.fetch("/sync/pull")).json()).items).toEqual([]);
  expect(
    await t.run((ctx) => ctx.db.query("workoutSessions").collect()),
  ).toHaveLength(11);
});

it("resumes an interrupted import without leaking rows or overwriting an offline edit", async () => {
  const t = setup();
  const firstWorkoutId = await t.run(async ({ db }) => {
    const userId = await db.insert("users", {
      workosId: "legacy",
      email,
      emailVerifiedAt: 1,
      unit: "lb",
      createdAt: 1,
    });
    const addWorkout = (startedAt: number) =>
      db.insert("workoutSessions", {
        userId,
        status: "completed",
        startedAt,
        completedAt: startedAt + 1,
        noteBody: "Legacy note",
      });

    const firstId = await addWorkout(10);
    for (let i = 0; i < 8; i++) await addWorkout(12 + i * 2);
    return firstId;
  });
  const firstClient = t.withIdentity(identity);
  for (let i = 0; i < 5; i++) {
    expect(
      await (await firstClient.fetch("/sync/bootstrap", bootstrap)).json(),
    ).toEqual({ status: "more" });
  }
  const partial = await (await firstClient.fetch("/sync/pull")).json();
  const workouts = partial.items.filter(
    (item: { aggregateType: string }) => item.aggregateType === "workout",
  );
  expect(workouts).toHaveLength(8);
  expect(
    await t.run((ctx) => ctx.db.query("nativeAccountLinks").unique()),
  ).toMatchObject({ stage: "workoutSessions" });

  // The device loses its authenticated connection. Neither the anonymous
  // retry nor another subject with the same email can advance this import.
  expect((await t.fetch("/sync/bootstrap", bootstrap)).status).toBe(401);
  const otherClient = t.withIdentity({ ...identity, subject: "other_user" });
  expect(
    await (await otherClient.fetch("/sync/bootstrap", bootstrap)).json(),
  ).toEqual({ status: "needs_review" });
  expect((await (await otherClient.fetch("/sync/pull")).json()).items).toEqual(
    [],
  );

  // Use a fresh client to model a restarted app. The server owns the cursor
  // and the original subject retains the link even after an email change.
  const resumed = t.withIdentity({ ...identity, email: "new@example.com" });
  const edited = workouts.find(
    (item: { aggregateId: string }) => item.aggregateId === firstWorkoutId,
  );
  edited.doc.workout.details.notes = "Edited offline";
  edited.doc.workout.updatedAt = 100;
  const pushEdit = {
    method: "POST",
    body: JSON.stringify({
      ops: [
        { ...edited, opId: "offline-note", baseVersion: 1, updatedAt: 100 },
      ],
    }),
  };
  expect((await resumed.fetch("/sync/push", pushEdit)).status).toBe(200);
  expect(
    await (await resumed.fetch("/sync/bootstrap", bootstrap)).json(),
  ).toEqual({ status: "more" });
  expect(
    await (await resumed.fetch("/sync/bootstrap", bootstrap)).json(),
  ).toEqual({ status: "ready" });
  expect((await resumed.fetch("/sync/push", pushEdit)).status).toBe(200);

  const final = await (await resumed.fetch("/sync/pull")).json();
  expect(final.items).toHaveLength(10);
  const changes = await (
    await resumed.fetch("/sync/pull?cursor=" + partial.cursor)
  ).json();
  expect(changes.items).toHaveLength(2);
  expect(changes.items[0]).toMatchObject({
    aggregateId: firstWorkoutId,
    version: 2,
    doc: { workout: { details: { notes: "Edited offline" } } },
  });
  expect((await (await otherClient.fetch("/sync/pull")).json()).items).toEqual(
    [],
  );
});

it("keeps custom exercises, stations, notes and activity-only events in the iOS pull format", async () => {
  const t = setup();
  await t.run(async ({ db }) => {
    const userId = await db.insert("users", {
      workosId: "old",
      email,
      emailVerifiedAt: 1,
      unit: "lb",
      createdAt: 1,
    });
    const placeId = await db.insert("places", {
      userId,
      name: "Home",
      starred: true,
      archived: false,
    });
    const lift = await db.insert("customExercises", {
      userId,
      name: "Belt squat",
      category: "legs",
      usesBar: false,
      archived: false,
    });
    const exerciseSlug = "custom:" + lift;
    const machineId = await db.insert("machines", {
      userId,
      placeId,
      exerciseSlug,
      name: "Left",
      isDefault: true,
      archived: false,
    });
    const templateId = await db.insert("workoutTemplates", {
      userId,
      name: "Lower",
      createdAt: 1,
      updatedAt: 3,
    });
    await db.insert("exerciseNotes", {
      userId,
      exerciseSlug,
      notes: "Low pulley",
    });
    await db.insert("templateExercises", {
      templateId,
      exerciseSlug,
      orderIndex: 0,
      sets: [
        { weight: 45.5, reps: 10 },
        { weight: 0, reps: 0 },
      ],
    });
    const sessionId = await db.insert("workoutSessions", {
      userId,
      placeId,
      templateId,
      status: "completed",
      startedAt: 10,
      completedAt: 110,
    });
    const sessionExerciseId = await db.insert("sessionExercises", {
      sessionId,
      exerciseSlug,
      machineId,
      orderIndex: 0,
    });
    await db.insert("sets", {
      sessionExerciseId,
      orderIndex: 0,
      weight: 45.5,
      reps: 10,
      completed: true,
    });
    await db.insert("workoutSessions", {
      userId,
      status: "completed",
      sessionKind: "health_summary",
      startedAt: 150,
      durationSeconds: 75,
      activityType: "Running",
      countsTowardGoals: false,
      externalProvider: "apple_health",
      externalId: "legacy-uuid",
      sourceName: "Watch",
      sourceBundleId: "com.apple.health",
      distanceMeters: 300,
    });
  });
  const client = t.withIdentity(identity);
  for (let i = 0; i < 5; i++)
    expect(
      await (await client.fetch("/sync/bootstrap", bootstrap)).json(),
    ).toEqual({ status: "more" });
  const page = await (await client.fetch("/sync/pull")).json();
  expect(
    page.items.map((item: { aggregateType: string }) => item.aggregateType),
  ).toEqual([
    "settings",
    "place",
    "machine",
    "exercise",
    "template",
    "workout",
    "workout",
  ]);
  expect(page.items[4].doc.exercises[0]).toMatchObject({
    exerciseId: page.items[3].aggregateId,
    stickyNote: "Low pulley",
  });
  expect(page.items[5].doc.exercises[0].exercise.machineId).toBe(
    page.items[2].aggregateId,
  );
  expect(page.items[6].doc.workout).toMatchObject({
    endedAt: 75150,
    details: {
      title: "Running",
      externalProvider: "apple_health",
      externalId: "legacy-uuid",
      sourceName: "Watch",
      sourceBundleId: "com.apple.health",
      distanceMeters: 300,
      countsTowardGoals: false,
    },
  });
});

it("keeps an existing sync owner through bootstrap and a changed email", async () => {
  const t = setup();
  const tokenIdentifier = issuer + "|user_one";
  await t.run(async (ctx) => {
    const userId = await ctx.db.insert("users", {
      workosId: "legacy",
      email,
      emailVerifiedAt: 1,
      unit: "kg",
      createdAt: 1,
    });
    await ctx.db.insert("nativeIdentities", {
      tokenIdentifier,
      ownerId: userId,
      legacyUserId: userId,
      createdAt: 2,
    });
  });
  const client = t.withIdentity({ ...identity, tokenIdentifier });
  expect(
    await (await client.fetch("/sync/bootstrap", bootstrap)).json(),
  ).toEqual({ status: "more" });
  const changed = t.withIdentity({
    ...identity,
    tokenIdentifier,
    email: "new@example.com",
  });
  const page = await (await changed.fetch("/sync/pull")).json();
  expect(page.items).toHaveLength(1);
  expect(page.items[0].aggregateType).toBe("settings");
  const other = t.withIdentity({ ...identity, subject: "other" });
  expect((await (await other.fetch("/sync/pull")).json()).items).toEqual([]);
});
