// Local logic tests on simulated sensor data. See docs/development.md for the build command.

import Foundation
import simd

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print((ok ? "PASS " : "FAIL ") + what)
    if !ok { failures += 1 }
}

let deg = Double.pi / 180
let g = SIMD3<Double>(0, 9.81, 0)

do {
    var wear = GlassesWear()
    check(!wear.isWorn(at: 0), "screen capture starts in the resting state")
    wear.observe(1200, at: 0)
    wear.observe(1200, at: 0.5)
    check(!wear.isWorn(at: 0.5), "glasses on a table do not enable capture")
    wear.observe(16_000, at: 1)
    check(!wear.isWorn(at: 1.1), "a single proximity spike cannot enable capture")
    wear.observe(16_000, at: 1.31)
    check(wear.isWorn(at: 1.31), "confirmed wear enables capture")
    wear.observe(1200, at: 1.5)
    wear.observe(1200, at: 1.81)
    check(!wear.isWorn(at: 1.81), "taking the glasses off disables capture")
    wear.observe(16_000, at: 2)
    wear.observe(16_000, at: 2.31)
    check(wear.isWorn(at: 2.31) && !wear.isWorn(at: 3.32), "missing sensor updates disable capture")
    wear.observe(16_000, at: 3.4)
    check(!wear.isWorn(at: 3.4), "capture requires fresh wear confirmation after a sensor gap")
}

/// Feeds `seconds` of 500 Hz samples for a true orientation path; returns the last true orientation.
@discardableResult
func simulate(_ f: inout Fusion, seconds: Double, bias: SIMD3<Double>, temperature: (Double) -> Double = { _ in 30 },
              start: Double = 0, noise: Double = 0, rate: (Double) -> SIMD3<Double>, truth: inout simd_quatd, tick: inout UInt32) -> simd_quatd {
    var t = start
    let dt = 0.002
    while t < start + seconds {
        let w = rate(t)
        let l = simd_length(w) * dt
        if l > 0 { truth = simd_normalize(truth * simd_quatd(angle: l, axis: w / simd_length(w))) }
        var acc = truth.inverse.act(g)
        if noise > 0 { acc += SIMD3(Double.random(in: -noise...noise), Double.random(in: -noise...noise), Double.random(in: -noise...noise)) }
        tick &+= 20
        f.update(acc: acc, gyro: w + bias, temperature: temperature(t), tick: tick)
        t += dt
    }
    return truth
}

func tilt(_ a: simd_quatd, _ b: simd_quatd) -> Double {
    // Angle between the "up" each orientation implies (pitch/roll error, ignoring yaw).
    let ua = a.inverse.act(SIMD3(0, 1, 0)), ub = b.inverse.act(SIMD3(0, 1, 0))
    return acos(max(-1, min(1, simd_dot(ua, ub))))
}

// 1. Rest detection learns a small bias (complementary).
do {
    var f = Fusion(bias: .zero)
    var truth = simd_quatd.identity
    var tick: UInt32 = 0
    let bias = SIMD3(0.1, 0.3, -0.2) * deg
    simulate(&f, seconds: 30, bias: bias, rate: { _ in .zero }, truth: &truth, tick: &tick)
    check(simd_length(f.bias - bias) < 0.03 * deg, String(format: "rest bias learned (error %.3f °/s)", simd_length(f.bias - bias) / deg))
}

// Slow yaw has constant gravity and can look like rest. While worn it must stay real motion.
do {
    var f = Fusion(bias: .zero)
    var tick: UInt32 = 0
    for _ in 0..<10_000 {
        tick &+= 20
        f.update(acc: g, gyro: SIMD3(0, 0.35 * deg, 0), temperature: 36, tick: tick, allowRestBias: false)
    }
    check(abs(degrees(f.q.yawPitch.yaw) - 7) < 0.05 && f.bias == .zero && f.temperature.isEmpty,
          "slow turns while worn do not contaminate the resting bias or temperature model")

    let actualBias = SIMD3(0, 0.15 * deg, 0)
    f.referenceBias = SIMD3(0, 0.10 * deg, 0)
    for _ in 0..<15_000 {
        tick &+= 20
        f.update(acc: g, gyro: actualBias, temperature: 36, tick: tick)
    }
    check(simd_length(f.bias - actualBias) < 0.01 * deg && abs(f.omega.y + 0.10 * deg) < 0.01 * deg,
          "resting glasses learn their own bias while applying a separate temporary reference")
}

// Table calibration only replaces the bias after a complete, uninterrupted sample window.
do {
    let previousBias = SIMD3(0.02, -0.03, 0.01) * deg
    let actualBias = SIMD3(0.01, 0.02, -0.01) * deg
    var f = Fusion(bias: previousBias)
    var tick: UInt32 = 0
    f.update(acc: g, gyro: actualBias, temperature: 37, tick: tick)

    func feed(_ count: Int, yawOffset: Double = 0, noise: Double = 0.08) {
        for _ in 0..<count {
            tick &+= 20
            let jitter = (tick / 20).isMultiple(of: 2) ? noise : -noise
            let gyro = actualBias + SIMD3(0, (yawOffset + jitter) * deg, 0)
            f.update(acc: g, gyro: gyro, temperature: 37, tick: tick)
        }
    }

    f.calibrateOnTable(.quick)
    feed(1500)
    check(f.state == .ready && f.tableCalibrationSucceeded && simd_length(f.bias - actualBias) < 1e-8,
          "quick gyro calibration still finishes after 3 seconds of valid samples")

    f.bias = previousBias
    f.calibrateOnTable(.extended)
    feed(1500, yawOffset: 0.018)
    feed(13499, yawOffset: -0.002)
    let stillMeasuring: Bool
    if case .calibratingOnTable = f.state { stillMeasuring = true } else { stillMeasuring = false }
    check(stillMeasuring && !f.tableCalibrationSucceeded && f.bias == previousBias,
          "extended calibration keeps the previous bias until all 30 seconds are sampled")
    feed(1, yawOffset: -0.002)
    check(f.state == .ready && f.tableCalibrationSucceeded && simd_length(f.bias - actualBias) < 1e-8,
          "extended calibration averages all 15,000 samples and replaces the bias once")

    f.calibrateOnTable(.extended)
    feed(14500)
    feed(500, yawOffset: 0.25)
    check(f.state == .calibratingOnTable(0) && !f.tableCalibrationSucceeded,
          "extended calibration restarts when a slow movement shifts the gyro average")
    feed(14500)
    tick &+= 1_000
    f.update(acc: g, gyro: actualBias, temperature: 37, tick: tick)
    check(f.state == .calibratingOnTable(0), "a gap in gyro reports restarts the stillness countdown")
    feed(500)
    f.resetAfterDisconnect()
    check(f.state == .ready && !f.tableCalibrationSucceeded && simd_length(f.bias - actualBias) < 1e-8,
          "disconnecting mid-calibration preserves the last valid bias and reports no success")
}

