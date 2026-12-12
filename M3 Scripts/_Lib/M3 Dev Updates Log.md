# M3 Dev Updates Log

What changed in the M3 scripts, newest first. The Dev Updates Log window in M3 Hub shows this file.

How to add an update: put a new `## ` heading at the top, with the date (and the release version, once there is one, like `## 1.2.0 · 2026-12-10`). Under it, a `### ` heading per tool (or `### General`) and one `- ` line per change, written for the people using the tools.

## 0.5.4 · 2026-12-11

### Region Stem Export Manager and Track Stem Export Manager
- The three export buttons now look alike, with none of them highlighted in blue. A button turns blue while your mouse is over it.

### Track Stem Export Manager
- New **Buses** rows above the Stems list: click **+ Add bus** and pick a mix bus or folder track (like "Track 54 — Mix Bus"), as many as you need, and it selects the tracks inside them for you, ready to export. Choose **Children** for just the tracks directly under each bus, or **Every track** for every individual layer inside, sub-folders included. The buses are saved with the project. If you change the selection by hand, **Select again** puts the buses' tracks back. All the other options, like skipping and removing silent stems, work as before.

### Multiple Preset Render, Region Stem Export Manager and Track Stem Export Manager
- The file list at the bottom (Check Output Files / Preview, and Last render / Last export) is gone, so the windows take less space. The line under the buttons still tells you how many files were written, skipped or missing.

### All M3 windows
- Checkboxes are a bit smaller, so they sit more neatly next to their labels and the rest of each row. Project Health Monitor's checkboxes now match the others.

### Global Script Settings (new, Beta)
- New in M3 Hub: **Global Script Settings**, for settings that apply to every M3 window.
- M3 windows no longer dock: any you had docked float again. If you want docking back, tick **Allow docking script windows** there. Piano Roll's own Dock button still works.

## 0.5.3 · 2026-12-11

### Track Stem Export Manager (new, Beta)
- New in M3 Render: **Track Stem Export Manager**, for sessions where everything sits under one mix bus and you want each layer track as its own stem. It works just like Region Stem Export Manager, but the stems are **the tracks you have selected** in REAPER: select the folder items (the assets) and the tracks, then export.
- Every option from Region Stem Export Manager is there, including skipping likely silent files and skipping the stem when an asset has only one, which keeps the file count down when most layers only play in some assets.
- The first time you open it, it's set up like the team's manual process: Regions + matrix, skip likely silent files, remove stems that came out silent, and stems named `Asset_STEM_Track`.

### Region Stem Export Manager and Track Stem Export Manager
- New option: **Remove stems that came out silent**. REAPER's "likely silent" check still renders a stem when its track has blank MIDI or silent audio items (handy as visual placeholders), so you got empty stems to delete by hand. This checks each stem's real level after the export and deletes the silent ones. Only stems this export just wrote are touched, never the asset files.
- **Skip the stem when an asset has only one** now also works with that option: once the silent stems are removed, an asset left with one stem loses that one too.

## 0.5.2 · 2026-12-11

### Region Stem Export Manager
- New option: **Skip files that are likely silent**, REAPER's own render option. A stem with no audio items over an asset's range isn't written, so you don't get empty stem files. REAPER decides this from the items, not by listening: a track whose sound comes only from a synth, FX or sends counts as silent too. After an export the window says how many files were skipped.
- New option under it: **Skip the stem when an asset has only one**. When only one of an asset's stems has sound, that stem is the same as the asset's own file, so it isn't exported (the asset's file still is). No more deleting those by hand.
- New options: **Close this window when done** and **Open render folder when done**, like in Multiple Preset Render.
- The **Assets** list at the top now folds up like the file list: click its heading.

## 0.5.1 · 2026-12-11

### Track folder actions
- **Move Selected Tracks Up a Folder Level** now comes in two versions. **- Above Parent** (new) puts the track just above its folder track: a track inside track 30 lands right above track 30. **- Below Parent** is the one from 0.5.0, which puts it just below the folder. If you gave the old one a shortcut, set it again on the version you want.

## 0.5.0 · 2026-12-11

