import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:lodestar/engine/ridge.dart';

void main() {
  test('matrix-free ridge satisfies the original dense system', () {
    final random = Random(31);
    for (final n in [0, 1, 40, 300]) {
      final rows = List.generate(
        n,
        (_) => <int, double>{
          for (var j = 0; j < 60; j++)
            if (random.nextDouble() < .25) j: random.nextDouble() * 2 - 1,
        },
      );
      final y = List.generate(n, (_) => random.nextDouble() * 4 - 2);
      final alpha = solveRidgeDual(rows, y, 60, lambda: .6);
      for (var i = 0; i < n; i++) {
        var actual = .6 * alpha[i];
        for (var j = 0; j < n; j++) {
          var kernel = 0.0;
          for (final e in rows[i].entries) {
            kernel += e.value * (rows[j][e.key] ?? 0);
          }
          actual += kernel * alpha[j];
        }
        expect(actual, closeTo(y[i], 1e-5));
      }
    }
  });
  test('duplicate feature rows and zero signals remain stable', () {
    final rows = List.generate(1000, (_) => {0: 1.0, 1: .5});
    final y = List.generate(1000, (i) => i.isEven ? 1.0 : -1.0);
    final alpha = solveRidgeDual(rows, y, 2, lambda: .6);
    for (var i = 0; i < y.length; i++) {
      expect(alpha[i], closeTo(y[i] / .6, 1e-8));
    }
    expect(
      solveRidgeDual(rows, List.filled(1000, 0), 2, lambda: .6),
      everyElement(0),
    );
  });
}
