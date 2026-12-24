package dev.orion.vision;

/**
 * The hand model's input straight from a YUV_420_888 picture, in one pass:
 * colour conversion, the
 * upright rotation and the downscale together, written into a region of an
 * ARGB buffer. Before 2026-11-17 the same picture went through three full
 * copies (YUV to a 640 x 480 ARGB bitmap, a rotated copy, then a 1152 x 864
 * padded bitmap drawn with filtering), 50 ms a frame on the hot phone.
 *
 * Pure Java with no Android types, so the laptop can test it and time it
 * (tools/hands_prep). Nearest-neighbour sampling: the model resizes the
 * picture to 192 x 192 for the palm detector and crops the hand to 224 x 224
 * for the landmarks, so the input is resampled again either way.
 *
 * Not thread safe: one instance per thread (the analysis thread has one).
 */
public final class HandInputKernel {
    private static final int[] Y = new int[256];
    private static final int[] RV = new int[256];
    private static final int[] GV = new int[256];
    private static final int[] GU = new int[256];
    private static final int[] BU = new int[256];
    /** Clamp to 0..255 by table, index v + CLAMP_OFF (v from -259 to 534). */
    private static final int CLAMP_OFF = 384;
    private static final int[] CLAMP = new int[1024];

    static {
        for (int i = 0; i < 256; i++) {
            int yy = i - 16;
            Y[i] = yy < 0 ? 0 : 1192 * yy;
            RV[i] = 1634 * (i - 128);
            GV[i] = 833 * (i - 128);
            GU[i] = 400 * (i - 128);
            BU[i] = 2066 * (i - 128);
        }
        for (int i = 0; i < CLAMP.length; i++) {
            int v = i - CLAMP_OFF;
            CLAMP[i] = v < 0 ? 0 : (v > 255 ? 255 : v);
        }
    }

    // Per-column and per-row source offsets, kept between calls.
    private int[] colA = new int[0];
    private int[] colB = new int[0];
    private int[] rowA = new int[0];
    private int[] rowB = new int[0];

    /** The upright picture's width for a sensor picture and rotation. */
    public static int uprightWidth(int srcW, int srcH, int rotation) {
        return rotation == 90 || rotation == 270 ? srcH : srcW;
    }

    public static int uprightHeight(int srcW, int srcH, int rotation) {
        return rotation == 90 || rotation == 270 ? srcW : srcH;
    }

    /**
     * Converts the sensor picture ([srcW] x [srcH], planes as YUV_420_888
     * gives them), turned upright by [rotation] (0, 90, 180, 270 clockwise,
     * as Matrix.postRotate turns it), scaled to [outW] x [outH], into [out]
     * starting at [outOffset] with [outStride] ints per row. Opaque ARGB.
     */
    public void convert(
            byte[] y, int yRow, byte[] u, byte[] v, int uvRow, int uvPixel,
            int srcW, int srcH, int rotation,
            int[] out, int outOffset, int outStride, int outW, int outH) {
        final int uw = uprightWidth(srcW, srcH, rotation);
        final int uh = uprightHeight(srcW, srcH, rotation);
        if (rotation == 0 && outW == srcW && outH == srcH && (srcW & 1) == 0) {
            convertSame(y, yRow, u, v, uvRow, uvPixel, srcW, srcH, out, outOffset, outStride);
            return;
        }
        if (colA.length < outW) {
            colA = new int[outW];
            colB = new int[outW];
        }
        if (rowA.length < outH) {
            rowA = new int[outH];
            rowB = new int[outH];
        }
        final boolean swap = rotation == 90 || rotation == 270;
        // Upright coordinates of each output column and row (pixel centres).
        for (int i = 0; i < outW; i++) {
            int x = (int) (((2L * i + 1) * uw) / (2L * outW));
            if (x >= uw) x = uw - 1;
            colA[i] = x;
        }
        for (int j = 0; j < outH; j++) {
            int yy = (int) (((2L * j + 1) * uh) / (2L * outH));
            if (yy >= uh) yy = uh - 1;
            rowA[j] = yy;
        }
        // Upright (x, y) to sensor (sx, sy):
        //   0: (x, y); 90: (y, srcH-1-x); 180: (srcW-1-x, srcH-1-y); 270: (srcW-1-y, x).
        if (!swap) {
            for (int i = 0; i < outW; i++) {
                int sx = rotation == 180 ? srcW - 1 - colA[i] : colA[i];
                colA[i] = sx; // the Y offset in a row
                colB[i] = (sx >> 1) * uvPixel; // the UV offset in a row
            }
            for (int j = 0; j < outH; j++) {
                int sy = rotation == 180 ? srcH - 1 - rowA[j] : rowA[j];
                rowA[j] = sy * yRow;
                rowB[j] = (sy >> 1) * uvRow;
            }
        } else {
            for (int i = 0; i < outW; i++) {
                int sy = rotation == 90 ? srcH - 1 - colA[i] : colA[i];
                colA[i] = sy * yRow;
                colB[i] = (sy >> 1) * uvRow;
            }
            for (int j = 0; j < outH; j++) {
                int sx = rotation == 90 ? rowA[j] : srcW - 1 - rowA[j];
                rowA[j] = sx;
                rowB[j] = (sx >> 1) * uvPixel;
            }
        }
        final int[] ya = Y, rv = RV, gv = GV, gu = GU, bu = BU, cl = CLAMP;
        final int[] ca = colA, cb = colB;
        for (int j = 0; j < outH; j++) {
            final int ra = rowA[j];
            final int rb = rowB[j];
            int o = outOffset + j * outStride;
            for (int i = 0; i < outW; i++) {
                final int c = ya[y[ra + ca[i]] & 0xff];
                final int k = rb + cb[i];
                final int uu = u[k] & 0xff;
                final int vv = v[k] & 0xff;
                final int r = cl[((c + rv[vv]) >> 10) + CLAMP_OFF];
                final int g = cl[((c - gv[vv] - gu[uu]) >> 10) + CLAMP_OFF];
                final int b = cl[((c + bu[uu]) >> 10) + CLAMP_OFF];
                out[o++] = 0xff000000 | (r << 16) | (g << 8) | b;
            }
        }
    }

