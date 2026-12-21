import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:slideup/features/video_player/services/pcm_ring_buffer.dart';

Float32List _samples(List<double> values) => Float32List.fromList(values);

void main() {
  group('PcmRingBuffer', () {
    test('preserves FIFO order', () {
      final buffer = PcmRingBuffer(capacitySamples: 8)
        ..add(_samples([1, 2, 3]))
        ..add(_samples([4, 5]));

      expect(buffer.length, 5);
      expect(buffer.take(3), _samples([1, 2, 3]));
      expect(buffer.take(10), _samples([4, 5]));
      expect(buffer.isEmpty, isTrue);
    });

    test('wraps around the backing store', () {
      final buffer = PcmRingBuffer(capacitySamples: 4)
        ..add(_samples([1, 2, 3]))
        ..take(2)
        ..add(_samples([4, 5, 6]));

      expect(buffer.take(10), _samples([3, 4, 5, 6]));
    });

    test('drops the oldest samples when full', () {
      final buffer = PcmRingBuffer(capacitySamples: 4)
        ..add(_samples([1, 2, 3, 4]))
        ..add(_samples([5, 6]));

      expect(buffer.droppedSamples, 2);
      expect(buffer.length, 4);
      expect(buffer.take(10), _samples([3, 4, 5, 6]));
    });

    test('oversized block keeps only its newest tail', () {
      final buffer = PcmRingBuffer(capacitySamples: 3)
        ..add(_samples([9, 9]))
        ..add(_samples([1, 2, 3, 4, 5]));

      expect(buffer.length, 3);
      expect(buffer.droppedSamples, 4);
      expect(buffer.take(10), _samples([3, 4, 5]));
    });

    test('take is bounded by available samples', () {
      final buffer = PcmRingBuffer(capacitySamples: 4)..add(_samples([1, 2]));

      expect(buffer.take(10), _samples([1, 2]));
      expect(buffer.take(1), isEmpty);
    });

    test('exact capacity then partial take then overflow add', () {
      final buffer = PcmRingBuffer(capacitySamples: 4)
        ..add(_samples([1, 2, 3, 4]));

      expect(buffer.length, 4);
      expect(buffer.freeSamples, 0);
      expect(buffer.droppedSamples, 0);

      expect(buffer.take(2), _samples([1, 2]));
      expect(buffer.length, 2);
      expect(buffer.freeSamples, 2);

      // Only two samples fit: the oldest buffered ones (3, 4) are dropped.
      buffer.add(_samples([5, 6, 7]));
      expect(buffer.droppedSamples, 1);
      expect(buffer.length, 4);
      expect(buffer.take(10), _samples([4, 5, 6, 7]));
    });

    test('oversized block on an empty buffer drops its own head', () {
      final buffer = PcmRingBuffer(capacitySamples: 3)
        ..add(_samples([1, 2, 3, 4, 5]));

      expect(buffer.length, 3);
      expect(buffer.droppedSamples, 2);
      expect(buffer.take(10), _samples([3, 4, 5]));
    });

    test('clear resets contents and counters', () {
      final buffer = PcmRingBuffer(capacitySamples: 2)
        ..add(_samples([1, 2, 3]))
        ..clear();

      expect(buffer.isEmpty, isTrue);
      expect(buffer.droppedSamples, 0);
      buffer.add(_samples([4]));
      expect(buffer.take(10), _samples([4]));
    });
  });
}
