import 'dart:typed_data';

import 'package:dio/dio.dart';

/// An [HttpClientAdapter] that counts the requests reaching its inner one.
///
/// The gate's first promise is that a refused request is never sent, which
/// only the transport can witness.
class CountingAdapter implements HttpClientAdapter {
  /// Counts, then hands each request to [_inner].
  CountingAdapter(this._inner);

  final HttpClientAdapter _inner;

  /// How many requests were sent.
  int calls = 0;

  /// How many times this was closed.
  int closes = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    calls += 1;
    return _inner.fetch(options, requestStream, cancelFuture);
  }

  @override
  void close({bool force = false}) {
    closes += 1;
    _inner.close(force: force);
  }
}
