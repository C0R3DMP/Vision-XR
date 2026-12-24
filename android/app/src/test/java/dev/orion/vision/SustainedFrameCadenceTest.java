package dev.orion.vision;

import org.junit.Test;
import static org.junit.Assert.*;

public class SustainedFrameCadenceTest {
    @Test public void cap120To60And30() {
        for (int target : new int[]{60, 30}) {
            SustainedFrameCadence p = new SustainedFrameCadence();
            p.update(120, target);
            int draws = 0;
            for (int i=0;i<120;i++) {
                if (p.shouldDraw(i * 8_333_333L)) draws++;
            }
            assertEquals(target, draws);
        }
    }
    @Test public void panelNeverChangesModeButCoolingStillCaps() {
        SustainedFrameCadence p = new SustainedFrameCadence();
        p.update(60, 30);
        assertTrue(p.shouldDraw(0));
        assertFalse(p.shouldDraw(16_666_667));
        assertTrue(p.shouldDraw(33_333_333));
        assertTrue(p.shouldDraw(100_000_000)); // missed frames; no burst
        assertFalse(p.shouldDraw(116_666_667));
        p.update(60, 60);
        assertTrue(p.shouldDraw(133_333_333));
    }
    @Test public void hiddenColorKeepsCalibrationAndRestoresCameraImmediately() {
        HiddenCameraCadence p = new HiddenCameraCadence();
        int draws = 0;
        for (int i=0;i<30;i++) if (p.shouldDraw(false, i*33_333_333L, 1)) draws++;
        assertEquals(10, draws);
        assertTrue(p.shouldDraw(false, 970_000_000L, 2)); // new calibration epoch
        assertFalse(p.shouldDraw(false, 980_000_000L, 2));
        assertTrue(p.shouldDraw(true, 990_000_000L, 2));
    }
}
