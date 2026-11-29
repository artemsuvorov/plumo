import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/core/redaction.dart';

/// No token reaches a log or an error (ADR-017, section 6).
void main() {
  const String access = 'ghu_16C7e42F292c6912E7710c838347Ae178B4a';
  const String refresh =
      'ghr_1B4a2e77838347a7E420ce178F2E7c6912E169246c34E1ccbF66C46812d16D5B'
      '1A9Dc86A1498';

  test('GitHub tokens are taken out wherever they appear', () {
    final String out = redactSecrets(
      'failed with $access, then $refresh; ghp_abc gho_x ghs_y',
    );
    expect(out, isNot(contains('gh')));
    expect(out, contains(redacted));
  });

  test('Authorization values are taken out', () {
    for (final String header in <String>[
      'Authorization: Bearer abc.def',
      'authorization: token xyz',
      '{"Authorization": "Basic dXNlcjpwYXNz"}',
    ]) {
      final String out = redactSecrets(header);
      expect(out, isNot(contains('abc.def')));
      expect(out, isNot(contains('xyz')));
      expect(out, isNot(contains('dXNlcjpwYXNz')));
    }
  });

  test('secret fields of JSON and form bodies are taken out', () {
    final String json = redactSecrets(
      '{"access_token":"a1","expires_in":28800,"refresh_token":"r1",'
      '"device_code":"d1"}',
    );
    expect(json, isNot(contains('"a1"')));
    expect(json, isNot(contains('"r1"')));
    expect(json, isNot(contains('"d1"')));
    expect(json, contains('28800'));
    final String form = redactSecrets(
      'client_id=Iv1.abc&device_code=d2&refresh_token=r2&grant_type=x',
    );
    expect(form, isNot(contains('d2')));
    expect(form, isNot(contains('r2')));
    expect(form, contains('client_id=Iv1.abc'));
  });

  test('user info in a URL is taken out', () {
    expect(
      redactSecrets('https://x-access-token:secret@github.com/o/r.git'),
      'https://$redacted@github.com/o/r.git',
    );
  });

  test('ordinary text is unchanged', () {
    const String text = 'The remote github.com/o/r.git could not be found';
    expect(redactSecrets(text), text);
  });
}
