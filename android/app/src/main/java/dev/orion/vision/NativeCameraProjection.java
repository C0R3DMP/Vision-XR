package dev.orion.vision;

import java.util.LinkedHashMap;
import java.util.LinkedHashSet;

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
    /** One validated producer basis per epoch in the current wire protocol.
     * A changed basis must retire the epoch, not invent a per-frame revision.
     */
    public static final class Basis {
        public final long epoch, revision;
        public final NativeCameraProjection projection;
        public final int rotation, width, height;
        public final String cameraId;
        private Basis(long epoch, NativeCameraProjection projection,
                      int rotation, int width, int height, String cameraId) {
            this.epoch = epoch;
            this.revision = 1L; // first and only basis in this epoch
            this.projection = projection;
            this.rotation = rotation;
            this.width = width;
            this.height = height;
            this.cameraId = cameraId;
        }
    }

    public static final class Stamp {
        public final Basis basis;
        public final long captureNs;
        // Written/read only under the owning Frames monitor.
        private boolean discarded;
        private Stamp(Basis basis, long captureNs) {
            this.basis = basis;
            this.captureNs = captureNs;
        }
    }

    public static final class Frames {
        private final LinkedHashMap<Long, Stamp> entries = new LinkedHashMap<>();
        // Keep recently submitted timestamps across reset. A delayed old
        // buffer must not be attributed to a new basis with the same timestamp.
        private final LinkedHashSet<Long> recentlySubmitted = new LinkedHashSet<>();
        private long generation;
        private long newestSubmitted;
        private Basis basis;

        public synchronized long reset() {
            entries.clear();
            newestSubmitted = 0L;
            basis = null;
            return ++generation;
        }
        /** A vendor update from a now-retired generation must not mint a
         * fresh epoch after pause/stop reset the producer.
         */
        public synchronized long resetIfCurrent(long expected) {
            return expected > 0 && expected == generation ? reset() : 0L;
        }
        public synchronized long generation() {
            return generation;
        }
        public synchronized Basis bind(long epoch, NativeCameraProjection projection,
                                       int rotation, int width, int height, String cameraId) {
            if (epoch <= 0 || epoch != generation || basis != null || projection == null
                    || rotation < 0 || rotation > 3 || width <= 0 || height <= 0) return null;
            basis = new Basis(epoch, projection, rotation, width, height, cameraId);
            return basis;
        }
        public synchronized boolean isCurrentBasis(Basis candidate) {
            return candidate != null && candidate == basis && candidate.epoch == generation;
        }

        public synchronized Stamp publish(Basis candidate, long timestamp) {
            if (!isCurrentBasis(candidate) || timestamp <= newestSubmitted
                    || !recentlySubmitted.add(timestamp)) return null;
            newestSubmitted = timestamp;
            if (recentlySubmitted.size() > 128) recentlySubmitted.remove(recentlySubmitted.iterator().next());
            Stamp stamp = new Stamp(candidate, timestamp);
            entries.put(timestamp, stamp);
            if (entries.size() > 16) entries.remove(entries.keySet().iterator().next());
            return stamp;
        }
        public synchronized Stamp findStamp(long timestamp) {
            return entries.get(timestamp);
        }
        public synchronized boolean isCurrent(Stamp stamp) {
            // The lookup window exists to resolve newly latched buffers, not
            // to retire already resolved immutable stamps. Discard and basis
            // reset explicitly revoke provenance; age is checked by the caller.
            return stamp != null && isCurrentBasis(stamp.basis) && !stamp.discarded;
        }
        public synchronized void discard(Stamp stamp) {
            if (isCurrent(stamp)) {
                stamp.discarded = true;
                if (entries.get(stamp.captureNs) == stamp) entries.remove(stamp.captureNs);
            }
        }
    }

    /** GL-owner-only snapshot: resolve only when an actual buffer latches,
     * never re-resolve the timestamp of an unchanged latched texture.
     */
    public static final class Latched {
        private Frames owner;
        private Object source;
        private Stamp stamp;

        public void capture(Frames owner, Object source, long captureNs) {
            clear();
            if (owner == null || source == null || captureNs <= 0) return;
            this.owner = owner;
            this.source = source;
            this.stamp = owner.findStamp(captureNs);
        }
        public Stamp current(Frames actualOwner, Object actualSource) {
            return owner != null && owner == actualOwner && source == actualSource
                    && owner.isCurrent(stamp) ? stamp : null;
        }
        public void clear() {
            owner = null;
            source = null;
            stamp = null;
        }
    }
}
