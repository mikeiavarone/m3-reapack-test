# M3 Scripts Catalog

Made by the publish step from the full catalog. Do not edit.

### Setup

#### M3_Setup_Markers Generator
- **What it does:** Reaper Markers Generator V2 rebuilt inside REAPER, as a window.

#### M3_Setup_Markers Generator with Headers and Spacers
- **What it does:** Markers Generator plus group lines, so it lays out the whole session.

#### M3_Setup_Create Spaced Markers
- **What it does:** asks how many markers and how far apart, in seconds (default 5 markers, 30 s apart). It then adds `Marker 1` … `Marker N` starting at the edit cursor.

#### M3_Setup_Batch Color Markers
- **What it does:** opens a window that recolors many markers at once by name. Regions aren't touched. Two modes, picked with the Single | Presets switch at the top:

### Edit

#### M3_Edit_Toggle Low Pass Filter for Beginning Fade
- **What it does:** turns REAPER's low-pass fade on or off for the fade-in of the selected items. Any fade-out setting is left as it is.

#### M3_Edit_Toggle Low Pass Filter for Ending Fade
- **What it does:** the same as the Beginning Fade toggle, for the fade-out.

#### M3_Edit_Toggle Low Pass Filter for Beginning and Ending Fades
- **What it does:** if both fades have the low-pass on, turns it off for both. Otherwise it turns it on for both.

#### M3_Edit_Trim Items to Active Take
- **What it does:** cuts silence quieter than -30 dB from the start and end of each selected audio item, judged on its active take; MIDI is skipped. A message box reports how many items were trimmed.

#### M3_Edit_Combine Render Selected Items to New Item
- **What it does:** glues a copy of the selected items into one new item. The new item goes on the topmost selected track, 0.25 s after the latest item ends. The originals are untouched and stay selected.

#### M3_Edit_Pitch Mode Menu
- **Status:** Beta
- **What it does:** a small window for the selected audio items' pitch settings, without opening Item Properties. On top, "Preserve pitch when changing rate" and how many items are selected. On the left, Project default and each pitch algorithm (élastique, Rubber Band, Rrreeeaaa and so on); one click sets it. On the right, every option of that algorithm, with a search box for the long lists (Rubber Band has 3,888). Each click is one undo step, and the window follows the item selection while it's open. Hover tooltips explain Preserve pitch, Project default and the search box (switch in the top bar).

#### M3_Edit_Pitch Mode Menu Dropdown
- **Status:** Beta
- **What it does:** a quick menu at the mouse for the selected audio items: "Preserve pitch when changing rate", Project default and each pitch algorithm, one click each, plus "More options in Item Properties...". An item already on the chosen algorithm keeps its option; others get the first. For a specific option, use Pitch Mode Menu (the window).

### Organize

#### M3_Organize_Sort Selected Items by Color
- **What it does:** regroups the selected items by item color, starting at the topmost selected track and keeping their timing.

#### M3_Organize_Sort Selected Items By Starting Position Across Tracks - Continuous Downward
- **What it does:** a single downward staircase. In start-time order, each step goes one track lower than the last, starting at the topmost selected track.

#### M3_Organize_Sort Selected Items By Starting Position Across Tracks - Separate Muted Items Continuous Downward
- **What it does:** two downward staircases in start-time order, starting at the topmost selected track. Unmuted items go first; one empty track separates them from the muted items, which follow in the same way. A crossfade group with any unmuted item counts as unmuted.

#### M3_Organize_Sort Selected Items By Starting Position Across Tracks - Loop Within First and Last Item
- **What it does:** a staircase that stays on the tracks the selected items already use. Steps are dealt out in start-time order, wrapping back to the top track.

#### M3_Organize_Move Selected Items To Fewest Tracks
- **What it does:** packs the selected items onto as few tracks as possible, from the topmost one down, with no overlaps. Items keep their exact timeline positions and their top-to-bottom order: when two items overlap in time, the one that was higher stays higher. Items that don't overlap anything above them move up into free space. If no items are selected, it uses every item on the selected tracks.

#### M3_Organize_Move Selected Items To Fewest Tracks - Separate Muted Items
- **What it does:** the same packing as Move Selected Items To Fewest Tracks, done twice. Unmuted items pack first from the topmost track, then one track is left with no selected items, then the muted items pack below it. Each group keeps its top-to-bottom order the same way. If nothing is muted, it works like the main script; if everything is muted, the muted items pack from the top.

#### M3_Organize_Move Selected Color Items to Same Colored Folder
- **What it does:** groups the selected items by color. It moves each group onto non-overlapping tracks inside the folder of the group's first item.

