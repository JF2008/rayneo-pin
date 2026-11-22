import Foundation
import simd

struct CompassCalibration: Codable, Equatable {
    let bias: SIMD3<Double>
    let strength: Double
    let horizontalStrength: Double
    // Older calibrations stored only the horizontal component and total magnitude.
    var verticalStrength: Double? = nil
}

/// Fit a constant magnetic field in the room and a constant sensor offset in the glasses.
/// The gyro gives the relative orientation over the short calibration sweep.
struct CompassCalibrator {
    private var count = 0
    private var rotationSum = simd_double3x3(columns: (.zero, .zero, .zero))
    private var localSum = SIMD3<Double>.zero
    private var worldSum = SIMD3<Double>.zero
    private var strengthSquaredSum = 0.0
    private var start: simd_quatd?
    private var minYaw = 0.0, maxYaw = 0.0
    private var minPitch = 0.0, maxPitch = 0.0

    mutating func add(_ field: SIMD3<Double>, pose: simd_quatd) {
        let strength = simd_length_squared(field)
        guard strength > 1, strength < 40_000 else { return }
        let rotation = simd_double3x3(pose)
        count += 1
        rotationSum += rotation
        localSum += field
        worldSum += rotation * field
        strengthSquaredSum += strength
        if start == nil { start = pose }
        let view = ((start ?? pose).inverse * pose).yawPitch
        minYaw = min(minYaw, view.yaw)
        maxYaw = max(maxYaw, view.yaw)
        minPitch = min(minPitch, view.pitch)
        maxPitch = max(maxPitch, view.pitch)
    }

    func calibration() -> CompassCalibration? {
        let degree = Double.pi / 180
        guard count >= 100, maxYaw - minYaw >= 40 * degree, maxPitch - minPitch >= 25 * degree else { return nil }
        let weight = 1 / Double(count)
        let rotation = rotationSum * weight
        let local = localSum * weight
        let world = worldSum * weight
        // Eliminate the sensor offset from the least-squares system for the world field.
        let system = matrix_identity_double3x3 - rotation * rotation.transpose
        guard simd_determinant(system) > 1e-5 else { return nil }
        let field = system.inverse * (world - rotation * local)
        let bias = local - rotation.transpose * field
        let strength = simd_length(field)
        let horizontal = hypot(field.x, field.z)
        let errorSquared = strengthSquaredSum * weight - simd_dot(field, world) - simd_dot(bias, local)
        let residual = sqrt(max(0, errorSquared))
        guard (15...100).contains(strength), horizontal >= max(5, strength * 0.12),
              simd_length(bias) < 200, residual < max(1.5, horizontal * 0.20) else { return nil }
        return CompassCalibration(bias: bias, strength: strength, horizontalStrength: horizontal, verticalStrength: field.y)
    }
}

/// The tilt-compensated field should keep its world bearing as the head turns. A changing
/// bearing can also mean a nearby magnetic disturbance. Limit correction to rotation the
/// gyro independently supports over both the current quiet period and the last few seconds.
struct CompassHeading {
    private struct Observation {
        var field: SIMD3<Double>
        var pose: simd_quatd

        var bearing: Double { atan2(field.x, field.z) }
    }

    private struct Baseline {
        let observation: Observation
        let correction: Double
        let tick: UInt32

        func age(at tick: UInt32) -> Double { Double(tick &- self.tick) * 0.0001 }

        func yawTravel(to pose: simd_quatd) -> Double {
            // Twist about world up. This also works when the wearer looks straight up or down.
            let turn = pose * observation.pose.inverse
            return wrapAngle(2 * atan2(turn.imag.y, turn.real))
        }

        func supportedCorrections(yawTravel: Double) -> ClosedRange<Double> {
            let other = correction - yawTravel
            return min(correction, other)...max(correction, other)
        }

        func supported(_ target: Double, at pose: simd_quatd) -> Double {
            let range = supportedCorrections(yawTravel: yawTravel(to: pose))
            return min(max(target, range.lowerBound), range.upperBound)
        }
    }

    private static let degree = Double.pi / 180
    private static let maxDriftRate = 0.15 * degree
    private var lastTick: UInt32?
    private var filtered: Observation?
    private var reference: Double?
    private var quietStart: Baseline?
    private var recent: Baseline?
    private var lastTrusted: Baseline?
    private var filterAge = 0.0
    private var settlingTime = 0.0
    private(set) var correction = 0.0
    private(set) var tracking = false

    private mutating func clearBaselines(keepingOrigin: Bool = false) {
        if !keepingOrigin {
            quietStart = nil
            lastTrusted = nil
        }
        recent = nil
        settlingTime = 0
        tracking = false
    }

    private mutating func interrupt(keepingOrigin: Bool = false) {
        filtered = nil
        filterAge = 0
        clearBaselines(keepingOrigin: keepingOrigin)
    }