// 2. Both filters keep pitch/roll level while turning, with a pitch-axis bias; Kalman also learns it.
for mode in [Fusion.Mode.complementary, .kalman] {
    var f = Fusion(bias: .zero)
    f.setMode(mode)
    var truth = simd_quatd.identity
    var tick: UInt32 = 0
    let bias = SIMD3(0.5, 0, 0) * deg
    let motion: (Double) -> SIMD3<Double> = { t in SIMD3(0.2 * sin(1.3 * t), 0.8 * sin(0.7 * t), 0.1 * cos(0.9 * t)) }
    simulate(&f, seconds: 120, bias: bias, noise: 0.3, rate: motion, truth: &truth, tick: &tick)
    let err = tilt(f.q, truth) / deg
    check(err < 1.5 && err.isFinite, String(format: "%@: tilt error %.2f° after 2 min of motion", mode.rawValue, err))
    if mode == .kalman {
        check(abs(f.bias.x - bias.x) < 0.15 * deg, String(format: "kalman: pitch-axis bias learned while moving (%.3f vs %.3f °/s)", f.bias.x / deg, bias.x / deg))
    }
}

// 3. Strict gravity rejection: a sustained 3 m/s² forward acceleration doesn't tilt the estimate much.
for strict in [false, true] {
    var f = Fusion(bias: .zero)
    f.strictAccel = strict
    var tick: UInt32 = 0
    for i in 0..<2500 { // 5 s still, then 2 s accelerating
        tick &+= 20
        let acc = i < 1500 ? g : g + SIMD3(0, 0, -3)
        f.update(acc: acc, gyro: .zero, temperature: 30, tick: tick)
    }
    print(String(format: "      strict=%@: tilt after 2 s of acceleration %.2f°", strict ? "on" : "off", tilt(f.q, .identity) / deg))
    if strict { check(tilt(f.q, .identity) < 1.0 * deg, "strict gravity rejection holds tilt under 1° while accelerating") }
}

// 4. Temperature model: slope from bins, and the fusion follows warming.
do {
    var m = TemperatureModel()
    for (t, b) in [(30.0, 0.10), (31.0, 0.12), (32.0, 0.14), (33.0, 0.16)] { m.add(temperature: t, bias: SIMD3(0, b, 0) * deg, weight: 5) }
    let s = m.slope ?? .zero
    check(abs(s.y / deg - 0.02) < 0.002, String(format: "temperature slope %.4f °/s/°C (expected 0.0200)", s.y / deg))
    let data = try! JSONEncoder().encode(m)
    let back = try! JSONDecoder().decode(TemperatureModel.self, from: data)
    check(back.slope.map { abs($0.y - s.y) < 1e-12 } == true, "temperature model survives JSON")

    var f = Fusion(bias: SIMD3(0, 0.10, 0) * deg)
    f.temperature = m
    var truth = simd_quatd.identity
    var tick: UInt32 = 0
    // Warm from 30 to 33 °C over 60 s while moving (no rest), true bias following the slope.
    var t0 = 0.0
    while t0 < 60 {
        let temp = 30 + 3 * t0 / 60
        let bias = SIMD3(0, 0.10 + 0.02 * (temp - 30), 0) * deg
        simulate(&f, seconds: 1, bias: bias, temperature: { _ in temp }, start: t0, rate: { t in SIMD3(0, 0.5 * sin(t), 0) }, truth: &truth, tick: &tick)
        t0 += 1
    }
    check(abs(f.bias.y / deg - 0.16) < 0.015, String(format: "bias tracked warming without rest: %.3f °/s (true 0.160)", f.bias.y / deg))
}

// A single table-rest bin can contain motion. It must not manufacture a yaw rate for
// the entire warm-up, including temperatures the glasses have never calibrated.
do {
    let previousModel = try! JSONDecoder().decode(TemperatureModel.self, from: Data("""
        {"bins":{"60":{"t":30,"b":[0,0,0],"w":10},"66":{"t":33,"b":[0,0.0003,0],"w":10}}}
        """.utf8))
    check(abs((previousModel.slope?.y ?? 0) - 0.0001) < 1e-9, "existing temperature bins retain their measured gyro offsets")
    var model = TemperatureModel()
    for t in 30...40 {
        let yawBias = t == 32 ? 0.33 : 0.01 * Double(t - 30)
        model.add(temperature: Double(t), bias: SIMD3(0, yawBias * deg, 0), weight: 10)
    }
    check(abs((model.slope?.y ?? 0) / deg - 0.01) < 1e-6,
          "an outlying temperature bin does not steer the warm-up estimate")
    var fusion = Fusion(bias: .zero)
    fusion.temperature = model
    for i in 0...50_000 {
        let t = 40.0 + min(Double(i) / 2_500, 12)
        fusion.update(acc: g, gyro: .zero, temperature: t, tick: UInt32(i * 20), allowRestBias: false)
    }
    check(fusion.bias == .zero, "warming outside the measured range cannot introduce a new gyro bias")
}

// 5. Double tap: two sharp taps detected; a fast but smooth head turn is not.
do {
    var d = TapDetector()
    var hits = 0
    var t = 0.0
    for i in 0..<1000 {
        let tap = i == 250 || i == 400 // at 0.5 s and 0.8 s
        let gyro = tap ? SIMD3(0.6, 0.2, 0) : .zero
        let acc = tap ? g + SIMD3(0, 0, 5) : g
        if d.update(gyro: gyro, acc: acc, time: t) { hits += 1 }
        t += 0.002
    }
    check(hits == 1, "double tap detected once (\(hits))")
    var e = TapDetector()
    var false_ = 0
    t = 0
    for i in 0..<1500 {
        let ramp = min(Double(i) * 0.002 / 0.15, 1) * 4 * sin(Double(i) * 0.002 * 3) // up to 4 rad/s swings
        if e.update(gyro: SIMD3(0, ramp, 0), acc: g + SIMD3(0, 0, 0.5 * sin(Double(i) * 0.01)), time: t) { false_ += 1 }
        t += 0.002
    }
    check(false_ == 0, "no tap from fast smooth head turns")
}

