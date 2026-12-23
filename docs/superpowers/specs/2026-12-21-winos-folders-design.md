# WinOS Desktop Folders — Design

Date: 2026-12-21
Status: pending approval
File: `WinOS.lua` (single file, ~3067 lines)

## Intent

Desktop folders so the user can tidy the desktop. Long-press empty desktop →
context menu gains "New Folder". Name it with the notepad-style touch keyboard.
Folder appears as a desktop icon. Tap opens a window listing member apps.
Dragging an app icon onto a folder **moves** it (icon disappears from desktop,
lives inside the folder). Icons come back via a "Move to Desktop" action in the
folder window.

## Goals / Non-goals

- Goals: create/name/move folders, tap-to-open, drag-icon-into-folder (move),
  extract icon back to desktop, persistence across restarts.
- Non-goals: nested folders, arbitrary files in folders (members are built-in
  app icons only), folder icons inside other folders.

## Data model

- `DESKTOP_FOLDERS = { { name, x, y, members = { <icon id> } } }`, appended
  after the notepad section (needs the keyboard helpers).
- Members are ids of built-in icons (`myradio`, `tools`, `calc`, ...). An id
  lives either in `DESKTOP_ICONS` or in exactly one folder's `members`.
- Config line 6 (new, optional → old cfg files keep working):
  `name|x,y|id,id;name|x,y|id,id`
  Names may contain `,.-` (keyboard row 4) but never `;`, `|`, `=` — those are
  field separators; sanitize on entry anyway. Max name length 16.
- Line 5 (icon positions) unchanged; loadConfig then strips member ids from
  `DESKTOP_ICONS` so moved icons don't reappear.

## Flows

### New Folder

1. Desktop context menu (WinOS.lua:2134) gains `{ label = "New Folder", ... }`
   as first item.
2. Action opens a small dialog window: single-line name field + shared touch
   keyboard (`npDrawKeys`/`npTapKeys`/`npSpecs` reused as-is; the dialog's
   state mimics `st.text`/`st.cur` so `npInsert`/`npBackspace` work) plus
   OK / Cancel. Default name "Folder" pre-filled.
3. OK: sanitize + trim; empty → "Folder"; duplicate name → "Folder (2)", etc.
   Place at the first free desktop slot (scan the icon grid left→right, top→
   bottom for an unoccupied cell). Save config.

### Folder icon & window

- Classic Win95 yellow-folder glyph in `drawIconGraphic` (id `"folder"` —
  folders are drawn in `drawDesktopIcons` from `DESKTOP_FOLDERS`, not mixed
  into `DESKTOP_ICONS`).
- Tap folder icon → window `id = "folder:" .. name`: grid of member icons
  (reuse `drawIconGraphic` per cell), tap a member → run its action. Bottom
  bar: "Move to Desktop" button — moves the selected member back; tap
  selects, tap-again-with-button extracts. Simplest that fits: tap member =
  select/highlight; "To Desktop" button extracts selected; tap selected
  member again = launch.
- Long-press empty space inside folder window: not added (out of scope).

### Delete (empty folders only)

- Long-press a folder icon starts a drag like any icon (repositioning stays
  available for all folders). On release (BREAK): if the finger never moved
  (> 12px) and the folder is empty → confirmation dialog "Delete folder
  'name'?" with Yes/No; if the folder has members → `setStatus("Folder not
  empty")`. A moved long-press never offers delete.
- Yes → remove folder from `DESKTOP_FOLDERS`, `saveConfig()`. No → dismiss.

### Drag-to-folder (move)

- While `iconDrag` is active and a SLIDE happens, highlight the folder under
  the finger (draw its cell with a navy tint).
- On BREAK: if the release point is over a folder icon (not the dragged
  icon, which is in `DESKTOP_ICONS` so no self-drop possible) → remove the
  icon from `DESKTOP_ICONS`, append its id to folder `members`, `saveConfig()`.
- Folders themselves: draggable to reposition (same hold→drag path), but a
  folder cannot be dropped on another folder (no nesting).

### Persistence & pruning

- `saveConfig` writes line 6.
- `loadConfig` parses line 6, clamps folder x/y, applies.
- `pruneMissing` strips member ids whose icon was pruned (missing script),
  so a folder never references a dead icon.

## Approaches considered

- **Move vs copy** (user decision): move. Folder is a real container; copy
  would make folders bookmarks with duplicate-launch ambiguity.
- **Name entry**: reuse notepad keyboard vs build a new mini-keyboard.
  Reuse — `npDrawKeys` is already caller-generic; a second keyboard is pure
  duplication on a 480x272 screen budget.
- **Folder membership storage**: static Lua table + config line 6 (chosen)
  vs one config file per folder (rejected: SD-write churn, slower, more code).

## Size

Small-to-medium single-file change: ~280-330 new lines in `WinOS.lua`.

## Left to the builder

- Exact free-slot scan for new-folder placement.
- Member grid layout inside the folder window.
- Whether drag hover-highlight ships or is deferred.