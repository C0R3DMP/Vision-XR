import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../loop/turn_timing.dart';
import '../ports/audio_port.dart';
import '../ports/speech_port.dart';
import 'wav.dart';

/// How Orion's lines are rendered by Fish Audio.
class FishVoiceConfig {
  const FishVoiceConfig({
    this.endpoint = 'https://api.fish.audio/v1/tts',
    this.model = 'drama-3',
    this.referenceId = '9a68c1d739134940a4297c996c5ca6a1',
    this.format = 'wav',
    this.temperature = 0.65,
    this.topP = 0.8,
    this.latency = 'normal',
    this.normalize = true,
    this.requestTimeout = const Duration(seconds: 15),
    this.streamTimeout = const Duration(seconds: 60),
  });

  /// `POST /v1/tts`; the response is a chunked audio stream.
  final String endpoint;

  /// The `model` request header. Drama 3 is my choice.
  final String model;

  /// The Orion voice on my Fish account.
  final String referenceId;

  /// `wav`: the header names the sample rate and channels, the samples need
  /// no decoder, and the first chunk plays the moment it lands.
  final String format;
  final double temperature;
  final double topP;
  final String latency;

  /// Fish rewrites numbers, dates and units as words. The prompt asks the
  /// model to write them as words too, so this is the second net.
  final bool normalize;
  final Duration requestTimeout;
  final Duration streamTimeout;

  Map<String, Object?> body(String text, String language) => <String, Object?>{
        'text': text,
        'reference_id': referenceId,
        'format': format,
        'normalize': normalize,
        'latency': latency,
        'temperature': temperature,
        'top_p': topP,
        'language': language,
      };
}

/// Removes the tone tags (`[warm] ...`) for the transcript and for the
/// Android voice, which would read them aloud.
String stripVoiceTags(String text) =>
    text.replaceAll(_tag, ' ').replaceAll(RegExp(r'[ \t]{2,}'), ' ').replaceAll(RegExp(r' ([.,!?ØŸØŒ])'), r'$1').trim();

final RegExp _tag = RegExp(r'\[[^\]\n]{1,60}\]');

/// The length of a spoken line estimated from its text, for the sink's
/// pre-roll: about 75 ms a character in English and 100 in Arabic (Drama 3
/// with the Orion voice on the phone, 2026-11-18: 68 to 71 ms English, 90 to
/// 112 ms Arabic). An overestimate only makes the pre-roll safer.
int expectedSpeechMs(String text, String language) {
  final words = stripVoiceTags(text);
  final perChar = language.toLowerCase().startsWith('ar') ? 100 : 75;
  return words.length * perChar;
}

/// A stable 128-bit hex digest of [s] (four FNV-1a 32-bit chains), for the
/// audio cache file names.
String contentHash(String s) {
  final bytes = utf8.encode(s);
  final out = StringBuffer();
  for (final seed in const <int>[0x811c9dc5, 0x01000193, 0x9e3779b9, 0x7f4a7c15]) {
    var h = seed;
    for (final b in bytes) {
      h = ((h ^ b) * 16777619) & 0xFFFFFFFF;
    }
    out.write(h.toRadixString(16).padLeft(8, '0'));
  }
  return out.toString();
}

class _Utterance {
  _Utterance(this.text, this.language, this.rec);

  final String text;
  final String language;
  final VoiceRecord rec;
  final Completer<void> ready = Completer<void>();
  final Completer<void> done = Completer<void>();
  final StreamController<Uint8List> pcm = StreamController<Uint8List>();
  final BytesBuilder file = BytesBuilder(copy: false);

  /// Bytes of an incomplete frame held back from the last chunk, so every
  /// chunk handed to the sink is whole 16-bit frames (an AudioTrack takes
  /// whole frames only; a stray byte would shift every later sample).
  Uint8List carry = Uint8List(0);
  WavHeader? header;

  /// Queues [bytes] for playback in whole frames, keeping the tail for the next chunk.
  void addPcm(Uint8List bytes) {
    final frame = header!.bytesPerFrame;
    Uint8List data = bytes;
    if (carry.isNotEmpty) {
      data = Uint8List(carry.length + bytes.length)
        ..setRange(0, carry.length, carry)
        ..setRange(carry.length, carry.length + bytes.length, bytes);
    }
    final whole = data.length - data.length % frame;
    carry = whole == data.length ? Uint8List(0) : Uint8List.fromList(data.sublist(whole));
    if (whole > 0) pcm.add(whole == data.length ? data : Uint8List.sublistView(data, 0, whole));
  }
  Object? failure;
  StreamSubscription<List<int>>? sub;
  bool cancelled = false;
  File? cacheFile;

