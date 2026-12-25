# The composer's choices become small menus

Status: approved by the owner, 2026-12-24. Size: a small change on the Mac, and another on the iPhone.

## Why

The owner, 2026-12-24: "why can't I change the folder or provider or model by clicking on the buttons below the message input?" The line under the Mac's message field names the folder, provider, model and permission, but it is text (D-224, D-298). It sits where buttons would be, was taken for buttons, and nothing says that `/` in the field makes the changes.

The iPhone hides the same choices (D-288): all of them are behind the ＋, so the new-thread screen never says where the thread will start.

## What the owner decided

- The choices under the field are clickable.
- They look like option B, "Small menus": each has a small arrow, with the folder on the left and the rest on the right. Mockups: `composer-clickable.html` and `small-menus-cases-v4.html` in the visual companion's session.
- On the iPhone, option 1, "A row under the field": the same small menus under the new-thread field, with provider and model in one menu. Mockups: `iphone-new-thread-v3.html` and `iphone-row-cases-v3.html`.

Everything else below is the builder's proposal.

## Goals

- On the Mac, each choice can be seen and changed with one click, on the new-thread screen and in a thread.
- On the iPhone, a new thread's choices can be seen without a tap, and each opens with one.
- The line looks clickable before the pointer reaches it.

Not goals: the iPad at its regular width (its pickers stay), the iPhone's composer inside a thread, new shortcuts, remembering a model per provider, any change to what is stored or synced.

It would be a failure if a click lost a choice the owner had made, or if a narrow window or a small iPhone hid the permission.

## The Mac's line

From the left: the folder. Then, against the right edge: the provider, the model, the permission.

| Choice | Icon | When nothing is chosen | Click opens |
|---|---|---|---|
| Folder | folder | No folder | the "Start in" list, already in the app, with "No folder" and "Choose folder… ⌘O" |
| Provider | its logo | No runtime | a menu: Claude Code, Codex, then B4 agents under their own headings |
| Model | none | Default model | a menu of that provider's models, "Default model" first |
| Permission | shield | Permissions | a menu of that provider's permissions, "As configured" first |

- Words are caption size and muted, icons are ghosted, and each choice ends in a small down arrow. Pointing at one gives it ink words on the raised fill (changed while building: opening one was to do the same, but SwiftUI does not say when a menu is open).
- The menus are the system's, with a check on the current choice.
- The choices fall under the field's text on the left, and end the same distance from its right edge.

## The Mac's behaviour

- **Provider and model are separate menus.** One menu of both would hold about 17 items.
- **Another provider** starts on its default model and configured permission. **The current provider chosen again changes nothing**: today's `selectRuntime` with no model would clear the model.
- **A B4 agent** decides its own model and permission, so neither is drawn. A remote one has no folder, as today.
- **In a thread** the folder is not drawn, as today. The provider is fixed: its logo and name with no arrow and no hover. The model and permission change the next turn, and "Default model" and "As configured" are offered only until something is chosen (the existing rule in `PickerMenus`).
- **A hidden question's button** stays at the left of the line.
- **"Starting…"** still takes the line's place, and a failed start or a blocked reason still sits under it.
- **Choosing an item in a menu** puts the cursor in the field, the current choice again included, and so does closing the folder's list by a choice, Escape or a click beside it. **Escape in a menu** leaves the cursor where it was (corrected while building: this said that closing any menu returned it).
- `/browse`, `/environment`, `/model` and `/permissions` work as before, and the line follows them.

## When the Mac's room runs out

The line is at least 432 pt wide (`InspectorState.detailFloor` less the margins). In order:

1. The folder is cut in the middle, down to 116 pt with its icon and arrow (the old floor of 88 was for the name alone). Changed while building from 120, with tighter insets, so that "Default model" is whole beside "Bypass permissions" at 432 pt.
2. The provider drops to its logo and arrow. The field's placeholder already names it, and its help tag and VoiceOver label keep the name.
3. The model is cut at its end.

The permission is never cut.

## The iPhone's row

