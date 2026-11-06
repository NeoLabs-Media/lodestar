import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lodestar/engine/catalog_loader.dart';
import 'package:lodestar/app_state.dart';
import 'package:lodestar/data/user_store.dart';
import 'package:lodestar/engine/recommender.dart';

void main() {
  late CatalogStore store;
  setUpAll(() {
    store = CatalogStore.open('catalog.db');
    store.data.meta['detail_base'] = 'catalog_details/startup-test/';
  });
  tearDownAll(() => store.close());

  List<UserEntry> entries(int count) => [
    for (var i = 0; i < count; i++)
      UserEntry(
        id: store.data.titles[i].id,
        status: EntryStatus.watched,
        rating: (i % 10 + 1).toDouble(),
      ),
  ];

  test(
    'first feed yields to the event loop and matches synchronous ranking',
    () async {
      final rec = Recommender(store.data);
      final model = rec.fit(entries(500));
      var eventRan = false;
      Timer.run(() => eventRan = true);
      final progress = <double>[];
      final feed = await rec.recommendAsync(
        model,
        Controls(),
        count: 20,
        onProgress: progress.add,
      );
      expect(eventRan, isTrue);
      expect(progress.last, 1);
      expect(progress, orderedEquals(progress.toList()..sort()));
      final sync = rec.recommend(model, Controls(), count: 20);
      expect(feed.map((r) => r.idx), sync.map((r) => r.idx));
      expect(feed.map((r) => r.score), sync.map((r) => r.score));
    },
  );

  test(
    'stale startup computations stop instead of blocking a newer refresh',
    () async {
      final rec = Recommender(store.data);
      final model = rec.fit(entries(500));
      var cancelled = false;
      final feed = await rec.recommendAsync(
        model,
        Controls(),
        cancelled: () => cancelled,
        onProgress: (_) => cancelled = true,
      );
      expect(cancelled, isTrue);
      expect(feed, isEmpty);
    },
  );

  test(
    'restart cache preserves results and invalidates when watched titles change',
    () async {
      final original = Recommender(store.data);
      final model = original.fit(entries(100));
      final expected = original.recommend(model, Controls());
      final cache = original.takeSimilarityCache();
      expect(cache, isNotNull);
      final restored = Recommender(store.data)..restoreSimilarityCache(cache);
      final actual = restored.recommend(restored.fit(entries(100)), Controls());
      expect(actual.map((r) => r.idx), expected.map((r) => r.idx));
      expect(actual.map((r) => r.score), expected.map((r) => r.score));
      expect(restored.takeSimilarityCache(), isNull);
      final updated = restored.recommend(
        restored.fit(entries(101)),
        Controls(),
      );
      final fresh = Recommender(store.data);
      final reference = fresh.recommend(fresh.fit(entries(101)), Controls());
      expect(updated.map((r) => r.idx), reference.map((r) => r.idx));
      expect(updated.map((r) => r.score), reference.map((r) => r.score));
      expect(restored.takeSimilarityCache(), isNotNull);
      final wrongVersion = jsonDecode(cache!) as Map<String, dynamic>;
      wrongVersion['catalog'] = 'catalog_details/different-version/';
      final invalid = Recommender(store.data)
        ..restoreSimilarityCache(jsonEncode(wrongVersion));
      invalid.recommend(invalid.fit(entries(100)), Controls());
      expect(invalid.takeSimilarityCache(), isNotNull);
    },
  );
  test(
    'failed first-feed computation exits loading and can be retried',
    () async {
      final users = UserStore.open(':memory:');
      addTearDown(users.close);
      final app = AppState()
        ..ready = true
        ..data = store.data
        ..users = users
        ..recommender = _FailingRecommender(store.data);
      addTearDown(app.dispose);
      await app.refresh();
      expect(app.computing, isFalse);
      expect(app.recommendationError, isNotNull);
      app.recommender = Recommender(store.data);
      await app.refresh();
      expect(app.computing, isFalse);
      expect(app.recommendationError, isNull);
      expect(app.feed, isNotEmpty);
    },
  );
}

class _FailingRecommender extends Recommender {
  _FailingRecommender(super.data);

  @override
  TasteModel fit(List<UserEntry> entries) =>
      throw StateError('Interrupted computation');
}
