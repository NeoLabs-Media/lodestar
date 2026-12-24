// Rewatch mode: only liked titles, ordered by rating and time since logged, under the normal filters.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lodestar/app_state.dart';
import 'package:lodestar/engine/recommender.dart';
import 'package:lodestar/ui/feed_page.dart';
import 'package:lodestar/ui/theme.dart';
import 'package:lodestar/ui/widgets.dart';
import 'package:provider/provider.dart';

import 'not_for_me_test.dart' show boot;

UserEntry watched(int id, double? rating, {int daysAgo = 0}) => UserEntry(
  id: id,
  status: EntryStatus.watched,
  rating: rating,
  updatedAt: DateTime.now()
      .subtract(Duration(days: daysAgo))
      .millisecondsSinceEpoch,
);

List<int> ids(AppState app, List<Rec> recs) => [
  for (final r in recs) app.data.titles[r.idx].id,
];

void main() {
  Cover.offline = true;
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'only liked watched titles, never unrated, disliked or planned',
    () async {
      final app = await boot(
        null,
        entries: [
          watched(3, 9),
          watched(103, 7),
          watched(203, 4),
          watched(4, null),
          UserEntry(id: 104, status: EntryStatus.planned, updatedAt: 0),
        ],
      );
      app.setRewatchMode(true);
      await app.refresh();
      expect(ids(app, app.feed).toSet(), {3, 103});
      expect(app.feed.every((r) => r.yourRating! >= 7 && r.match == 0), isTrue);
      expect(app.feed.first.why, startsWith('You rated it'));

      app.setRewatchMode(false);
      await app.refresh();
      expect(app.feed, isNotEmpty);
      expect(app.feed.every((r) => r.yourRating == null), isTrue);
      expect(ids(app, app.feed), isNot(contains(3)));
    },
  );

  test('a higher rating and a longer gap both rank higher', () async {
    final app = await boot(
      null,
      entries: [watched(3, 10), watched(103, 7), watched(203, 7, daysAgo: 800)],
    );
    final m = app.recommender.fit(app.entries.values.toList());
    final recs = app.recommender.rewatch(m, app.controls, diversify: false);
    expect(ids(app, recs).first, 3);
    final rested = recs.firstWhere((r) => app.data.titles[r.idx].id == 203);
    expect(rested.why, contains('logged 2 years ago'));
    double score(List<Rec> l, int id) =>
        l.firstWhere((r) => app.data.titles[r.idx].id == id).score;
    final later = app.recommender.rewatch(
      m,
      app.controls,
      now: DateTime.now().add(const Duration(days: 400)),
    );
    expect(score(later, 103) - score(recs, 103), closeTo(0.8, 0.01));
  });

  test('filters apply', () async {
    final app = await boot(null, entries: [watched(3, 9), watched(103, 9)]);
    app.controls.kinds.add('movie');
    app.setRewatchMode(true);
    await app.refresh();
    expect(app.feed, isNotEmpty);
    expect(
      app.feed.every((r) => app.data.titles[r.idx].kind == 'movie'),
      isTrue,
    );
  });

  for (final size in const [Size(1300, 900), Size(390, 800)]) {
    testWidgets('the switch shows rewatch cards at $size', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final app = await boot(t, entries: [watched(3, 9), watched(103, 8)]);
      await t.pumpWidget(
        ChangeNotifierProvider.value(
          value: app,
          child: MaterialApp(
            theme: Atlas.theme(),
            home: Scaffold(body: FeedPage(onGoLibrary: () {})),
          ),
        ),
      );
      await t.tap(find.text('Rewatch'));
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('Watch it again'), findsOneWidget);
      expect(find.text('I rewatched this'), findsOneWidget);
      expect(find.text('Plan to watch'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }
}
