import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orion_assistant/orion_assistant.dart';

/// A stand-in for api.fish.audio on the loopback: checks the request the way
/// the real endpoint would and streams the fixture WAV in timed chunks, the
/// way the real one streams its audio.
class FakeFish {
  FakeFish(this.wav);

  final Uint8List wav;
  late HttpServer server;
  final List<Map<String, Object?>> requests = <Map<String, Object?>>[];
  final List<Map<String, String>> headers = <Map<String, String>>[];
  final List<int> requestAtMs = <int>[];
  int status = 200;
  Duration headDelay = const Duration(milliseconds: 80);
  Duration chunkDelay = const Duration(milliseconds: 15);
  int chunkBytes = 8192;

  /// PCM bytes in the first chunk after the 44 byte header.
  int firstChunkBytes = 2000;
  int? firstByteAtMs;
  int? doneAtMs;

  /// Lines whose text contains a key here get that WAV instead of [wav].
  final Map<String, Uint8List> wavFor = <String, Uint8List>{};

  static int _now() => DateTime.now().millisecondsSinceEpoch;

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  String get url => 'http://127.0.0.1:${server.port}/v1/tts';

  Future<void> _handle(HttpRequest req) async {
    requestAtMs.add(_now());
    headers.add(<String, String>{
      'method': req.method,
      'path': req.uri.path,
      'model': req.headers.value('model') ?? '',
      'authorization': req.headers.value('authorization') ?? '',
      'content-type': req.headers.value('content-type') ?? '',
    });
    final body = await utf8.decoder.bind(req).join();
    final json = jsonDecode(body) as Map<String, Object?>;
    requests.add(json);
    final text = '${json['text']}';
    final wav = wavFor.entries.where((e) => text.contains(e.key)).map((e) => e.value).firstOrNull ?? this.wav;
    final res = req.response;
    if (status != 200) {
      res.statusCode = status;
      res.headers.contentType = ContentType.json;
      res.write('{"status":$status,"message":"no permission"}');
      await res.close();
      return;
    }
    // The audio goes out as a hand-framed chunked response on the raw socket
    // with TCP_NODELAY, so every chunk leaves the moment it is written (the
    // buffered HttpResponse on Windows held the first small chunk behind the
    // delayed ACK for about 200 ms, which is a test artefact, not the API's).
    final socket = await res.detachSocket(writeHeaders: false);
    socket.setOption(SocketOption.tcpNoDelay, true);
    await Future<void>.delayed(headDelay);
    var off = 0;
    // The first chunk is small, like the real stream's header plus a few frames.
    var next = math.min(wav.length, 44 + firstChunkBytes);
    var first = true;
    while (off < wav.length) {
      final part = wav.sublist(off, next);
      try {
        final out = BytesBuilder(copy: false);
        if (first) {
          out.add(utf8.encode('HTTP/1.1 200 OK\r\nContent-Type: audio/wav\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n'));
          first = false;
        }
        out.add(utf8.encode('${part.length.toRadixString(16)}\r\n'));
        out.add(part);
        out.add(utf8.encode('\r\n'));
        socket.add(out.takeBytes());
        await socket.flush();
      } catch (_) {
        // The client went away (stop).
        await socket.close();
        return;
      }
      firstByteAtMs ??= _now();
      off = next;
      next = math.min(wav.length, off + chunkBytes);
      if (off < wav.length) await Future<void>.delayed(chunkDelay);
    }
    doneAtMs = _now();
    try {
      socket.add(utf8.encode('0\r\n\r\n'));
      await socket.flush();
    } catch (_) {}
    await socket.close();
  }

  Future<void> close() => server.close(force: true);
}

String sse(List<Map<String, Object?>> blocks, {String stopReason = 'end_turn'}) {
  final b = StringBuffer();
  void ev(String type, Map<String, Object?> data) {
    b.write('event: $type\ndata: ${jsonEncode(<String, Object?>{'type': type, ...data})}\n\n');
  }

  ev('message_start', <String, Object?>{
    'message': <String, Object?>{'id': 'm', 'model': 'claude-sonnet-5-5', 'usage': <String, Object?>{'input_tokens': 10, 'output_tokens': 1}},
  });
  for (var i = 0; i < blocks.length; i++) {
    final blk = blocks[i];
    ev('content_block_start', <String, Object?>{
      'index': i,
      'content_block': <String, Object?>{'type': 'tool_use', 'id': blk['id'], 'name': blk['name'], 'input': <String, Object?>{}},
    });
    ev('content_block_delta', <String, Object?>{'index': i, 'delta': <String, Object?>{'type': 'input_json_delta', 'partial_json': jsonEncode(blk['input'])}});
    ev('content_block_stop', <String, Object?>{'index': i});
  }
  ev('message_delta', <String, Object?>{'delta': <String, Object?>{'stop_reason': stopReason}, 'usage': <String, Object?>{'output_tokens': 20}});
  ev('message_stop', <String, Object?>{});
  return b.toString();
}

