import 'dart:async';
import 'dart:typed_data';

import '../ports/audio_port.dart';

/// Records what a sink would play: the format of each utterance, every
/// chunk with the wall time it arrived, and the stops. [playMsPerSecond]
/// lets a test make playback take real time (the default plays instantly).
class FakePcmSink implements PcmSinkPort {
  FakePcmSink({this.playMsPerSecond = 0});

  /// How many wall ms one second of audio takes to "play" in [finish].
  final int playMsPerSecond;

  final List<String> events = <String>[];

  /// Epoch ms of every write, in order.
  final List<int> writeAtMs = <int>[];

  /// Epoch ms of every finish, in order.
  final List<int> finishAtMs = <int>[];
  final List<Uint8List> utterances = <Uint8List>[];
  BytesBuilder? _current;
  int _sampleRate = 0;
  int _channels = 1;
  bool _stopped = false;

  /// The [open] call's length estimate.
  int? lastExpectedMs;

  int? get firstWriteMs => writeAtMs.isEmpty ? null : writeAtMs.first;
  int get sampleRate => _sampleRate;
  int get channels => _channels;

  static int _now() => DateTime.now().millisecondsSinceEpoch;

  @override
  Future<void> open({required int sampleRate, required int channels, int expectedMs = 0}) async {
    lastExpectedMs = expectedMs;
    _sampleRate = sampleRate;
    _channels = channels;
    _stopped = false;
    _current = BytesBuilder(copy: false);
    events.add('open $sampleRate $channels');
  }

  @override
  Future<void> write(Uint8List pcm) async {
    if (_stopped) return;
    // An AudioTrack takes whole frames only; the voice must never send less.
    if (pcm.length % (_channels * 2) != 0) {
      throw StateError('write of ${pcm.length} bytes is not whole ${_channels * 2}-byte frames');
    }
    writeAtMs.add(_now());
    _current?.add(pcm);
    events.add('write ${pcm.length}');
  }

  @override
  Future<Map<String, Object?>?> finish() async {
    final b = _current;
    _current = null;
    if (b == null) return null;
    final bytes = b.takeBytes();
    utterances.add(bytes);
    if (playMsPerSecond > 0 && _sampleRate > 0) {
      final seconds = bytes.length / (_sampleRate * _channels * 2);
      await Future<void>.delayed(Duration(milliseconds: (seconds * playMsPerSecond).round()));
    }
    finishAtMs.add(_now());
    events.add('finish ${bytes.length}');
    return <String, Object?>{'stalls': 0, 'underruns': 0, 'frames': bytes.length ~/ (_channels * 2)};
  }

  @override
  Future<void> stop() async {
    _stopped = true;
    final b = _current;
    _current = null;
    events.add('stop${b == null ? '' : ' ${b.length}'}');
  }
}
