import dev.orion.vision.HandInputKernel;

import java.util.Random;

/**
 * Checks and times HandInputKernel on the laptop's JVM. Run from the repo root:
 *
 *   javac -d build/hands_prep android/app/src/main/java/dev/orion/vision/HandInputKernel.java tools/hands_prep/HandsPrepBench.java
 *   java -cp build/hands_prep HandsPrepBench
 *
 * Correctness: every rotation against a reference that converts the whole
 * picture the old way (YuvCopy.toBitmap's formula), rotates it as
 * Matrix.postRotate does and samples it at the same pixel centres; exact
 * equality is required. Timing: the old pipeline's per-pixel work (convert
 * 640 x 480, rotate copy, pad into 1152 x 864) against the new single pass,
 * plain (640 x 480) and padded (356 x 267 inside a 640 x 480 input). The
 * JVM on a laptop is not ART on a throttled phone; the ratio is the point.
 */
public final class HandsPrepBench {
    static final int W = 640, H = 480;

    public static void main(String[] args) {
        Random rnd = new Random(7);
        int yRow = W + 32, uvRow = W + 32, uvPixel = 2; // NV12-like, padded rows
        byte[] y = new byte[yRow * H];
        byte[] u = new byte[uvRow * H / 2];
        byte[] v = new byte[uvRow * H / 2];
        rnd.nextBytes(y);
        rnd.nextBytes(u);
        rnd.nextBytes(v);
        HandInputKernel k = new HandInputKernel();
        int fails = 0;
        for (int rot : new int[] {0, 90, 180, 270}) {
            int uw = HandInputKernel.uprightWidth(W, H, rot), uh = HandInputKernel.uprightHeight(W, H, rot);
            int[] ref = reference(y, yRow, u, v, uvRow, uvPixel, rot);
            for (int[] size : new int[][] {{uw, uh}, {356, 267}, {uw / 2, uh / 2}, {201, 133}}) {
                int ow = size[0], oh = size[1];
                int[] out = new int[ow * oh];
                k.convert(y, yRow, u, v, uvRow, uvPixel, W, H, rot, out, 0, ow, ow, oh);
                int bad = 0;
                for (int j = 0; j < oh; j++) {
                    int sy = (int) (((2L * j + 1) * uh) / (2L * oh));
                    for (int i = 0; i < ow; i++) {
                        int sx = (int) (((2L * i + 1) * uw) / (2L * ow));
                        if (out[j * ow + i] != ref[sy * uw + sx]) bad++;
                    }
                }
                System.out.printf("rotation %3d, %4d x %4d: %s%n", rot, ow, oh, bad == 0 ? "exact" : bad + " px differ");
                if (bad != 0) fails++;
            }
        }
        // Geometry: the padded input at the plain input's size.
        double[] g = HandInputKernel.geometry(640, 480, 0.4, 640);
        System.out.printf("padded geometry (pad 0.4, max side 640): model %.0f x %.0f, picture %.0f x %.0f at (%.0f, %.0f), scale %.5f%n",
                g[0], g[1], g[5], g[6], g[2], g[3], g[4]);
        double[] g0 = HandInputKernel.geometry(640, 480, 0.4, 0);
        System.out.printf("old padded geometry (no cap): model %.0f x %.0f%n", g0[0], g0[1]);

        // Timing.
        int[] plain = new int[W * H];
        int[] padded = new int[640 * 480];
        int[] oldFull = new int[W * H];
        int[] oldRot = new int[W * H];
        int[] oldPad = new int[1152 * 864];
        for (int warm = 0; warm < 300; warm++) {
            k.convert(y, yRow, u, v, uvRow, uvPixel, W, H, 0, plain, 0, W, W, H);
            k.convert(y, yRow, u, v, uvRow, uvPixel, W, H, 0, padded, 107 * 640 + 142, 640, 356, 267);
            oldPipeline(y, yRow, u, v, uvRow, uvPixel, oldFull, oldRot, oldPad);
        }
        int n = 400;
        long t0 = System.nanoTime();
        for (int i = 0; i < n; i++) oldPipeline(y, yRow, u, v, uvRow, uvPixel, oldFull, oldRot, oldPad);
        long t1 = System.nanoTime();
        for (int i = 0; i < n; i++) k.convert(y, yRow, u, v, uvRow, uvPixel, W, H, 0, plain, 0, W, W, H);
        long t2 = System.nanoTime();
        for (int i = 0; i < n; i++) k.convert(y, yRow, u, v, uvRow, uvPixel, W, H, 0, padded, 107 * 640 + 142, 640, 356, 267);
        long t3 = System.nanoTime();
        double old = (t1 - t0) / 1e6 / n, newPlain = (t2 - t1) / 1e6 / n, newPad = (t3 - t2) / 1e6 / n;
        System.out.printf("old pipeline (convert, rotate copy, pad 1152 x 864): %.3f ms%n", old);
        System.out.printf("new plain 640 x 480:  %.3f ms (%.1fx less)%n", newPlain, old / newPlain);
        System.out.printf("new padded 356 x 267: %.3f ms (%.1fx less)%n", newPad, old / newPad);
        if (fails > 0) {
            System.out.println("FAILED");
            System.exit(1);
        }
    }

