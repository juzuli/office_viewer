import 'dart:async';
import 'dart:collection';
import 'dart:js_interop';

@JS('MessageChannel')
extension type _MessageChannel._(JSObject _) implements JSObject {
  external factory _MessageChannel();
  external _MessagePort get port1;
  external _MessagePort get port2;
}

extension type _MessagePort._(JSObject _) implements JSObject {
  external set onmessage(JSFunction handler);
  external void postMessage(JSAny? message);
}

final Queue<Completer<void>> _waiting = Queue<Completer<void>>();

final _MessageChannel _channel = _open();

_MessageChannel _open() {
  final channel = _MessageChannel();
  channel.port1.onmessage = ((JSAny? _) {
    _waiting.removeFirst().complete();
  }).toJS;
  return channel;
}

/// Completes in a later browser task, so frames and input can run first.
///
/// A message is delivered as soon as the browser is free, whereas a
/// zero-length timer can be held back for some milliseconds.
Future<void>? nextTask() {
  final turn = Completer<void>();
  _waiting.add(turn);
  _channel.port2.postMessage(null);
  return turn.future;
}