  void markReady() {
    if (!ready.isCompleted) ready.complete();
  }

  void closePcm() {
    if (!pcm.isClosed) pcm.close();
  }
}

/// Orion's voice: Fish Audio Drama 3 with my Orion voice, streamed
/// into a PCM sink as it is generated.
///
/// - Each [speak] is one request. Requests start the moment a line is
///   queued, so the next sentence is fetched while the current one plays;
///   playback stays in order through one serial player.
/// - [stop] cancels the queue, the in-flight requests and the track at once
///   (a new command, the wake word).
/// - Finished audio is cached by a hash of the text, voice and sampling
///   settings, so a repeated phrase never calls the API twice.
/// - Without a key, or when a request fails, the line goes to the
///   [fallback] engine (Android TextToSpeech) with the tone tags removed and
///   [status] says why. The key is read into memory only and never logged.
/// - Every line's timings are kept as a voice record (in memory, see TurnTimings).
class FishVoice extends TextToSpeechPort {
  FishVoice({
    required this.keyProvider,
    required this.sink,
    this.fallback,
    this.cacheDir,
    this.log,
    this.config = const FishVoiceConfig(),
    http.Client? client,
  }) : _client = client ?? http.Client();

  /// Reads the key when a request is built; the key stays in memory only
  /// and is never logged or shown.
  final Future<String?> Function() keyProvider;
  final PcmSinkPort sink;
  final TextToSpeechPort? fallback;
  final Directory? cacheDir;
  final TurnTimings? log;
  final FishVoiceConfig config;
  final http.Client _client;

  /// What the HUD shows: the engine in use and why.
  final ValueNotifier<String> _status = ValueNotifier<String>('voice starting');

  final List<_Utterance> _queue = <_Utterance>[];

  /// Cache files still being written, so a repeat of a line that just
  /// finished waits for the file instead of calling the API again.
  final Map<String, Future<void>> _cacheWrites = <String, Future<void>>{};

  /// The cache files of the app's own fixed lines ([prefetch]). Only these
  /// are ever written to the phone: a reply made for the wearer plays from
  /// memory and is not kept.
  final Set<String> _fixed = <String>{};
  _Utterance? _current;
  bool _playing = false;
  bool _speaking = false;
  bool _hasKey = false;

  static const String noKeyStatus = 'no Fish Audio key: phone voice';

  @override
  ValueListenable<String> get status => _status;

  @override
  String get engineName => _hasKey ? config.model : 'android';

  @override
  bool get queuesInternally => true;

  bool get hasKey => _hasKey;

  @override
  Future<void> initialize() async {
    await fallback?.initialize();
    await refresh();
  }

  @override
  Future<void> refresh() async {
    final key = await keyProvider();
    final has = key != null && key.trim().isNotEmpty;
    if (has != _hasKey || _status.value == 'voice starting') {
      _hasKey = has;
      _status.value = has ? config.model : noKeyStatus;
    }
  }

  @override
  bool get isSpeaking => _speaking || (fallback?.isSpeaking ?? false);

  @override
  Future<void> speak(String text, {String language = 'en-US'}) async {
    final t = text.trim();
    if (t.isEmpty) return;
    if (!_hasKey) {
      await refresh();
      if (!_hasKey) {
        await _fallbackSpeak(t, language, VoiceRecord(text: t, language: language, startedAt: DateTime.now()), 'no key');
        return;
      }
    }
    final u = _Utterance(t, language, VoiceRecord(text: t, language: language, startedAt: DateTime.now()));
    _queue.add(u);
    _speaking = true;
    unawaited(_fetch(u));
    if (!_playing) {
      _playing = true;
      unawaited(_runQueue());
    }
    await u.done.future;
  }

  @override
  Future<void> stop() async {
    final waiting = <_Utterance>[..._queue];
    _queue.clear();
    final playing = _current;
    for (final u in <_Utterance>[...waiting, ?playing]) {
      u.cancelled = true;
      unawaited(u.sub?.cancel());
      u.closePcm();
      u.markReady();
    }
    // The playing line ends through its player; the waiting ones end here.
    for (final u in waiting) {
      u.rec.error = 'cancelled';
      u.rec.markEnd();
      log?.addVoice(u.rec);
      if (!u.done.isCompleted) u.done.complete();
    }
    _speaking = false;
    try {
      await sink.stop();
    } catch (_) {}
    await fallback?.stop();
  }

