import 'dart:math' as math;
import 'dart:typed_data';

/// Solve (X Xᵀ + λI)α = y using conjugate gradients. Sparse matrix-vector
/// products cost O(nonzero features), with no rating-count-squared allocation.
Float64List solveRidgeDual(
  List<Map<int, double>> rows,
  List<double> y,
  int featureCount, {
  required double lambda,
}) {
  final n = rows.length;
  final x = Float64List(n);
  final r = Float64List.fromList(y);
  final p = Float64List.fromList(y);
  final ap = Float64List(n);
  final features = Float64List(featureCount);
  double dot(List<double> a, List<double> b) {
    var sum = 0.0;
    for (var i = 0; i < a.length; i++) {
      sum += a[i] * b[i];
    }
    return sum;
  }

  var rr = dot(r, r);
  final tolerance = rr * 1e-14;
  // In exact arithmetic CG converges in at most n steps. Allow another pass
  // for floating-point roundoff; normally the residual converges much earlier.
  for (var step = 0; step < 2 * n && rr > tolerance; step++) {
    features.fillRange(0, featureCount, 0);
    for (var i = 0; i < n; i++) {
      for (final e in rows[i].entries) {
        features[e.key] += e.value * p[i];
      }
    }
    for (var i = 0; i < n; i++) {
      var value = lambda * p[i];
      for (final e in rows[i].entries) {
        value += e.value * features[e.key];
      }
      ap[i] = value;
    }
    final alpha = rr / dot(p, ap);
    for (var i = 0; i < n; i++) {
      x[i] += alpha * p[i];
      r[i] -= alpha * ap[i];
    }
    final next = dot(r, r);
    final beta = next / math.max(rr, 1e-300);
    for (var i = 0; i < n; i++) {
      p[i] = r[i] + beta * p[i];
    }
    rr = next;
  }
  return x;
}