void main() {
  late Uint8List pcm;
  late Uint8List wav;
  late FakeFish fish;
  late Directory tmp;

  setUpAll(() {
    // The fixture: a 0.6 s tone, 44.1 kHz mono. Written once and kept in git.
    final f = File('test/fixtures/orion_tone.wav');
    if (!f.existsSync()) {
      f.parent.createSync(recursive: true);
      f.writeAsBytesSync(wavFile(tonePcm(), sampleRate: 44100, channels: 1));
    }
    wav = f.readAsBytesSync();
    final h = WavHeader.parse(wav)!;
    pcm = Uint8List.sublistView(wav, h.dataOffset);
  });

  setUp(() async {
    fish = FakeFish(wav);
    await fish.start();
    tmp = Directory.systemTemp.createTempSync('orion_voice_');
  });

  tearDown(() async {
    await fish.close();
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  FishVoice voice({FakePcmSink? sink, TextToSpeechPort? fallback, String? key = 'test-key', TurnTimings? log}) => FishVoice(
        keyProvider: () async => key,
        sink: sink ?? FakePcmSink(),
        fallback: fallback,
        cacheDir: Directory('${tmp.path}/cache'),
        log: log,
        config: FishVoiceConfig(endpoint: fish.url),
      );

  test('wav header, tags and hash', () {
    final h = WavHeader.parse(wav)!;
    expect(h.sampleRate, 44100);
    expect(h.channels, 1);
    expect(h.bitsPerSample, 16);
    expect(h.dataOffset, 44);
    expect(WavHeader.parse(Uint8List.sublistView(wav, 0, 20)), isNull);
    expect(() => WavHeader.parse(Uint8List.fromList(List<int>.filled(64, 7))), throwsFormatException);
    expect(stripVoiceTags('[warm] Opening Instagram.'), 'Opening Instagram.');
    expect(stripVoiceTags('[warm] Hello, [slightly amused] friend.'), 'Hello, friend.');
    expect(stripVoiceTags('[calm] أهلاً. [warm] نوافذك جاهزة.'), 'أهلاً. نوافذك جاهزة.');
    expect(stripVoiceTags('no tags here'), 'no tags here');
    expect(contentHash('a'), contentHash('a'));
    expect(contentHash('a'), isNot(contentHash('b')));
    expect(contentHash('a').length, 32);
  });

  test('streams the first chunk before the response ends, caches, replays from the cache', () async {
    // Odd chunk sizes: the network splits anywhere, the sink gets whole frames.
    fish.firstChunkBytes = 2001;
    fish.chunkBytes = 4097;
    final sink = FakePcmSink();
    final log = TurnTimings();
    final v = voice(sink: sink, log: log);
    await v.initialize();
    expect(v.status.value, 'drama-3');
    expect(v.engineName, 'drama-3');

    await v.speak('[warm] Opening Instagram.');

    // The request the real endpoint expects.
    final h = fish.headers.single;
    expect(h['method'], 'POST');
    expect(h['path'], '/v1/tts');
    expect(h['model'], 'drama-3');
    expect(h['authorization'], 'Bearer test-key');
    expect(h['content-type'], startsWith('application/json'));
    final body = fish.requests.single;
    expect(body['text'], '[warm] Opening Instagram.');
    expect(body['reference_id'], '9a68c1d739134940a4297c996c5ca6a1');
    expect(body['format'], 'wav');
    expect(body['normalize'], true);
    expect(body['latency'], 'normal');
    expect(body['temperature'], 0.65);
    expect(body['top_p'], 0.8);
    expect(body['language'], 'en');

    // Played as streamed PCM, in full, and the first write came before the
    // server had finished sending.
    expect(sink.events.first, 'open 44100 1');
    expect(sink.events.last, 'finish ${pcm.length}');
    expect(sink.utterances.single, pcm);
    expect(sink.writeAtMs.length, greaterThan(1), reason: 'several chunks, not one blob');
    expect(sink.events.where((e) => e.startsWith('write')).every((e) => int.parse(e.split(' ')[1]).isEven), isTrue,
        reason: 'whole frames only');
    expect(sink.firstWriteMs!, lessThan(fish.doneAtMs!), reason: 'the first chunk played while the rest was arriving');

    // Timings in the log.
    final rec = log.voiceRecords.single;
    expect(rec.engine, 'drama-3');
    expect(rec.cached, isFalse);
    expect(rec.requestToFirstAudioMs, isNotNull);
    expect(rec.requestToFirstAudioMs!, greaterThanOrEqualTo(60));
    expect(rec.firstPlayMs, isNotNull);
    expect(rec.endMs, isNotNull);
    expect(rec.bytes, pcm.length);
    expect(rec.error, isNull);
    // Nothing is written to a log.
    expect(Directory(tmp.path).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.jsonl')), isEmpty);

    // A line made for the wearer is not kept on the phone: the same line
    // again is fetched again.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final cacheDir = Directory('${tmp.path}/cache');
    List<File> wavs() => !cacheDir.existsSync() ? <File>[] : cacheDir.listSync().whereType<File>().where((f) => f.path.endsWith('.wav')).toList();
    expect(wavs(), isEmpty);
    await v.speak('[warm] Opening Instagram.');
    expect(fish.requests.length, 2);
    expect(log.voiceRecords[1].cached, isFalse);

    // A fixed line (the fast path's) is rendered once into the cache and
    // then plays from it with no request.
    expect(await v.prefetch('[warm] Opening YouTube.'), isTrue);
    expect(fish.requests.length, 3);
    expect(wavs().length, 1);
    expect(wavs().single.lengthSync(), wav.length);
    await v.speak('[warm] Opening YouTube.');
    expect(fish.requests.length, 3);
    expect(sink.utterances.last, pcm);
    expect(log.voiceRecords.last.cached, isTrue);
    expect(log.voiceRecords.last.engine, 'drama-3 (cached)');

    // A different tag is a different line.
    await v.speak('[calm] Opening Instagram.');
    expect(fish.requests.length, 4);
    // Arabic goes with language ar.
    await v.speak('[calm] أهلاً.', language: 'ar');
    expect(fish.requests.last['language'], 'ar');
    v.dispose();
  });

  test('two lines play in order and the second is fetched while the first plays', () async {
    final sink = FakePcmSink(playMsPerSecond: 1000);
    final short = wavFile(tonePcm(seconds: 0.2, hz: 660), sampleRate: 44100, channels: 1);
    fish.wavFor['Two'] = short;
    final v = voice(sink: sink);
    await v.initialize();
    final a = v.speak('[calm] One.');
    final b = v.speak('[calm] Two.');
    await Future.wait(<Future<void>>[a, b]);
    // Both requests went out (in whichever order the sockets opened); the
    // playback order is the order of the lines.
    expect(fish.requests.map((r) => r['text']).toSet(), <String>{'[calm] One.', '[calm] Two.'});
    expect(sink.utterances.length, 2);
    expect(sink.utterances[0].length, pcm.length, reason: 'One plays first');
    expect(sink.utterances[1].length, short.length - 44, reason: 'Two plays second');
    final opens = sink.events.where((e) => e.startsWith('open')).length;
    final finishes = sink.events.where((e) => e.startsWith('finish')).toList();
    expect(opens, 2);
    expect(finishes.length, 2);
    // open, writes, finish, open, writes, finish: no interleaving.
    final firstFinish = sink.events.indexOf(finishes.first);
    final secondOpen = sink.events.lastIndexOf('open 44100 1');
    expect(secondOpen, greaterThan(firstFinish));
    // Prefetch: both requests reached the server before the first line finished playing.
    expect(fish.requestAtMs.reduce(math.max), lessThan(sink.finishAtMs.first));
    v.dispose();
  });

  test('stop cancels the queue, the stream and the track', () async {
    fish.chunkDelay = const Duration(milliseconds: 100);
    fish.chunkBytes = 4096;
    final sink = FakePcmSink();
    final log = TurnTimings();
    final v = voice(sink: sink, log: log);
    await v.initialize();
    final a = v.speak('[calm] A long one.');
    final b = v.speak('[calm] Another.');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(sink.writeAtMs, isNotEmpty,
        reason: 'playback had started; sink ${sink.events}, requests at ${fish.requestAtMs}, first byte ${fish.firstByteAtMs}, '
            'records ${log.voiceRecords.map((r) => r.summary)}');
    expect(v.isSpeaking, isTrue);
    final sw = Stopwatch()..start();
    await v.stop();
    await Future.wait(<Future<void>>[a, b]);
    expect(sw.elapsedMilliseconds, lessThan(500));
    expect(v.isSpeaking, isFalse);
    expect(sink.events, contains(startsWith('stop')));
    expect(sink.events.where((e) => e.startsWith('finish')), isEmpty);
    expect(sink.utterances, isEmpty);
    // Nothing half-finished went into the cache.
    final cache = Directory('${tmp.path}/cache');
    expect(!cache.existsSync() || cache.listSync().where((f) => f.path.endsWith('.wav')).isEmpty, isTrue);
    // A new line after stop plays normally.
    fish.chunkDelay = const Duration(milliseconds: 5);
    await v.speak('[warm] Back.');
    expect(sink.utterances.single, pcm);
    v.dispose();
  });

  test('no key: the Android voice speaks without the tags and the status says so', () async {
    final fb = FakeTextToSpeech();
    final log = TurnTimings();
    final v = voice(key: null, fallback: fb, log: log);
    await v.initialize();
    expect(v.status.value, FishVoice.noKeyStatus);
    expect(v.engineName, 'android');
    await v.speak('[warm] Hello, [calm] friend.');
    expect(fb.spoken, <String>['[en-US] Hello, friend.']);
    expect(fish.requests, isEmpty);
    expect(log.voiceRecords.single.engine, 'android-tts');
    expect(log.voiceRecords.single.error, 'no key');
    v.dispose();
  });

  test('a rejected request falls back to the Android voice and reports the code', () async {
    fish.status = 401;
    final fb = FakeTextToSpeech();
    final sink = FakePcmSink();
    final log = TurnTimings();
    final v = voice(sink: sink, fallback: fb, log: log);
    await v.initialize();
    await v.speak('[warm] Hello there.');
    expect(fb.spoken, <String>['[en-US] Hello there.']);
    expect(sink.events, isEmpty);
    expect(v.status.value, contains('HTTP 401'));
    expect(v.status.value, contains('Android voice'));
    expect(v.status.value, isNot(contains('test-key')));
    expect(log.voiceRecords.single.engine, 'android-tts');
    expect(log.voiceRecords.single.error, contains('HTTP 401'));
    v.dispose();
  });

  test('the say action goes through the Fish voice; the transcript shows the words only', () async {
    final sink = FakePcmSink();
    final v = voice(sink: sink);
    final client = MockClient.streaming((req, bodyStream) async {
      await bodyStream.bytesToString();
      return http.StreamedResponse(
        Stream<List<int>>.value(utf8.encode(sse(<Map<String, Object?>>[
          <String, Object?>{'type': 'tool_use', 'id': 't1', 'name': 'say', 'input': <String, Object?>{'text': '[warm] Opening Instagram.'}},
          <String, Object?>{'type': 'tool_use', 'id': 't2', 'name': 'say', 'input': <String, Object?>{'text': '[quietly pleased] Here you go.'}},
        ]))),
        200,
      );
    });
    final a = OrionAssistant(windows: FakeWindowManager(), keyProvider: () async => 'k', tts: v, httpClient: client);
    final rec = await a.handleCommand('open instagram');
    expect(rec.error, isNull);
    expect(a.voiceStatus, 'drama-3');
    expect(sink.utterances.length, 2);
    expect(fish.requests.map((r) => r['text']).toSet(), <String>{'[warm] Opening Instagram.', '[quietly pleased] Here you go.'});
    expect(a.transcript.where((e) => e.kind == TranscriptKind.orion).map((e) => e.text), <String>['Opening Instagram.', 'Here you go.']);
    expect(a.phase, AssistantPhase.idle);
    expect(rec.firstSpeechMs, isNotNull);
    a.dispose();
    v.dispose();
  });
}
