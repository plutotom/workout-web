# Grayed Lift product backlog

Decisions from December 23, 2026. See [the native plan](PLAN.md) for architecture and migration constraints.

## Done — Exercise Library & Progress

Open Exercises from Settings to search or browse the catalog, filter to logged
movements, and open individual equipment variations. Each variation shows progress
charts, personal records, and dated sets from completed workouts, available offline.

Profile placement, custom creation from the library, and gym-specific progress
filters can be revisited separately.

## Implemented locally — awaiting device testing

1. Recover an accidental finish for 60 minutes via Undo, a dismissible Train card, or History. Preserve the original session and prevent a second active workout.
2. Save the actual plate combination per set. Apply from the calculator, carry it forward, recall it by variation and location, and clear stale configurations on manual weight changes. Keep standalone math available.
3. Remember folded exercises locally per workout across relaunch and resume. New exercises start expanded.

## Remember the last gym per template

When starting a template, preselect the gym used the last time that template was completed. For example, Legs at Gym 1 should still open at Gym 1 after doing Push at Gym 2. Allow changing the gym for the new session. Use the normal default if there is no usable prior gym.

## Apple Health — installed for testing in build 27

The [review prototype](Prototypes/HealthReview.html) is implemented in SwiftUI. Verify the pending count after the first launch, the History preview, automatic return with seven-second Undo, and notifications after a new Watch lift. New imports are limited to Apple recordings. Revisit third-party support later.

## Before inviting existing users

Verify backups and account migration with synthetic accounts, including offline edits, retries, ownership, and Health deduplication. Preserve workouts, templates, custom exercises, and notes. Leave social data out.
