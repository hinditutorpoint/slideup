import 'dart:typed_data';

/// Bounded FIFO buffer of mono PCM samples with drop-oldest overflow.
///
/// A real-time caption pipeline must never fall behind the video: when the
/// recognizer is slower than playback, old audio is worthless because its
/// captions would appear after the scene has already passed. [add] therefore
/// discards the oldest samples once [capacitySamples] is reached, keeping the
/// buffered audio aligned with what is playing now.
class PcmRingBuffer {
  PcmRingBuffer({required this.capacitySamples})
    : assert(capacitySamples > 0),
      _data = Float32List(capacitySamples);

  /// Maximum number of samples retained at once.
  final int capacitySamples;

  final Float32List _data;
  int _writeIndex = 0;
  int _readIndex = 0;
  int _length = 0;
  int _droppedSamples = 0;

  /// Number of samples currently buffered.
  int get length => _length;

  /// Total samples discarded because the buffer was full.
  int get droppedSamples => _droppedSamples;

  bool get isEmpty => _length == 0;

  bool get isNotEmpty => _length != 0;

  /// Space left before the next [add] starts dropping samples.
  int get freeSamples => capacitySamples - _length;

  /// Appends [samples], dropping the oldest buffered samples on overflow.
  void add(Float32List samples) {
    if (samples.isEmpty) return;

    if (samples.length >= capacitySamples) {
      // The incoming block alone exceeds capacity: keep only its newest tail.
      _droppedSamples += _length + (samples.length - capacitySamples);
      final start = samples.length - capacitySamples;
      for (var i = 0; i < capacitySamples; i++) {
        _data[i] = samples[start + i];
      }
      _writeIndex = 0;
      _readIndex = 0;
      _length = capacitySamples;
      return;
    }

    final overflow = _length + samples.length - capacitySamples;
    if (overflow > 0) {
      _readIndex = (_readIndex + overflow) % capacitySamples;
      _length -= overflow;
      _droppedSamples += overflow;
    }

    for (var i = 0; i < samples.length; i++) {
      _data[_writeIndex] = samples[i];
      _writeIndex = (_writeIndex + 1) % capacitySamples;
    }
    _length += samples.length;
  }

  /// Removes and returns up to [maxSamples] of the oldest buffered samples.
  Float32List take(int maxSamples) {
    if (maxSamples <= 0 || _length == 0) return Float32List(0);
    final count = maxSamples < _length ? maxSamples : _length;
    final out = Float32List(count);
    for (var i = 0; i < count; i++) {
      out[i] = _data[_readIndex];
      _readIndex = (_readIndex + 1) % capacitySamples;
    }
    _length -= count;
    return out;
  }

  /// Discards everything, including the dropped-sample counter.
  void clear() {
    _writeIndex = 0;
    _readIndex = 0;
    _length = 0;
    _droppedSamples = 0;
  }
}
