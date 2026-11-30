# M3 Tools Test

A test ReaPack repository with one harmless script. It exists to try out installing and updating M3 tools through ReaPack.

## Install

1. Install [ReaPack](https://reapack.com) and, from **Extensions > ReaPack > Browse packages**, install **ReaImGui**.
2. Choose **Extensions > ReaPack > Import repositories...** and paste:
   `https://github.com/mikeiavarone/m3-reapack-test/raw/main/index.xml`
3. In **Browse packages**, search for **M3 ReaPack Testing Script**, right-click it, choose **Install**, and click **Apply**.
4. Run **Script: M3_TEST_ReaPack Testing Script.lua** from the Action List.

The window should say **Install looks good** and show the version. Use **Copy report** to send the results back.

## Update

Choose **Extensions > ReaPack > Synchronize packages**. Run the script again and check that the version changed.

## Remove

In **Browse packages**, right-click the package and choose **Uninstall**. Then remove the repository in **Extensions > ReaPack > Manage repositories**.

The Inter fonts in `M3 Scripts/_Lib/fonts/` are licensed under the SIL Open Font License (`OFL.txt`).