### Script Window Themes (new, Beta)
- New in M3 Hub: **Script Window Themes**, for trying different looks for the M3 script windows (not REAPER's own theme). It comes with Mac-style Light, Mac-style Dark, Plugin-style and High Contrast, next to M3 Default.
- Click a theme to preview it in Script Window Themes, with a sample of every kind of button, slider and list. **Use for all M3 windows** switches every M3 window to it, and open windows change within a second. **Back to M3 Default for all windows** undoes it.
- **Edit** changes any colour, the text sizes, the rounding and spacing, and the font (Inter, or your computer's own interface font). Save your version under My themes.

### Check for Updates
- **Update Now** now installs the update: it runs ReaPack's Synchronize packages, which fetches the latest list and installs the new version (and any other ReaPack updates you have), then tells you when it's done. Before, it only opened ReaPack's package browser, where the new version often didn't show yet.
- The **Update available** button in the top bar of M3 windows is now green and bold, so it's easier to spot.

### Track folder actions (new, Beta)
- **Add Child Track to Selected Track:** adds a new track inside the selected track, at the bottom of its folder, and selects it. A track that isn't a folder yet becomes one.
- **Add Child Track to Selected Track with Parent Color:** the same, but the new track takes the folder track's color instead of your default track color.
- **Move Selected Tracks Up a Folder Level:** takes the selected track (and anything inside it) out of its folder and puts it just below that folder. Handy for turning a subfolder into a folder of its own.
- **Move Selected Tracks Down a Folder Level:** puts the selected track (and anything inside it) into the track above it, at the bottom. That track becomes a folder if it wasn't one.
- All four work on several selected tracks at once, and one Undo puts everything back.

### Region Stem Export Manager (new, Beta)
- New in M3 Render: exports every selected asset built with an NVK folder item, together with its stems. Each asset gets its own render, and each stem you pick (Music, Water, Magic…) renders over exactly the same stretch of time as its folder item. So every file of an asset is the same length and lines up in the client's session, with leading and trailing silence kept.
- Pick the stem tracks from dropdowns that show the real track numbers ("Track 37 — Music"). Unnamed tracks are hidden by default. It warns you if one chosen track is inside another, because its sound would then be in both stems.
- **Export Assets**, **Export Stems** or **Export Assets + Stems**. Choose whether each stem goes through the master (mix bus and reverb returns included) or is just the track's own output.
- The assets go in your render folder and their stems in a **Stems** folder inside it. You can also give each asset its own folder inside Stems. The render folder is the same Directory Multiple Preset Render uses for the project, so you don't have to enter it twice.
- **Preview** lists every file before anything renders. Afterwards your render settings, selection and regions are exactly as they were.

## 0.4.0 · 2026-12-10

### Markers Generator and Markers Generator with Headers and Spacers
- They remember your setup for each project. After you add markers, open the window again in the same project and your pasted assets, counts and options are back, so you can fix a mistake without pasting everything again.
- New **Delete & Replace Current Markers** button, next to Add Markers to Project. It deletes every marker already in the project (regions stay) and adds the new ones in one step. It asks first and tells you how many markers it will delete, and one Undo brings the old ones back. Handy for fixing markers you made earlier, or for a session that came with markers already in it.

### Floating Notes (new, beta)
- A notepad and thought inbox for REAPER, in the Focus group. Type a thought and press Cmd/Ctrl+Enter to capture it. You can tag and categorize thoughts, archive them, search them, keep a free scratchpad, and export to Markdown. Notes can belong to the project or be the same everywhere.

### Pomodoro Timer
- Three new actions for shortcuts and toolbar buttons: "Pomodoro Timer - Start or Pause" (its button stays lit while the timer runs), "Pomodoro Timer - Reset" and "Pomodoro Timer - Skip". Start or Pause opens the timer if it's closed.
- New setting **Focus only (no breaks)**, under Durations: each focus session is followed straight by the next one. Turn it on during a break and the timer goes straight back to focus.

### Multiple Preset Render
- The Directory is now saved in each project, so every project remembers its own render folder. (It used to be one folder for all of REAPER.)
- Click the arrow on the Output Files or Last Render heading to fold the file list away, and again to bring it back.
- Two new options under the jobs: "Close this window when done" closes the window once every file is written, and "Open render folder when done" opens the folder the files went to.

## 0.3.0 · 2026-12-08

### General
- Hover tooltips: in Move or Copy Items to Markers, Pitch Mode Menu and Clean Up Old Scripts, hold the mouse over a button or option to see what it does. To turn them off (in every M3 window at once), click the "i" in the window's top bar.

### Move or Copy Items to Markers
- New "Top of folder" checkbox under Tracks. Select any track in a folder and the items land on that folder's first track, keeping their spacing.

### Pitch Mode Menu Dropdown
- New in M3 Edit (Beta): a quick menu at the mouse to pick the pitch algorithm or turn "Preserve pitch when changing rate" on or off for the selected items, in one click. For an algorithm's options, use Pitch Mode Menu.

## 0.2.0 · 2026-12-07

### Clean Up Old Scripts
- New in M3 Hub (Beta): finds old M3 scripts you added by hand and removes them from the Action List, moving the files to a backup folder. Open it once after installing M3 Workflow through ReaPack.

### Pitch Mode Menu
- New in M3 Edit (Beta): a small window to set the pitch algorithm, its options and "Preserve pitch when changing rate" on the selected items, without opening Item Properties. Algorithms are on the left, their options on the right, with a search box for long lists.

## 0.1.0 · 2026-12-03

### M3 Workflow
- First beta release: every M3 tool in one ReaPack package. Tools marked (Beta) are still being built.
- Open M3 Scripts Overview to see every tool, its shortcut and a Run button.
- Use Send Feedback (the speech bubble in any M3 window) to report bugs and ideas.

### Scripts Overview
- Tools that are still being built now show "(Beta)" after their name.

### Dev Updates Log
- New window in M3 Hub that lists what changed in each update.

### Send Feedback
- The script menu lists every M3 tool, after General / Other.

### Project Health Monitor
- Files outside the project folder are grouped, one warning per folder, instead of one per file.
- The list updates by itself a second after you stop editing. Click Scan project after changing files on disk.
- Findings about an item now have a Select item button that selects it and moves the cursor there.
- Moved to M3 Focus (Beta).

### Pomodoro Timer
- Skipping a focus session no longer counts it toward today's total or the next long break.
- If the computer sleeps or REAPER stalls for more than 10 minutes, the timer pauses instead of racing ahead.
- Today's count resets at midnight while the window is open.

### Toggle Low Pass Filter (Beginning, Ending, Both)
- A mixed selection now ends up all on or all off, decided by the first selected item.
- The Beginning Fade toggle no longer stops with an error on some items.

### Combine Render Selected Items to New Item
- Items on several tracks now combine into one mixed item.
- A time selection no longer stretches the result.

### MIDI tools
- Toggle Draw Mode, Duplicate Selected Notes and Piano Roll moved to the new M3 MIDI group (Beta).

## 2026-12-02

### General
- Scripts are sorted into groups: Setup, Edit, Organize, Render, Focus, MIDI and Hub. Your shortcuts and toolbar buttons still work.
- Scripts Overview, Check for Updates and Send Feedback moved into M3 Hub.

### To Do List
- New: a checklist window with optional sections. One list is saved with the project, the other is the same in every project.
- Pressing Esc to close a menu no longer closes the whole window.

### Move or Copy Items to Markers
- Renamed from Items to Marker.

### Delete Parent Track MIDI Item if Children Tracks are Empty
- Renamed from Delete Parent MIDI If Children Empty.

## 2026-12-01

### Move Selected Items To Fewest Tracks
- Items keep their top-to-bottom order.
- New version that keeps muted items apart: Move Selected Items To Fewest Tracks - Separate Muted Items.

## 2026-11-30

### Pomodoro Timer
- New: a focus timer with short and long breaks, reminders, sounds and a keep-on-top pin.

### Sort Selected Items By Starting Position Across Tracks
- Crossfaded items stay together in all three staircase sorts.

## 2026-11-28

### Project Health Monitor
- New: scans the project for missing media, offline FX, duplicate region names and sample-rate mismatches (Beta).

## 2026-11-27

### Piano Roll
- New: a piano roll window with expression lanes, triplets, note filters and velocity ramps (Beta).

## 2026-11-26

### Multiple Preset Render
- Render job presets are kept after REAPER restarts.
- Each job's preset can be edited.
- Checks before rendering, and a simpler window.

### M3 Hub
- New: Scripts Overview lists every M3 tool with its shortcut and a Run button.
- New: Check for Updates, and an update notice in M3 windows.
- New: Send Feedback, also reachable from M3 windows.

### Batch Color Markers
- Simpler controls.

## 2026-11-25

### Multiple Preset Render
- Rebuilt around real REAPER render presets, with all-settings and Jobs presets.

### Batch Color Markers
- Header and demo modes, alphabetical modes and a Presets tab.

### Markers Generator and Markers Generator with Headers and Spacers
- New M3 look. Section headers ($) and subheaders (%) in Headers and Spacers.

### Move Selected Items To Fewest Tracks
- Never leaves overlapping items.

### Move or Copy Items to Markers
- New (as Items to Marker): move or copy selected items to one or several markers.

## 2026-11-24

### Markers Generator
- New: Reaper Markers Generator V2 rebuilt inside REAPER, as a window.

### Markers Generator with Headers and Spacers
- New: Markers Generator plus group lines (!, @, #) and an Add spacers option, to lay out the whole session.

### General
- The M3 scripts were collected into one place, and two broken scripts were fixed.
