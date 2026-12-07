import 'package:native_platform/src/images/game_image_fetch.dart';
import 'package:observability/observability.dart';

final BgeLogger _log = BgeLogger('bge.images');

/// Logs [error] at warn on `bge.images` (#449), with [message], by the
/// error's type and, for a [GameImageFetchException], its status code.
///
/// Shared by the server tier's hooks for a game image cache that is replaced
/// or can't open, and the session loader's hook for its background errors.
///
/// Never the error itself, its text or a cover's address: an address names
/// a game in a private collection, and an error's text can carry it
/// (`dart:io`'s `HttpException` does). #449 keeps no plaintext record of
/// what a collection holds, and a log is one.
///
/// Never throws: it is the hook of an installer whose throw would fail a
/// server's activation, and of a background check whose throw would escape
/// as uncaught.
void logGameImageError(String message, Object error, StackTrace stackTrace) {
  try {
    _log.warn(
      message,
      stackTrace: stackTrace,
      context: {
        'cause': error.runtimeType.toString(),
        if (error is GameImageFetchException) 'statusCode': error.statusCode,
      },
    );
  } on Object {
    // A log that fails has nowhere left to report to.
  }
}