    /// A glance away and back has no net physical yaw. If the gyro and the world bearing
    /// accumulated the same small error across that glance, we can still account for it.
    /// Discarding it at every glance lets a sub-degree error accumulate for hours.
    private mutating func beginWindow(_ sample: Observation, tick: UInt32) {
        let degree = Self.degree
        let error = reference.map { wrapAngle(sample.bearing + correction - $0) } ?? 0
        var supported = 0.0
        var returningTo: Baseline?
        if let before = lastTrusted, let origin = quietStart, let reference, before.age(at: tick) <= 20 {
            let gyro = before.yawTravel(to: sample.pose)
            let field = wrapAngle(sample.bearing - before.observation.bearing)
            if abs(wrapAngle(gyro - field)) < 0.35 * degree,
               abs(field) <= Self.maxDriftRate * before.age(at: tick) + 0.15 * degree {
                // Carry verified drift that was still being smoothed before the glance.
                // Bound both endpoints by net gyro travel from the same original sightline.
                let beforeError = wrapAngle(before.observation.bearing + before.correction - reference)
                let beforeTarget = origin.supported(before.correction - beforeError, at: before.observation.pose)
                let afterTarget = origin.supported(beforeTarget - field, at: sample.pose)
                let available = correction - afterTarget
                supported = min(max(error, min(0, available)), max(0, available))
                returningTo = origin
            }
        }
        if reference == nil || abs(error - supported) > degree {
            reference = sample.bearing + correction
            supported = 0
            returningTo = nil
        }
        // Changing this bound leaves the displayed heading continuous after the turn.
        let baseline = Baseline(observation: sample, correction: correction - supported, tick: tick)
        quietStart = returningTo ?? baseline
        recent = baseline
        lastTrusted = Baseline(observation: sample, correction: correction, tick: tick)
        tracking = true
    }

    mutating func update(_ field: SIMD3<Double>, pose: simd_quatd, speed: Double, tick: UInt32,
                         calibration: CompassCalibration) {
        let previousTick = lastTick
        lastTick = tick
        guard let previousTick, previousTick != tick else { return }
        let dt = Double(tick &- previousTick) * 0.0001
        let degree = Self.degree
        let measured = pose.act(field - calibration.bias)
        let strength = simd_length(measured)
        guard dt <= 0.1, simd_length_squared(field) > 1,
              abs(strength - calibration.strength) < 0.20 * calibration.strength else {
            interrupt()
            return
        }
        guard speed < 8 * degree else {
            interrupt(keepingOrigin: true)
            return
        }

        var sample = filtered ?? Observation(field: measured, pose: pose)
        // Average across small natural head movements. Normalize the first samples so one
        // noisy reading cannot set the reference for the rest of the session.
        let tau = 2.0
        filterAge += dt
        let blend = expm1(-dt / tau) / expm1(-filterAge / tau)
        sample.field += (measured - sample.field) * blend
        sample.pose = simd_normalize(simd_slerp(sample.pose, pose, blend))
        filtered = sample
        let horizontal = hypot(sample.field.x, sample.field.z)
        guard abs(simd_length(sample.field) - calibration.strength) < 0.08 * calibration.strength,
              abs(horizontal - calibration.horizontalStrength) < 0.22 * calibration.horizontalStrength,
              calibration.verticalStrength.map({ abs(sample.field.y - $0) < 0.12 * calibration.strength }) ?? true else {
            interrupt()
            return
        }

        // A smooth head turn can have small instantaneous gyro readings for many seconds.
        // If it has moved appreciably away from its recent average, that turn is not evidence
        // of gyro bias. In a room with a magnetic gradient the compass can turn with it.
        let departure = pose * sample.pose.inverse
        if 2 * atan2(simd_length(departure.imag), abs(departure.real)) > 0.5 * degree {
            clearBaselines(keepingOrigin: true)
            return
        }
        settlingTime += dt
        guard settlingTime >= 1.5 else { return }
        let bearing = sample.bearing
        guard let quietStart, let recent, let reference else {
            beginWindow(sample, tick: tick)
            return
        }

        let recentTime = recent.age(at: tick)
        let gyroChange = recent.yawTravel(to: sample.pose)
        let fieldChange = wrapAngle(bearing - recent.observation.bearing)
        let corroborated = min(max(fieldChange, min(0, gyroChange)), max(0, gyroChange))
        let error = wrapAngle(bearing + correction - reference)
        // A calibrated gyro can drift slowly. An abrupt change in world field, or a change
        // in a direction the gyro never turned, is evidence against the magnetic reference.
        let maxRate = Self.maxDriftRate
        if abs(fieldChange - corroborated) > degree || abs(fieldChange) > degree + maxRate * recentTime {
            // Keep the last trusted observations. Repeatedly accepting the disturbed field as
            // a new baseline would let small back-and-forth head movements ratchet the pin.
            tracking = false
            lastTrusted = nil
            if abs(error) < 0.3 * degree {
                // The field returned to the original bearing. A baseline taken partway
                // through a slow disturbance may no longer describe it.
                self.recent = Baseline(observation: sample, correction: correction, tick: tick)
            }
            return
        }

        let netTravel = quietStart.yawTravel(to: sample.pose)
        let netRange = quietStart.supportedCorrections(yawTravel: netTravel)
        let recentRange = recent.supportedCorrections(yawTravel: gyroChange)
        let step = min(max(abs(error) - 0.06 * degree, 0) * -expm1(-dt / 1.5), maxRate * dt)
        // Limit each new step, without snapping to a bound when a real head turn reverses.
        if error > 0 {
            let room = correction - max(netRange.lowerBound, recentRange.lowerBound)
            correction -= min(step, max(0, room))
        } else {
            let room = min(netRange.upperBound, recentRange.upperBound) - correction
            correction += min(step, max(0, room))
        }
        tracking = true
        let now = Baseline(observation: sample, correction: correction, tick: tick)
        lastTrusted = now
        if recentTime >= 8 {
            self.recent = now
        }
        if abs(netTravel) > 60 * degree {
            self.quietStart = now
        }
    }
}
