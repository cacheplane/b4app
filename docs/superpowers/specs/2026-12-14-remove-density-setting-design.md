# Remove the density setting: design

Date: 2026-12-14. Amends D-213, D-218 and D-224 (density). Lands before
`2026-12-14-background-tasks-design.md`, whose two-line thread row assumes one layout.

## Why

The owner decided on 2026-12-14 that Dense is the only way the Mac draws, and that the setting goes.
One layout means the thread row, the composer and every later sidebar change are designed once.

## What changes

- The Mac always draws as Dense does today: quiet threads in tiny rows (20 pt, 11 pt title), and the
  composer's one-line summary (`ComposerSummaryLine`) in place of the picker row, on the thread
  composer and the new-thread composer.
- The Display page of Settings holds only the Dense switch, so the page and its entry
  (`SettingsPage.display`, `DisplaySettingsView`) are removed.
- The phone is unchanged: it never had the setting and keeps its pickers (D-224).

## Approaches

- **A. Remove the setting from the app and the protocol; leave the stored value where it is
  (chosen).** `ViewSettings.density` and its `Density` type, `setDensity`, the `density` parameter of
  `viewSettings.set`, and every branch on it in `WorkspaceUI` go. The `density` column stays in the
  coordinator's `viewSettings` table, the hub's table and column list, and the phone's mirror: an
  applied migration is never edited (D-178), and a column nobody reads costs nothing. The Mac stops
  writing it; old values sync as inert data.
- **B. Also drop the column in all three stores.** Three new migrations, the hub's column spec, the
  archive codec's column history and the fixtures all change, for no visible gain. Not chosen; it
  can follow any time.
- **C. Keep the value and force it to dense.** Leaves dead code and a setting that cannot be set.

## Details

- `ViewSettings` decodes leniently already; a `density` key from an old Mac or the hub is ignored.
  Its encoder no longer writes the key. The legacy reading of `quietThreads` values `small` and
  `tiny` as `shown` stays; the part that implied a density from `tiny` goes.
- The coordinator's `ViewSettingsStore`, `Router`, `RemoteApply`, the clocked-column lists
  (`SyncColumns`, the trigger function) and the mirror's writes stop naming `density` as something
  they set. The trigger function's `clocked` list may keep the name, since removing it needs a new
  migration and buys nothing; if the test that reads the list back against `SyncColumns.clocked`
  needs them equal, keep `density` in both and say why in a comment.
- The hub is untouched. `Tests/Fixtures/sync/changes.json` keeps its `viewSettings` rows as they
  are; a row that carries `density` still decodes.
- `ArchiveCodec` keeps `density` in its column history, since archives made before this still carry
  it.
- Tests that toggle density are removed or rewritten to assert the one layout; `ThreadListView`'s
  `tiny` stays as the quiet row's drawing.
- AGENTS.md's paragraph on `viewSettings` and density, `docs/schema.md`, and `docs/milestones.md`
  are updated. A decision file records the removal and what it amends.

## Left to the builder

Whether a small helper replaces the removed `model.viewSettings.density == .dense` checks or the
branches are deleted outright, and the exact set of tests to rewrite.
