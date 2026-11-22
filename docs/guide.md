# User guide

## Local builds

Quit RayNeoPin and run `./build.sh --install` from the project folder to update the app in Applications. macOS may ask for Screen Recording permission again after an ad-hoc rebuild. To use an existing local code-signing identity, pass its name in `SIGN_ID` when running `build.sh`.

## Menu and Settings

The menu bar menu keeps the everyday actions: Recenter, Presets, Zoom, Display, Head Tracking, and **Settings…** (⌘,). Each item shows its hotkey on the right. Everything else is in the Settings window:

| Page | Contents |
|---|---|
| General | Live status, quick actions, open at login, developer mode |
| Display | Setup, resolution, side screens, zoom, FOV, curved screen, warmth and brightness |
| Virtual Environments | Choose a scene, resize the desktop, and hide the desktop while looking around |
| Text Clarity | Sharpening style and strength, sampling, pixel lock |
| Head Tracking | Sensor source, AirPods and their calibration progress |
| Anchoring | Lock axes, Smooth Follow, recentering, double tap, screen height |
| Accuracy | Sensor fusion, temperature compensation, calibrations, experimental drift references |
| Performance | Smoothing, prediction, frame pacing, idle frame skipping |
| Shortcuts | Every hotkey |
| Privacy | Permissions and optional local diagnostics |

Choose **Preset → Steady Follow** or press **⌃⌥2** for a screen that softens small shakes and gently follows your viewing direction. It compensates rotations left/right, up/down and sideways. The screen gradually catches up after both small sustained turns and larger movements. Recenter with **⌃⌥R** to place it in front of you immediately.

Under **Anchoring**, the **Follow style** setting selects Steady Follow or Smooth Follow. The dead zone applies to Smooth Follow. Steady Follow manages its own motion filtering and disables competing recentering and pixel snapping controls while active. **⌃⌥F** toggles the selected follow style.

Choose **Preset → Pinned** or press **⌃⌥1**, then look at where you want the screen and press **⌃⌥R**. Pinned holds the screen at that angle. It starts flat by default. In **Settings → Display**, turn on **Curve ultrawide screens** to bend a screen with a 21:9 aspect ratio or wider. The curved screen stays pinned. **Settings → Head Tracking → Steady image** enables extra gyro compensation for small head movements and is on by default. Pinned estimates the small change in eye position when you turn your head about your neck. Leaning or moving your whole body requires recentering because the glasses provide rotation tracking.

## Display setups

Choose a setup under **Display**.

| Setup | Displays in macOS | Desktop | Refresh |
|---|---|---|---|
| **Glasses Screen** (default) | Mac + glasses | 1920×1080 (16:9) | 120 Hz |
| **Glasses Screen Ultrawide** | Mac + glasses | 3840×1080 (32:9), using the glasses' 3D mode | 60 Hz |
| **Virtual Display** | Mac + glasses + virtual | 16:9 following the zoom, 16:10, 21:9, 32:9 or 32:10 | 120 Hz |
| **Mirror** a display or window | unchanged | that display or window | — |

- **Glasses Screen:** you work on the glasses' own desktop, placed above the Mac's screen in the display arrangement. RayNeoPin captures it and redraws it fixed in space. The hardware cursor is hidden while it's over the glasses. RayNeoPin draws its own cursor (current shape, at display rate) on the pinned screen in every setup.
- **Ultrawide:** switches the glasses to side-by-side mode, so macOS sees one 3840×1080 display. It is rendered once per eye, as a screen twice as wide as your field of view. The glasses only offer 32:9 here.
- **Virtual Display:** a separate virtual monitor. The glasses' own display is kept off-limits to the cursor, and any window macOS puts there is moved to the virtual monitor; this needs Accessibility permission. Set its size under **Resolution**:
  - *Crisp* (default): desktop pixels map 1:1 to glasses pixels at any zoom.
  - 16:9, 16:10, or ultrawide 21:9 / 32:9 / 32:10 (e.g. 3840×1200), all at 120 Hz. An ultrawide screen is wider than your field of view: turn your head, or zoom out to fit it.
  - *Manual*: pick the mode in **System Settings › Displays › RayNeoPin Display**, where every mode is listed.

  Picking a resolution switches to this setup.

## Virtual environments

Choose a scene in **Settings → Virtual Environments**. **Moonveil Grove** is a forest clearing with a gateway to a mountain kingdom. **Orbital Observatory** is a station with a view of a ringed planet. Both are 16K panoramas. **Lakeside Night** is an 8K photograph.