The new-thread screen at a compact width (an iPad's too).

- **From the left:** the folder. Against the right edge: the model behind its provider's logo, then the permission behind the shield. Each ends in the small arrow. Words are the phone's small size (15 pt) and each target is 44 pt tall.
- **Words when nothing is chosen:** "No folder", "Default" and "Permissions".
- **Folder** opens the "Start in" sheet, as the ＋ does today. **Model** opens today's "Runtime and model" list: every provider with its models, so one tap changes both. **Permission** opens that provider's list. A B4 agent shows only the folder and its own name.
- **Provider and model stay one menu here,** because four choices do not fit across a phone.
- **The ＋ goes from this screen,** since it holds only these choices, and the field takes its width.
- **Order under the field:** the row, then "Starting…", a failure or a blocked reason, then the open tabs, which are drawn only while the keyboard is down, as today.
- **The `/` list stands over the field** and is never taller than the room there (added while building): this row lifts the field, and a long list went off the top of the screen. It scrolls inside that height, on every screen that shows it. Where not even one row fits, on a phone on its side with the keyboard up, it stands over part of the field.
- **Inside a thread nothing changes.** The ＋ keeps the model and permission. They change rarely there, and a row would sit over the transcript above the tabs for good.

When room runs out:

1. The folder is cut in the middle, down to 110 pt with its icon and arrow.
2. If the model and permission still do not fit whole beside it, the folder takes a line of its own, with the other two on the line below. This is the small iPhone (375 pt) and the larger text sizes. At 375 pt it is so even with nothing chosen (found while building: this said only with long names): the folder at its least, "Default" and "Permissions" need 10 pt more than the row has.
3. If the model and permission do not both fit whole on that line either, each choice takes a line (added while building: "Default" was cut beside "Bypass permissions" at the two largest standard sizes).
4. At the accessibility text sizes each choice takes a line, the picker row's existing rule.

The permission is never cut on the iPhone at the standard text sizes.

## Accessibility

Each choice is its own control: "Folder, b4app", "Provider, Claude Code", "Model, Default model", "Permissions, As configured". A thread's provider reads as text. Tab reaches them when the Mac's full keyboard access is on. The iPhone's model control reads "Runtime and model, Claude Code, Default", since its provider is only a logo.

## Approaches

1. **Grow the shared picker row (chosen).** When this was chosen, `ComposerPickerRow` still had its Mac branches, its hover and the menus' items, all from `PickerMenus`. The Mac draws it again, with the provider and model split and the icons and arrows added. The iPhone's new-thread screen draws the same row in place of the ＋. One source for what every menu offers; the iPad's row at a regular width must be kept as it is. Changed while building: the Mac and the iPhone draw a new view, `ComposerChoicesRow`, which shares only the menus' items with `ComposerPickerRow`; only the iPad at a regular width draws that one now, and main's clean-up has since removed its Mac branches.
2. **Make `ComposerSummaryLine` clickable.** Keeps the platforms apart, but copies the picker row's selection rules, and the two would drift.
3. **Open the command palette from each word.** Least code, but a click would open a search box in the middle of the window for a choice between two providers.

## The builder's to settle

File layout, how the fitting is measured, and which tests move. `ComposerSummaryLine` goes; `ComposerSummary`'s words stay for the small menus, the iPad's row and the ＋ menu (corrected while building: this said the palette uses them, but it writes its own). A new decision amends D-224, D-288 and D-298. The Mac and the iPhone can land as two steps, the Mac first.

## Checks

- Tests: each choice changes the draft or thread; the current provider chosen again keeps the model and permission; a B4 agent hides both; a thread's provider is not a control; the order things give way at 432 pt with the longest labels; the iPad's row is unchanged.
- iPhone tests: the row's three choices on a new thread and no ＋; each opens and changes the draft; the ＋ and its menu unchanged in a thread; the folder's own line at 375 pt with the longest names; every choice whole and tappable at the largest standard and accessibility text sizes; the tabs under the row with the keyboard down. The layout tests that open the ＋ on this screen (`GlassComposerTests`, `BannerLayoutTests`) move to the row.
- On screen, light and dark, the iPhone in the Simulator too: the menus, the "Start in" list, and the cursor in the field after a choice.