// 6. 1€ filter: converges on a constant, follows a fast turn closely, never NaN.
do {
    var e = OneEuroQuat()
    let target = simd_quatd(angle: 0.3, axis: SIMD3(0, 1, 0))
    var q = simd_quatd.identity
    e.reset(.identity)
    for _ in 0..<360 { q = e.filter(target, gyro: .zero, dt: 1 / 120) }
    check(shortestAngle(q, target) < 0.001, "1€ converges on a still pose")
    var lagMax = 0.0
    var truth = simd_quatd.identity
    e.reset(truth)
    for i in 0..<120 {
        truth = simd_quatd(angle: 1.5 * Double(i) / 120, axis: SIMD3(0, 1, 0)) // 1.5 rad/s turn
        q = e.filter(truth, gyro: SIMD3(0, 1.5, 0), dt: 1 / 120)
        if i > 30 { lagMax = max(lagMax, shortestAngle(q, truth)) }
    }
    check(lagMax < 2 * deg && q.vector.x.isFinite, String(format: "1€ lag during a 86 °/s turn: %.2f°", lagMax / deg))

    e.reset(.identity)
    let glitch = simd_quatd(angle: 0.8 * deg, axis: SIMD3(0, 0, 1))
    _ = e.filter(glitch, gyro: .zero, dt: 1 / 120)
    q = e.filter(glitch, gyro: .zero, dt: 1 / 120)
    check(shortestAngle(.identity, q) < 0.05 * deg, "a brief roll error without gyro motion does not open the pose filter")
}

// 7. AirPods calibration: tilted in the ears, 60 ms Bluetooth delay, noisy. Must finish within
//    seconds of head movement (not sit at 95%) and then match the glasses.
do {
    var history = PoseHistory(capacity: 2600)
    var cal = AirPodsCalibration()
    let X = simd_quatd(angle: 0.5, axis: simd_normalize(SIMD3(1, 0.3, 0.2))) // glasses → AirPods body
    let W = simd_quatd(angle: 1.2, axis: SIMD3(0, 1, 0)) // AirPods world → glasses world
    let lagTrue = 0.06
    var qg = simd_quatd.identity
    var t = 0.0
    var pending: [Headphones.Sample] = []
    var readyAt: Double?
    let motion: (Double) -> SIMD3<Double> = { t in SIMD3(0.9 * sin(2.1 * t), 1.6 * sin(1.3 * t + 0.4), 0.3 * sin(1.7 * t)) }
    var nextAirPods = 0.0
    var lastProgress = 0.0, progressDropped = false
    while t < 40, readyAt == nil {
        let w = motion(t)
        qg = simd_normalize(qg.extrapolated(w, 0.002))
        history.append(PoseSample(time: t, q: qg, omega: w))
        if t >= nextAirPods {
            nextAirPods += 0.04 // 25 Hz
            let noise = SIMD3(Double.random(in: -0.03...0.03), Double.random(in: -0.03...0.03), Double.random(in: -0.03...0.03))
            let bodyToWorld = W.inverse * qg * X.inverse
            // 1 in 8 samples is a glitch (a bud shifting in the ear, a Bluetooth hiccup).
            let glitch = Int.random(in: 0..<8) == 0 ? SIMD3(Double.random(in: -3...3), Double.random(in: -3...3), 0) : .zero
            pending.append(Headphones.Sample(q: bodyToWorld, rate: X.act(w) + noise + glitch, angles: .zero, time: t - lagTrue, arrival: t))
        }
        if pending.count >= 3 { // Bluetooth delivers in bursts
            let h = history
            cal.ingest(pending, glasses: { h.pose(at: $0) })
            pending.removeAll()
            if cal.progress < lastProgress { progressDropped = true }
            lastProgress = cal.progress
            if cal.ready { readyAt = t }
        }
        t += 0.002
    }
    check(readyAt.map { $0 < 12 } == true, String(format: "AirPods calibration, 1 in 8 samples glitched, finished after %.1f s of movement (lag %.0f ms, fit %.0f%%, glitches skipped %d)",
                                                    readyAt ?? -1, cal.lag * 1000, cal.fitError * 100, cal.glitches))
    check(!progressDropped, "AirPods progress bar never went backwards")
    if readyAt != nil {
        let s = Headphones.Sample(q: W.inverse * qg * X.inverse, rate: .zero, angles: .zero, time: t, arrival: t)
        let err = cal.pose(s).map { shortestAngle($0, qg) } ?? .pi
        check(err < 2 * deg, String(format: "AirPods pose matches the glasses within %.2f°", err / deg))
    }
    // macOS re-centers AirPods yaw when Spatial Audio starts: a 10° jump of their world frame.
    if readyAt != nil {
        let W2 = simd_quatd(angle: 10 * deg, axis: SIMD3(0, 1, 0)) * W
        var t2 = t
        var history2 = history
        var q2 = qg
        let jumpsBefore = cal.jumps
        while t2 < t + 2 {
            let w = motion(t2)
            q2 = simd_normalize(q2.extrapolated(w, 0.002))
            history2.append(PoseSample(time: t2, q: q2, omega: w))
            if t2 >= nextAirPods {
                nextAirPods += 0.04
                let h = history2
                cal.ingest([Headphones.Sample(q: (t2 > t + 1 ? W2 : W).inverse * q2 * X.inverse, rate: X.act(w), angles: .zero,
                                              time: t2 - lagTrue, arrival: t2)], glasses: { h.pose(at: $0) })
            }
            t2 += 0.002
        }
        let s2 = Headphones.Sample(q: W2.inverse * q2 * X.inverse, rate: .zero, angles: .zero, time: t2, arrival: t2)
        let err2 = cal.pose(s2).map { shortestAngle($0, q2) } ?? .pi
        check(cal.jumps > jumpsBefore && err2 < 2 * deg,
              String(format: "AirPods 10° re-center (Spatial Audio) detected and absorbed: error %.2f° (jumps %d→%d, ready %d, fit %.3f, lag %.0f ms, reseats %d, gaps %d)",
                     err2 / deg, jumpsBefore, cal.jumps, cal.ready ? 1 : 0, cal.fitError, cal.lag * 1000, cal.reseats, cal.gaps))
    }
}

