# Privacy

Diagnostic recording is **off by default**. Turn it on in **Settings › Privacy** to record motion and timing while diagnosing drift or tracking glitches. Recordings stay in `~/Library/Logs/RayNeoPin`. The same settings page lists the recorded fields and lets you find or delete the files.

- Recorded: glasses and AirPods motion samples, frame timings, calibration progress, events such as recenters, the app and macOS versions, the Mac model, display resolutions, and this app's settings.
- Never recorded: screen contents, window titles, app names, anything you type, file names, your name or account, AirPods names or Bluetooth addresses, display names, location.

Run `python3 tools/analyze_telemetry.py` from the project folder to summarize the newest recording and write a local HTML report. You can also pass a session folder or a previously saved zip.
