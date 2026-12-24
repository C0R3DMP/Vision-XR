/// Wire format for a geometry-tagged Flutter texture. V1 remains the idle
/// legacy format. V2 is not presented until the geometry transaction is wired.
final class GeometryStrip {
  static const word = 0xFFFFFF;
  static const max48 = 0xFFFFFFFFFFFF;
  static const virtualBit = 0x800000;
  static const magicV1 = 0x5AC33C;
  static const magicV2 = 0xA53CC3;
  static const v1Cells = 4;
  static const v2Cells = 6;

  static List<int> encodeV2(int poseUs, int sequence, int generation) {
    if (poseUs <= 0 || poseUs > max48 || sequence < 0 || sequence > word ||
        generation <= 0 || generation > max48) {
      throw ArgumentError('invalid geometry strip');
    }
    return [magicV2, poseUs & word, (poseUs >> 24) & word,
      sequence, generation & word, (generation >> 24) & word];
  }

  static ({int poseUs, int sequence, int? generation})? decode(
    List<int> cells, {bool allowLegacy = false}
  ) {
    if (cells.isEmpty) return null;
    final v2 = cells[0] == magicV2;
    if (v2 ? cells.length != v2Cells :
        (!allowLegacy || cells[0] != magicV1 ||
          (cells.length != v1Cells && cells.length != v2Cells))) {
      return null;
    }
    // Extra cells after legacy V1 belong to ordinary UI, not its wire format.
    if (cells.take(v2 ? v2Cells : v1Cells).any((v) => v < 0 || v > word)) {
      return null;
    }
    final poseUs = (cells[2] << 24) | cells[1];
    final generation = v2 ? (cells[5] << 24) | cells[4] : null;
    if (v2 && (poseUs == 0 || generation == 0)) return null;
    return (poseUs: poseUs, sequence: cells[3], generation: generation);
  }
}
