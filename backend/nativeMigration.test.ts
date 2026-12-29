import { convexTest } from "convex-test";
import { afterEach, expect, it, vi } from "vitest";
import { api } from "./_generated/api";
import schema from "./schema";

const modules = {
  "./_generated/api.ts": () => import("./_generated/api"),
  "./http.ts": () => import("./http"),
  "./routes/auth/users.ts": () => import("./routes/auth/users"),
  "./routes/auth/bootstrap.ts": () => import("./routes/auth/bootstrap"),
  "./routes/billing/userInfo.ts": () => import("./routes/billing/userInfo"),
  "./routes/workouts/queries.ts": () => import("./routes/workouts/queries"),
  "./routes/sync/store.ts": () => import("./routes/sync/store"),
  "./routes/sync/legacy.ts": () => import("./routes/sync/legacy"),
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
const push = { method: "POST", body: JSON.stringify({ ops: [] }) };
afterEach(() => vi.unstubAllEnvs());

function setup() {
  vi.stubEnv("CLERK_JWT_ISSUER_DOMAIN", issuer);
  vi.stubEnv("WORKOS_CLIENT_ID", "pilot_test_client");
  vi.stubEnv("NATIVE_MIGRATION_PILOT", undefined);
  vi.stubEnv("NATIVE_MIGRATION_ACCOUNTS", undefined);
  return convexTest(schema, modules);
}

function allow(accounts: { email: string; legacyUserId: string }[]) {
  vi.stubEnv("NATIVE_MIGRATION_PILOT", "true");
  vi.stubEnv("NATIVE_MIGRATION_ACCOUNTS", JSON.stringify(accounts));
}

async function expectAllDenied(
  client: Pick<ReturnType<typeof setup>, "fetch">,
) {
  expect((await client.fetch("/sync/bootstrap", bootstrap)).status).toBe(403);
  expect((await client.fetch("/sync/push", push)).status).toBe(403);
  expect((await client.fetch("/sync/pull")).status).toBe(403);
}

it("enables native routes only for the allowed issuer and verified cohort", async () => {
  const t = setup();
  const first = await t.run(({ db }) =>
    db.insert("users", {
      workosId: "legacy_first",
      email,
      unit: "lb",
      createdAt: 1,
      emailVerifiedAt: 2,
    }),
  );
  const pendingEmail = "pending@example.com";
  const pending = await t.run(({ db }) =>
    db.insert("users", {
      workosId: "legacy_pending",
      email: pendingEmail,
      unit: "lb",
      createdAt: 1,
    }),
  );
  const client = t.withIdentity(identity);
  await expectAllDenied(client);
  allow([
    { email, legacyUserId: first },
    { email: pendingEmail, legacyUserId: pending },
  ]);
  for (const claims of [
    { emailVerified: false },
    { emailVerified: undefined },
    { email: "unlisted@example.com" },
    { issuer: "https://not-the-pilot.example.com" },
  ])
    await expectAllDenied(t.withIdentity({ ...identity, ...claims }));

  expect((await client.fetch("/sync/pull")).status).toBe(403);
  expect((await client.fetch("/sync/push", push)).status).toBe(403);
  const notVerified = t.withIdentity({
    ...identity,
    subject: "pending",
    email: pendingEmail,
  });
  expect(
    await (await notVerified.fetch("/sync/bootstrap", bootstrap)).json(),
  ).toEqual({ status: "needs_review" });
  expect((await notVerified.fetch("/sync/pull")).status).toBe(403);
  expect((await notVerified.fetch("/sync/push", push)).status).toBe(403);
  allow([{ email, legacyUserId: pending }]);
  expect(
    await (await client.fetch("/sync/bootstrap", bootstrap)).json(),
  ).toEqual({ status: "needs_review" });
  allow([
    { email, legacyUserId: first },
    { email: pendingEmail, legacyUserId: first },
  ]);
  await expectAllDenied(client);
  expect(
    await t.run(({ db }) => db.query("nativeAccountLinks").collect()),
  ).toEqual([]);
});

it("preserves WorkOS reads and writes and rejects cross-provider subjects", async () => {
  const t = setup();
  const subject = "legacy_with_profile";
  const legacyUserId = await t.run(({ db }) =>
    db.insert("users", {
      workosId: subject,
      email,
      unit: "lb",
      createdAt: 1,
      emailVerifiedAt: Date.now(),
    }),
  );
  const workos = t.withIdentity({
    subject,
    issuer: "https://api.workos.com/user_management/pilot_test_client",
  });
  expect(await workos.action(api.routes.auth.users.getOrCreate, {})).toBe(
    legacyUserId,
  );
  expect((await workos.query(api.routes.auth.users.current, {}))?.unit).toBe(
    "lb",
  );
  await workos.mutation(api.routes.auth.users.setUnit, { unit: "kg" });

  allow([{ email, legacyUserId }]);
  const clerk = t.withIdentity({ ...identity, subject });
  expect(await clerk.query(api.routes.auth.users.current, {})).toBeNull();
  expect(await clerk.query(api.routes.billing.userInfo.get, {})).toBeNull();
  await expect(
    clerk.action(api.routes.auth.users.getOrCreate, {}),
  ).rejects.toThrow("Not authenticated");
  await expect(
    clerk.mutation(api.routes.auth.users.setUnit, { unit: "lb" }),
  ).rejects.toThrow("Not authenticated");
  expect(await clerk.query(api.routes.workouts.queries.recent, {})).toEqual({
    sessions: [],
    total: 0,
  });
  expect((await workos.query(api.routes.auth.users.current, {}))?.unit).toBe(
    "kg",
  );
  await expectAllDenied(workos);
});

it("resumes an interrupted import without leaking rows or overwriting an offline edit", async () => {
  const t = setup();
  const { firstWorkoutId, legacyUserId } = await t.run(async ({ db }) => {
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
    return { firstWorkoutId: firstId, legacyUserId: userId };
  });
  allow([{ email, legacyUserId }]);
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
  expect((await otherClient.fetch("/sync/pull")).status).toBe(403);

  const changed = t.withIdentity({ ...identity, email: "new@example.com" });
  await expectAllDenied(changed);

  // Equivalent normalized email on a new client resumes the server cursor.
  const resumed = t.withIdentity({ ...identity, email });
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
  expect(await t.run(({ db }) => db.get(firstWorkoutId))).toMatchObject({
    noteBody: "Legacy note",
    completedAt: 11,
  });
  const changes = await (
    await resumed.fetch("/sync/pull?cursor=" + partial.cursor)
  ).json();
  expect(changes.items).toHaveLength(2);
  expect(changes.items[0]).toMatchObject({
    aggregateId: firstWorkoutId,
    version: 2,
    doc: { workout: { details: { notes: "Edited offline" } } },
  });
  expect((await otherClient.fetch("/sync/pull")).status).toBe(403);
});

it("keeps custom exercises, stations, notes and activity-only events in the iOS pull format", async () => {
  const t = setup();
  const legacyUserId = await t.run(async ({ db }) => {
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
    return userId;
  });
  allow([{ email, legacyUserId }]);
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

it("pins both owners across cohort edits, revocation, duplicates and backout", async () => {
  const t = setup();
  const seed = (workosId: string, email: string) =>
    t.run(({ db }) =>
      db.insert("users", {
        email,
        workosId,
        emailVerifiedAt: 1,
        unit: "kg",
        createdAt: 1,
      }),
    );
  const legacyUserId = await seed("old", email);
  const second = {
    email: "second@example.com",
    legacyUserId: await seed("second", "second@example.com"),
  };
  const cohort = [{ email, legacyUserId }, second];
  allow(cohort);
  const client = t.withIdentity(identity);
  const page = async (c: typeof client) =>
    (await c.fetch("/sync/bootstrap", bootstrap)).json();
  const blocked = async (c: typeof client) => {
    expect(await page(c)).toEqual({ status: "needs_review" });
    expect((await c.fetch("/sync/push", push)).status).toBe(403);
    expect((await c.fetch("/sync/pull")).status).toBe(403);
  };
  expect(await page(client)).toEqual({ status: "more" });
  const link = () => t.run(({ db }) => db.query("nativeAccountLinks").unique());
  const before = await link();
  await blocked(t.withIdentity({ ...identity, email: second.email }));
  await blocked(t.withIdentity({ ...identity, subject: "second" }));
  await blocked(
    t.withIdentity({
      ...identity,
      subject: "changed",
      tokenIdentifier: before!.identity,
    }),
  );
  await expectAllDenied(t.withIdentity({ ...identity, emailVerified: false }));
  allow([second]);
  await expectAllDenied(client);
  allow(cohort);
  vi.stubEnv("NATIVE_MIGRATION_PILOT", "false");
  await expectAllDenied(client);
  allow(cohort);
  const duplicate = await seed("duplicate", email.toUpperCase());
  await blocked(client);
  await t.run(({ db }) => db.delete(duplicate));
  await t.run(({ db }) =>
    db.patch(legacyUserId, { emailVerifiedAt: undefined }),
  );
  await blocked(client);
  await t.run(({ db }) =>
    db.patch(legacyUserId, { emailVerifiedAt: 2, workosId: "changed" }),
  );
  await blocked(client);
  const changedEmail = "changed@example.com";
  await t.run(({ db }) =>
    db.patch(legacyUserId, { workosId: "old", email: changedEmail }),
  );
  allow([{ email: changedEmail, legacyUserId }]);
  await blocked(t.withIdentity({ ...identity, email: changedEmail }));
  expect(await link()).toEqual(before);
  await t.run(({ db }) => db.patch(legacyUserId, { email }));
  allow(cohort);
  expect(await page(client)).toEqual({ status: "more" });
  expect(await link()).toMatchObject({
    _id: before!._id,
    stage: "customExercises",
  });
  const other = t.withIdentity({
    ...identity,
    subject: "other",
    email: second.email,
  });
  expect(await page(other)).toEqual({ status: "more" });
  expect((await (await other.fetch("/sync/pull")).json()).items).toMatchObject([
    { aggregateId: "other" },
  ]);
  const bad = {
    method: "POST",
    body: JSON.stringify({
      ops: [
        {
          aggregateType: "workout",
          aggregateId: "w",
          baseVersion: 0,
          updatedAt: 3,
          opId: "wrong",
          doc: {
            workout: { ownerId: identity.subject, id: "w" },
            exercises: [
              {
                exercise: { ownerId: identity.subject },
                sets: [{ ownerId: "other" }],
              },
            ],
          },
        },
      ],
    }),
  };
  expect((await client.fetch("/sync/push", bad)).status).toBe(403);
  expect(await t.run(({ db }) => db.query("appliedOps").collect())).toEqual([]);
});

it("adds Clerk only with valid activation and keeps both WorkOS providers on backout", async () => {
  setup();
  async function providers() {
    vi.resetModules();
    return (await import("./auth.config")).default.providers;
  }
  const baseline = await providers();
  expect(baseline).toMatchObject([
    { issuer: "https://api.workos.com/", applicationID: "pilot_test_client" },
    { issuer: "https://api.workos.com/user_management/pilot_test_client" },
  ]);
  allow([{ email, legacyUserId: "synthetic" }]);
  expect(await providers()).toEqual([
    ...baseline,
    { domain: issuer, applicationID: "convex" },
  ]);
  for (const invalid of [
    "http://example.com",
    "https://api.workos.com/",
    "https://example.com/path",
    "",
  ]) {
    vi.stubEnv("CLERK_JWT_ISSUER_DOMAIN", invalid);
    expect(await providers()).toEqual(baseline);
  }
  vi.stubEnv("CLERK_JWT_ISSUER_DOMAIN", issuer);
  vi.stubEnv("NATIVE_MIGRATION_ACCOUNTS", "invalid");
  expect(await providers()).toEqual(baseline);
  allow([{ email, legacyUserId: "synthetic" }]);
  vi.stubEnv("NATIVE_MIGRATION_PILOT", "false");
  expect(await providers()).toEqual(baseline);
});

it("rolls back the link, initial settings and cursor on a mid-page storage failure", async () => {
  const t = setup();
  const { legacyUserId, collisions } = await t.run(async ({ db }) => {
    const legacyUserId = await db.insert("users", {
      email,
      workosId: "old",
      emailVerifiedAt: 1,
      unit: "kg",
      createdAt: 1,
    });
    const id = await db.insert("places", {
      userId: legacyUserId,
      name: "Gym",
      starred: true,
      archived: false,
    });
    // Cause the real store's unique lookup to fail after it has inserted settings.
    const row = {
      id,
      ownerId: issuer + "|" + identity.subject,
      version: 1,
      seq: 1,
      updatedAt: 1,
      doc: {},
    };
    return {
      legacyUserId,
      collisions: [
        await db.insert("nativePlaces", row),
        await db.insert("nativePlaces", row),
      ],
    };
  });
  allow([{ email, legacyUserId }]);
  const client = t.withIdentity(identity);
  await expect(client.fetch("/sync/bootstrap", bootstrap)).rejects.toThrow(
    /unique/i,
  );
  await t.run(async ({ db }) => {
    expect(await db.query("nativeAccountLinks").collect()).toEqual([]);
    expect(await db.query("nativeSettings").collect()).toEqual([]);
    expect(await db.query("userSeq").collect()).toEqual([]);
    for (const id of collisions) await db.delete(id);
  });
  expect(
    await (await client.fetch("/sync/bootstrap", bootstrap)).json(),
  ).toEqual({ status: "more" });
  expect((await (await client.fetch("/sync/pull")).json()).items).toMatchObject(
    [
      { aggregateType: "settings", seq: 1 },
      { aggregateType: "place", seq: 2 },
    ],
  );
});