// 7b. Calibrated, then sitting still for 40 s: must stay calibrated (the "stuck at 99%" bug).
do {
    var history = PoseHistory(capacity: 15000)
    var cal = AirPodsCalibration()
    let X = simd_quatd(angle: 0.4, axis: simd_normalize(SIMD3(1, 0.2, 0.3)))
    var q = simd_quatd.identity, t = 0.0, next = 0.0
    var readyAt: Double?, lostAt: Double?
    while t < 50 {
        // Cosine rates: the head swings to both sides (left and right, up and down), as the guided
        // calibration asks, then stays still.
        let w = t < 10 ? SIMD3(0.8 * cos(2 * t), 1.5 * cos(1.3 * t), 0.2 * cos(t)) : SIMD3<Double>(repeating: 0.001)
        q = simd_normalize(q.extrapolated(w, 0.002))
        history.append(PoseSample(time: t, q: q, omega: w))
        if t >= next {
            next += 0.04
            let h = history
            cal.ingest([Headphones.Sample(q: q * X.inverse, rate: X.act(w), angles: .zero, time: t - 0.05, arrival: t)], glasses: { h.pose(at: $0) })
            if cal.ready, readyAt == nil { readyAt = t }
            if readyAt != nil, !cal.ready, lostAt == nil { lostAt = t }
        }
        t += 0.002
    }
    check(readyAt != nil && lostAt == nil, "AirPods stay calibrated through 40 s of sitting still"
          + (readyAt == nil ? " (never calibrated)" : lostAt.map { String(format: " (lost at %.0f s)", $0) } ?? ""))
}

// 8. Calibration hint follows the real direction: after turning left it must ask for the right.
do {
    var history = PoseHistory(capacity: 3000)
    var cal = AirPodsCalibration()
    var t = 0.0, yaw = 0.0
    var hintAfterLeft = ""
    while t < 3 {
        // Left = counterclockwise seen from above = +yaw about +y; 0–1.5 s turn left to +30°.
        let w = SIMD3(0.0, t < 1.5 ? 0.35 : 0, 0.0)
        yaw += w.y * 0.002
        let q = simd_quatd(angle: yaw, axis: SIMD3(0, 1, 0))
        history.append(PoseSample(time: t, q: q, omega: w))
        if Int(t * 500) % 20 == 0 {
            let h = history
            cal.ingest([Headphones.Sample(q: q, rate: w, angles: .zero, time: t - 0.05, arrival: t)], glasses: { h.pose(at: $0) })
        }
        if t > 1.6, hintAfterLeft.isEmpty { hintAfterLeft = cal.hint }
        t += 0.002
    }
    check(hintAfterLeft.contains("RIGHT"), "after turning left the hint asks for the right (\(hintAfterLeft))")
}

// 9. The glasses' gyro reads a false 1 °/s turn for 30 s while the head (and AirPods) stay still
// (seen in telemetry): with a trusted AirPods calibration the screen must not slide far.
do {
    let deg = Double.pi / 180
    var trusted = HeadingReference(), capped = HeadingReference()
    var glassesYaw = 0.0
    var worstTrusted = 0.0, worstCapped = 0.0
    for _ in 0..<(25 * 30) {
        glassesYaw += 1 * deg / 25
        trusted.update(glasses: glassesYaw, airpods: 0, dt: 1.0 / 25, trusted: true)
        capped.update(glasses: glassesYaw, airpods: 0, dt: 1.0 / 25)
        worstTrusted = max(worstTrusted, abs(glassesYaw + trusted.correction))
        worstCapped = max(worstCapped, abs(glassesYaw + capped.correction))
    }
    check(worstTrusted < 4 * deg, String(format: "a false 1 °/s glasses turn: the screen slides at most %.1f° (was %.1f°)", worstTrusted / deg, worstCapped / deg))
}

// A small tilt in the glasses' fit should not leave a slanted screen immediately after recentering.
do {
    let pose = simd_quatd.ypr(SIMD3(18, -9, 6) * deg)
    var params = Renderer.Params()
    let anchor = Renderer.centeredAnchor(pose, params)
    check(shortestAngle(anchor, pose) < 1e-6, "recenter aligns the pinned screen with the current viewing angle")
    let tilt = simd_quatd(angle: 5 * deg, axis: SIMD3(0, 0, 1))
    check(shortestAngle(anchor.inverse * (pose * tilt), tilt) < 1e-6, "the recentered screen remains pinned as the head tilts")
    params.lockRoll = true
    check(abs(Renderer.centeredAnchor(pose, params).ypr.z) < 1e-6, "locking roll keeps the level reference for head-following modes")
}

do {
    let texture = SIMD2<Double>(1600, 900)
    let center = SIMD2<Double>(960, 540)
    let relative = [SIMD2(-800.0, -450.0), SIMD2(800, -450), SIMD2(-800, 450), SIMD2(800, 450)]
    let shift = SIMD2(0.4, -0.25)
    let near = Renderer.pixelAlignment(relative.map { $0 + center + shift }, center: center + shift, texture: texture)
    check(near?.origin == SIMD2(160, 90) && near?.blend == 1, "a level screen still aligns to exact pixels")
    let angle = 0.5 * deg
    let tilted = relative.map { point in
        center + SIMD2(point.x * cos(angle) - point.y * sin(angle), point.x * sin(angle) + point.y * cos(angle))
    }
    check(Renderer.pixelAlignment(tilted, center: center, texture: texture) == nil, "pixel lock does not flatten a small real tilt")
    let atRest = Renderer.motionSharpness(0.8, motion: 0)
    let slow = Renderer.motionSharpness(0.8, motion: 0.5)
    let fast = Renderer.motionSharpness(0.8, motion: 1)
    check(atRest > slow && slow > fast && fast >= 0.8 * atRest, "sharpness eases down through turns and retains edge contrast")
}

// Steady Follow must stabilize real small rotations, including those below the old 0.1° hold.
// Reconstruct the screen's world orientation from the head pose and rendered compensation.
do {
    var worstRatio = 0.0
    for hz in [60.0, 90, 120] {
        let dt = 1 / hz
        for axis in [SIMD3<Double>(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)] {
            for frequency in [2.0, 8, 12] {
                var follow = SteadyFollow()
                let amplitude = 0.08 * deg
                let cycle = 2 * Double.pi * frequency
                _ = follow.update(.identity, gyro: axis * amplitude * cycle, dt: dt)
                var inputEnergy = 0.0, outputEnergy = 0.0
                for i in 1...Int(4 * hz) {
                    let time = Double(i) * dt
                    let angle = amplitude * sin(cycle * time)
                    let pose = simd_quatd(angle: angle, axis: axis)
                    let result = follow.update(pose, gyro: axis * amplitude * cycle * cos(cycle * time), dt: dt)
                    let compensation = result.anchor.inverse * result.pose
                    let worldScreen = pose * compensation.inverse
                    if time > 1 {
                        inputEnergy += angle * angle
                        outputEnergy += pow(shortestAngle(.identity, worldScreen), 2)
                    }
                }
                worstRatio = max(worstRatio, sqrt(outputEnergy / inputEnergy))
            }
        }
    }
    check(worstRatio < 0.23, String(format: "Steady Follow reduces simulated 2–12 Hz rotational shake by at least %.1f%% at 60/90/120 Hz", (1 - worstRatio) * 100))
}

