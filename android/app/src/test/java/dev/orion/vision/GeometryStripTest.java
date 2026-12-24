package dev.orion.vision;

import static org.junit.Assert.*;
import java.nio.file.Files;
import java.nio.file.Path;
import org.junit.Test;

public class GeometryStripTest {
    @Test public void sharedWireFixturesDecodeExactly() throws Exception {
        Path root = Path.of("").toAbsolutePath();
        while (root != null && !Files.exists(root.resolve("test/fixtures/geometry_strip_v2.tsv"))) {
            root = root.getParent();
        }
        assertNotNull("shared fixture root", root);
        int count = 0;
        for (String line : Files.readAllLines(root.resolve("test/fixtures/geometry_strip_v2.tsv"))) {
            if (line.isBlank() || line.startsWith("#")) continue;
            String[] v = line.split(" ");
            int[] cells = new int[6];
            for (int i = 0; i < 6; i++) cells[i] = Integer.parseInt(v[i + 3], 16);
            GeometryStrip.Frame f = GeometryStrip.decode(cells, false);
            assertNotNull(f);
            assertEquals(Long.parseLong(v[0], 16), f.poseUs);
            assertEquals(Integer.parseInt(v[1], 16), f.sequence);
            assertEquals(Long.parseLong(v[2], 16), f.generation);
            assertTrue(GeometryStrip.isTagged(cells));
            assertFalse(GeometryStrip.allowsLegacyUi(f));
            count++;
        }
        assertEquals(4, count);
    }

    @Test public void legacyExtraPixelsIgnoredAndNeverTagged() {
        int[] legacy = {GeometryStrip.MAGIC_V1, 0, 0, 0x80004d, -1, 0x1000000};
        assertNull(GeometryStrip.decode(legacy, false));
        GeometryStrip.Frame f = GeometryStrip.decode(legacy, true);
        assertNotNull(f);
        assertEquals(0, f.poseUs);
        assertEquals(0x80004d, f.sequence);
        assertEquals(0L, f.generation);
        assertFalse(GeometryStrip.isTagged(legacy));
        assertTrue(GeometryStrip.allowsLegacyUi(f));
    }

    @Test public void malformedTaggedStripIsNotLegacy() {
        int m = GeometryStrip.MAGIC_V2;
        for (int[] invalid : new int[][] {
                {m,1,0,0}, {m,1,0,0,1}, {m,1,0,0,1,0,0},
                {m,0,0,0,1,0}, {m,1,0,0,0,0},
                {m,1,0,0,1,-1}, {m,1,0,0,1,0x1000000}
        }) {
            assertNull(GeometryStrip.decode(invalid, true));
            assertTrue(GeometryStrip.isTagged(invalid));
            assertFalse(GeometryStrip.allowsLegacyUi(GeometryStrip.decode(invalid, true)));
        }
        assertNull(GeometryStrip.decode(new int[]{0,1,0,0,1,0}, true));
        assertFalse(GeometryStrip.allowsLegacyUi(null));
    }
}