#### M3_Organize_Move or Copy Items to Markers
- **What it does:** a window in the M3 look that moves or copies the selected items to a marker you pick from a searchable list (regions optional). It lists markers from every ruler lane (REAPER 7.62+): each row shows its lane, and a dropdown can narrow the list to one lane. The earliest item lands on the marker (its start or its snap offset) and the others keep their spacing.

#### M3_Organize_Append Selected Items Name with Track Name
- **What it does:** adds `_<track name>` to the end of each selected item's active take name (`Clip_01` on track "Vox" becomes `Clip_01_Vox`). It skips tracks with no name.

#### M3_Organize_Delete Parent Track MIDI Item if Children Tracks are Empty
- **What it does:** for each selected folder track, deletes every item on it that has no item under it in time on any child track. Non-folder tracks are skipped. A message box reports how many items were deleted.

#### M3_Organize_Add Child Track to Selected Track
- **Status:** Beta
- **What it does:** adds a new, unnamed track inside each selected track, as its last child. A track that isn't a folder becomes one, with the new track as its only child. The new tracks end up selected. One undo point.

#### M3_Organize_Add Child Track to Selected Track with Parent Color
- **Status:** Beta
- **What it does:** the same as Add Child Track to Selected Track, but the new track takes its parent's color instead of the default new-track color. A parent with no color of its own leaves the new track with REAPER's default.

#### M3_Organize_Move Selected Tracks Up a Folder Level - Above Parent
- **Status:** Beta
- **What it does:** moves each selected track, with its children, out of its folder to just above that folder's track, one level up. For example, a child of track 30 lands right above track 30. A subfolder becomes a folder of its own. Top-level tracks stay put. With several tracks selected they keep their order. One undo point, none when nothing can move.

#### M3_Organize_Move Selected Tracks Up a Folder Level - Below Parent
- **Status:** Beta
- **What it does:** moves each selected track, with its children, out of its folder to just after that folder, one level up. A subfolder becomes a folder of its own. The last child of a folder only changes level and doesn't move. Top-level tracks stay put. With several tracks selected they keep their order. One undo point, none when nothing can move.

#### M3_Organize_Move Selected Tracks Down a Folder Level
- **Status:** Beta
- **What it does:** moves each selected track, with its children, into the track above it at the same level, as its last child. That track becomes a folder if it wasn't. No track changes position. The first track of a folder (or of the project) stays put. One undo point, none when nothing can move.

### Render

#### M3_Render_Multiple Preset Render
- **What it does:** renders the project several times in a row. Each job has its own render preset, taken from the presets saved in REAPER's Render window, and its own folder. For example, job 1 renders the video to `Bounced Files/Video` and job 2 the stereo WAV to `Bounced Files/Audio`.

