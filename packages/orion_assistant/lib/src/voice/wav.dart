import 'dart:math' as math;
import 'dart:typed_data';

/// The format block of a RIFF WAVE stream and where its samples start.
class WavHeader {
  const WavHeader({
    required this.sampleRate,
    required this.channels,
    required this.bitsPerSample,
    required this.dataOffset,
  });

  final int sampleRate;
  final int channels;
  final int bitsPerSample;

  /// Byte offset of the first sample in the stream.
  final int dataOffset;

  int get bytesPerFrame => channels * bitsPerSample ~/ 8;

  /// Parses the header out of the first bytes of a WAV stream. Returns null
  /// when [bytes] does not yet hold the whole header (the caller reads more)
  /// and throws when the bytes are not a PCM WAVE file at all. Streaming
  /// writers put 0 or 0xFFFFFFFF in the size fields, so the sizes are ignored.
  static WavHeader? parse(Uint8List bytes) {
    if (bytes.length < 12) return null;
    final d = ByteData.sublistView(bytes);
    if (_tag(d, 0) != 'RIFF' || _tag(d, 8) != 'WAVE') {
      throw const FormatException('not a RIFF WAVE stream');
    }
    var pos = 12;
    int? sampleRate;
    int? channels;
    int? bits;
    while (true) {
      if (bytes.length < pos + 8) return null;
      final id = _tag(d, pos);
      final size = d.getUint32(pos + 4, Endian.little);
      if (id == 'fmt ') {
        if (bytes.length < pos + 8 + 16) return null;
        final format = d.getUint16(pos + 8, Endian.little);
        if (format != 1 && format != 0xFFFE) throw FormatException('WAVE format $format is not PCM');
        channels = d.getUint16(pos + 10, Endian.little);
        sampleRate = d.getUint32(pos + 12, Endian.little);
        bits = d.getUint16(pos + 22, Endian.little);
        pos += 8 + size + (size.isOdd ? 1 : 0);
      } else if (id == 'data') {
        if (sampleRate == null || channels == null || bits == null) {
          throw const FormatException('data chunk before fmt chunk');
        }
        return WavHeader(sampleRate: sampleRate, channels: channels, bitsPerSample: bits, dataOffset: pos + 8);
      } else {
        // LIST, fact and friends: skip.
        if (size == 0xFFFFFFFF) throw FormatException('unbounded $id chunk before data');
        pos += 8 + size + (size.isOdd ? 1 : 0);
      }
    }
  }

  static String _tag(ByteData d, int at) => String.fromCharCodes(<int>[
        d.getUint8(at),
        d.getUint8(at + 1),
        d.getUint8(at + 2),
        d.getUint8(at + 3),
      ]);
}

/// A complete 16-bit PCM WAV file around [pcm].
Uint8List wavFile(Uint8List pcm, {required int sampleRate, required int channels}) {
  final out = ByteData(44 + pcm.length);
  void tag(int at, String s) {
    for (var i = 0; i < 4; i++) {
      out.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  out.setUint32(4, 36 + pcm.length, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  out.setUint32(16, 16, Endian.little);
  out.setUint16(20, 1, Endian.little);
  out.setUint16(22, channels, Endian.little);
  out.setUint32(24, sampleRate, Endian.little);
  out.setUint32(28, sampleRate * channels * 2, Endian.little);
  out.setUint16(32, channels * 2, Endian.little);
  out.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  out.setUint32(40, pcm.length, Endian.little);
  final bytes = out.buffer.asUint8List();
  bytes.setRange(44, 44 + pcm.length, pcm);
  return bytes;
}

/// A deterministic test tone: [seconds] of a sine at [hz] with a short fade
/// in and out, 16-bit mono. The fixture WAV in test/fixtures is this.
Uint8List tonePcm({double seconds = 0.6, double hz = 440, int sampleRate = 44100}) {
  final n = (seconds * sampleRate).round();
  final out = ByteData(n * 2);
  final fade = (0.02 * sampleRate).round();
  for (var i = 0; i < n; i++) {
    var a = 0.4 * math.sin(2 * math.pi * hz * i / sampleRate);
    if (i < fade) a *= i / fade;
    if (n - i < fade) a *= (n - i) / fade;
    out.setInt16(i * 2, (a * 32767).round(), Endian.little);
  }
  return out.buffer.asUint8List();
}
