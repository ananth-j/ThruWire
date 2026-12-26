import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/features/logcat/logcat_controller.dart';
import 'package:thruwire/protocol/messages.dart';
import 'package:thruwire/protocol/models/log_entry.dart';

LogEntry line(int seq, String msg, {String tag = 'T'}) => LogEntry(
  seq: seq,
  time: '12-25 10:00:00.000',
  pid: 1,
  tid: 1,
  level: 'I',
  tag: tag,
  msg: msg,
);

/// Backtracks for minutes under `(a+)+$`.
final String hostile = '${'a' * 34}!';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LogcatController controller;

  setUp(() {
    controller = LogcatController();
    controller.toggleRegex();
  });
  tearDown(() => controller.dispose());

  List<String> shown() => [for (final e in controller.visible) e.msg];

  test(
    'a runaway pattern is stopped without blocking the UI isolate',
    () async {
      controller.handleMessage(HistoryMessage([line(0, hostile)]));

      final call = Stopwatch()..start();
      controller.setSearch(r'(a+)+$');
      expect(call.elapsedMilliseconds, lessThan(200));

      await controller.regexIdle.timeout(const Duration(seconds: 10));
      expect(controller.activeTab.regexTooSlow, isTrue);
      expect(controller.visible, isEmpty);
    },
  );

  test('a new search works after a pattern was stopped', () async {
    controller.handleMessage(HistoryMessage([line(0, hostile)]));
    controller.setSearch(r'(a+)+$');
    await controller.regexIdle;

    controller.setSearch('a+!');
    await controller.regexIdle;
    expect(controller.activeTab.regexTooSlow, isFalse);
    expect(shown(), [hostile]);
  });

  test('lines that arrive later are matched, in order', () async {
    controller.setSearch(r'keep \d+');
    controller.handleMessage(HistoryMessage([line(0, 'keep 0')]));
    controller.handleMessage(
      LogBatchMessage([line(1, 'drop'), line(2, 'keep 2')]),
    );
    await controller.regexIdle;
    expect(shown(), ['keep 0', 'keep 2']);
  });

  test('more lines than one chunk are all matched', () async {
    controller.handleMessage(
      HistoryMessage([for (var i = 0; i < 1000; i++) line(i, 'row $i')]),
    );
    controller.setSearch(r'row \d*7$');
    await controller.regexIdle;
    expect(controller.visible.length, 100);
  });

  test('field and negated regex terms without the regex toggle', () async {
    controller.toggleRegex();
    controller.handleMessage(
      HistoryMessage([
        line(0, 'one', tag: 'Net'),
        line(1, 'two', tag: 'Net'),
        line(2, 'one', tag: 'Ui'),
      ]),
    );
    controller.setSearch(r'tag~:^N -message~:tw.');
    await controller.regexIdle;
    expect(shown(), ['one']);
    expect(controller.visible.single.seq, 0);
  });

  test('one batch larger than the buffer stays within the cap', () {
    final small = LogcatController(maxLines: 10);
    addTearDown(small.dispose);
    small.handleMessage(
      LogBatchMessage([for (var i = 0; i < 35; i++) line(i, 'm$i')]),
    );
    expect(small.visible.length, 10);
    expect(small.visible.first.seq, 25);
  });
}
