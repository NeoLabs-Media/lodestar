import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lodestar/engine/catalog_loader.dart';

void main() {
  test(
    'on-demand details share a request, cache results, and retry failures',
    () async {
      final store = CatalogStore.open('test/fixtures/mixed.db');
      addTearDown(store.close);
      store.data.meta['detail_base'] = 'catalog_details/test-version/';
      final detail = {'full': 'A complete synopsis', 'chars': []};
      final bytes = Uint8List.fromList(
        ZLibEncoder().encode(utf8.encode(jsonEncode(detail))),
      );
      var requests = 0;
      var fail = true;
      await http.runWithClient(
        () async {
          await expectLater(store.detailAsync(0), throwsStateError);
          fail = false;
          final results = await Future.wait([
            store.detailAsync(0),
            store.detailAsync(0),
          ]);
          expect(results, [detail, detail]);
          expect(await store.detailAsync(0), detail);
          expect(store.detail(0), detail);
          expect(requests, 2);
        },
        () => MockClient((request) async {
          requests++;
          expect(
            request.url.path,
            endsWith('/assets/catalog_details/test-version/1.z'),
          );
          return http.Response.bytes(bytes, fail ? 503 : 200);
        }),
      );
    },
  );

  test('thresholded cosine preserves every similarity above the threshold', () {
    final store = CatalogStore.open('test/fixtures/mixed.db');
    addTearDown(store.close);
    final data = store.data;
    for (var a = 0; a < data.n; a++) {
      for (var b = 0; b < data.n; b++) {
        final exact = data.cosine(a, b);
        for (final threshold in [.1, .5, .9, exact - 1e-6]) {
          if (exact > threshold) {
            expect(data.cosineAbove(a, b, threshold), exact);
          }
        }
      }
    }
  });
}
