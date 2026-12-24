import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orion_assistant/orion_assistant.dart';

/// The on-device fast path: the grammar,
/// the loop running routed commands with no request, the fall back to
/// Claude, and the one-round rule for simple replies.
void main() {
  final router = IntentRouter(apps: kShellRouterApps);

  group('grammar', () {
    const positives = <String, (String, Map<String, String>)>{
      'Open YouTube.': ('open_app', <String, String>{'app': 'youtube'}),
      'Can you open Instagram?': ('open_app', <String, String>{'app': 'instagram'}),
      'Open Google Chrome.': ('open_app', <String, String>{'app': 'browser'}),
      'Open the browser. Open the browser.': ('open_app', <String, String>{'app': 'browser'}),
      'Hey Orion, open YouTube Shorts please': ('open_app', <String, String>{'app': 'shorts'}),
      'هاي أوراين، ممكن تفتح الانستغرام؟': ('open_app', <String, String>{'app': 'instagram'}),
      'ممكن تفتح المتصفح.': ('open_app', <String, String>{'app': 'browser'}),
      'Close YouTube.': ('close_app', <String, String>{'app': 'youtube'}),
      'Close all windows, please.': ('close_all', <String, String>{}),
      'Close everything on the screen.': ('close_all', <String, String>{}),
      'ممكن تسكر كل الشاشات المفتوحة.': ('close_all', <String, String>{}),
      'close this window': ('close_window', <String, String>{}),
      'Re-center all windows.': ('recenter', <String, String>{}),
      'Center of the window.': ('center_window', <String, String>{}),
      'move it to the left': ('move_window', <String, String>{'dir': 'left'}),
      'حرك النافذة لليمين': ('move_window', <String, String>{'dir': 'right'}),
      'make it bigger': ('resize_window', <String, String>{'scale': '1.25'}),
      'Skip to the next reel.': ('scroll', <String, String>{'direction': 'down', 'reel': 'true'}),
      'stop talking': ('stop', <String, String>{}),
      'turn the volume up': ('volume', <String, String>{'step': 'up'}),
      'hide the keyboard': ('hide_keyboard', <String, String>{}),
      'go back': ('back', <String, String>{}),
    };
    for (final e in positives.entries) {
      test(e.key, () {
        final r = router.route(e.key);
        expect(r.intent, e.value.$1, reason: r.rule);
        expect(r.slots, e.value.$2);
        expect(r.confidence, greaterThanOrEqualTo(0.8));
      });
    }

    // His commands that need Claude, and hard negatives around the same words.
    const negatives = <String>[
      'Can you play YouTube?', 'Open YouTube short and Instagram.', 'Close those apps.', 'Open the settings.',
      'Open the app menu.', 'Search Wikipedia on the browser.', 'Open the browser and search on Wikipedia, please.',
      'Open the Adolf Hitler choice.', 'شو موجود عالشاشة حاليا؟', 'ممكن تفتح على ويكيبيديا وتعمل سيرش على ماشين ليرنينغ.',
      'تقدر تشيل هاي النافذة تبع الانستغرام تبع تسجيل الدخول.', 'Hey, Orion.', 'Hello.', 'Okay.', "don't close youtube",
      'is the recording still running', 'close everything except youtube', 'سكر كل اشي الا اليوتيوب', 'make the text bigger',
      'كبر الخط', 'open youtube and search for lofi', 'play lofi on youtube', 'what do you see', 'close the popup',
      // Everyday nouns that are also app names: only a plain open or close names the app.
      'start the video', 'show me the video', 'شغل الفيديو', 'play music', 'turn off the music', 'focus on the video',
    ];
    for (final n in negatives) {
      test('to Claude: $n', () {
        final r = router.route(n);
        expect(r.intent, 'none', reason: '${r.rule} ${r.slots}');
      });
    }

    test('is fast', () {
      final sw = Stopwatch()..start();
      for (var i = 0; i < 200; i++) {
        for (final t in <String>[...positives.keys, ...negatives]) {
          router.route(t);
        }
      }
      final perCall = sw.elapsedMicroseconds / (200 * (positives.length + negatives.length));
      // The budget is 2 to 3 ms on the phone; on the laptop it is far under.
      expect(perCall, lessThan(1000));
    });
  });

  group('loop', () {
    http.Client noNetwork(List<String> seen) => MockClient((req) async {
          seen.add(req.url.path);
          return http.Response('{}', 500);
        });

    test('a routed command runs on the device with no request and a cached reply', () async {
      final seen = <String>[];
      final wm = FakeWindowManager();
      final tts = FakeTextToSpeech();
      final a = OrionAssistant(windows: wm, keyProvider: () async => null, tts: tts, httpClient: noNetwork(seen), fastCommands: () => true);
      final rec = await a.handleCommand('Open YouTube.');
      expect(seen, isEmpty);
      expect(wm.calls, <String>['open youtube wide_video']);
      expect(rec.model, 'local');
      expect(rec.route?['intent'], 'open_app');
      expect(rec.route?['claude_skipped'], true);
      expect(rec.firstActionMs, isNotNull);
      expect(tts.spoken, <String>['[en-US] [warm] Opening YouTube.']);
      final ar = await a.handleCommand('ممكن تفتح الانستغرام');
      expect(ar.model, 'local');
      expect(tts.spoken.last, startsWith('[ar] [warm] فتحت'));
      expect(rec.toJson()['route'], isA<Map<String, Object?>>());
    });

    test('screen recording requests have no on-device action or advertised tool', () async {
      final net = <String>[];
      final wm = FakeWindowManager();
      final tts = FakeTextToSpeech();
      final assistant = OrionAssistant(
        windows: wm,
        keyProvider: () async => null,
        tts: tts,
        httpClient: noNetwork(net),
        fastCommands: () => true,
      );
      const names = ['start_recording', 'stop_recording'];
      final tools = allTools().map((tool) => tool['name']);
      for (final name in names) {
        expect(tools, isNot(contains(name)));
        expect(validateToolInput(name, <String, Object?>{}), 'unknown tool $name');
        for (final arabic in [false, true]) {
          expect(fastLine(name, arabic: arabic), isNull);
        }
      }
      expect(orionSystemPrompt, contains('Screen recording is unavailable in this release.'));
      expect(orionSystemPrompt, isNot(contains('start or stop the recording')));
      expect(fastLinesToWarm(kShellRouterApps.map((app) => app.id)).map((line) => line.$1),
          isNot(contains('[calm] Recording started.')));
      for (final text in [
        'Start recording.', 'Record my screen.', 'Stop screen recording.',
        'ابدأ تسجيل الشاشة', 'وقف التصوير.',
      ]) {
        final record = await assistant.handleCommand(text);
        expect(record.route?['intent'], 'none', reason: text);
        expect(record.model, isNot('local'), reason: text);
      }
      expect(net, isEmpty);
      expect(wm.calls, isEmpty);
      expect(tts.spoken, isNot(contains('[en-US] [calm] Recording started.')));
    });

    test('close by name only when exactly one window answers; else Claude', () async {
      final seen = <String>[];
      final wm = FakeWindowManager();
      wm.seed('youtube', 'YouTube');
      final a = OrionAssistant(windows: wm, keyProvider: () async => null, tts: FakeTextToSpeech(), httpClient: noNetwork(seen), fastCommands: () => true);
      final rec = await a.handleCommand('close youtube');
      expect(rec.model, 'local');
      expect(wm.calls, contains('close youtube'));
      // Nothing named Instagram is open: Claude decides (here: no key).
      final rec2 = await a.handleCommand('close instagram');
      expect(rec2.model, isNot('local'));
      expect(rec2.route?['claude_skipped'], false);
    });

    test('anything open-ended goes to Claude with the route logged', () async {
      final wm = FakeWindowManager();
      final a = OrionAssistant(windows: wm, keyProvider: () async => null, tts: FakeTextToSpeech(), fastCommands: () => true);
      final rec = await a.handleCommand('open youtube and search for lofi');
      expect(rec.model, 'claude-sonnet-5-5');
      expect(rec.route?['intent'], 'none');
      expect(wm.calls, isEmpty);
    });

    test('the switch off sends everything to Claude', () async {
      final wm = FakeWindowManager();
      final a = OrionAssistant(windows: wm, keyProvider: () async => null, tts: FakeTextToSpeech(), fastCommands: () => false);
      final rec = await a.handleCommand('Open YouTube.');
      expect(rec.model, 'claude-sonnet-5-5');
      expect(wm.calls, isEmpty);
    });

    test('window actions need a focused window; app actions come from the host', () async {
      final wm = FakeWindowManager();
      var volume = '';
      final a = OrionAssistant(
        windows: wm,
        keyProvider: () async => null,
        tts: FakeTextToSpeech(),
        fastCommands: () => true,
        localActions: <String, Future<String> Function(Map<String, String>)>{
          'volume': (s) async => volume = s['step']!,
          'chime': (_) async => '',
        },
      );
      expect((await a.handleCommand('move it left')).model, isNot('local'));
      wm.seed('notes', 'Notes');
      expect((await a.handleCommand('move it left')).model, 'local');
      expect(wm.calls.last, 'move notes left 1.0');
      expect((await a.handleCommand('volume down')).model, 'local');
      expect(volume, 'down');
      // No host action for dim: Claude.
      expect((await a.handleCommand('dim the room')).model, isNot('local'));
      // Recognised but ambiguous here: "stop" (the voice, the recording or the
      // browser?), "go home" (the page or the Home View?), "next reel" outside
      // the reels feeds, and "back" inside them.
      for (final t in <String>['stop', 'go home', 'next reel']) {
        expect((await a.handleCommand(t)).model, isNot('local'), reason: t);
      }
      // A page goes back on the device.
      expect((await a.handleCommand('go back')).model, 'local');
      wm.seed('instagram', 'Instagram');
      expect((await a.handleCommand('next reel')).model, 'local');
      expect(wm.calls.last, startsWith('scroll instagram'));
      expect((await a.handleCommand('go back')).model, isNot('local'));
    });
  });

  group('one round', () {
    Map<String, Object?> tu(String name, Map<String, Object?> input) =>
        <String, Object?>{'type': 'tool_use', 'id': 'x', 'name': name, 'input': input};
    final say = tu('say', <String, Object?>{'text': '[warm] Opening.'});

    test('a one-step command with a say ends after the first reply', () {
      expect(OrionAssistant.isSimpleReply('open the browser', <Object?>[tu('open_app', <String, Object?>{'name': 'browser', 'query': ''}), say], <bool>[false, false]), isTrue);
      expect(OrionAssistant.isSimpleReply('وقف التصوير', <Object?>[tu('stop_recording', <String, Object?>{}), say], <bool>[false, false]), isFalse);
    });

    test('not when more steps may follow, a tool failed, or nothing was said', () {
      final open = tu('open_app', <String, Object?>{'name': 'youtube', 'query': ''});
      expect(OrionAssistant.isSimpleReply('open youtube and search for lofi', <Object?>[open, say], <bool>[false, false]), isFalse);
      expect(OrionAssistant.isSimpleReply('play lofi', <Object?>[tu('open_app', <String, Object?>{'name': 'youtube', 'query': 'lofi'}), say], <bool>[false, false]), isFalse);
      expect(OrionAssistant.isSimpleReply('open youtube', <Object?>[open, say], <bool>[true, false]), isFalse);
      expect(OrionAssistant.isSimpleReply('open youtube', <Object?>[open], <bool>[false]), isFalse);
      expect(OrionAssistant.isSimpleReply('like this reel', <Object?>[tu('tap', <String, Object?>{}), say], <bool>[false, false]), isFalse);
      expect(OrionAssistant.isSimpleReply('ممكن تفتح على ويكيبيديا وتعمل سيرش', <Object?>[open, say], <bool>[false, false]), isFalse);
    });

    test('the loop does not send the follow-up request', () async {
      var calls = 0;
      final client = MockClient.streaming((req, body) async {
        await body.bytesToString();
        calls++;
        final events = StringBuffer();
        void ev(String t, Map<String, Object?> d) => events.write('event: $t\ndata: ${jsonEncode(<String, Object?>{'type': t, ...d})}\n\n');
        ev('message_start', <String, Object?>{'message': <String, Object?>{'id': 'msg_1', 'model': 'claude-sonnet-5-5', 'usage': <String, Object?>{'input_tokens': 10}}});
        final blocks = <Map<String, Object?>>[
          tu('open_app', <String, Object?>{'name': 'notes', 'layout': 'standard', 'query': ''}),
          <String, Object?>{'type': 'tool_use', 'id': 'y', 'name': 'say', 'input': <String, Object?>{'text': '[warm] Opening Notes.'}},
        ];
        for (var i = 0; i < blocks.length; i++) {
          final b = blocks[i];
          ev('content_block_start', <String, Object?>{'index': i, 'content_block': <String, Object?>{...b, 'input': <String, Object?>{}}});
          ev('content_block_delta', <String, Object?>{'index': i, 'delta': <String, Object?>{'type': 'input_json_delta', 'partial_json': jsonEncode(b['input'])}});
          ev('content_block_stop', <String, Object?>{'index': i});
        }
        ev('message_delta', <String, Object?>{'delta': <String, Object?>{'stop_reason': 'tool_use'}, 'usage': <String, Object?>{'output_tokens': 20}});
        ev('message_stop', <String, Object?>{});
        return http.StreamedResponse(Stream<List<int>>.value(utf8.encode(events.toString())), 200);
      });
      final wm = FakeWindowManager();
      final a = OrionAssistant(windows: wm, keyProvider: () async => 'k', tts: FakeTextToSpeech(), httpClient: client, skipSimpleFollowUp: () => true);
      final rec = await a.handleCommand('notes please');
      expect(calls, 1, reason: '${rec.toJson()}');
      expect(rec.followUpSkipped, isTrue, reason: '${rec.toJson()}');
      expect(rec.rounds, 1);
      expect(wm.calls, contains('open notes'));
    });
  });

  test('every fixed reply is listed for the cache warm-up', () {
    final lines = fastLinesToWarm(<String>['youtube', 'instagram']);
    // Seven common replies, two replies per app, and a failure reply in each language.
    expect(lines.length, 2 * (7 + 2 * 2 + 1));
    expect(lines.every((l) => l.$1.startsWith('[')), isTrue);
    expect(lines.where((l) => l.$2 == 'ar').length, lines.length ~/ 2);
  });
}
