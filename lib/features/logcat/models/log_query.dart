import '../../../core/utils/string_match.dart';

/// A small Android Studio Logcat-style query evaluator.
///
/// Terms are ANDed. Supported fields are tag, package, process, message, and
/// level. Prefix a term with `-` to exclude it, or use `field~:pattern` for a
/// regular expression. Unqualified terms search the tag and message.
class LogQuery {
  LogQuery(String source, {this.useRegex = false})
    : terms = _parseTerms(source, useRegex) {
    hasNoiseTerm = terms.any(
      (t) => t.field == 'is' && t.value.toLowerCase() == 'noise',
    );
  }

  final bool useRegex;
  final List<LogQueryTerm> terms;

  /// Whether the query explicitly checks for noise status (e.g. `is:noise` or `-is:noise`).
  late final bool hasNoiseTerm;

  bool get isEmpty => terms.isEmpty;

  /// Whether any term has to be matched by [regexTermsMatch].
  late final bool hasRegexTerm = terms.any((t) => t.runsUserRegex);

  /// Evaluates only the terms that run a user's regular expression. This can
  /// take arbitrarily long, so call it off the UI isolate.
  bool regexTermsMatch({
    required String tag,
    required String msg,
    required String? pkg,
    required int pid,
    required int? appPid,
    required String package,
  }) {
    for (final term in terms) {
      if (!term.runsUserRegex) continue;
      final matched = switch (term.field) {
        'tag' => term.matches(tag),
        'message' => term.matches(msg),
        'package' => term.matches(pkg ?? (appPid == pid ? package : '')),
        'process' => term.matches(pkg ?? (appPid == pid ? package : '$pid')),
        _ => term.matchesTagAndMessage(tag, msg),
      };
      if (!matched) return false;
    }
    return true;
  }
}

class LogQueryTerm {
  LogQueryTerm({
    required this.field,
    required this.value,
    required this.negated,
    required this.regex,
    this.compiledRegex,
  }) : _lowerValue = value.toLowerCase(),
       _isAscii = isAsciiString(value),
       _hasSpace = value.contains(' ');

  final String? field;
  final String value;
  final bool negated;
  final bool regex;
  final RegExp? compiledRegex;
  final String _lowerValue;
  final bool _isAscii;
  final bool _hasSpace;

  /// `level` and `is` compare fixed words, so they never need a regex.
  bool get runsUserRegex => regex && field != 'level' && field != 'is';

  bool matches(String candidate) {
    final matched =
        regex
            ? compiledRegex?.hasMatch(candidate) ?? false
            : containsIgnoreCase(
              candidate,
              _lowerValue,
              needleIsAscii: _isAscii,
            );
    return negated ? !matched : matched;
  }

  /// Evaluates an unqualified term against `'$tag $msg'` without allocating
  /// a concatenated string on the common path.
  bool matchesTagAndMessage(String tag, String msg) {
    bool matched;
    if (regex) {
      final re = compiledRegex;
      if (re == null) {
        matched = false;
      } else {
        matched =
            re.hasMatch(tag) || re.hasMatch(msg) || re.hasMatch('$tag $msg');
      }
    } else {
      matched =
          containsIgnoreCase(tag, _lowerValue, needleIsAscii: _isAscii) ||
          containsIgnoreCase(msg, _lowerValue, needleIsAscii: _isAscii);
      if (!matched && _hasSpace) {
        matched = containsIgnoreCase(
          '$tag $msg',
          _lowerValue,
          needleIsAscii: _isAscii,
        );
      }
    }
    return negated ? !matched : matched;
  }
}

final RegExp _tokenRegex = RegExp(r'''(?:[^\s"']+|"[^"]*"|'[^']*')+''');

List<LogQueryTerm> _parseTerms(String source, bool useRegex) {
  final tokens = _tokenRegex
      .allMatches(source)
      .map((m) => m.group(0)!)
      .toList(growable: false);
  final terms = <LogQueryTerm>[];

  for (var token in tokens) {
    if (token == '&') continue;
    var negated = token.startsWith('-');
    if (negated) token = token.substring(1);

    String? field;
    var regex = useRegex;
    final separator = token.indexOf(':');
    if (separator > 0) {
      var fieldText = token.substring(0, separator).toLowerCase();
      if (fieldText.endsWith('~')) {
        fieldText = fieldText.substring(0, fieldText.length - 1);
        regex = true;
      }
      if (const {
        'tag',
        'package',
        'process',
        'message',
        'level',
        'is',
      }.contains(fieldText)) {
        field = fieldText;
        token = token.substring(separator + 1);
      }
    }

    if ((token.startsWith('"') && token.endsWith('"')) ||
        (token.startsWith("'") && token.endsWith("'"))) {
      token = token.substring(1, token.length - 1);
    }
    if (token.isEmpty) continue;

    RegExp? compiled;
    if (regex) {
      try {
        compiled = RegExp(token, caseSensitive: false);
      } on FormatException {
        // Invalid regexes deliberately match no entries.
      }
    }
    terms.add(
      LogQueryTerm(
        field: field,
        value: token,
        negated: negated,
        regex: regex,
        compiledRegex: compiled,
      ),
    );
  }
  return terms;
}
