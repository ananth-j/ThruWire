import 'dart:collection';

/// A circular-buffer [List] with O(1) indexed access, amortized O(1) append,
/// and O(k) front-trimming via [removeRange] when `start == 0` (avoiding the
/// O(n) element-shifting memmove of a standard growable [List]).
class RingBufferList<E> extends ListBase<E> {
  RingBufferList([int initialCapacity = 64])
    : _buf = List<E?>.filled(_nextPowerOfTwo(initialCapacity), null),
      _mask = _nextPowerOfTwo(initialCapacity) - 1;

  List<E?> _buf;
  int _mask;
  int _head = 0;
  int _length = 0;

  static int _nextPowerOfTwo(int minCapacity) {
    var cap = 16;
    while (cap < minCapacity) {
      cap <<= 1;
    }
    return cap;
  }

  void _ensureCapacity(int requiredCapacity) {
    if (requiredCapacity <= _buf.length) return;
    final newCap = _nextPowerOfTwo(requiredCapacity);
    final next = List<E?>.filled(newCap, null);
    for (var i = 0; i < _length; i++) {
      next[i] = _buf[(_head + i) & _mask];
    }
    _buf = next;
    _mask = newCap - 1;
    _head = 0;
  }

  @override
  int get length => _length;

  @override
  set length(int newLength) {
    if (newLength < 0) {
      throw RangeError.value(newLength, 'newLength');
    }
    if (newLength == _length) return;
    if (newLength < _length) {
      for (var i = newLength; i < _length; i++) {
        _buf[(_head + i) & _mask] = null;
      }
      _length = newLength;
      if (_length == 0) _head = 0;
      return;
    }
    throw UnsupportedError(
      'Growing RingBufferList via length= is unsupported for non-nullable types',
    );
  }

  @override
  E operator [](int index) {
    RangeError.checkValidIndex(index, this);
    return _buf[(_head + index) & _mask] as E;
  }

  @override
  void operator []=(int index, E value) {
    RangeError.checkValidIndex(index, this);
    _buf[(_head + index) & _mask] = value;
  }

  @override
  void add(E element) {
    if (_length == _buf.length) {
      _ensureCapacity(_length + 1);
    }
    _buf[(_head + _length) & _mask] = element;
    _length++;
  }

  @override
  void addAll(Iterable<E> iterable) {
    if (iterable is List<E>) {
      final count = iterable.length;
      if (count == 0) return;
      _ensureCapacity(_length + count);
      for (var i = 0; i < count; i++) {
        _buf[(_head + _length + i) & _mask] = iterable[i];
      }
      _length += count;
      return;
    }
    for (final element in iterable) {
      add(element);
    }
  }

  @override
  void clear() {
    for (var i = 0; i < _length; i++) {
      _buf[(_head + i) & _mask] = null;
    }
    _head = 0;
    _length = 0;
  }

  @override
  void removeRange(int start, int end) {
    RangeError.checkValidRange(start, end, _length);
    final count = end - start;
    if (count == 0) return;

    if (start == 0) {
      for (var i = 0; i < count; i++) {
        _buf[(_head + i) & _mask] = null;
      }
      _head = (_head + count) & _mask;
      _length -= count;
      if (_length == 0) _head = 0;
      return;
    }

    if (end == _length) {
      for (var i = start; i < _length; i++) {
        _buf[(_head + i) & _mask] = null;
      }
      _length = start;
      return;
    }

    final tailCount = _length - end;
    if (start < tailCount) {
      for (var i = start - 1; i >= 0; i--) {
        _buf[(_head + i + count) & _mask] = _buf[(_head + i) & _mask];
      }
      for (var i = 0; i < count; i++) {
        _buf[(_head + i) & _mask] = null;
      }
      _head = (_head + count) & _mask;
    } else {
      for (var i = 0; i < tailCount; i++) {
        _buf[(_head + start + i) & _mask] = _buf[(_head + end + i) & _mask];
      }
      for (var i = _length - count; i < _length; i++) {
        _buf[(_head + i) & _mask] = null;
      }
    }
    _length -= count;
  }

  @override
  List<E> sublist(int start, [int? end]) {
    final resolvedEnd = RangeError.checkValidRange(start, end, _length);
    final count = resolvedEnd - start;
    return List<E>.generate(count, (i) => this[start + i], growable: true);
  }
}
