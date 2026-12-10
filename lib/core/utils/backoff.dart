/// Delay before reconnect attempt number [attempt] (0 for the first retry):
/// [base], then doubling each time, never more than [max].
///
/// A fixed short delay hammers a bridge that is down for good, while a long
/// fixed delay makes recovery feel stuck. Doubling gives fast recovery from a
/// blip and a calm retry rate during a real outage.
Duration reconnectDelay(
  int attempt, {
  Duration base = const Duration(seconds: 1),
  Duration max = const Duration(seconds: 10),
}) {
  if (attempt < 0) attempt = 0;
  // Beyond ~30 doublings the shift would overflow; the cap applies long before.
  final factor = 1 << (attempt > 30 ? 30 : attempt);
  final micros = base.inMicroseconds * factor;
  return micros >= max.inMicroseconds ? max : Duration(microseconds: micros);
}
