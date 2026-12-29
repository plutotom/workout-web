# Native migration pilot

The integration backend serves the existing web and Expo apps and the Swift client at `7d70792`. Deploy the additive integration branch only. Keep both WorkOS providers, `WORKOS_CLIENT_ID`, `WORKOS_API_KEY`, and the existing web and Expo settings in place.

## Before activation

1. Run `pnpm test:review` and check both suites. Require Unit tests and Offline account lifecycle on the current integration commit before merging. Exercise the deployed configuration on an isolated deployment with synthetic accounts first. Local Convex tests inject identities and cannot prove token issuance or signature validation.
2. Configure the trusted Clerk instance's `convex` JWT template with audience `convex`, stable user subject, primary `email`, and boolean `email_verified` derived from verification of that same address. Reject missing or false verification. Confirm a signed token works and wrong audiences and issuers fail. Never log tokens.
3. Set the Swift build's `CLERK_PUBLISHABLE_KEY` and `CONVEX_SITE_HOST` for that same environment. Use the HTTP host ending in `.convex.site`. Verify sign-in, import, offline edits, restart, reconnect, retry, and account switching before distribution.
4. Configure these private Convex deployment variables. Keep the roster out of source control, client builds, logs and tickets.

| Key                         | Value                                                                                                                                                                                                              |
| --------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `CLERK_JWT_ISSUER_DOMAIN`   | Exact HTTPS issuer origin of the trusted Clerk instance                                                                                                                                                            |
| `NATIVE_MIGRATION_ACCOUNTS` | JSON array such as `[{"email":"pilot@example.invalid","legacyUserId":"synthetic"}]`. Replace the example with unique trimmed lowercase addresses paired with their corresponding legacy Convex users document IDs. |
| `NATIVE_MIGRATION_PILOT`    | Only literal `true` enables the pilot. Set last. Missing or false disables it.                                                                                                                                     |

Include all intended existing users with verified ownership. The remaining unverified account must complete the existing WorkOS verification flow before becoming eligible. No advance Clerk subject registration is needed. Redeploy the integration auth configuration after provider changes and verify that both WorkOS issuers still work. Use a synthetic cohort for staging.

## Operation and backout

The Swift client repeats POST `/sync/bootstrap` while the result is `more`, then syncs on `ready`. Stop for `needs_review`. A successful first page atomically pins the Clerk identity, subject, normalized email, legacy user and WorkOS subject. Each page commits its cursor with the inserted records. Every route rechecks current eligibility, verification and exclusive ownership. A changed mapping requires review. Never delete a link to permit a different claimant.

The import copies settings, places, machines, custom exercises, templates and completed workouts once. Native writes stay in separate tables. Later legacy edits do not automatically reach native devices, and native edits do not flow back into the old app. Finish and sync pending Expo workouts before import. Avoid editing the same history in both apps. The normalized email check scans legacy users to catch older mixed-case duplicates. Revisit indexing before scaling beyond a small deployment.

To stop access, set `NATIVE_MIGRATION_PILOT=false` and verify bootstrap, push and pull deny access. Redeploy the disabled auth configuration to remove Clerk trust. Confirm WorkOS still reads and writes the original data. Keep the additive schema, links, cursor, deduplication records and native rows intact. Disabling sync leaves local copies on devices. Restore the same verified mapping and issuer to resume. Never roll back by deploying a schema that removes populated tables.
