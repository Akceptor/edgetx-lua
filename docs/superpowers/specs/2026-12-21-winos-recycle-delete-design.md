# WinOS Recycle & Long-Press Delete — Design

Date: 2026-12-21
Status: draft (awaiting approval)
File: `WinOS.lua` (single file)

## Intent

Make deletion safe: nothing is ever removed permanently. Long-press on any
item shows a menu with **Delete**; deleting moves the item into the existing
**Recycle** folder. The Recycle bin is the only place where items are "dead":
apps inside cannot be launched, nested folders cannot be opened, and a
long-press there offers **Recover** to move the item back out.

## Goals / Non-goals

- Goals:
  - Long-press (hold ~500 ms, finger still) on any desktop/folder item opens a
    context menu; menu item set depends on the item and its location.
  - Delete moves an icon or a folder — empty or not — into Recycle.
  - Long-press empty space inside a folder window → create a folder there.
  - Recycle items: launch and open-folder disabled; long-press shows Recover.
  - Empty folders inside Recycle additionally offer Delete (permanent
    removal) so the bin can be cleaned up.
  - Recycle persists across restarts (it already does; members stay as refs).
- Non-goals:
  - Empty Recycle as a whole (only per-item Delete for empty folders).
  - Long-press on taskbar/start-menu items.
  - Drag-to-recycle-bin as a delete gesture (long-press menu only).

## Current state (what this change touches)

- `DESKTOP_FOLDERS` entries: `{ name, x, y, members, recycle? }`; members are
  icon ids or `"@"..folderName` refs. Recycle bin auto-created in `init()`
  with `recycle = true` (WinOS.lua:3453–3463).
- Long-press today: `holdState` fires a drag for icons and desktop folders;
  stationary folder release opens `openFolderContextMenu` (Open/Rename/Delete,
  delete = empty-only hard remove via `openFolderDeleteConfirm`).
- Folder window (`openFolderWindow`) has no empty-space gesture and allows
  launching members and opening nested folders unconditionally.
- Desktop empty-space long-press already opens the desktop context menu
  (New Folder / Wallpaper / Theme / Refresh / Properties).

## Approaches

1. **Location-aware long-press menu** (chosen). One gesture; menu content is a
   function of `(target, location)`. Keeps drag-to-reposition, matches
   desktop-OS conventions, reuses `contextMenu` rendering.
2. Keep the stationary-release delete dialog and only add Recover inside
   Recycle. Rejected: delete stays a hidden gesture and the "not empty" rule
   survives, which the user explicitly dropped.
3. Per-item explicit Delete buttons in windows instead of long-press menus.
   Rejected: screen budget, and the user asked for long-press menus.

## Design

### Gesture rules

- Long-press starts exactly as today (`holdState`, ~50 ticks). If the finger
  moves >12 px the press becomes a drag (reposition), as now — a moved
  long-press never shows a menu.
- If the press stays still and is released (BREAK without TAP, not moved):
  - Desktop item (icon or folder, not in Recycle): `openItemContextMenu`.
  - Desktop empty space: existing desktop context menu (unchanged).
  - Folder window empty space (not over a member cell): `openFolderSpaceMenu`.
  - Recycle bin icon itself: long-press opens it (tap already opens it; menu
    on the bin is not requested).
- Moved releases keep current drop semantics (into folder cells, etc.).

### Menus

`openItemContextMenu(target, location, px, py)` — items built by location:

| Location            | Item(s)                              |
|---------------------|--------------------------------------|
| Desktop (icon/folder) | `Delete`                          |
| Inside a folder     | `Delete`                            |
| Inside Recycle      | `Recover`                           |
| Empty folder in Recycle | `Recover` + `Delete`            |
| Recycle bin itself  | open window (no menu)               |

- Exclusions for `Delete`: Recycle bin itself and My Radio (`myradio`), per
  request.
- `openFolderSpaceMenu(folder, px, py)`: single item `New Folder` →
  `openNewFolderDialog` with the in-folder placement option (see below).
- Desktop empty-space menu unchanged.

### Delete semantics

- Icon: remove from its parent (desktop or folder `members`) and add the id
  to `Recycle.members`. If the icon was on the desktop, keep `onDesktop`
  state such that it is not drawn on the desktop while recycled.
- Folder: remove from its parent (desktop list or parent folder's members)
  and add `"@"..name` to `Recycle.members`. The folder keeps its `members`;
  nothing is deleted, so non-empty folders are fine (user decision).
- Name collisions inside Recycle: Recycle membership is by ref, so a folder
  name colliding with an existing Recycle entry is impossible unless the
  user deliberately creates two same-named folders; on recovery the name
  gets the normal `uniqueFolderName` treatment if needed.
- `openFolderDeleteConfirm` is deleted (replaced by the menu flow).

### Recycle behavior

- `Recycle.members` holds icon ids and `"@"..folderName` refs.
- Folder window of a recycled folder: members are drawn; tapping a member
  does nothing (no launch, no open nested folder).
- Recycle bin window: tapping a member does nothing.
- Recover: remove the ref from `Recycle.members`; the item returns to the
  desktop at `findFreeSlot()` (icons get `onDesktop = true`; nested folders
  become desktop-level, losing their parent — acceptable simplification).
  `saveConfig()` after.
- **Delete inside Recycle** (permanent removal): offered for an item inside
  Recycle only when the item is a folder with zero members. Icons get no
  Delete (nothing to make room with; Recycle is the only cleanup path).
  Yes/No confirm, then the ref is removed from `Recycle.members` and, for a
  folder, the folder is removed from `DESKTOP_FOLDERS` (it has no members to
  orphan). `saveConfig()` after.
- The Recycle bin is never itself a member of anything (existing invariant).

### In-folder creation

- Long-press empty space in any folder window opens `openNewFolderDialog`
  with a placement target: the new folder is created as a member of that
  folder (`parent.members += "@"name`), not on the desktop. `x/y` are still
  assigned (findFreeSlot) so the model stays uniform; they only matter for
  desktop-level folders.
- The dialog is reused with an optional `parentFolder` argument; when set,
  OK adds the ref to that folder's members instead of the desktop list.

### Persistence

- No new config format. Recycle bin and members already round-trip through
  line 6 (`recycle = true` flag persists via the `|r` suffix added in
  09acee1). Verify `loadConfig` keeps the flag (it does, WinOS.lua:465).

### Guards

- `pruneMissing` must keep Recycle's members even if the referenced icon was
  pruned? No — pruning removes icons whose scripts are missing; a recycled
  icon with a missing script would be dropped, which is fine and consistent.
- Cycle guards unchanged (`folderIsInside`, self-drop check).
- A recycled folder cannot be dropped into another folder (recycle membership
  is managed only by Delete/Recover).

## Left to the builder

- Exact menu item ordering and label text.
- Whether Recover restores position when free (nice-to-have) or always uses
  `findFreeSlot()`.
- Harness scenarios (extend `$TMPDIR/winos-smoke/winos-smoke.lua` per the
  existing plan's harness): delete icon → in Recycle; delete folder → in
  Recycle; recover → back on desktop; recycle member tap does nothing;
  empty-space long-press in folder creates nested folder; long-press
  My Radio/Recycle shows no Delete; empty folder in Recycle shows
  Recover + Delete, and Delete there removes it permanently.

## Size

Small-to-medium single-file change: ~150–250 new lines in `WinOS.lua`.