  /// Renders [text] into the voice cache without playing it (the fast
  /// path's fixed lines, warmed while the headset is idle). Returns true when
  /// the line is in the cache afterwards. One request at a time.
  Future<bool> prefetch(String text, {String language = 'en-US'}) async {
    final t = text.trim();
    if (t.isEmpty || cacheDir == null) return false;
    if (!_hasKey) await refresh();
    if (!_hasKey) return false;
    final u = _Utterance(t, language, VoiceRecord(text: t, language: language, startedAt: DateTime.now()));
    final f = _cacheFileFor(u);
    if (f != null) _fixed.add(f.path);
    if (f != null && await f.exists()) return true;
    final drain = u.pcm.stream.drain<void>();
    await _fetch(u);
    await drain;
    final w = f == null ? null : _cacheWrites[f.path];
    if (w != null) await w;
    return u.failure == null && f != null && await f.exists();
  }

  // The fetch side ---------------------------------------------------------

  String _fishLanguage(String language) => language.toLowerCase().startsWith('ar') ? 'ar' : 'en';

  File? _cacheFileFor(_Utterance u) {
    final d = cacheDir;
    if (d == null) return null;
    final key = <String>[
      config.model,
      config.referenceId,
      config.temperature.toString(),
      config.topP.toString(),
      config.format,
      _fishLanguage(u.language),
      u.text,
    ].join('|');
    return File('${d.path}${Platform.pathSeparator}${contentHash(key)}.wav');
  }

  Future<void> _fetch(_Utterance u) async {
    try {
      final f = u.cacheFile = _cacheFileFor(u);
      if (f != null) await _cacheWrites[f.path];
      if (f != null && await f.exists()) {
        final bytes = await f.readAsBytes();
        final h = WavHeader.parse(bytes);
        if (h != null && bytes.length > h.dataOffset) {
          u.rec.cached = true;
          u.header = h;
          u.rec.markRequestSent();
          u.rec.markFirstAudio();
          u.addPcm(Uint8List.sublistView(bytes, h.dataOffset));
          u.closePcm();
          u.markReady();
          return;
        }
      }
      final key = await keyProvider();
      if (key == null || key.trim().isEmpty) throw const VoiceError('no key');
      final req = http.Request('POST', Uri.parse(config.endpoint))
        ..headers['authorization'] = 'Bearer ${key.trim()}'
        ..headers['content-type'] = 'application/json'
        ..headers['model'] = config.model
        ..body = jsonEncode(config.body(u.text, _fishLanguage(u.language)));
      u.rec.markRequestSent();
      final resp = await _client.send(req).timeout(config.requestTimeout);
      if (u.cancelled) return;
      if (resp.statusCode != 200) {
        final body = await resp.stream.bytesToString().timeout(config.requestTimeout, onTimeout: () => '');
        throw VoiceError('HTTP ${resp.statusCode}', detail: body.length > 160 ? body.substring(0, 160) : body);
      }
      final streamDone = Completer<void>();
      final head = BytesBuilder(copy: false);
      u.sub = resp.stream.listen(
        (chunk) {
          if (u.cancelled || u.pcm.isClosed) return;
          final bytes = Uint8List.fromList(chunk);
          if (u.header == null) {
            head.add(bytes);
            final sofar = head.toBytes();
            final WavHeader? h;
            try {
              h = WavHeader.parse(sofar);
            } catch (e) {
              if (!streamDone.isCompleted) streamDone.completeError(e);
              unawaited(u.sub?.cancel());
              return;
            }
            if (h == null) return;
            u.header = h;
            u.file.add(sofar);
            final rest = Uint8List.sublistView(sofar, h.dataOffset);
            if (rest.isNotEmpty) {
              u.rec.markFirstAudio();
              u.addPcm(rest);
            }
            u.markReady();
          } else {
            u.file.add(bytes);
            u.rec.markFirstAudio();
            u.addPcm(bytes);
          }
        },
        onError: (Object e) {
          if (!streamDone.isCompleted) streamDone.completeError(e);
        },
        onDone: () {
          if (!streamDone.isCompleted) streamDone.complete();
        },
        cancelOnError: true,
      );
      await streamDone.future.timeout(config.streamTimeout);
      if (u.cancelled) return;
      if (u.header == null) throw const VoiceError('the stream ended before the WAV header');
      // A trailing partial frame (under one sample) is dropped.
      u.closePcm();
      u.markReady();
      if (f != null && _fixed.contains(f.path) && u.file.length > u.header!.dataOffset) {
        final w = _writeCache(f, u.file.takeBytes());
        _cacheWrites[f.path] = w;
        unawaited(w.whenComplete(() => _cacheWrites.remove(f.path)));
      }
    } catch (e) {
      u.failure = e;
      u.closePcm();
      u.markReady();
    }
  }

