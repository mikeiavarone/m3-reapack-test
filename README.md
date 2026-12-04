# M3 Workflow (beta)

REAPER scripts for setting up sessions, editing, organizing, rendering, staying focused and writing MIDI, with one shared look. This is a beta for testers: tools marked **(Beta)** are still being built, and things may change between updates.

## Install

1. Install **ReaPack** if you don't have it: [reapack.com](https://reapack.com). Restart REAPER.
2. In REAPER, choose **Extensions → ReaPack → Import repositories…** and paste this link:

   ```
   https://github.com/mikeiavarone/m3-reapack-test/raw/main/index.xml
   ```

3. Choose **Extensions → ReaPack → Browse packages…**, search for **M3 Workflow**, right-click it and choose **Install**. Also install **ReaImGui** (and **SWS**, which Multiple Preset Render needs) if you don't have them. Click **Apply**.
4. Open the **Action List** and search for **M3**. Start with **Script: M3_Hub_Scripts Overview.lua**: it lists every tool with what it does, its shortcut and a **Run** button. Add shortcuts or toolbar buttons for the tools you use.

## Updates

- An M3 window shows **Update available** in its title bar when there's a new version. You can also run **M3_Hub_Check for Updates**.
- To update, open **Browse packages**, right-click **M3 Workflow**, choose **Update**, then **Apply**. This updates only M3 Workflow. **Synchronize packages** works too, but it also updates everything else you've installed through ReaPack.
- GitHub can take up to 5 minutes to show a new version. If an update you were told about is missing, choose **Refresh repositories** in Browse packages and try again.
- **M3_Hub_Dev Updates Log** shows what changed in each update.
- Your shortcuts and toolbar buttons keep working after an update.

## Feedback

Click the speech bubble in the title bar of any M3 window, or run **M3_Hub_Send Feedback**. Pick the tool (or General / Other), write what happened, and send. Sending works on macOS.

## MIDI writing shortcuts (optional)

**Toggle Draw Mode** (B) and **Duplicate Selected Notes** (Cmd+D) are installed in the MIDI Editor section of the Action List. For the full Ableton-style shortcut set:

1. Download [M3 MIDI Writing (macOS).ReaperKeyMap](<presets/M3 MIDI Writing (macOS).ReaperKeyMap>).
2. Back up your shortcuts first: **Actions → Show action list → Key map… → Export all…**.
3. In the Action List, set the section to **MIDI Editor**, choose **Key map… → Import shortcuts/custom actions, ignore other sections…**, and pick the file.
4. In the MIDI Editor section, find **M3_MIDI_Toggle Draw Mode** and **M3_MIDI_Duplicate Selected Notes** and use **Add** to give them **B** and **Cmd+D**.

## Requirements

- REAPER 7 on macOS. Windows and Linux aren't tested yet.
- ReaPack and ReaImGui 0.10 or newer. SWS for Multiple Preset Render.

## License

© Mike Iavarone. All rights reserved. See [LICENSE](LICENSE). The Inter font in `M3 Scripts/_Lib/fonts` is under the SIL Open Font License (`OFL.txt`).
