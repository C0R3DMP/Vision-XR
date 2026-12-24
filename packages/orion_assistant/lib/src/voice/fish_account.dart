import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../api/provider_catalog.dart' show KeyCheck, KeyState;

/// Checks a Fish Audio key with one real call that costs nothing:
/// `GET /wallet/self/api-credit` answers 200 with the account's API credit
/// for a valid key and 401 for a wrong one (docs.fish.audio, API reference
/// and Errors, read 2026-11-23). The key goes to api.fish.audio only, and
/// nothing of the answer is kept but whether there is credit.
class FishAccount {
  const FishAccount._();

  static const String keyPage = 'https://fish.audio/?fpr=ipdev';

  static Future<KeyCheck> check(
    String key, {
    http.Client? client,
    String baseUrl = 'https://api.fish.audio',
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final k = key.trim();
    if (k.isEmpty) return const KeyCheck(KeyState.wrongKey, 'Enter a key first.');
    final c = client ?? http.Client();
    try {
      final res = await c.get(Uri.parse('$baseUrl/wallet/self/api-credit?check_free_credit=true'), headers: <String, String>{'authorization': 'Bearer $k'}).timeout(timeout);
      switch (res.statusCode) {
        case 200:
          var credit = 0.0;
          var free = false;
          try {
            final j = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
            if (j is Map) {
              credit = double.tryParse('${j['credit'] ?? ''}') ?? 0;
              free = j['has_free_credit'] == true;
            }
          } catch (_) {
            // A 200 without a readable balance: the key itself was accepted.
            return const KeyCheck(KeyState.ok, 'The key works.');
          }
          if (credit > 0 || free) return const KeyCheck(KeyState.ok, 'The key works.');
          return const KeyCheck(KeyState.noCredit, 'The key works, but the account has no API credit. Add credit at fish.audio.');
        case 401:
          return const KeyCheck(KeyState.wrongKey, 'This key was rejected. Check that it is copied in full.');
        case 402:
          return const KeyCheck(KeyState.noCredit, 'The key works, but the account has no API credit. Add credit at fish.audio.');
        case 403:
          return const KeyCheck(KeyState.wrongKey, 'This key is not allowed to use the API.');
        case 429:
          return const KeyCheck(KeyState.busy, 'Fish Audio limits requests right now. Try again in a moment.');
        default:
          return res.statusCode >= 500
              ? const KeyCheck(KeyState.busy, 'Fish Audio is busy right now. Try again in a moment.')
              : const KeyCheck(KeyState.failed, 'Fish Audio refused the request.');
      }
    } on TimeoutException {
      return const KeyCheck(KeyState.noNetwork, 'No connection. Check the internet and try again.');
    } catch (_) {
      return const KeyCheck(KeyState.noNetwork, 'No connection. Check the internet and try again.');
    } finally {
      if (client == null) c.close();
    }
  }
}
