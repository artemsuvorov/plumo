/// Local servers that misbehave in controlled ways, for transport tests on
/// every platform without the network (M6, slice 2). They run in the test's
/// isolate; the Git worker runs in its own, so a blocked native call never
/// blocks them.
library;

import 'dart:async';
import 'dart:io';

/// Accepts connections and never answers: a stalled server, for plain HTTP
/// or for a TLS handshake that never completes.
final class StallingServer {
  StallingServer._(this._server);

  final ServerSocket _server;
  final List<Socket> _held = <Socket>[];

  static Future<StallingServer> start() async {
    final StallingServer s = StallingServer._(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    );
    s._server.listen((Socket socket) {
      s._held.add(socket);
      socket.listen((_) {}, onError: (_) {}, cancelOnError: true);
    });
    return s;
  }

  int get port => _server.port;

  Future<void> close() async {
    for (final Socket s in _held) {
      s.destroy();
    }
    await _server.close();
  }
}

/// Accepts a connection, reads the request, and closes it without a reply.
final class ClosingServer {
  ClosingServer._(this._server);

  final ServerSocket _server;

  static Future<ClosingServer> start() async {
    final ClosingServer s = ClosingServer._(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    );
    s._server.listen((Socket socket) {
      socket.listen(
        (_) => socket.destroy(),
        onError: (_) {},
        cancelOnError: true,
      );
    });
    return s;
  }

  int get port => _server.port;

  Future<void> close() => _server.close();
}

/// Answers every request with 401 and a Basic challenge.
final class UnauthorizedServer {
  UnauthorizedServer._(this._server);

  final HttpServer _server;

  /// The Authorization headers received.
  final List<String> authorizations = <String>[];

  static Future<UnauthorizedServer> start() async {
    final UnauthorizedServer s = UnauthorizedServer._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    s._server.listen((HttpRequest request) {
      final String? auth = request.headers.value('authorization');
      if (auth != null) {
        s.authorizations.add(auth);
      }
      request.response
        ..statusCode = HttpStatus.unauthorized
        ..headers.set('WWW-Authenticate', 'Basic realm="test"');
      unawaited(request.response.close());
    });
    return s;
  }

  int get port => _server.port;

  Future<void> close() => _server.close(force: true);
}

/// An HTTPS server with a self-signed certificate that no platform trusts:
/// TLS verification must refuse it before any request is sent.
final class SelfSignedServer {
  SelfSignedServer._(this._server);

  final HttpServer _server;

  /// Requests that got past TLS; must stay zero.
  int requests = 0;

  static Future<SelfSignedServer> start() async {
    final SecurityContext context = SecurityContext()
      ..useCertificateChainBytes(selfSignedCertificate.codeUnits)
      ..usePrivateKeyBytes(selfSignedKey.codeUnits);
    final SelfSignedServer s = SelfSignedServer._(
      await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, context),
    );
    s._server.listen((HttpRequest request) {
      s.requests++;
      request.response.statusCode = HttpStatus.notFound;
      unawaited(request.response.close());
    }, onError: (_) {});
    return s;
  }

  int get port => _server.port;

  Future<void> close() => _server.close(force: true);
}

/// Answers a request with headers and the start of a body, then goes
/// silent: a response that stalls after it began.
final class PartialResponseServer {
  PartialResponseServer._(this._server);

  final ServerSocket _server;
  final List<Socket> _held = <Socket>[];

  static Future<PartialResponseServer> start() async {
    final PartialResponseServer s = PartialResponseServer._(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    );
    s._server.listen((Socket socket) {
      s._held.add(socket);
      bool answered = false;
      socket.listen(
        (List<int> data) {
          if (answered) {
            return;
          }
          answered = true;
          socket.write(
            'HTTP/1.1 200 OK\r\n'
            'Content-Type: application/x-git-upload-pack-advertisement\r\n'
            'Content-Length: 4096\r\n\r\n'
            '001e# service=git-upload-pack\n',
          );
        },
        onError: (_) {},
        cancelOnError: true,
      );
    });
    return s;
  }

  int get port => _server.port;

  Future<void> close() async {
    for (final Socket s in _held) {
      s.destroy();
    }
    await _server.close();
  }
}

/// Speaks just enough of Git's smart HTTP to accept a push: it advertises
/// an empty repository, then stops reading the upload, so the client's
/// writes block once the connection's buffers are full.
final class UploadStallServer {
  UploadStallServer._(this._server);