    /**
     * The upright, unscaled case (the plain input under ARCore on the S22
     * Ultra): rows in order, one chroma sample per pixel pair.
     */
    private static void convertSame(
            byte[] y, int yRow, byte[] u, byte[] v, int uvRow, int uvPixel,
            int w, int h, int[] out, int outOffset, int outStride) {
        final int[] ya = Y, cl = CLAMP;
        for (int j = 0; j < h; j++) {
            int yo = j * yRow;
            int k = (j >> 1) * uvRow;
            int o = outOffset + j * outStride;
            for (int i = 0; i < w; i += 2, k += uvPixel) {
                final int uu = (u[k] & 0xff) - 128;
                final int vv = (v[k] & 0xff) - 128;
                final int dr = 1634 * vv + (CLAMP_OFF << 10);
                final int dg = -833 * vv - 400 * uu + (CLAMP_OFF << 10);
                final int db = 2066 * uu + (CLAMP_OFF << 10);
                int c = ya[y[yo++] & 0xff];
                out[o++] = 0xff000000 | (cl[(c + dr) >> 10] << 16) | (cl[(c + dg) >> 10] << 8) | cl[(c + db) >> 10];
                c = ya[y[yo++] & 0xff];
                out[o++] = 0xff000000 | (cl[(c + dr) >> 10] << 16) | (cl[(c + dg) >> 10] << 8) | cl[(c + db) >> 10];
            }
        }
    }

    /**
     * The model input's geometry for an upright picture [uw] x [uh] with
     * [pad] of its size added in black on every side, the whole scaled so its
     * longest side is at most [maxSide] (0: no cap): {modelW, modelH, padL,
     * padT, scale, innerW, innerH}. padL and padT are whole px and the scale
     * is innerW / uw, the figures the picture is really drawn with, which Dart
     * maps back (camera_geometry.dart, HandInputGeometry).
     */
    public static double[] geometry(int uw, int uh, double pad, int maxSide) {
        double pw = uw * (1 + 2 * pad);
        double ph = uh * (1 + 2 * pad);
        double k = maxSide > 0 ? Math.min(1.0, maxSide / Math.max(pw, ph)) : 1.0;
        int mw = (int) Math.round(pw * k);
        int mh = (int) Math.round(ph * k);
        int iw = Math.max(1, (int) Math.round(uw * k));
        int ih = Math.max(1, (int) Math.round(uh * k));
        int pl = (int) Math.round(uw * pad * k);
        int pt = (int) Math.round(uh * pad * k);
        if (pl + iw > mw) pl = Math.max(0, mw - iw);
        if (pt + ih > mh) pt = Math.max(0, mh - ih);
        return new double[] {mw, mh, pl, pt, (double) iw / uw, iw, ih};
    }
}
