import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/core/utils/ring_buffer_list.dart';
import 'package:thruwire/core/utils/string_match.dart';
import 'package:thruwire/features/logcat/models/log_query.dart';

void main() {
  group('RingBufferList', () {
    test('supports wrap-around growth, front trimming, and sublist', () {
      final ring = RingBufferList<int>(16);

      // Push 20 items (triggers capacity growth)
      for (var i = 0; i < 20; i++) {
        ring.add(i);
      }
      expect(ring.length, 20);
      expect(ring.first, 0);
      expect(ring.last, 19);

      // Front-trim 12 items so head wraps around when adding more
      ring.removeRange(0, 12);
      expect(ring.length, 8);
      expect(ring.toList(), [12, 13, 14, 15, 16, 17, 18, 19]);

      ring.addAll(List.generate(15, (i) => 20 + i));
      expect(ring.length, 23);
      expect(ring.first, 12);
      expect(ring.last, 34);
      expect(ring.sublist(5, 10), [17, 18, 19, 20, 21]);

      // Middle removal and tail removal
      ring.removeRange(2, 5);
      expect(ring.sublist(0, 4), [12, 13, 17, 18]);

      ring.removeRange(ring.length - 3, ring.length);
      expect(ring.last, 31);

      ring.clear();
      expect(ring, isEmpty);
    });
  });

  group('containsIgnoreCase & LogQueryTerm.matchesTagAndMessage', () {
    test('matches ASCII and non-ASCII substrings case-insensitively', () {
      expect(containsIgnoreCase('MainActivity', 'main'), isTrue);
      expect(containsIgnoreCase('AuthService', 'SERV'), isFalse);
      expect(containsIgnoreCase('AuthService', 'serv'), isTrue);
      expect(containsIgnoreCase('short', 'longer_needle'), isFalse);
      expect(containsIgnoreCase('CaféMenu', 'café'), isTrue);
    });

    test(
      'matchesTagAndMessage handles single, multi-word, regex, and negation',
      () {
        final simple = LogQuery('auth').terms.single;
        expect(simple.matchesTagAndMessage('AuthService', 'Login ok'), isTrue);
        expect(
          simple.matchesTagAndMessage('Network', 'User auth failed'),
          isTrue,
        );
        expect(simple.matchesTagAndMessage('Network', 'Ping ok'), isFalse);

        final multiWord = LogQuery('"AuthService Login"').terms.single;
        expect(
          multiWord.matchesTagAndMessage('AuthService', 'Login ok'),
          isTrue,
        );
        expect(
          multiWord.matchesTagAndMessage('AuthService', 'Logout'),
          isFalse,
        );

        final negated = LogQuery('-noise').terms.single;
        expect(negated.matchesTagAndMessage('Tag', 'clean msg'), isTrue);
        expect(negated.matchesTagAndMessage('Tag', 'NOISE msg'), isFalse);

        final regex = LogQuery(r'Tag.*failed', useRegex: true).terms.single;
        expect(regex.matchesTagAndMessage('TagOne', 'request failed'), isTrue);
        expect(regex.matchesTagAndMessage('TagOne', 'request ok'), isFalse);
      },
    );
  });
}