  final ServerSocket _server;
  final List<Socket> _held = <Socket>[];

  /// Bytes of upload received before the server stopped reading.
  int received = 0;

  static Future<UploadStallServer> start() async {
    final UploadStallServer s = UploadStallServer._(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    );
    s._server.listen((Socket socket) {
      s._held.add(socket);
      late final StreamSubscription<List<int>> sub;
      final StringBuffer head = StringBuffer();
      sub = socket.listen(
        (List<int> data) {
          head.write(String.fromCharCodes(data));
          final String text = head.toString();
          if (text.startsWith('GET ') && text.contains('\r\n\r\n')) {
            head.clear();
            final String body = _advertisement();
            socket.write(
              'HTTP/1.1 200 OK\r\n'
              'Content-Type: application/x-git-receive-pack-advertisement\r\n'
              'Cache-Control: no-cache\r\n'
              'Content-Length: ${body.length}\r\n\r\n$body',
            );
          } else if (text.startsWith('POST ')) {
            s.received += data.length;
            // Stop reading: the client's upload backs up.
            sub.pause();
          }
        },
        onError: (_) {},
        cancelOnError: true,
      );
    });
    return s;
  }

  static String _pkt(String line) =>
      '${(line.length + 4).toRadixString(16).padLeft(4, '0')}$line';

  static String _advertisement() =>
      '${_pkt('# service=git-receive-pack\n')}0000'
      '${_pkt('${'0' * 40} capabilities^{}\u0000report-status ofs-delta\n')}'
      '0000';

  int get port => _server.port;

  Future<void> close() async {
    for (final Socket s in _held) {
      s.destroy();
    }
    await _server.close();
  }
}

/// A throwaway self-signed certificate for 127.0.0.1 and localhost, valid
/// until 2126, made only for these tests. Its key protects nothing.
const String selfSignedCertificate = '''
-----BEGIN CERTIFICATE-----
MIIDJzCCAg+gAwIBAgIUEbauhfza4H5O/ZDttqSoxvSwBxowDQYJKoZIhvcNAQEL
BQAwFDESMBAGA1UEAwwJbG9jYWxob3N0MCAXDTI2MTEyODE0NDIyN1oYDzIxMjYx
MTA0MTQ0MjI3WjAUMRIwEAYDVQQDDAlsb2NhbGhvc3QwggEiMA0GCSqGSIb3DQEB
AQUAA4IBDwAwggEKAoIBAQCKjTykN3BhV95L6kKKto+yQX1CuoqrU5sAHbWpMsPR
v7fS/W+kr5QgtzGTZ6pX8WepUW6+/2WRvESfkRtlvWrXqjaKGGPHr/wC0OXtYbus
D5rBbjxXNLRt/hb3SYD/dWPF2mpJilkB3+lEDwoUmR03zOKQKwaNltCmpkMdsHDh
FuMHoONoV2eh5027xjUG2zU/aADRjB/XlMbOV1OeMNNlOTz1Avu9oL+gO0jkfhoA
o6scFu2oM6Yv31mxDnekKMgd05hVMTiquqyZPx3iiv2KsrQe+Kx19TGPtO087GmQ
HIlIxCXycrdgYJjWeJEen4JUlmxIpXim/evxLq2uCN3PAgMBAAGjbzBtMB0GA1Ud
DgQWBBSZduuLj+uFFaivRCzj0eGx7OJpbjAfBgNVHSMEGDAWgBSZduuLj+uFFaiv
RCzj0eGx7OJpbjAPBgNVHRMBAf8EBTADAQH/MBoGA1UdEQQTMBGHBH8AAAGCCWxv
Y2FsaG9zdDANBgkqhkiG9w0BAQsFAAOCAQEAhlagwYRMZtcF0rgEfVgeKstkooUi
xgTS3A53KhyUkUUUyQwwG7ZmLKdZzjS4g47IlCUN+H3uGcLtB75RxHzQsDlJVklZ
GsjBQICv+RiNl/9YLT1RcTctUDdLZH9BJGU8jmZ7Emr9gcQ8xZIYhbIIv5lYDt+o
uZQwuK1lQQGVjdEE/7NqdfZ8NsYeegrMwEZ7BpG7uDrfRNq1gQtP0s098kB4QCDv
8GPRZZ9aVqnwdJb2XJcR8FHfHsyaqMXVjeaz6G09hE7ep2dfLYtEq2YwWAuQPXQL
uSW+QPLcs1eL6N0v8hljhkiwP5JbXh7B/lK9zO1I/XCMNvTCK8n05gCRNw==
-----END CERTIFICATE-----
''';

