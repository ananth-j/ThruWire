import 'dart:io';

/// The command that opens [url] in the default browser. Without arguments for
/// the system it answers for this computer.
(String, List<String>) browserCommand(String url, {String? operatingSystem}) =>
    switch (operatingSystem ?? Platform.operatingSystem) {
      'macos' => ('open', [url]),
      // Not `cmd /c start`: cmd would interpret characters such as & in a URL.
      'windows' => ('rundll32', ['url.dll,FileProtocolHandler', url]),
      _ => ('xdg-open', [url]),
    };

/// Opens [url] in the default browser. Returns whether that worked.
Future<bool> openInBrowser(String url) async {
  final (executable, arguments) = browserCommand(url);
  try {
    return (await Process.run(executable, arguments)).exitCode == 0;
  } on ProcessException {
    return false;
  }
}
