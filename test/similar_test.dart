// "More like this": ordering, what is left out, the reasons shown, and the screens.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lodestar/app_state.dart';
import 'package:lodestar/engine/recommender.dart';
import 'package:lodestar/ui/similar.dart';
import 'package:lodestar/ui/theme.dart';
import 'package:lodestar/ui/widgets.dart';
import 'package:provider/provider.dart';

import 'not_for_me_test.dart' show boot;

void main() {
  Cover.offline = true;
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'best first, without the title, its series or a second series entry',
    () async {
      final app = await boot(null);
      final engine = app.recommender.similarity;
      for (var i = 0; i < app.data.n; i += 7) {
        final hits = engine.rank(i, count: 10);
        expect(hits, isNotEmpty);
        expect(
          hits.map((h) => h.score),
          orderedEquals(
            hits.map((h) => h.score).toList()..sort((a, b) => b.compareTo(a)),
          ),
        );
        for (final h in hits) {
          expect(engine.sameSeries(i, h.idx), isFalse);
          expect(h.similarity, inInclusiveRange(0, 1));
          expect(
            hits.where((o) => engine.sameSeries(h.idx, o.idx)),
            hasLength(1),
          );
        }
      }
    },
  );

  test('kind restriction, filter and the related list', () async {
    final app = await boot(null);
    final engine = app.recommender.similarity;
    final data = app.data;
    final source = data.idToIdx[3]!;
    final movies = engine.rank(source, kinds: {'movie'});
    expect(movies, isNotEmpty);
    expect(movies.every((h) => data.titles[h.idx].kind == 'movie'), isTrue);

    final all = engine.rank(source);
    final banned = all.first.idx;
    expect(
      engine.rank(source, include: (i) => i != banned).map((h) => h.idx),
      isNot(contains(banned)),
    );

    final late = all.last;
    final listed = engine.listed(source, [
      {'t': data.titles[late.idx].display, 'w': 'Because.'},
      {'t': 'No Such Title Anywhere', 'w': ''},
    ]);
    expect(listed, {late.idx: 'Because.'});
    final boosted = engine
        .rank(source, listed: listed)
        .firstWhere((h) => h.idx == late.idx);
    expect(boosted.score, closeTo(late.score + 0.6, 1e-6));
    expect(engine.why(source, late.idx, listed: listed).note, 'Because.');
  });

  testWidgets('the Similar page lists matches and can hide watched ones', (
    t,
  ) async {
    final AppState app = await boot(t);
    final source = app.data.idToIdx[3]!;
    final first = app.recommender.similarity
        .rank(source, kinds: {app.data.titles[source].kind})
        .first
        .idx;
    final name = app.data.titles[first].display;
    await t.runAsync(() async {
      app.setStatus(first, EntryStatus.watched);
    });
    t.view.physicalSize = const Size(390, 3000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: app,
        child: MaterialApp(
          theme: Atlas.theme(),
          home: SimilarPage(idx: source),
        ),
      ),
    );
    for (var k = 0; k < 6; k++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Closest matches'), findsOneWidget);
    expect(find.text(name), findsOneWidget);
    await t.tap(find.text('Hide watched'));
    await t.pump();
    expect(find.text(name), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 2));
  });
}
