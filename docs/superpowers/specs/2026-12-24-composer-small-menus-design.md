# The Mac composer's line becomes small menus

Status: waiting for the owner's approval. Size: a small change.

## Why

The owner, 2026-12-24: "why can't I change the folder or provider or model by clicking on the buttons below the message input?" The line under the Mac's message field names the folder, provider, model and permission, but it is text (D-224, D-298). It sits where buttons would be, was taken for buttons, and nothing says that `/` in the field makes the changes.

## What the owner decided

- The choices under the field are clickable.
- They look like option B, "Small menus": each has a small arrow, with the folder on the left and the rest on the right. Mockups: `composer-clickable.html` and `small-menus-cases-v4.html` in the visual companion's session.

Everything else below is the builder's proposal.

## Goals

- Each choice can be seen and changed with one click, on the new-thread screen and in a thread.
- The line looks clickable before the pointer reaches it.

Not goals: the iPhone and iPad (their pickers stay), new shortcuts, remembering a model per provider, any change to what is stored or synced.

It would be a failure if a click lost a choice the owner had made, or if a narrow window hid the permission.

## The line

From the left: the folder. Then, against the right edge: the provider, the model, the permission.

| Choice | Icon | When nothing is chosen | Click opens |
|---|---|---|---|
| Folder | folder | No folder | the "Start in" list, already in the app, with "No folder" and "Choose folder… ⌘O" |
| Provider | its logo | No runtime | a menu: Claude Code, Codex, then B4 agents under their own headings |
| Model | none | Default model | a menu of that provider's models, "Default model" first |
| Permission | shield | Permissions | a menu of that provider's permissions, "As configured" first |

- Words are caption size and muted, icons are ghosted, and each choice ends in a small down arrow. Pointing at one, or opening it, gives it ink words on the raised fill.
- The menus are the system's, with a check on the current choice.
- The choices fall under the field's text on the left, and end the same distance from its right edge.

## Behaviour

- **Provider and model are separate menus.** One menu of both would hold about 17 items.
- **Another provider** starts on its default model and configured permission. **The current provider chosen again changes nothing**: today's `selectRuntime` with no model would clear the model.
- **A B4 agent** decides its own model and permission, so neither is drawn. A remote one has no folder, as today.
- **In a thread** the folder is not drawn, as today. The provider is fixed: its logo and name with no arrow and no hover. The model and permission change the next turn, and "Default model" and "As configured" are offered only until something is chosen (the existing rule in `PickerMenus`).
- **A hidden question's button** stays at the left of the line.
- **"Starting…"** still takes the line's place, and a failed start or a blocked reason still sits under it.
- **Closing any menu or the list** returns the cursor to the field.
- `/browse`, `/environment`, `/model` and `/permissions` work as before, and the line follows them.

## When room runs out

The line is at least 432 pt wide (`InspectorState.detailFloor` less the margins). In order:

1. The folder is cut in the middle, down to 120 pt with its icon and arrow (the old floor of 88 was for the name alone).
2. The provider drops to its logo and arrow. The field's placeholder already names it, and its help tag and VoiceOver label keep the name.
3. The model is cut at its end.

The permission is never cut.

## Accessibility

Each choice is its own control: "Folder, b4app", "Provider, Claude Code", "Model, Default model", "Permissions, As configured". A thread's provider reads as text. Tab reaches them when the Mac's full keyboard access is on.

## Approaches

1. **Grow the shared picker row (chosen).** `ComposerPickerRow` still has its Mac branches, its hover and the menus' items, all from `PickerMenus`. The Mac draws it again, with the provider and model split and the icons and arrows added. One source for what every menu offers; the iPad's row must be kept as it is.
2. **Make `ComposerSummaryLine` clickable.** Keeps the platforms apart, but copies the picker row's selection rules, and the two would drift.
3. **Open the command palette from each word.** Least code, but a click would open a search box in the middle of the window for a choice between two providers.

## The builder's to settle

File layout, how the fitting is measured, and which tests move. `ComposerSummaryLine` goes; `ComposerSummary`'s words stay where the palette uses them. A new decision amends D-224 and D-298.

## Checks

- Tests: each choice changes the draft or thread; the current provider chosen again keeps the model and permission; a B4 agent hides both; a thread's provider is not a control; the order things give way at 432 pt with the longest labels; the iPad's row is unchanged.
- On screen, light and dark: the four menus, the "Start in" list, and the cursor returning to the field.
