import 'dart:typed_data';

/// A raw PCM playback sink: 16-bit little-endian samples pushed as they
/// arrive from the network and played with the lowest start latency the
/// device gives. The app implements it over an Android AudioTrack in
/// streaming mode; tests use [FakePcmSink].
abstract class PcmSinkPort {
  /// Opens the track for one utterance. [sampleRate] in Hz, [channels] 1 or 2.
  /// [expectedMs] is the line's length estimated from its text (0 when
  /// unknown); the Android sink sizes its pre-roll from it when the stream
  /// arrives slower than real time.
  Future<void> open({required int sampleRate, required int channels, int expectedMs = 0});

  /// Queues samples. The Android sink queues them natively and returns at
  /// once; playback starts once its jitter buffer holds enough.
  Future<void> write(Uint8List pcm);

  /// Marks the end of the stream and resolves when every written sample has
  /// played, then closes the track. Returns the line's playback numbers
  /// (pre-roll, stalls, underruns, delivery rate ...) when the sink has them.
  Future<Map<String, Object?>?> finish();

  /// Stops at once, drops what is buffered and closes the track.
  Future<void> stop();
}
