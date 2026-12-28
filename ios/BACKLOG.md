# Grayed Lift product backlog

Decisions from December 23, 2026. See [the native plan](PLAN.md) for architecture and migration constraints.

## Next up for design — Exercise Library & Progress

From Profile, search or browse movements and custom exercises. Open an exercise to see how the weight has changed over time and find the workouts behind each data point.

- Chart weight over time. Keep units clear and distinguish equipment variations.
- Show dated sessions with sets, reps, and weights. Tap a session to open the original workout.
- Highlight personal records and label estimated one-rep max separately from recorded lifts.
- Filter by equipment variation and gym location so different machines can be compared deliberately.
- Later, let someone open the same view during a workout without losing their place.

Before building, decide what a chart point represents when a session contains several different weights and how to display incomplete history offline.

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
