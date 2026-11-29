// A separate Plumo process for the refresh tests (M7, slice 5): it prepares
// one account's credentials through the real provider, file lock, and
// HTTP refresh against the fake GitHub, over a file-backed store that the
// test shares. Pure Dart, so it runs from the SDK.
//
// Argument: JSON {"store": ..., "locks": ..., "web": ..., "user": ...,
//                 "pauseAfterRefresh": bool}
// Prints {"event": "rotated"} after GitHub answered a refresh and before it
// is stored, when pauseAfterRefresh is set, and then waits to be killed.
// Otherwise prints {"event": "done", "result": ..., "token": ...}, the
// fake test token.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:plumo/features/github/data/account_lock.dart';
import 'package:plumo/features/github/data/github_credential_provider.dart';
import 'package:plumo/features/github/data/github_http.dart';
import 'package:plumo/features/github/data/github_oauth.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';

import 'file_secure_store.dart';

Future<void> main(List<String> args) async {
  final Map<String, Object?> a =
      jsonDecode(args.single) as Map<String, Object?>;
  final Uri web = Uri.parse(a['web']! as String);
  final GitHubHttp http = GitHubHttp(timeout: const Duration(seconds: 10));
  final GitHubOAuth oauth = GitHubOAuth(
    http,
    app: const GitHubAppConfig(clientId: 'Iv1.testclient', slug: 'plumo-test'),
    endpoints: GitHubEndpoints(web: web, api: web, gitHost: '127.0.0.1'),
  );
  final bool pause = a['pauseAfterRefresh'] == true;
  final GitHubCredentialProvider provider = GitHubCredentialProvider(
    userId: a['user']! as int,
    credentials: GitHubCredentials(FileSecureStore(a['store']! as String)),
    lock: FileAccountLock(folder: Directory(a['locks']! as String)),
    refresh: (String token) async {
      final GitHubTokenPair pair = await oauth.refresh(token);
      if (pause) {
        stdout.writeln(jsonEncode(<String, Object?>{'event': 'rotated'}));
        await stdout.flush();
        await Completer<void>().future; // Killed here.
      }
      return pair;
    },
  );
  final CredentialPreparation result = await provider.prepare();
  stdout.writeln(
    jsonEncode(<String, Object?>{
      'event': 'done',
      'result': result.runtimeType.toString(),
      'token': result is CredentialReady ? result.accessToken : null,
    }),
  );
  http.close();
  exit(0);
}