#### M3_Render_Region Stem Export Manager
- **Status:** Beta
- **What it does:** exports each asset built with an NVK folder item, and its stems (for one stem per selected track instead of stem buses, see Track Stem Export Manager below). Select the folder items and pick the stem tracks. Each asset gets its own full render (the master over exactly that folder item's range), and each of its stems renders over the same range, so all of an asset's files are the same length and line up (leading and trailing silence kept). There is no whole-session mixdown. Buttons: **Export Assets**, **Export Stems** and **Export Assets + Stems**.

#### M3_Render_Track Stem Export Manager
- **Status:** Beta
- **What it does:** the same as Region Stem Export Manager, for sessions kept under one mix bus: **each track selected in REAPER becomes a stem** (exactly the selection, folder tracks included), instead of a saved list of stem buses. Handy when the client didn't ask for specific stems and every layer track should be its own file. The assets are still the selected NVK folder items, and everything else works the same: both engines, Stem signal, Format, Folder, name patterns, Stems folder, Skip files that are likely silent, Skip the stem when an asset has only one, and Close / Open render folder when done.

### Focus

#### M3_Focus_Pomodoro Timer

- **What it does:** A dockable focus/break timer with custom focus, short-break, and long-break lengths and the number of focus sessions before a long break (0 turns long breaks off). **Focus only (no breaks)** leaves out the breaks: each focus session is followed by the next one, and sessions still count toward today's total. The pin button keeps the window on top of other windows. An optional reminder chimes every N minutes; when a reminder lands on the end of a phase, only the end sound plays.

#### M3_Focus_Pomodoro Timer - Start or Pause

- **Status:** Beta. Still being built; Scripts Overview shows it as (Beta).
- **What it does:** Starts the Pomodoro Timer, or pauses it if it's running (the time is kept). If the timer window is closed, it opens it and starts. Its toolbar button stays lit while the timer runs.

#### M3_Focus_Pomodoro Timer - Reset

- **Status:** Beta. Still being built; Scripts Overview shows it as (Beta).
- **What it does:** Resets the Pomodoro Timer to the start of the current phase, paused (like the window's Reset button), whether the timer window is open or closed.

#### M3_Focus_Pomodoro Timer - Skip

- **Status:** Beta. Still being built; Scripts Overview shows it as (Beta).
- **What it does:** Skips to the Pomodoro Timer's next phase, like the window's Skip button. The timer stays running or paused, and a skipped focus session isn't counted. Works with the timer window open or closed.

#### M3_Focus_To Do List

- **What it does:** A dockable checklist. Tasks can be grouped under optional section headers (phases such as Recording, Edit, Mix); each section shows its progress and can be collapsed. Tick a task to cross it out. Two lists: **Project** (saved in the `.rpp`, so it travels with the project) and **Global** (the same in every project).

#### M3_Focus_Project Health Monitor

- **Status:** Beta. Still being built; Scripts Overview shows it as (Beta).
- **What it does:** Scans the active project for unavailable media, external media, offline FX, duplicate region names, unsaved changes, and differing project and render sample rates. Files outside the project folder are grouped, one finding per folder. Findings can select the item, jump to the region, or show the track FX chain. The window rescans a second after edits stop.

#### M3_Focus_Floating Notes

- **Status:** Beta. Still being built; Scripts Overview shows it as (Beta).
- **What it does:** A notepad and thought inbox. Type a thought and press Cmd/Ctrl+Enter (or Capture) to save it with a timestamp, and optionally a category and tags. Click a thought to edit, archive, copy or delete it. Also has an Archive tab, a free Scratchpad, search over text, categories and tags, and Markdown export. **Project** notes are saved in the `.rpp`; **Global** notes are the same in every project.

### MIDI

#### M3_MIDI_Toggle Draw Mode
- **Status:** Beta. Still being built; Scripts Overview shows it as (Beta).
- **What it does:** switches the MIDI editor's mouse to Draw Mode: click an empty cell to add a note at the grid length, click a note to erase it, drag to paint. Run it again to put your previous mouse settings back.

#### M3_MIDI_Duplicate Selected Notes
- **Status:** Beta. Still being built; Scripts Overview shows it as (Beta).
- **What it does:** repeats the selected notes to their right inside the active MIDI item, without changing the item's length. With snap on, the gap rounds up to the grid so pickups keep their timing. The copies become the selection.

#### M3_MIDI_Piano Roll
- **Status:** Beta. Still being built; Scripts Overview shows it as (Beta).
- **What it does:** an Ableton-style piano roll in an M3 window for the selected MIDI item: write, select, move and resize notes, velocity, preview, and a dockable layout.

### Hub

#### M3_Hub_Scripts Overview

- **What it does:** Lists the M3 tools by group with their descriptions and this computer's shortcuts, and runs registered tools. Filter by group or search by tool, description, or shortcut. Use Refresh after changing shortcuts or registering another tool.

#### M3_Hub_Check for Updates

- **What it does:** Compares the installed M3 Tools ReaPack bundle with its latest stable version. **Update Now** (green) runs ReaPack's Synchronize packages, which downloads the repository lists and installs the update (and any other ReaPack updates; pinned packages stay), then says when the new version is in. Can snooze or turn off the "Update available" button that M3 windows show in their title bar; that button is green and bold so it stands out.

#### M3_Hub_Send Feedback

- **What it does:** Sends a bug report, idea, or general feedback to M3 Workflow through Formspree. A message is required; the subject and reply email are optional. Bug reports also include the REAPER version and OS shown in the form.

#### M3_Hub_Script Window Themes
- **Status:** Beta
- **What it does:** build and try alternative looks for the M3 windows.

#### M3_Hub_Global Script Settings
- **Status:** Beta
- **What it does:** settings for every M3 script window, in one place.

#### M3_Hub_Dev Updates Log

- **What it does:** Shows what changed in the M3 scripts, one update at a time, newest first and grouped by tool. Search by tool or change. The newest update starts open.

#### M3_Hub_Clean Up Old Scripts
- **Status:** Beta
- **What it does:** finds old M3 scripts that were installed by hand (for example, files sent before M3 Workflow was on ReaPack) and removes them: each ticked script is taken out of the Action List and its file is moved to `REAPER/M3 Old Scripts Backup/<date and time>/`. Nothing is deleted. Open it once after installing M3 Workflow. Hover tooltips explain the tick boxes, Open Backup Folder and Set Shortcut (switch in the top bar).
