/// Checks whether [s] contains only 7-bit ASCII code units.
bool isAsciiString(String s) {
  for (var i = 0; i < s.length; i++) {
    if (s.codeUnitAt(i) > 0x7F) return false;
  }
  return true;
}

/// Checks whether [haystack] contains [lowerNeedle] (already lowercased)
/// without allocating lowercased copies on the common ASCII path.
bool containsIgnoreCase(
  String haystack,
  String lowerNeedle, {
  bool? needleIsAscii,
}) {
  final nLen = lowerNeedle.length;
  if (nLen == 0) return true;
  final hLen = haystack.length;
  if (nLen > hLen) return false;

  final isAscii = needleIsAscii ?? isAsciiString(lowerNeedle);
  if (!isAscii) {
    return haystack.toLowerCase().contains(lowerNeedle);
  }

  final limit = hLen - nLen;
  final firstChar = lowerNeedle.codeUnitAt(0);
  for (var i = 0; i <= limit; i++) {
    var hc = haystack.codeUnitAt(i);
    if (hc > 0x7F) {
      return haystack.toLowerCase().contains(lowerNeedle);
    }
    if (hc >= 0x41 && hc <= 0x5A) hc += 32;
    if (hc != firstChar) continue;

    var matched = true;
    for (var j = 1; j < nLen; j++) {
      var c = haystack.codeUnitAt(i + j);
      if (c > 0x7F) {
        return haystack.toLowerCase().contains(lowerNeedle);
      }
      if (c >= 0x41 && c <= 0x5A) c += 32;
      if (c != lowerNeedle.codeUnitAt(j)) {
        matched = false;
        break;
      }
    }
    if (matched) return true;
  }
  return false;
}