// A deliberate turn settles gently, including a small turn that never crosses a dead zone.
do {
    var worstEndError = 0.0, worstOvershoot = 0.0, firstFrameFraction = 0.0
    for hz in [60.0, 90, 120] {
        for angle in [0.05, 3, 30] {
            var follow = SteadyFollow()
            _ = follow.update(.identity, gyro: .zero, dt: 1 / hz)
            let target = simd_quatd(angle: angle * deg, axis: SIMD3(0, 1, 0))
            var previous = 0.0
            for i in 1...Int(3 * hz) {
                let result = follow.update(target, gyro: .zero, dt: 1 / hz)
                let yaw = result.anchor.yawPitch.yaw / deg
                worstOvershoot = max(worstOvershoot, yaw - angle, previous - yaw)
                previous = yaw
                if i == 1 { firstFrameFraction = max(firstFrameFraction, yaw / angle) }
                if i == Int(3 * hz) { worstEndError = max(worstEndError, shortestAngle(result.anchor, target) / deg) }
            }
        }
    }
    check(worstEndError < 0.01 && worstOvershoot < 1e-6 && firstFrameFraction < 0.03,
          String(format: "Steady Follow eases into turns and settles without overshoot (error %.5f°)", worstEndError))
}

// Track a 90°/s turn, stop, then reverse. Include irregular frame intervals and high head pitch.
do {
    var maxLag = 0.0, maxEndpointError = 0.0
    for hz in [60.0, 90, 120] {
        var follow = SteadyFollow()
        let base = simd_quatd.ypr(SIMD3(175, 80, 35) * deg)
        var pose = base
        _ = follow.update(pose, gyro: .zero, dt: 1 / hz)
        var time = 0.0
        for i in 1...Int(6 * hz) {
            let dt = (i % 2 == 0 ? 1.2 : 0.8) / hz
            time += dt
            let rate = time < 1 ? 90.0 : time < 3 ? 0 : time < 4 ? -90.0 : 0
            let gyro = SIMD3(0, rate * deg, 0)
            pose = pose.extrapolated(gyro, dt)
            let result = follow.update(pose, gyro: gyro, dt: dt)
            maxLag = max(maxLag, shortestAngle(result.anchor, pose) / deg)
            if i == Int(6 * hz) { maxEndpointError = max(maxEndpointError, shortestAngle(result.anchor, pose) / deg) }
        }
    }
    check(maxLag < 10 && maxEndpointError < 0.02,
          String(format: "Steady Follow handles turns, reversals and looking upward (lag %.2f°, final error %.4f°)", maxLag, maxEndpointError))
}

do {
    var follow = SteadyFollow()
    let original = simd_quatd.ypr(SIMD3(179, 10, 4) * deg)
    _ = follow.update(original, gyro: .zero, dt: 1 / 120)
    let target = simd_quatd.ypr(SIMD3(-179, 10, 4) * deg)
    var result = (anchor: original, pose: original)
    var maxTravel = 0.0
    for i in 0..<360 {
        let input = i % 2 == 0 ? target : simd_quatd(vector: -target.vector)
        result = follow.update(input, gyro: .zero, dt: 1 / 120)
        maxTravel = max(maxTravel, shortestAngle(original, result.anchor) / deg)
    }
    check(maxTravel < 2.01 && shortestAngle(result.anchor, target) < 0.001 * deg,
          "Steady Follow crosses ±180° and quaternion sign changes without a long spin")

    let recentered = simd_quatd.ypr(SIMD3(-70, 60, -25) * deg)
    result = follow.update(recentered, gyro: .zero, dt: 1 / 120, reset: true)
    check(shortestAngle(result.anchor, recentered) < 1e-8 && shortestAngle(result.pose, recentered) < 1e-8,
          "Steady Follow recenter clears stored motion immediately")
    result = follow.update(original, gyro: .zero, dt: 5)
    check(shortestAngle(result.anchor, original) < 1e-8 && shortestAngle(result.pose, original) < 1e-8,
          "Steady Follow resumes after a tracking gap with a fresh anchor")
}

// Include the predicted pose and the later bottom scanline in the stabilization check.
do {
    var worstRatio = 0.0
    for hz in [60.0, 90, 120] {
        let dt = 1 / hz
        let prediction = 0.010 + 0.45 * dt
        for frequency in [2.0, 8] {
            let cycle = 2 * Double.pi * frequency
            let amplitude = 0.08 * deg
            var follow = SteadyFollow()
            _ = follow.update(.identity, gyro: SIMD3(0, amplitude * cycle, 0), dt: dt)
            var inputEnergy = [0.0, 0.0], outputEnergy = [0.0, 0.0]
            for i in 1...Int(4 * hz) {
                let time = Double(i) * dt
                let pose = simd_quatd(angle: amplitude * sin(cycle * time), axis: SIMD3(0, 1, 0))
                let gyro = SIMD3(0, amplitude * cycle * cos(cycle * time), 0)
                let result = follow.update(pose, gyro: gyro, dt: dt)
                for row in 0...1 {
                    let scanout = Double(row) * 0.007
                    let predicted = result.pose.predicted(gyro, prediction).extrapolated(gyro, scanout)
                    let actualAngle = amplitude * sin(cycle * (time + prediction + scanout))
                    let actual = simd_quatd(angle: actualAngle, axis: SIMD3(0, 1, 0))
                    let worldScreen = actual * (result.anchor.inverse * predicted).inverse
                    if time > 1 {
                        inputEnergy[row] += actualAngle * actualAngle
                        outputEnergy[row] += pow(shortestAngle(.identity, worldScreen), 2)
                    }
                }
            }
            for row in 0...1 { worstRatio = max(worstRatio, sqrt(outputEnergy[row] / inputEnergy[row])) }
        }
    }
    check(worstRatio < 0.8, String(format: "Steady Follow reduces 2–8 Hz shake including predicted display latency and scanout (worst residual %.1f%%)", worstRatio * 100))
}

