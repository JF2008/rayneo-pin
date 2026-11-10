import SwiftUI

/// Describes the optional diagnostics stored on this Mac.
struct TelemetryDisclosure: View {
    private static let streams: [(name: String, what: String)] = [
        ("imu", "Glasses motion sensor, every sample (~500/s): acceleration, rotation, temperature, the worn sensor, and the head angle and drift estimate computed from them."),
        ("airpods", "AirPods head motion (~25/s) next to the glasses at the same instant, which earbud sent it, and the AirPods calibration's progress and fit."),
        ("frames", "Every frame drawn in the glasses: head angle, prediction, smoothing, zoom, timing and why it was drawn. No image."),
        ("state", "A 20/s overview: connected or not, sensor rates and delays, tracking mode, calibration progress, frame rate."),
        ("events", "Recenters, double taps, calibration steps, connections, AirPods glitches and re-references."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Self.streams, id: \.name) { s in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(s.name).csv").font(.system(.body, design: .monospaced).weight(.semibold))
                    Text(s.what).fixedSize(horizontal: false, vertical: true)
                    Text((Telemetry.headers[s.name] ?? []).joined(separator: ", "))
                        .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("session.json").font(.system(.body, design: .monospaced).weight(.semibold))
                Text("App version, macOS version, Mac model (like Mac15,6), each display's resolution, scale and refresh rate, and this app's own settings.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Never recorded").font(.headline)
                Text("Screen contents or screenshots, window titles, app names, anything you type or the text under the cursor, file names, your name, account or email, AirPods names or Bluetooth addresses, display names, location.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
