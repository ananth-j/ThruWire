import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/core/utils/open_url.dart';

void main() {
  test('each system opens links with its own command, without a shell', () {
    const url = 'https://example.test/?a=1&b=2';
    (String, List<String>) on(String os) =>
        browserCommand(url, operatingSystem: os);

    for (final (os, program) in [
      ('macos', 'open'),
      ('windows', 'rundll32'),
      ('linux', 'xdg-open'),
    ]) {
      final (executable, arguments) = on(os);
      expect(executable, program);
      expect(arguments.last, url);
    }
  });
}