do {
    var follow = SteadyFollow()
    _ = follow.update(.identity, gyro: .zero, dt: 1 / 60)
    var maxRoll = 0.0
    for i in 0..<180 {
        let pose = simd_quatd(angle: (i < 2 ? 0.8 : 0) * deg, axis: SIMD3(0, 0, 1))
        let result = follow.update(pose, gyro: .zero, dt: 1 / 60)
        maxRoll = max(maxRoll, shortestAngle(result.anchor, result.pose) / deg)
    }
    check(maxRoll < 0.25, String(format: "Steady Follow softens a brief false tilt without gyro motion (%.3f° from 0.8°)", maxRoll))

    var maximumOffset = 0.0
    let driftRate = SIMD3(0, 0.2 * deg, 0)
    _ = follow.update(.identity, gyro: driftRate, dt: 1 / 120, reset: true)
    for i in 1...7200 {
        let pose = simd_quatd(angle: Double(i) / 120 * driftRate.y, axis: SIMD3(0, 1, 0))
        let result = follow.update(pose, gyro: driftRate, dt: 1 / 120)
        maximumOffset = max(maximumOffset, shortestAngle(result.anchor, result.pose) / deg)
    }
    check(maximumOffset < 0.1, String(format: "slow sensor drift stays bounded in Steady Follow over one minute (%.3f°)", maximumOffset))
}

// Presets persist through the normal settings model, including older installs with no style key.
do {
    let domain = "local.rayneopin.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    let settings = Settings(defaults: defaults)
    var params = Renderer.Params()
    settings.apply(to: &params)
    check(settings.currentPreset == .pinned && params.tracking == .glasses && params.fovDiagonal == 46
          && params.compensatesMotion && settings.highRefresh && settings.pacing == .metalLink,
          "new settings default to Pinned, 46° and low-latency 120 Hz with glasses tracking")
    check(params.smartFilter && params.motionSharpen && settings.flag("gammaResample") && settings.flag("compassCorrection")
          && settings.flag("strictAccel") && settings.flag("temperatureComp") && !params.cameraDrift,
          "new settings enable clarity and local drift corrections")
    check(params.environment == .none && !params.hideDesktop, "the environment and hide controls start off")
    settings.zoom = 1.2
    settings.environment = .lakesideNight
    settings.apply(to: &params)
    check(params.environment == .lakesideNight && params.zoom == 0.75, "entering the environment uses its desktop size")
    settings.zoom = 0.4
    settings.environment = .none
    check(settings.zoom == 1.2, "leaving the environment restores the previous desktop size")
    settings.environment = .lakesideNight
    check(Settings(defaults: defaults).zoom == 0.4, "the environment remembers its own desktop size")
    settings.environment = .none
    defaults.set(true, forKey: "useAirPods")
    check(settings.tracking == .both, "existing AirPods tracking preferences still apply")
    defaults.removeObject(forKey: "useAirPods")
    settings.autoRecenter = true
    settings.setFlag("lookAwayRecenter", true)
    settings.setFlag("typingDrift", true)
    settings.setFlag("follow", true)
    settings.lockPitch = true
    settings.lockRoll = true
    check(settings.followStyle == .smooth && settings.currentPreset == .fixedViewHeight,
          "existing follow settings retain their behavior without a follow-style key")
    settings.applyPreset(.steadyFollow)
    Settings(defaults: defaults).apply(to: &params)
    check(params.isSteadyFollow && !params.lockYaw && !params.lockPitch && !params.lockRoll && params.yawGain == 1
          && settings.currentPreset == .steadyFollow, "Steady Follow persists and enables compensation on all three axes")
    settings.setFlag("follow", false)
    settings.apply(to: &params)
    check(!params.isSteadyFollow, "turning Follow off disables Steady Follow")
    settings.applyPreset(.pinned)
    settings.steady = false
    settings.setChoice("yawGain", "1.5")
    let reloaded = Settings(defaults: defaults)
    reloaded.apply(to: &params)
    check(params.isPinned && reloaded.currentPreset == .pinned && !params.compensatesMotion && !reloaded.compensatesMotion
          && !params.autoRecenter && !params.lookAwayRecenter && !params.typingDrift,
          "turning off Steady image persists and keeps the Pinned anchor fixed")
    let ultrawide = 32.0 / 9
    check(params.yawGain == 1.5 && params.curvatureRadius(aspect: ultrawide, distance: 6) == 0 && !params.snapsToPixels,
          "Pinned starts flat, uses the requested neck saver gain, and keeps perspective")
    settings.curved = true
    reloaded.apply(to: &params)
    check(params.isPinned && params.curvatureRadius(aspect: ultrawide, distance: 6) == 6
          && params.curvatureRadius(aspect: 16.0 / 9, distance: 6) == 0 && !params.autoRecenter,
          "turning on curvature affects only ultrawide screens and keeps the Pinned anchor fixed")
    settings.curved = false
    reloaded.apply(to: &params)
    check(params.isPinned && params.curvatureRadius(aspect: ultrawide, distance: 6) == 0,
          "turning off curvature restores the flat Pinned screen")
    defaults.removeObject(forKey: "curved")
    settings.steady = true
    settings.apply(to: &params)
    check(params.isPinned && params.compensatesMotion && settings.compensatesMotion,
          "turning Steady image back on restores gyro motion compensation")
    settings.steady = false
    settings.applyPreset(.fixedViewHeight)
    settings.apply(to: &params)
    check(params.follow && params.followStyle == .smooth && params.lockPitch && params.lockRoll,
          "Fixed View Height selects its original smooth follow behavior")
    check(params.autoRecenter && params.lookAwayRecenter && params.typingDrift,
          "returning to Smooth Follow restores the user's saved recentering options")
    check(!params.compensatesMotion && params.yawGain == 1.5 && params.curved && params.snapsToPixels,
          "returning to Smooth Follow restores the user's saved rotation gain and geometry options")
}

do {
    let helperOffset = SIMD3<Double>(0, 0.075, -0.08)
    let head = simd_quatd.ypr(SIMD3(18, -7, 4) * deg)
    let panel = simd_quatd.ypr(SIMD3(-12, 5, 0) * deg)
    let view = Renderer.PinnedView(top: head, bottom: simd_quatd(vector: -head.vector), panel: panel,
                                   halfView: SIMD2(0.36, 0.20), size: SIMD2(3.5, 2))
    let rotation = simd_quatd(vector: SIMD4<Double>(view.top))
    let pivot = SIMD3(Double(view.pivot.x), Double(view.pivot.y), Double(view.pivot.z))
    let eyeOffset = SIMD3(Double(view.eyeFromNeck.x), Double(view.eyeFromNeck.y), Double(view.eyeFromNeck.z))
    check(view.top == view.bottom, "equivalent quaternion signs cannot bend a pinned screen during scanout")
    check(simd_length(pivot + rotation.act(eyeOffset) - panel.inverse.act(head.act(helperOffset) - helperOffset)) < 1e-7,
          "Pinned moves the eye about a fixed neck pivot with raised and side-screen anchors")
}

