package dev.orion.vision;

/** Matches Dart's GeometryStrip. Extra sampled cells after V1 are ignored. */
final class GeometryStrip {
    static final int WORD = 0xFFFFFF;
    static final int MAGIC_V1 = 0x5AC33C;
    static final int MAGIC_V2 = 0xA53CC3;
    static final int V1_CELLS = 4;
    static final int V2_CELLS = 6;

    static final class Frame {
        final long poseUs, generation; // zero is reserved for legacy V1
        final int sequence;
        Frame(long poseUs, int sequence, long generation) {
            this.poseUs = poseUs;
            this.sequence = sequence;
            this.generation = generation;
        }
    }

    private GeometryStrip() {}

    static Frame decode(int[] cells, boolean allowLegacy) {
        if (cells == null || cells.length == 0) return null;
        boolean v2 = cells[0] == MAGIC_V2;
        if (v2 ? cells.length != V2_CELLS :
                (!allowLegacy || cells[0] != MAGIC_V1
                        || (cells.length != V1_CELLS && cells.length != V2_CELLS))) return null;
        for (int i = 0; i < (v2 ? V2_CELLS : V1_CELLS); i++) {
            if (cells[i] < 0 || cells[i] > WORD) return null;
        }
        long poseUs = ((long) cells[2] << 24) | cells[1];
        long generation = v2 ? ((long) cells[5] << 24) | cells[4] : 0;
        if (v2 && (poseUs == 0 || generation == 0)) return null;
        return new Frame(poseUs, cells[3], generation);
    }

    static boolean allowsLegacyUi(Frame frame) {
        return frame != null && frame.generation == 0;
    }

    // Until the exact EGL geometry/input handoff is active, even malformed V2
    // is never displayed as legacy UI. It still uses the full exclusion band.
    static boolean isTagged(int[] cells) {
        return cells != null && cells.length > 0 && cells[0] == MAGIC_V2;
    }
}