  Future<void> _writeCache(File f, Uint8List bytes) async {
    try {
      await f.parent.create(recursive: true);
      final tmp = File('${f.path}.part');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(f.path);
    } catch (_) {}
  }

  // The play side ----------------------------------------------------------

  Future<void> _runQueue() async {
    try {
      while (_queue.isNotEmpty) {
        final u = _queue.removeAt(0);
        _current = u;
        await _play(u);
        _current = null;
      }
    } finally {
      _playing = false;
      _speaking = false;
      _current = null;
    }
  }

  Future<void> _play(_Utterance u) async {
    var opened = false;
    try {
      await u.ready.future;
      if (u.cancelled) return;
      final failure = u.failure;
      if (failure != null) {
        _status.value = '${config.model} ${_describe(failure)}: Android voice';
        await _fallbackSpeak(u.text, u.language, u.rec, _describe(failure), fresh: false);
        return;
      }
      final h = u.header!;
      final openAtMs = u.rec.nowMs;
      await sink.open(sampleRate: h.sampleRate, channels: h.channels, expectedMs: expectedSpeechMs(u.text, u.language));
      opened = true;
      await for (final chunk in u.pcm.stream) {
        if (u.cancelled) break;
        u.rec.firstWriteMs ??= u.rec.nowMs;
        u.rec.bytes += chunk.length;
        await sink.write(chunk);
      }
      if (!u.cancelled) {
        final stats = await sink.finish();
        u.rec.playback = stats;
        // First play is when the sound started: the sink's own start when it
        // reports one (after its pre-roll), else the first write.
        final playedAt = stats?['played_at_ms'];
        if (playedAt is num) {
          u.rec.firstPlayMs ??= openAtMs + playedAt.toInt();
        } else {
          u.rec.firstPlayMs ??= u.rec.firstWriteMs;
        }
        u.rec.engine = u.rec.cached ? '${config.model} (cached)' : config.model;
        if (_status.value != config.model) _status.value = config.model;
      }
    } catch (e) {
      // A stop (a new command, push to talk) closes the track under a write;
      // that is the cancel working, not a failure.
      u.rec.error = u.cancelled ? 'cancelled' : e.toString();
      if (opened) {
        try {
          await sink.stop();
        } catch (_) {}
      }
    } finally {
      u.rec.markEnd();
      log?.addVoice(u.rec);
      if (!u.done.isCompleted) u.done.complete();
    }
  }

  Future<void> _fallbackSpeak(String text, String language, VoiceRecord rec, String reason, {bool fresh = true}) async {
    rec.engine = 'android-tts';
    rec.error ??= reason;
    final fb = fallback;
    try {
      if (fb != null) {
        _speaking = true;
        rec.markFirstPlay();
        await fb.speak(stripVoiceTags(text), language: language);
      }
    } catch (e) {
      rec.error = '$reason; android: $e';
    } finally {
      _speaking = false;
      if (fresh) {
        rec.markEnd();
        log?.addVoice(rec);
      }
    }
  }

  String _describe(Object e) => switch (e) {
        VoiceError(:final message) => message,
        TimeoutException() => 'timed out',
        SocketException() => 'offline',
        http.ClientException() => 'offline',
        FormatException(:final message) => 'bad audio ($message)',
        _ => 'failed',
      };

  void dispose() {
    _client.close();
    _status.dispose();
  }
}

/// A failure of the voice request that is safe to show (never the key).
class VoiceError implements Exception {
  const VoiceError(this.message, {this.detail});
  final String message;
  final String? detail;

  @override
  String toString() => detail == null || detail!.isEmpty ? message : '$message: $detail';
}
