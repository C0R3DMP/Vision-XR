package dev.orion.vision;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Map;

/** Immutable camera-frame hand packet conversion, with no global mutable lens reads. */
public final class ViewportHandMap {
    public final long epoch, revision;
    public final long timestampNs;
    private final float sx, sy, dx, dy;

    private ViewportHandMap(long epoch, long revision, long timestampNs, float sx, float sy, float dx, float dy) {
        this.epoch = epoch;
        this.revision = revision;
        this.timestampNs = timestampNs;
        this.sx = sx;
        this.sy = sy;
        this.dx = dx;
        this.dy = dy;
    }

    private static double number(Map<?, ?> source, String key) {
        Object value = source.get(key);
        return value instanceof Number ? ((Number)value).doubleValue() : Double.NaN;
    }

    private static long exact(Map<?, ?> source, String key) {
        Object value = source.get(key);
        if (!(value instanceof String) || !((String)value).matches("[0-9]{1,18}")) return 0;
        return Long.parseLong((String)value);
    }

    public static ViewportHandMap fromLens(Map<?, ?> lens, long captureNs) {
        if (lens == null || captureNs <= 0) return null;
        Object original = lens.get("view"), metadata = lens.get("viewportBasis");
        if (!(original instanceof Map) || !(metadata instanceof Map)) return null;
        Map<?, ?> old = (Map<?, ?>)original, packet = (Map<?, ?>)metadata;
        if (!"arcore-rear-upright".equals(packet.get("source")) ||
                exact(packet,"captureNs") != captureNs || exact(packet,"revision") != 1) return null;
        long epoch = exact(packet,"epoch"), revision = exact(packet,"revision");
        double oldW = number(old,"width"), oldH = number(old,"height");
        double oldFx = number(old,"fx"), oldFy = number(old,"fy");
        double oldCx = number(old,"cx"), oldCy = number(old,"cy");
        double xs = number(packet,"xSlope"), ys = number(packet,"ySlope");
        double xc = number(packet,"xCenter"), yc = number(packet,"yCenter");
        if (epoch < 1 || exact(lens,"projectionInputEpoch") != epoch || exact(lens,"projectionInputRevision") != revision || !(oldW >= 2 && oldW <= 8192 && oldH >= 2 && oldH <= 8192) ||
                !(oldFx > 0 && Double.isFinite(oldFx) && oldFy > 0 && Double.isFinite(oldFy)) ||
                !(oldCx >= 0 && oldCx <= oldW && oldCy >= 0 && oldCy <= oldH) ||
                !(xs >= .025 && xs <= 50 && ys >= .025 && ys <= 50 && xc > 0 && xc < 1 && yc > 0 && yc < 1)) {
            return null;
        }
        float sx = (float)(xs * (oldW / oldFx)), sy = (float)(ys * (oldH / oldFy));
        float dx = (float)(xc - xs * (oldCx / oldFx)), dy = (float)(yc - ys * (oldCy / oldFy));
        if (!(sx > 0 && sy > 0 && Float.isFinite(sx) && Float.isFinite(sy) &&
                Float.isFinite(dx) && Float.isFinite(dy))) return null;
        return new ViewportHandMap(epoch, revision, captureNs, sx, sy, dx, dy);
    }

    /**
     * Move old upright camera UVs to the exact new upright viewport. Do not
     * clamp off-sensor landmarks; texture sampling still rejects those rays.
     */
    public List<float[]> convert(List<float[]> oldHands) {
        if (oldHands.isEmpty()) return Collections.emptyList();
        List<float[]> output = new ArrayList<>(oldHands.size());
        for (float[] hand : oldHands) {
            if (hand.length != 42) continue;
            float[] updated = new float[42];
            boolean valid = true;
            for (int i=0; i<42; i+=2) {
                updated[i] = sx * hand[i] + dx;
                updated[i+1] = sy * hand[i+1] + dy;
                if (!Float.isFinite(updated[i]) || !Float.isFinite(updated[i+1])) {
                    valid = false; break;
                }
            }
            if (valid) output.add(updated);
        }
        return output;
    }
}
