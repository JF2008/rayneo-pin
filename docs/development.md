# Development

Run these commands from the local checkout with Xcode or the Command Line Tools installed.

```bash
./build.sh && open RayNeoPin.app
```

| Path | Contents |
|---|---|
| `Sources/IMU.swift` | HID protocol, fusion, bias, pose history |
| `Sources/Headphones.swift` | AirPods motion, calibration, device picker |
| `Sources/Renderer.swift` | Metal renderer, pose pipeline, developer overlay |
| `Sources/Overlay.swift` | The SwiftUI message card used in the glasses and on the Mac |
| `Sources/SettingsWindow.swift` | Settings window |
| `Sources/Telemetry.swift`, `Sources/Privacy.swift` | Local diagnostics and privacy disclosure |
| `Sources/RenderLab.swift` | Offscreen text-clarity scoring |
| `tests/main.swift` | Local logic tests for fusion, filters and AirPods calibration |
| `tools/analyze_telemetry.py` | Telemetry report |
| `Sources/Displays.swift` | Glasses display, virtual display, arrangement, cursor |
| `Sources/Capture.swift` | ScreenCaptureKit capture |
| `Sources/App.swift` | Menu, settings storage, setups and calibration |
| `tools/probe.swift` | Raw HID dump |

## Local checks

```zsh
mkdir -p .build
sources=(Sources/*.swift)
swiftc -swift-version 5 -target arm64-apple-macosx14.0 -import-objc-header Sources/CGVirtualDisplay.h \
  "${sources[@]:#Sources/main.swift}" tests/main.swift -o .build/logic-tests
./.build/logic-tests
```

If the default SDK cannot build SwiftUI, set `SDKROOT` to a compatible SDK already installed on this Mac for both the build and the tests.

Command-line flags:

| Flag | Output |
|---|---|
| `--imu-test` | Fused orientation and AirPods yaw in the terminal |
| `--list-headphones` | Paired AirPods, their model and head-tracking support |
| `--render-lab [dir]` | Text-clarity scores and crops for every readability option |
| `--settings-snapshot <dir>` | PNGs of every Settings page and message card |
| `RAYNEOPIN_DEBUG=1` | Lets screenshots capture the glasses window |

Open work:

- Magnetometer fusion for absolute heading.
- A signed, notarized release.
- Reports from other RayNeo models.

See [CONTRIBUTING.md](../CONTRIBUTING.md).