// Small head movements and sustained turns should both be compensated at the display time.
do {
    var worstRMS = 0.0
    for hz in [60.0, 120] {
        let dt = 1 / hz
        let prediction = 0.010 + 0.45 * dt
        let axis = SIMD3<Double>(0, 1, 0)
        func angle(_ t: Double) -> Double {
            (10 * sin(2.8 * t) + 0.18 * sin(5 * t) + 0.055 * sin(31 * t)) * deg
        }
        func rate(_ t: Double) -> SIMD3<Double> {
            let turn = 28.0 * cos(2.8 * t)
            let smallMotion = 0.90 * cos(5 * t) + 1.705 * cos(31 * t)
            return axis * ((turn + smallMotion) * deg)
        }
        var motion = MotionCompensation()
        _ = motion.update(.identity, gyro: rate(0), dt: dt)
        var error = 0.0
        let count = Int(4 * hz)
        for i in 1...count {
            let t = Double(i) * dt
            let pose = simd_quatd(angle: angle(t), axis: axis)
            let gyro = rate(t)
            let tracked = motion.update(pose, gyro: gyro, dt: dt).pose
            let predicted = tracked.predicted(gyro, prediction)
            let truth = simd_quatd(angle: angle(t + prediction), axis: axis)
            error += pow(shortestAngle(truth, predicted) / deg, 2)
        }
        worstRMS = max(worstRMS, sqrt(error / Double(count)))
    }
    check(worstRMS < 0.05, String(format: "Pinned tracks small motion and sustained turns with %.3f° RMS pose error", worstRMS))
}

// A known field and sensor offset must survive turns and keep long-term yaw error bounded.
do {
    let field = SIMD3<Double>(-6.4, 36, -5.6)
    let bias = SIMD3<Double>(34.7, -90.5, 41.1)
    var fit = CompassCalibrator()
    var oneAxis = CompassCalibrator()
    for i in 0..<400 {
        let t = Double(i) * 0.05
        let yaw = sin(t) * 50 * deg
        let pitch = sin(1.5 * t) * 25 * deg
        let pose = simd_quatd.yawPitch(yaw, pitch)
        fit.add(pose.inverse.act(field) + bias, pose: pose)
        let yawOnly = simd_quatd.yawPitch(yaw, 0)
        oneAxis.add(yawOnly.inverse.act(field) + bias, pose: yawOnly)
    }
    check(oneAxis.calibration() == nil, "compass calibration rejects a sweep without vertical movement")
    let result = fit.calibration()
    check(result.map { simd_length($0.bias - bias) < 1e-6 } == true,
          "compass calibration estimates sensor offset from turns and nods")

    if let calibration = result {
        var compass = CompassHeading()
        let dt = 1 / 120.0
        var frame = 0
        func observe(_ field: SIMD3<Double>, pose: simd_quatd, speed: Double) {
            frame += 1
            let tick = UInt32((Double(frame) * dt * 10_000).rounded())
            compass.update(field, pose: pose, speed: speed, tick: tick, calibration: calibration)
        }
        for _ in 0..<240 {
            observe(field + bias, pose: .identity, speed: 0)
        }
        let rate = 0.03 * deg
        var drift = 0.0
        for i in 1...14_400 {
            drift = Double(i) * dt * rate
            observe(field + bias, pose: .yawPitch(drift, 0), speed: rate)
        }
        let residual = abs(drift + compass.correction) / deg
        check(residual < 0.4 && compass.tracking, String(format: "compass reduces 3.6° of accumulated gyro drift to %.2f°", residual))

        let previous = compass.correction
        for _ in 0..<600 {
            observe(field + bias, pose: .yawPitch(drift + 0.7, 0), speed: 45 * deg)
        }
        check(compass.correction == previous, "compass correction holds its value during head turns")
        for _ in 0..<1200 {
            observe(field + bias + SIMD3(20, 0, -10), pose: .yawPitch(drift, 0), speed: 0)
        }
        check(compass.correction == previous && !compass.tracking, "a disturbed magnetic field cannot move the pinned screen")
        for _ in 0..<240 {
            observe(field + bias, pose: .yawPitch(drift, 0), speed: 0)
        }
        check(compass.tracking, "compass correction resumes after the original field returns")

        let domain = "local.rayneopin.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = Settings(defaults: defaults)
        settings.tracking = .glasses
        settings.applyPreset(.pinned)
        var params = Renderer.Params()
        settings.apply(to: &params)
        check(params.compassCalibration == nil, "existing Pinned settings need no compass calibration to keep working")
        settings.compassCalibration = calibration
        Settings(defaults: defaults).apply(to: &params)
        check(params.compassCalibration == calibration, "a valid saved compass calibration is used in Pinned with Glasses Only")
        settings.setFlag("cameraDrift", true)
        settings.apply(to: &params)
        check(params.compassCalibration == nil, "camera and compass heading corrections do not compete")
    }
}

