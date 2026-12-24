package dev.orion.vision

/**
 * The head's rotation from the rotation sensor, ported line for line from
 * Dart (HeadTracker.poseFromSensor and SceneGeometry.headRotation), so the
 * native compositor turns the picture exactly as the shell projects it. All
 * matrices are 3 x 3, row major. Checked against fixtures the Dart side
 * writes (test/spatial/compositor_math_test.dart writes
 * android/app/src/test/resources/compositor_fixture.json; the JVM test
 * PoseMathTest reads it).
 */
object PoseMath {
    /** SensorManager.getRotationMatrixFromVector's matrix from the unit quaternion (x, y, z, w). */
    fun quatToMatrix(q1: Double, q2: Double, q3: Double, q0: Double, out: DoubleArray) {
        val sq1 = 2 * q1 * q1
        val sq2 = 2 * q2 * q2
        val sq3 = 2 * q3 * q3
        val q1q2 = 2 * q1 * q2
        val q3q0 = 2 * q3 * q0
        val q1q3 = 2 * q1 * q3
        val q2q0 = 2 * q2 * q0
        val q2q3 = 2 * q2 * q3
        val q1q0 = 2 * q1 * q0
        out[0] = 1 - sq2 - sq3; out[1] = q1q2 - q3q0; out[2] = q1q3 + q2q0
        out[3] = q1q2 + q3q0; out[4] = 1 - sq1 - sq3; out[5] = q2q3 - q1q0
        out[6] = q1q3 - q2q0; out[7] = q2q3 + q1q0; out[8] = 1 - sq1 - sq2
    }

    /**
     * Yaw (from the sensor's own reference, not the app's start: the offset
     * cancels in [source]), pitch and roll of the headset from the sensor
     * matrix [m] (HeadTracker.poseFromSensor). [displayRotation] is
     * Android's Surface.ROTATION_* (3 turns the up axis over).
     */
    fun yawPitchRoll(m: DoubleArray, displayRotation: Int, rollSign: Double, out: DoubleArray) {
        val fx = -m[2]
        val fy = -m[5]
        val fz = -m[8]
        val sign = if (displayRotation == 3) -1.0 else 1.0
        val ux = sign * m[0]
        val uy = sign * m[3]
        val uz = sign * m[6]
        val yaw = Math.atan2(fx, fy)
        val pitch = Math.asin(fz.coerceIn(-1.0, 1.0))
        val hLen = Math.sqrt(fx * fx + fy * fy)
        val roll: Double
        if (hLen < 1e-4) {
            roll = 0.0
        } else {
            val dot = fz
            val vx = -fx * dot
            val vy = -fy * dot
            val vz = 1 - fz * dot
            val vLen = Math.sqrt(vx * vx + vy * vy + vz * vz)
            val wx = vx / vLen
            val wy = vy / vLen
            val wz = vz / vLen
            val rx = fy * wz - fz * wy
            val ry = fz * wx - fx * wz
            val rz = fx * wy - fy * wx
            roll = rollSign * Math.atan2(ux * rx + uy * ry + uz * rz, ux * wx + uy * wy + uz * wz)
        }
        out[0] = yaw
        out[1] = pitch
        out[2] = roll
    }

    /** SceneGeometry.headRotation: Ry(yaw) Rx(pitch) Rz(roll), head to world. */
    fun headRotation(yaw: Double, pitch: Double, roll: Double, out: DoubleArray) {
        val cy = Math.cos(yaw)
        val sy = Math.sin(yaw)
        val cp = Math.cos(pitch)
        val sp = Math.sin(pitch)
        val cr = Math.cos(roll)
        val sr = Math.sin(roll)
        val ry = doubleArrayOf(cy, 0.0, sy, 0.0, 1.0, 0.0, -sy, 0.0, cy)
        val rx = doubleArrayOf(1.0, 0.0, 0.0, 0.0, cp, sp, 0.0, -sp, cp)
        val rz = doubleArrayOf(cr, sr, 0.0, -sr, cr, 0.0, 0.0, 0.0, 1.0)
        val t = DoubleArray(9)
        mul(ry, rx, t)
        mul(t, rz, out)
    }

    /** The head's rotation (head to world) for the sensor matrix [m]. */
    fun headFromSensor(m: DoubleArray, displayRotation: Int, rollSign: Double, out: DoubleArray) {
        val ypr = DoubleArray(3)
        yawPitchRoll(m, displayRotation, rollSign, ypr)
        headRotation(ypr[0], ypr[1], ypr[2], out)
    }

    /**
     * The map from a direction in the head now to the same world direction
     * in the head at time T: S = H(T)^T H(now). The compositor samples the
     * picture drawn at T where S sends the screen's direction.
     */
    fun source(hT: DoubleArray, hNow: DoubleArray, out: DoubleArray) {
        val t = DoubleArray(9)
        transpose(hT, t)
        mul(t, hNow, out)
    }

    /** Eye px now to eye px of the picture drawn at T, through [s] (rotation only). */
    fun sourcePx(s: DoubleArray, axisX: Double, axisY: Double, focal: Double, px: Double, py: Double): DoubleArray? {
        val ex = (px - axisX) / focal
        val ey = -(py - axisY) / focal
        val x = s[0] * ex + s[1] * ey + s[2]
        val y = s[3] * ex + s[4] * ey + s[5]
        val z = s[6] * ex + s[7] * ey + s[8]
        if (z <= 0.01) return null
        return doubleArrayOf(axisX + focal * x / z, axisY - focal * y / z)
    }

    /** The angle of the rotation [s], degrees. */
    fun angleDeg(s: DoubleArray): Double {
        val c = ((s[0] + s[4] + s[8]) - 1) / 2
        return Math.toDegrees(Math.acos(c.coerceIn(-1.0, 1.0)))
    }

    fun mul(a: DoubleArray, b: DoubleArray, out: DoubleArray) {
        for (r in 0 until 3) for (c in 0 until 3) {
            out[r * 3 + c] = a[r * 3] * b[c] + a[r * 3 + 1] * b[3 + c] + a[r * 3 + 2] * b[6 + c]
        }
    }

    fun transpose(a: DoubleArray, out: DoubleArray) {
        for (r in 0 until 3) for (c in 0 until 3) out[c * 3 + r] = a[r * 3 + c]
    }
}
