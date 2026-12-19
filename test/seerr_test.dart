import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lodestar/app_state.dart';
import 'package:lodestar/engine/catalog_data.dart';
import 'package:lodestar/seerr/client.dart';
import 'package:lodestar/seerr/service.dart';
import 'package:lodestar/ui/seerr.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final posted = <Map>[];
  var requestStatus = 201;
  var movieStatus = 1;
  var results = <Map>[];

  http.Client fake() => MockClient((r) async {
    if (r.headers['X-Api-Key'] != 'k') return http.Response('{}', 401);
    http.Response ok(Object body, [int code = 200]) => http.Response(
      jsonEncode(body),
      code,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
    final path = r.url.path.replaceFirst('/api/v1', '');
    if (path == '/auth/me') return ok({'displayName': 'neo'});
    if (path == '/search') return ok({'results': results});
    if (path == '/request') {
      posted.add(jsonDecode(r.body) as Map);
      return ok({'message': 'nope'}, requestStatus);
    }
    return ok({
      'id': int.parse(r.url.pathSegments.last),
      'title': 'A Film',
      'releaseDate': '2001-01-01',
      'mediaInfo': {'status': movieStatus},
    });
  });

  late AppState app;
  late Directory dir;
  late Show anime;

  Future<void> open() async {
    dir = Directory.systemTemp.createTempSync('atlas_seerr');
    app = AppState();
    await app.init(supportDirOverride: dir.path);
    expect(app.error, isNull);
    app.seerr.httpFactory = fake;
    anime = app.data.titles.firstWhere(
      (t) => t.kind == 'anime' && t.format == 'TV' && t.year != null,
    );
    posted.clear();
    results = [];
    requestStatus = 201;
    movieStatus = 1;
  }

  Future<void> close() async {
    while (app.computing) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    dir.deleteSync(recursive: true);
  }

  Show movie(int tmdb) => Show(
    idx: 0,
    id: 1,
    key: 'tmdb:movie:$tmdb',
    kind: 'movie',
    title: 'A Film',
    tmdb: tmdb,
  );

  group('service', () {
    setUp(open);
    tearDown(close);

    test('the key is kept only when it works, and never backed up', () async {
      expect(
        await app.seerr.save('seerr.local:5055', 'bad'),
        contains('not saved'),
      );
      expect(app.seerr.configured, isTrue);
      expect(app.seerr.direct, isFalse);
      expect(await app.seerr.save('seerr.local:5055', 'k'), contains('neo'));
      expect(app.seerr.direct, isTrue);
      expect(app.exportBackup(), isNot(contains('seerr')));
      app.seerr.forget();
      expect(app.seerr.configured, isFalse);
    });

    test('pages open by TMDB id, otherwise by an encoded search', () async {
      await app.seerr.save('seerr.local:5055', '');
      expect(
        '${app.seerr.pageFor(movie(12))}',
        'http://seerr.local:5055/movie/12',
      );
      expect(
        '${app.seerr.pageFor(anime)}',
        startsWith('http://seerr.local:5055/search?query='),
      );
      expect(encodeQuery("K-On! (it's)"), 'K-On%21%20%28it%27s%29');
      final second = Show(
        idx: 0,
        id: 2,
        key: 'anilist:1',
        title: 'Shingeki no Kyojin Season 2',
        titleEn: 'Attack on Titan Season 2',
      );
      expect(SeerrService.searchTerm(second), 'Attack on Titan');
    });

    test('search picks only a single exact match', () async {
      await app.seerr.save('seerr.local', 'k');
      final name = SeerrService.searchTerm(anime);
      Map hit(int id, String n) => {
        'id': id,
        'mediaType': 'tv',
        'name': n,
        'firstAirDate': '${anime.year}-01-01',
      };
      results = [hit(1, name), hit(2, '$name Spinoff')];
      final c = app.seerr.client();
      expect((await app.seerr.find(c, anime)).single.tmdbId, 1);
      results = [hit(1, name), hit(2, name)];
      expect(await app.seerr.find(c, anime), hasLength(2));
    });

    test(
      'requests carry seasons for series only, and errors are readable',
      () async {
        await app.seerr.save('seerr.local', 'k');
        final c = app.seerr.client();
        await c.request(SeerrMedia(tmdbId: 5, movie: true, title: 'x'));
        await c.request(SeerrMedia(tmdbId: 6, movie: false, title: 'y'));
        await c.request(
          SeerrMedia(tmdbId: 7, movie: false, title: 'z'),
          seasons: [1],
        );
        expect(posted[0], {'mediaType': 'movie', 'mediaId': 5});
        expect(posted[1]['seasons'], 'all');
        expect(posted[2]['seasons'], [1]);
        for (final (code, text) in [
          (409, 'Already requested'),
          (202, 'Nothing left'),
          (403, 'nope'),
        ]) {
          requestStatus = code;
          await expectLater(
            c.request(SeerrMedia(tmdbId: 5, movie: true, title: 'x')),
            throwsA(
              isA<SeerrError>().having(
                (e) => e.message,
                'message',
                contains(text),
              ),
            ),
          );
        }
      },
    );
  });

  group('button', () {
    Future<void> show(WidgetTester tester, Show t) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SeerrButton(app: app, title: t),
        ),
      ),
    );

    testWidgets(
      'hidden, then opens Seerr, then requests after a confirmation',
      (tester) async {
        await tester.runAsync(open);
        await show(tester, movie(12));
        expect(find.byKey(const ValueKey('seerr-request')), findsNothing);

        final opened = <Uri>[];
        app.seerr.opener = (u) async {
          opened.add(u);
          return true;
        };
        await tester.runAsync(() => app.seerr.save('seerr.local', ''));
        await tester.pump();
        await tester.tap(find.text('Request on Seerr'));
        expect(opened.single.path, '/movie/12');

        await tester.runAsync(() => app.seerr.save('seerr.local', 'k'));
        await tester.pump();
        await tester.tap(find.text('Request'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          posted,
          isEmpty,
          reason: 'nothing is sent before the user confirms',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Request'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(posted.single['mediaId'], 12);
        expect(find.textContaining('Requested'), findsOneWidget);
        await tester.runAsync(close);
      },
    );
  });
}