// Long sessions use the hardware clock, including its wrap, through the same compass
// entry point the renderer calls. Field direction can change without changing strength or dip.
do {
    let north = SIMD3<Double>(7, 48, -18)
    let offset = SIMD3<Double>(35, -92, 41)
    let up = SIMD3<Double>(0, 1, 0)
    let calibration = CompassCalibration(bias: offset, strength: simd_length(north), horizontalStrength: hypot(north.x, north.z))
    func disturbance(_ t: Double) -> Double { min(max(0, (t - 900) / 30), 1, max(0, (1_020 - t) / 30)) }

    let legacy = try! JSONDecoder().decode(CompassCalibration.self, from: Data("""
        {"bias":[35,-92,41],"strength":51.8,"horizontalStrength":18.9}
        """.utf8))
    check(legacy.bias == offset && legacy.verticalStrength == nil, "a previously saved compass calibration remains usable")

    for sign in [-1.0, 1.0] {
        var compass = CompassHeading()
        var maxFalseMotion = 0.0
        for i in 0..<150_000 {
            let turn = sign * 4 * deg * disturbance(Double(i) / 100)
            let field = simd_quatd(angle: turn, axis: up).act(north)
            compass.update(field + offset, pose: .identity, speed: 0, tick: UInt32(i * 100), calibration: calibration)
            maxFalseMotion = max(maxFalseMotion, abs(compass.correction) / deg)
        }
        check(maxFalseMotion < 1e-6 && compass.tracking,
              String(format: "25-minute stationary replay, %+.0f° magnetic excursion at minute 15: %.4f° false pin motion", sign * 4, maxFalseMotion))
    }

    for hz in [60, 120] {
        let sign = hz == 60 ? -1.0 : 1.0
        var fusion = Fusion(bias: .zero)
        for t in 30...40 {
            let rate = t == 32 ? 0.33 : 0.0015 * Double(t - 30)
            fusion.temperature.add(temperature: Double(t), bias: up * (rate * deg), weight: 10)
        }
        var compass = CompassHeading()
        var truth = simd_quatd.identity, magnetic = north
        var frame = -1, peak = 0.0, peakInterference = 0.0, end = 0.0
        var tick = UInt32.max - 5_000_000
        for i in 0..<(1_500 * 500) {
            let t = Double(i) / 500
            // Natural small rotations, followed by a deliberately slow 12° head turn.
            let turn = sign * min(max(t - 1_125, 0), 60) * 0.2
            let yaw = 0.22 * sin(1.7 * t) + turn
            let next = simd_quatd.ypr(SIMD3(yaw, 0.12 * sin(t), 0.10 * sin(1.3 * t)) * deg)
            let gyro = next.angularVelocity(from: truth, dt: 0.002)
            truth = next
            let temp = 30 + 9 * -expm1(-t / 450)
            let warmBias = 0.0015 * (temp - 30)
            let transient = sign * 0.06 * min(max((t - 600) / 5, 0), 1, max((720 - t) / 5, 0))
            let noise = 0.20 * sin(2 * .pi * 37 * t)
            tick &+= 20
            fusion.update(acc: truth.inverse.act(g), gyro: gyro + up * ((warmBias + transient + noise) * deg),
                          temperature: temp, tick: tick, allowRestBias: false)
            if i.isMultiple(of: 5) {
                let bearing = sign * 4 * disturbance(t) + 0.8 * sin(2 * .pi * 7 * t)
                magnetic = truth.inverse.act(simd_quatd(angle: bearing * deg, axis: up).act(north)) + offset
            }
            let nextFrame = i * hz / 500
            guard frame != nextFrame else { continue }
            frame = nextFrame
            compass.update(magnetic, pose: fusion.q, speed: simd_length(fusion.omega), tick: tick, calibration: calibration)
            end = abs(wrapAngle(fusion.q.yawPitch.yaw + compass.correction - truth.yawPitch.yaw)) / deg
            peak = max(peak, end)
            if t >= 900 && t <= 1_025 { peakInterference = max(peakInterference, end) }
        }
        check(peak < 0.55 && end < 0.35, String(format: "%d Hz, 25 minutes of head motion, warm-up and temporary gyro bias: %.3f° peak, %.3f° final", hz, peak, end))
        check(peakInterference < 0.4, String(format: "%d Hz, two minutes of magnetic interference while gently moving: %.3f° peak yaw error", hz, peakInterference))
    }

    // Near a local magnetic source, a true slow turn can also rotate the world field.
    // A correction must not absorb the turn just because the gyro and that error share a sign.
    var gradient = CompassHeading()
    var peakGradient = 0.0
    for i in 0..<18_000 {
        let t = max(Double(i) / 100 - 5, 0)
        let yaw = 8 * (1 - cos(t * .pi / 20)) * deg
        let pose = simd_quatd.yawPitch(yaw, 0)
        let magnetic = pose.inverse.act(simd_quatd.yawPitch(0.35 * yaw, 0).act(north)) + offset
        gradient.update(magnetic, pose: pose, speed: abs(8 * deg * .pi / 20 * sin(t * .pi / 20)),
                        tick: UInt32(i * 100), calibration: calibration)
        peakGradient = max(peakGradient, abs(gradient.correction) / deg)
    }
    check(peakGradient < 0.25, String(format: "deliberate turns through a magnetic gradient: %.3f° maximum false correction", peakGradient))

    var glances = CompassHeading()
    var maxAfterGlance = 0.0
    for i in 0..<120_000 {
        let t = Double(i) / 100
        let phase = t.truncatingRemainder(dividingBy: 30)
        let onTurn = phase >= 12 && phase <= 16
        let a = (phase - 12) * .pi / 2
        let yaw = onTurn ? 8 * (1 - cos(a)) * deg : 0
        let rate = onTurn ? 4 * .pi * sin(a) * deg : 0
        let drift = 0.03 * t * deg
        let magnetic = simd_quatd.yawPitch(yaw, 0).inverse.act(north) + offset
        glances.update(magnetic, pose: .yawPitch(yaw + drift, 0), speed: abs(rate + 0.03 * deg),
                       tick: UInt32(i * 100), calibration: calibration)
        if phase >= 22 { maxAfterGlance = max(maxAfterGlance, abs(drift + glances.correction) / deg) }
    }
    check(maxAfterGlance < 0.65, String(format: "20 minutes of residual gyro bias with a real glance every 30 s: %.3f° maximum settled error", maxAfterGlance))

    var compass = CompassHeading()
    for _ in 0..<600 {
        compass.update(north + offset, pose: .identity, speed: 0, tick: 100, calibration: calibration)
    }
    check(!compass.tracking && compass.correction == 0, "repeated reports cannot establish compass confidence")
    for i in 1...240 {
        compass.update(north + offset, pose: .identity, speed: 0, tick: UInt32(100 + i * 100), calibration: calibration)
    }
    let shifted = simd_quatd(angle: 4 * deg, axis: up).act(north) + offset
    compass.update(shifted, pose: .identity, speed: 0, tick: 5_000_000, calibration: calibration)
    check(!compass.tracking && compass.correction == 0, "a sensor gap interrupts magnetic tracking without moving the pin")
    for i in 1...500 {
        compass.update(shifted, pose: .identity, speed: 0, tick: UInt32(5_000_000 + i * 100), calibration: calibration)
    }
    check(compass.tracking && compass.correction == 0, "reacquiring a different field after a gap preserves the current pin")
}

print(failures == 0 ? "All tests passed" : "\(failures) test(s) failed")
exit(failures == 0 ? 0 : 1)
