package dev.orion.vision;

/** Per-frame upright rotation; captured by value before dispatch to hand inference. */
public final class CaptureOrientation {
    public final int degrees;
    private CaptureOrientation(int degrees) { this.degrees = degrees; }
    public static CaptureOrientation of(int degrees) {
        if (degrees != 0 && degrees != 90 && degrees != 180 && degrees != 270) {
            throw new IllegalArgumentException("camera rotation is not an orthogonal quarter-turn");
        }
        return new CaptureOrientation(degrees);
    }

    /** Input x-right/y-down pixel coordinates; output fx,fy,cx,cy,width,height. */
    public double[] intrinsics(float[] focal, float[] principal, int[] dimensions) {
        final double w=dimensions[0], h=dimensions[1], fx=focal[0], fy=focal[1], cx=principal[0], cy=principal[1];
        switch (degrees) {
            case 90: return new double[]{fy,fx,h-cy,cx,h,w};
            case 180: return new double[]{fx,fy,w-cx,h-cy,w,h};
            case 270: return new double[]{fy,fx,cy,w-cx,h,w};
            default: return new double[]{fx,fy,cx,cy,w,h};
        }
    }
}
