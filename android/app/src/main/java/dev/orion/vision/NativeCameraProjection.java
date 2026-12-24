package dev.orion.vision;

import java.util.LinkedHashMap;

/**
 * Receiver-side angular projection for a producer that has already applied
 * ARCore's viewport-to-texture transform. All camera coordinates below are
 * normalized in that upright viewport, not in the source sensor.
 */
public final class NativeCameraProjection {
    public final float xSlope, ySlope, xCenter, yCenter;

    private NativeCameraProjection(float xSlope, float ySlope, float xCenter, float yCenter) {
        this.xSlope = xSlope;
        this.ySlope = ySlope;
        this.xCenter = xCenter;
        this.yCenter = yCenter;
    }

    /** Rear pinhole, GL column-major: the eye ray has +Z forward while GL uses -Z. */
    public static NativeCameraProjection fromGl(float[] p) {
        if (p == null || p.length != 16) return null;
        for (float x : p) if (!Float.isFinite(x)) return null;
        // Plain rear pinhole, no unexplained flips, shear or perspective terms.
        int[] zero = {1, 2, 3, 4, 6, 7, 12, 13, 15};
        for (int i : zero) if (Math.abs(p[i]) > 0.0001f) return null;
        if (Math.abs(p[11] + 1f) > 0.0001f || p[0] < 0.05f || p[0] > 100f
                || p[5] < 0.05f || p[5] > 100f || Math.abs(p[8]) >= 1f
                || Math.abs(p[9]) >= 1f) return null;
        return new NativeCameraProjection(p[0] * 0.5f, p[5] * 0.5f,
                (1f - p[8]) * 0.5f, (1f + p[9]) * 0.5f);
    }

    /** Top-down upright camera UV, with the established Orion per-eye room-centre offset. */
    public float[] uv(float x, float y, float z, float eyeCenterTan) {
        if (!(z > 0.01f)) return null;
        float u = xSlope * (x / z - eyeCenterTan) + xCenter;
        float v = yCenter - ySlope * y / z;
        if (!(u >= 0 && u <= 1 && v >= 0 && v <= 1)) return null;
        return new float[]{u, v};
    }


    /** Pixel-space inverse of the calibrated normalized UV transform for the same eye. */
    public float[] rectangle(float axisX, float axisY, float eyeFocal, float eyeCenterTan) {
        if (!Float.isFinite(axisX) || !Float.isFinite(axisY) || !Float.isFinite(eyeFocal)
                || !Float.isFinite(eyeCenterTan) || eyeFocal <= 0f) return null;
        float w = eyeFocal / xSlope;
        float h = eyeFocal / ySlope;
        float left = axisX + eyeCenterTan * eyeFocal - xCenter * w;
        float top = axisY - yCenter * h;
        if (!Float.isFinite(w) || !Float.isFinite(h) || !Float.isFinite(left) || !Float.isFinite(top)) {
            return null;
        }
        return new float[]{left, top, w, h};
    }

    /** Compare both edges: for an axis-aligned affine map these bound all inner displacements. */
    public static boolean equivalent(float[] candidate, float[] legacy, float maxEdgeDeltaPx) {
        if (candidate == null || legacy == null || candidate.length != 4 || legacy.length != 4
                || !Float.isFinite(maxEdgeDeltaPx) || maxEdgeDeltaPx < 0f) return false;
        for (int i = 0; i < 4; ++i) {
            if (!Float.isFinite(candidate[i]) || !Float.isFinite(legacy[i])) return false;
        }
        if (candidate[2] <= 0 || candidate[3] <= 0 || legacy[2] <= 0 || legacy[3] <= 0) return false;
        for (int axis = 0; axis < 2; ++axis) {
            if (Math.abs(candidate[axis] - legacy[axis]) > maxEdgeDeltaPx ||
                Math.abs(candidate[axis] + candidate[axis+2] - legacy[axis] - legacy[axis+2]) > maxEdgeDeltaPx) return false;
        }
        return true;
    }

    /**
     * One producer/consumer pair per Activity. A generation number prevents a
     * previous output surface from publishing after teardown or transition.
     */
    public static final class Frames {
        private final LinkedHashMap<Long, NativeCameraProjection> entries = new LinkedHashMap<>();
        private long generation;

        public synchronized long reset() {
            entries.clear();
            return ++generation;
        }
        public synchronized long generation() {
            return generation;
        }
        public synchronized void publish(long epoch, long timestamp, NativeCameraProjection p) {
            if (epoch != generation || timestamp <= 0 || p == null) return;
            entries.put(timestamp, p);
            if (entries.size() > 16) entries.remove(entries.keySet().iterator().next());
        }
        public synchronized long epochOf(long timestamp, NativeCameraProjection projection) {
            return projection != null && entries.get(timestamp) == projection ? generation : 0L;
        }
        public synchronized NativeCameraProjection find(long timestamp) {
            return entries.get(timestamp);
        }
        public synchronized void discard(long epoch, long timestamp) {
            if (epoch == generation) entries.remove(timestamp);
        }
    }
}