    /** The old formula on the whole picture, then rotated as Matrix.postRotate turns it. */
    static int[] reference(byte[] y, int yRow, byte[] u, byte[] v, int uvRow, int uvPixel, int rot) {
        int[] px = new int[W * H];
        convertOld(y, yRow, u, v, uvRow, uvPixel, px);
        if (rot == 0) return px;
        int uw = HandInputKernel.uprightWidth(W, H, rot), uh = HandInputKernel.uprightHeight(W, H, rot);
        int[] out = new int[uw * uh];
        for (int sy = 0; sy < H; sy++) {
            for (int sx = 0; sx < W; sx++) {
                int x, yy;
                switch (rot) {
                    case 90: x = H - 1 - sy; yy = sx; break;
                    case 180: x = W - 1 - sx; yy = H - 1 - sy; break;
                    default: x = sy; yy = W - 1 - sx; break; // 270
                }
                out[yy * uw + x] = px[sy * W + sx];
            }
        }
        return out;
    }

    /** YuvCopy.toBitmap's loop (ArCamera.kt), as it ran on the phone. */
    static void convertOld(byte[] y, int yRow, byte[] u, byte[] v, int uvRow, int uvPixel, int[] px) {
        for (int j = 0; j < H; j++) {
            int yo = j * yRow;
            int uvo = (j >> 1) * uvRow;
            for (int i = 0; i < W; i++) {
                int yy = (y[yo + i] & 0xff) - 16;
                int k = uvo + (i >> 1) * uvPixel;
                int uu = (u[k] & 0xff) - 128;
                int vv = (v[k] & 0xff) - 128;
                int c = yy < 0 ? 0 : 1192 * yy;
                int r = (c + 1634 * vv) >> 10;
                int g = (c - 833 * vv - 400 * uu) >> 10;
                int b = (c + 2066 * uu) >> 10;
                r = r < 0 ? 0 : (r > 255 ? 255 : r);
                g = g < 0 ? 0 : (g > 255 ? 255 : g);
                b = b < 0 ? 0 : (b > 255 ? 255 : b);
                px[j * W + i] = (0xff << 24) | (r << 16) | (g << 8) | b;
            }
        }
    }

    /** The old pipeline's pixel work: convert, a full copy (createBitmap), black fill and draw into 1152 x 864. */
    static void oldPipeline(byte[] y, int yRow, byte[] u, byte[] v, int uvRow, int uvPixel, int[] full, int[] rot, int[] pad) {
        convertOld(y, yRow, u, v, uvRow, uvPixel, full);
        System.arraycopy(full, 0, rot, 0, full.length);
        java.util.Arrays.fill(pad, 0xff000000);
        for (int j = 0; j < H; j++) System.arraycopy(rot, j * W, pad, (192 + j) * 1152 + 256, W);
    }
}