/// The private key of [selfSignedCertificate]; a test fixture, never a secret.
const String selfSignedKey = '''
-----BEGIN PRIVATE KEY-----
MIIEvAIBADANBgkqhkiG9w0BAQEFAASCBKYwggSiAgEAAoIBAQCKjTykN3BhV95L
6kKKto+yQX1CuoqrU5sAHbWpMsPRv7fS/W+kr5QgtzGTZ6pX8WepUW6+/2WRvESf
kRtlvWrXqjaKGGPHr/wC0OXtYbusD5rBbjxXNLRt/hb3SYD/dWPF2mpJilkB3+lE
DwoUmR03zOKQKwaNltCmpkMdsHDhFuMHoONoV2eh5027xjUG2zU/aADRjB/XlMbO
V1OeMNNlOTz1Avu9oL+gO0jkfhoAo6scFu2oM6Yv31mxDnekKMgd05hVMTiquqyZ
Px3iiv2KsrQe+Kx19TGPtO087GmQHIlIxCXycrdgYJjWeJEen4JUlmxIpXim/evx
Lq2uCN3PAgMBAAECggEAFyoH4ni2XEABlXWkDGb7XVUfqSFg/8XpmzpcXd5z6MSB
6k+e88y7GkEmk7t4Ol3M8/z+ZAZ1J8lvO7JZ/0eM7mOx3KK5Q/CDVMEyP97gLqMp
P3+7rOTN6bnagxuR6qPou3KJ5KOxv+N8r3lIOStkPCkQFARtgwyc88/GVtdh9+/J
nYSz7c5hf3pKoMI3fREFZ+P5Ooh3drA29n5FKIS86evAj0Y6g4j/2olFf23E3z8v
K4kV0Ean2frUgXNX5i36NnWoLLPAjCGoGYbpZt301OgDf0kdQeC3Y5AHJwcvmQWN
oYMOGdEle2rajtQA+qYOi/uxPLUgSa+n5yxJ+RSaiQKBgQDDywRsyPShDLnbkED4
DLcD3MRscQt82AZWHHhPPnKzyOG/BQoZbRonWHWh6gWnDYkExuhSjnSDt/kD59XV
1tPzbFd18TMH3EXWj1jhdHplPuWuK4wqZhHvINZ61+17Z2fPqiJiYeDrIOOuhpdK
iuC2yPZZ0e6vGhfe59BRJLZudQKBgQC1KCMHp6BJQt7wtWU5QW/DvWZE/1amzZCZ
DSYrNcKHeNAWA3B9VzIl5pkYoND95TN/1deLEHvF6JGVEpx7WyF3q7eOxKDeZ3Z9
Ui//gGus0B16yZx8Mqdw97/Mw/CABBdIZVm91/Dh8KZXIDpAIwNLQJ7+AsXnaf55
2NZDLYLaswKBgDrqt40ot3xTAQaSFQrPgK8X2r+rEMLjmpyE+qsV5pw1IcFCefSG
wSz/0H4FlufbCdU3KafWGDeev78uH0m22JbSjkr+ZtXBsf5LqnpFe6NF1wWfMxF7
H4BuyDu1CFBvIGz8DFbAj1cR0ZGuDI6w1cgLFx6WLpXgazh3V1djjcYVAoGARt5K
xeXXmJFmcbgkvz9QH7zqUzeoiFyGork4I1NGpISostPpn78KyTTq022mFI0jlnDr
f2WVZhjTSwQa308JSq2Mg3d8j0TeX6xVRpjQhqxru+s/In8WbeUdzVchsJLpINM1
RkVB4MGp8Q+Ueh64XSoMiMZA8YTPno8rUuBs/m0CgYBEzAXLUWAqyPsUmJiWI8eI
ewWfb5vg5q7TRdYH5iANHIZOWQZj6BXt9cykV12pS8heXuzEkbICahAFypuoUBIR
gpaz7l3b+WvEDeQr1WNDpCr2rloksCX0eaYWUi6a88XUnUtX7gJWGQbmSOKHbCFh
/YPE1JotWln8zMSnoo9Yug==
-----END PRIVATE KEY-----
''';