Turn your head to explore the scene. Recentering the desktop keeps its orientation independent of the landscape. Use **Desktop size** or **⌃⌥I / ⌃⌥O** to resize the floating display. RayNeoPin remembers the size separately from your normal desktop zoom.

Use **Hide desktop** or **⌃⌥H** to pause capture and see the scene by itself. Press **⌃⌥H** again to bring your desktop back. Choose **Turn Off** to exit the environment.

Lakeside Night is by Greg Zaal and Jarod Guest (CC0). Moonveil Grove uses Greg Zaal’s Mossy Forest photograph (CC0). The star field in Orbital Observatory is from the NASA/Goddard Space Flight Center Scientific Visualization Studio.

## Head tracking

Choose under **Head Tracking**.

| Source | Use |
|---|---|
| **Glasses Only** (default) | The glasses’ wired IMU for motion, with calibrated compass correction in Pinned |
| **Glasses + AirPods** | The glasses’ wired IMU for motion, with AirPods heading to reduce yaw drift |
| **AirPods Only** | The AirPods' attitude only. Higher latency (~25 Hz over Bluetooth), extrapolated to the display time |

**AirPods** lists your paired headphones with their model and head-tracking support. Head tracking works on AirPods Pro (all), AirPods 3 and 4, AirPods Max and Beats Fit Pro. Picking one connects it and makes it the sound output, because CoreMotion follows the current output.

The AirPods calibrate with a short guided movement, shown in the glasses on a bar that fills outward from the center:

1. Turn your head to the left, then to the right.
2. Look up, then down.

Each side only fills as far as the glasses and the AirPods agree you turned, so a glitch or a bud adjusting in your ear can't fill it. Each finished side plays a sound: left and right come from that ear, up is higher, down is lower. A chime marks the end. The result is saved per pair and per earbud; **Recalibrate AirPods** starts over.

**When the AirPods aren't available** (another device such as your iPhone has them, they're in their case, or they aren't the sound output), the glasses show a short notice, *Glasses head tracking only*, with the reason, and tracking continues with the glasses. RayNeoPin doesn't take them back on its own: watch something on your iPhone with them and they stay there. To use them for tracking again, recenter (⌃⌥R or a double tap) or put the glasses on, which recenters too: RayNeoPin makes them this Mac's output and plays a short chime as media, registered as Now Playing for its length. That is the signal macOS's own automatic switching acts on (the same as pressing play on the Mac), so the AirPods move here even from an iPhone playing music. A plain notification sound wouldn't: macOS never moves AirPods for those. It needs **Connect to This Mac: Automatically** in the AirPods' Bluetooth settings. **Bring AirPods Back to This Mac** in the menu does the same. A notice says when AirPods tracking resumes. Turn this off under Settings › Head Tracking.

## Calibration

**Compass.** In **Settings → Head Tracking**, choose **Calibrate Compass…** while wearing the glasses. Stay in one spot and look slowly left, right, up and down over the 20-second countdown. In **Pinned** with **Glasses Only**, the app compares the compass and gyro before correcting slow sideways drift. If the magnetic field turns while the glasses are still, the screen keeps its heading. Looking away and back briefly preserves verified drift correction. Recenter to choose a new pin. Existing compass and gyro calibrations work with this tracking.

**Gyro (glasses on a table).** The glasses turn their display off when not worn. RayNeoPin disables the proximity sensor for the duration, so the IMU keeps streaming, then restores it.

1. Place the glasses flat on a table with USB-C connected. In **Settings → Head Tracking**, choose **Calibrate 3 s…** or **Calibrate 30 s…**. Use the longer option for slow drift after the glasses have warmed up in use.
2. Leave the glasses still until the chime. If they move, the countdown restarts. The app gives the attempt up to 90 seconds.
3. A chime confirms the new calibration was saved. If the attempt times out or the glasses disconnect during sampling, RayNeoPin keeps the previous calibration.

The bias is saved and refined automatically whenever the glasses are at rest.

**Turn sensitivity (⌃⌥G).** Look at something, press ⌃⌥G, turn around once, look at it again and press ⌃⌥G. It refuses if the turn wasn't whole.

**FOV.** If the screen slides with your turn, adjust with ⌃⌥L / ⌃⌥K. The Air 4 Pro default is 46° diagonal.
