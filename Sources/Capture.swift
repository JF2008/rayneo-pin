// ScreenCaptureKit capture of a display or window into a single "latest frame" slot.

import CoreMedia
import CoreVideo
import os
import ScreenCaptureKit

enum Source: Equatable {
    case display(CGDirectDisplayID)
    case window(CGWindowID)
}

@MainActor final class Capture: NSObject, SCStreamOutput, SCStreamDelegate {
    var onError: ((String) -> Void)?
    var onStarted: (() -> Void)?
    /// Window numbers of our own windows, excluded from display captures.
    var ownWindowIDs: () -> [CGWindowID] = { [] }
    private(set) var source: Source?
    private var stream: SCStream?
    private var resting = true
    private var shuttingDown = false
    private var revision = 0
    private var operation: Task<Void, Never>?
    private let queue = DispatchQueue(label: "capture", qos: .userInteractive)

    private struct Frames {
        var streamID: ObjectIdentifier?
        // Holding the buffer keeps ScreenCaptureKit from recycling its IOSurface while we draw it.
        var latest: CVPixelBuffer?
        var serial = 0
        // Areas that changed since the previous frame was taken, in pixels. Nil means everything.
        var dirty: CGRect?
        var pointScale = 1.0
    }
    private let frames = OSAllocatedUnfairLock(uncheckedState: Frames())

    /// Changes on incoming frames and when the last frame is cleared.
    nonisolated func latestSerial() -> Int {
        frames.withLockUnchecked { $0.serial }
    }

    nonisolated func takeFrame(after serial: Int, force: Bool) -> (buffer: CVPixelBuffer?, serial: Int, dirty: CGRect?)? {
        frames.withLockUnchecked { frames in
            guard frames.serial != serial || force else { return nil }
            let frame = (frames.latest, frames.serial, frames.dirty)
            if frames.latest != nil { frames.dirty = .null }
            return frame
        }
    }

    private func clearFrames() {
        frames.withLockUnchecked { frames in
            if frames.latest != nil { frames.serial &+= 1 }
            frames.streamID = nil
            frames.latest = nil
            frames.dirty = nil
        }
    }

    /// Filter and pixel size for a source, from the current window list.
    private func makeFilter(_ source: Source, for request: Int) async throws -> (SCContentFilter, CGSize, points: CGFloat)? {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard request == revision else { return nil }
        switch source {
        case .display(let id):
            guard let display = content.displays.first(where: { $0.displayID == id })
            else { onError?("Display \(id) is not available for capture"); return nil }
            // Never capture our own windows: when the source is the glasses' own display, our
            // rendering sits on top of exactly what we capture. ScreenCaptureKit doesn't tie a
            // menu-bar app's windows to the app, so match them by window number.
            let ours = Set(ownWindowIDs())
            let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { ours.contains($0.windowID) })
            let mode = CGDisplayCopyDisplayMode(id)
            return (filter, CGSize(width: mode?.pixelWidth ?? display.width, height: mode?.pixelHeight ?? display.height), CGFloat(display.width))
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id })
            else { onError?("That window no longer exists"); return nil }
            return (SCContentFilter(desktopIndependentWindow: window), CGSize(width: window.frame.width * 2, height: window.frame.height * 2), window.frame.width)
        }
    }

    func start(_ source: Source) {
        guard !shuttingDown else { return }
        self.source = source
        reconcile()
    }

    func setResting(_ on: Bool) {
        guard !shuttingDown, resting != on else { return }
        resting = on
        reconcile()
    }

    func clearSource() {
        source = nil
        reconcile()
    }

    func shutDown() {
        guard !shuttingDown else { return }
        shuttingDown = true
        clearSource()
    }

    func waitForShutdown() async {
        await operation?.value
    }

    private func reconcile() {
        revision &+= 1
        clearFrames()
        // Only one worker owns start/stop. A cancelled request may still be starting in
        // ScreenCaptureKit, so let it finish and stop that stream before allowing another.
        guard operation == nil else { return }
        operation = Task {
            defer { operation = nil }
            var handled = revision
            repeat {
                handled = revision
                await closeStream()
                if handled == revision, !shuttingDown, !resting, let source {
                    await openStream(for: source, request: handled)
                }
            } while handled != revision
        }
    }

    private func openStream(for source: Source, request: Int) async {
        do {
            guard let (filter, captured, points) = try await makeFilter(source, for: request),
                  request == revision else { return }
            var size = captured
            let cap = 3840.0
            if size.width > cap { size = CGSize(width: cap, height: (size.height * cap / size.width).rounded()) }

            let config = SCStreamConfiguration()
            config.width = Int(size.width)
            config.height = Int(size.height)
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.colorSpaceName = CGColorSpace.sRGB
            config.minimumFrameInterval = CMTime(value: 1, timescale: 120)
            config.queueDepth = 4
            // For displays we draw the cursor ourselves (smoother, and it works while the hardware
            // cursor is hidden over the glasses); a single window keeps the captured one.
            if case .window = source { config.showsCursor = true } else { config.showsCursor = false }
            config.scalesToFit = true

            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            self.stream = stream
            do {
                try await stream.startCapture()
            } catch {
                if self.stream === stream { self.stream = nil }
                throw error
            }
            guard request == revision, self.stream === stream else { return }
            frames.withLockUnchecked {
                $0.streamID = ObjectIdentifier(stream)
                $0.pointScale = size.width / max(points, 1)
                $0.dirty = nil
            }
            onStarted?()
        } catch {
            if request == revision { onError?("Capture: \(error.localizedDescription)") }
        }
    }

    private func closeStream() async {
        guard let stream else { return }
        var logged = false
        while self.stream === stream {
            do {
                try await stream.stopCapture()
                self.stream = nil
            } catch {
                if !logged {
                    NSLog("RayNeoPin: retrying screen capture stop: %@", error.localizedDescription)
                    logged = true
                }
                // Keep ownership while stopping; the delegate may also confirm it has stopped.
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// A fullscreen app on another Space can leave the stream "frozen": frames keep arriving as
    /// complete but show a stale image. Re-applying the filter in place fixes it without the
    /// black flash of a restart (rokid-spatial's finding). Called on Space changes.
    func refreshFilter() async {
        let request = revision
        guard operation == nil, let stream, let source,
              let (filter, _, _) = try? await makeFilter(source, for: request),
              request == revision, self.stream === stream else { return }
        try? await stream.updateContentFilter(filter)
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let pb = CMSampleBufferGetImageBuffer(sb)
        else { return }
        // Changed areas, in points; scaled up (and padded), so a wrong guess only copies more.
        let rects = (attachments.first?[.dirtyRects] as? [NSDictionary])?.compactMap { CGRect(dictionaryRepresentation: $0) }
        frames.withLockUnchecked { frames in
            guard frames.streamID == ObjectIdentifier(stream) else { return }
            frames.latest = pb
            frames.serial &+= 1
            if let rects, let dirty = frames.dirty {
                let scale = frames.pointScale
                frames.dirty = rects.reduce(dirty) {
                    $0.union(CGRect(x: $1.minX * scale, y: $1.minY * scale, width: $1.width * scale,
                                    height: $1.height * scale).insetBy(dx: -4, dy: -4))
                }
            } else {
                frames.dirty = nil
            }
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard self.stream === stream else { return }
            self.stream = nil
            clearFrames()
            if !resting, !shuttingDown, (error as? SCStreamError)?.code != .userStopped {
                onError?("Capture stopped: \(error.localizedDescription)")
            }
        }
    }
}
