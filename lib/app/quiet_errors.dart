import 'package:flutter/foundation.dart';

/// The app keeps no log. An error nothing caught is named on the console by
/// its type only: no message, no stack, nothing the wearer said, typed or saw.
void installQuietErrorHandlers() {
  FlutterError.onError = (details) => reportUncaught('flutter', details.exception);
  PlatformDispatcher.instance.onError = (error, stack) {
    reportUncaught('platform', error);
    return true;
  };
}

void reportUncaught(String where, Object error) {
  // ignore: avoid_print
  print('orion: uncaught ${error.runtimeType} ($where)');
}
