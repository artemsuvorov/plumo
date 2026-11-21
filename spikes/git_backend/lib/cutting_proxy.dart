// M5 slice 4: a local HTTP CONNECT proxy that forwards TLS traffic
// unchanged and cuts the connection after a number of bytes, to interrupt a
// fetch or push halfway. It never sees plaintext: TLS runs end to end
// between the library and the server, with verification on.
//
// The proxy runs in its own isolate. git2dart's network calls are
// synchronous FFI calls that block the calling isolate, so a proxy in the
// same isolate could never answer them (found the hard way: the first
// version deadlocked).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

final class CuttingProxy {
  CuttingProxy._(this.port, this._commands, this._replies);

  final int port;
  final SendPort _commands;
  final StreamIterator<Object?> _replies;

  /// Tunnels opened and cut, known after [close].
  int tunnels = 0;
  int cuts = 0;

  String get url => 'http://127.0.0.1:$port';

  static Future<CuttingProxy> start({
    int? cutAfterDownload,
    int? cutAfterUpload,
  }) async {
    final ReceivePort replies = ReceivePort();
    await Isolate.spawn(_proxyMain, (
      replies.sendPort,
      cutAfterDownload,
      cutAfterUpload,
    ));
    final StreamIterator<Object?> it = StreamIterator<Object?>(replies);
    await it.moveNext();
    final (SendPort commands, int port) = it.current! as (SendPort, int);
    return CuttingProxy._(port, commands, it);
  }

  Future<void> close() async {
    _commands.send('close');
    await _replies.moveNext();
    final (int t, int c) = _replies.current! as (int, int);
    tunnels = t;
    cuts = c;
    await _replies.cancel();
  }
}

Future<void> _proxyMain((SendPort, int?, int?) args) async {
  final (SendPort out, int? down, int? up) = args;
  final ServerSocket server = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final _ProxyCore core = _ProxyCore(down, up);
  server.listen(core._handle);
  final ReceivePort commands = ReceivePort();
  out.send((commands.sendPort, server.port));
  await commands.first;
  await server.close();
  out.send((core.tunnels, core.cuts));
  Isolate.exit();
}

final class _ProxyCore {
  _ProxyCore(this.cutAfterDownload, this.cutAfterUpload);

  /// Bytes from the server to the client after which the tunnel is cut;
  /// null for no limit.
  final int? cutAfterDownload;

  /// Bytes from the client to the server after which the tunnel is cut.
  final int? cutAfterUpload;

  int tunnels = 0;
  int cuts = 0;

  Future<void> _handle(Socket client) async {
    final List<int> head = <int>[];
    late StreamSubscription<List<int>> sub;
    final Completer<void> headDone = Completer<void>();
    final List<List<int>> early = <List<int>>[];
    sub = client.listen(
      (List<int> data) {
        if (headDone.isCompleted) {
          early.add(data);
          return;
        }
        head.addAll(data);
        final String text = latin1.decode(head);
        final int end = text.indexOf('\r\n\r\n');
        if (end >= 0) {
          final List<int> rest = head.sublist(end + 4);
          if (rest.isNotEmpty) {
            early.add(rest);
          }
          head
            ..clear()
            ..addAll(latin1.encode(text.substring(0, end)));
          headDone.complete();
        }
      },
      onError: (Object _) => client.destroy(),
      onDone: () {
        if (!headDone.isCompleted) {
          headDone.complete();
        }
      },
    );
    await headDone.future;
    final List<String> words = latin1
        .decode(head)
        .split('\r\n')
        .first
        .split(' ');
    if (words.length < 2 || words[0] != 'CONNECT') {
      client.destroy();
      return;
    }
    final List<String> hostPort = words[1].split(':');
    final Socket upstream;
    try {
      upstream = await Socket.connect(hostPort[0], int.parse(hostPort[1]));
    } on Object {
      client.destroy();
      return;
    }
    tunnels++;
    client.add(latin1.encode('HTTP/1.1 200 Connection established\r\n\r\n'));
    int down = 0;
    int up = 0;
    void cut() {
      cuts++;
      client.destroy();
      upstream.destroy();
    }

    void toUpstream(List<int> data) {
      up += data.length;
      if (cutAfterUpload != null && up > cutAfterUpload!) {
        cut();
        return;
      }
      upstream.add(data);
    }

    early.forEach(toUpstream);
    sub.onData(toUpstream);
    sub.onDone(() => upstream.destroy());
    upstream.listen(
      (List<int> data) {
        down += data.length;
        if (cutAfterDownload != null && down > cutAfterDownload!) {
          cut();
          return;
        }
        client.add(data);
      },
      onError: (Object _) => client.destroy(),
      onDone: () => client.destroy(),
    );
  }
}
