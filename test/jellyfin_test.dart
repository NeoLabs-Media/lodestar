import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lodestar/app_state.dart';
import 'package:lodestar/engine/recommender.dart';
import 'package:lodestar/engine/search.dart';
import 'package:lodestar/jellyfin/client.dart';

/// A small stateful stand-in for the parts of Jellyfin the sync uses.
class FakeJellyfin {
  final items = <String, Map<String, dynamic>>{};
  final episodes = <Map<String, dynamic>>[];
  final writes = <String>[];
  bool down = false, revoked = false, rejectWrites = false;
  int approvalAfter = 1, _polls = 0;

  void add(
    String id,
    String type,
    String name, {
    int? year,
    Map<String, String> providers = const {},
    bool played = false,
    bool favorite = false,
    double? rating,
  }) => items[id] = {
    'Id': id,
    'Type': type,
    'Name': name,
    'ProductionYear': year,
    'ProviderIds': providers,
    'UserData': {'Played': played, 'IsFavorite': favorite, 'Rating': rating},
  };

  Map<String, dynamic> data(String id) =>
      items[id]!['UserData'] as Map<String, dynamic>;

  http.Client client() => MockClient((r) async {
    if (down) throw http.ClientException('offline');
    final path = r.url.path;
    http.Response ok([Object? body]) => http.Response(
      body == null ? '' : jsonEncode(body),
      body == null ? 204 : 200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
    const auth = {
      'AccessToken': 'tok',
      'User': {'Id': 'u1', 'Name': 'neo'},
    };
    if (path == '/Users/AuthenticateByName') {
      return jsonDecode(r.body)['Pw'] == 'pw'
          ? ok(auth)
          : http.Response('', 401);
    }
    if (path == '/QuickConnect/Initiate') {
      return ok({'Code': '123456', 'Secret': 's'});
    }
    if (path == '/QuickConnect/Connect') {
      return ok({'Authenticated': ++_polls > approvalAfter});
    }
    if (path == '/Users/AuthenticateWithQuickConnect') return ok(auth);
    if (revoked || !r.headers['Authorization']!.contains('Token="tok"')) {
      return http.Response('', 401);
    }
    if (path == '/Items') {
      final q = r.url.queryParameters;
      final types = q['includeItemTypes']!.split(',');
      final all = types.contains('Episode')
          ? (q['filters'] == 'IsPlayed' ? episodes : <Map<String, dynamic>>[])
          : items.values.where((i) => types.contains(i['Type'])).toList();
      final start = int.parse(q['startIndex']!);
      return ok({
        'Items': all.skip(start).take(int.parse(q['limit']!)).toList(),
        'TotalRecordCount': all.length,
      });
    }
    writes.add('${r.method} $path');
    if (rejectWrites) return http.Response('', 500);
    final parts = path.split('/');
    switch (parts[1]) {
      case 'UserPlayedItems':
        data(parts[2])['Played'] = r.method == 'POST';
      case 'UserFavoriteItems':
        data(parts[2])['IsFavorite'] = r.method == 'POST';
      case 'UserItems':
        data(parts[2])['Rating'] = jsonDecode(r.body)['Rating'];
      default:
        return http.Response('', 404);
    }
    return ok();
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState app;
  late Directory dir;
  late FakeJellyfin server;

  /// Catalog titles whose name is unique for their media type, so title matching is unambiguous.
  late List<int> films, shows;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('atlas_jf');
    app = AppState();
    await app.init(supportDirOverride: dir.path);
    expect(app.error, isNull);
    server = FakeJellyfin();
    app.jellyfin
      ..httpFactory = server.client
      ..pollEvery = const Duration(milliseconds: 1);
    final count = <String, int>{};
    for (final t in app.data.titles) {
      for (final n in {t.title, t.titleEn, ...t.synonyms}.whereType<String>()) {
        count.update(normalizeTitle(n), (v) => v + 1, ifAbsent: () => 1);
      }
    }
    List<int> unique(bool film) => [
      for (final t in app.data.titles)
        if (t.kind == 'anime' &&
            (t.format == 'MOVIE') == film &&
            t.year != null &&
            count[normalizeTitle(t.title)] == 1)
          t.idx,
    ].take(30).toList();
    films = unique(true);
    shows = unique(false);
  });

  tearDown(() async {
    app.jellyfin.stop();
    // let the feed recompute finish before its database disappears
    while (app.computing) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    dir.deleteSync(recursive: true);
  });

  void serve(
    String id,
    int idx, {
    bool played = false,
    bool favorite = false,
    double? rating,
  }) {
    final t = app.data.titles[idx];
    server.add(
      id,
      t.format == 'MOVIE' ? 'Movie' : 'Series',
      t.title,
      year: t.year,
      played: played,
      favorite: favorite,
      rating: rating,
    );
  }

  Future<void> connect() async {
    expect(await app.jellyfin.signIn('jf.local:8096', 'neo', 'pw'), isTrue);
  }

  Future<void> sync() async {
    await app.jellyfin.syncNow();
    expect(app.jellyfin.error, isNull);
  }

  test('server addresses are normalised', () {
    expect(normalizeServerUrl(' jf.local:8096/ '), 'http://jf.local:8096');
    expect(
      normalizeServerUrl('https://x.org/jellyfin/web/index.html#/home'),
      'https://x.org/jellyfin',
    );
    expect(() => normalizeServerUrl(''), throwsA(isA<JellyfinError>()));
    expect(() => normalizeServerUrl('ftp://x'), throwsA(isA<JellyfinError>()));
  });

  test(
    'password and Quick Connect sign-in; password is never stored',
    () async {
      expect(await app.jellyfin.signIn('jf.local', 'neo', 'nope'), isFalse);
      expect(app.jellyfin.error, contains('Wrong'));
      await connect();
      expect(app.users.setting('jellyfin'), isNot(contains('pw"')));
      expect(app.exportBackup(), isNot(contains('tok')));
      app.jellyfin.disconnect();
      expect(app.jellyfin.connected, isFalse);
      expect(await app.jellyfin.quickConnect('jf.local'), isTrue);
      expect(app.jellyfin.userName, 'neo');
    },
  );

  test('first sync only adds, in both directions', () async {
    serve('a', films[0], played: true, rating: 8);
    serve('b', films[1]);
    serve('c', films[2], favorite: true);
    serve('d', films[3]);
    app.rate(films[1], rating: 9);
    app.setStatus(films[3], EntryStatus.planned);
    await connect();

    final plan = (await app.jellyfin.preview())!;
    expect(plan.matched, 4);
    expect(plan.destructiveCount, 0);
    expect(server.writes, isEmpty, reason: 'a preview changes nothing');
    expect(app.entries[films[0]], isNull);

    await sync();
    expect(app.entries[films[0]]!.rating, 8);
    expect(app.entries[films[2]]!.status, EntryStatus.planned);
    expect(server.data('b'), containsPair('Played', true));
    expect(server.data('b'), containsPair('Rating', 9));
    expect(server.data('d'), containsPair('IsFavorite', true));

    server.writes.clear();
    await sync();
    expect(server.writes, isEmpty, reason: 'nothing changed since');
    expect((await app.jellyfin.preview())!.isEmpty, isTrue);
  });

  test('later changes follow the side that changed', () async {
    serve('a', films[0], played: true);
    serve('b', films[1]);
    serve('c', films[2], played: true, rating: 5);
    serve('d', films[3], favorite: true);
    await connect();
    await sync();

    server.data('a')['Played'] = false; // unmarked on the server
    app.rate(films[1], rating: 7); // watched here
    server.data('c')['Rating'] = 6.0; // both rate: Lodestar wins
    app.rate(films[2], rating: 10);
    app.setStatus(films[3], EntryStatus.watched); // planned -> watched
    await sync();

    expect(app.entries[films[0]], isNull);
    expect(server.data('b'), containsPair('Played', true));
    expect(server.data('c'), containsPair('Rating', 10));
    expect(server.data('d'), containsPair('Played', true));
    expect(server.data('d'), containsPair('IsFavorite', false));

    app.remove(films[1]); // removing a film here unmarks it there
    await sync();
    expect(server.data('b'), containsPair('Played', false));
    expect(app.entries[films[1]], isNull);
  });

  test('what the user typed survives an unmark on the server', () async {
    serve('a', films[0], played: true);
    await connect();
    await sync();
    app.rate(films[0], rating: 9, note: 'loved it');
    await sync();
    server.data('a')['Played'] = false;
    server.writes.clear();
    await sync();
    await sync();
    expect(app.entries[films[0]]!.note, 'loved it');
    expect(server.writes, isEmpty, reason: 'and it is not forced back either');
  });

  test('not for me is never overridden by the server', () async {
    serve('a', films[0], played: true, favorite: true);
    app.skip(films[0]);
    await connect();
    await sync();
    expect(app.entries[films[0]]!.status, EntryStatus.notInterested);
    expect(server.writes, isEmpty);
  });

  test(
    'series: progress is imported but never overwritten or erased',
    () async {
      serve('s', shows[0]);
      serve('t', shows[1]);
      serve('w', shows[2], played: true);
      server.episodes.add({'SeriesId': 's'});
      server.episodes.add({'SeriesId': 't'});
      app.rate(shows[1], rating: 8);
      await connect();
      await sync();
      expect(app.entries[shows[0]]!.status, EntryStatus.watched);
      expect(server.writes, ['POST /UserItems/t/UserData']);

      server.writes.clear();
      app.remove(shows[2]);
      await sync();
      expect(server.writes, isEmpty, reason: 'no "unplayed" on a whole series');
      expect(app.entries[shows[2]], isNull, reason: 'and it stays removed');
    },
  );

  test('anime seasons sync one by one when they carry anime ids', () async {
    final season = app.data.titles.firstWhere(
      (t) => t.kind == 'anime' && t.anilist != null && t.format != 'MOVIE',
    );
    server.add('show', 'Series', 'Unrelated Folder Name');
    server.add(
      's2',
      'Season',
      'Season 2',
      providers: {'AniList': '${season.anilist}'},
      played: true,
    );
    server.items['s2']!['SeriesId'] = 'show';
    await connect();
    await sync();
    expect(app.entries[season.idx]!.status, EntryStatus.watched);
    expect(app.jellyfin.unmatched, isEmpty);
  });

  test('ambiguous or unknown titles stay unmatched', () async {
    final t = app.data.titles[films[0]];
    server.add('x', 'Movie', t.title, year: t.year! + 9, played: true);
    server.add('y', 'Movie', 'Holiday video 2019', played: true);
    await connect();
    await sync();
    expect(app.entries, isEmpty);
    expect(app.jellyfin.unmatched, hasLength(2));
  });

  test('a big removal is held back until reviewed', () async {
    for (var i = 0; i < 15; i++) {
      serve('f$i', films[i], played: true);
    }
    await connect();
    await sync();
    for (var i = 0; i < 15; i++) {
      server.data('f$i')['Played'] = false;
    }
    await app.jellyfin.syncNow(automatic: true);
    expect(app.jellyfin.needsReview, isTrue);
    expect(app.entries, hasLength(15));
    final plan = (await app.jellyfin.preview())!;
    await app.jellyfin.syncNow(approvedRemovals: plan.destructiveCount);
    expect(app.entries, isEmpty);
  });

  test('restoring a backup never turns into removals', () async {
    serve('a', films[0], played: true);
    await connect();
    await sync();
    app.restoreBackup(
      '{"format":"lodestar-backup","version":1,"entries":[]}',
      replace: true,
    );
    expect(app.jellyfin.reviewed, isFalse);
    server.writes.clear();
    await sync();
    expect(server.writes, isEmpty);
    expect(app.entries[films[0]]!.status, EntryStatus.watched);
  });

  test(
    'failed writes are retried; outages and revoked tokens report',
    () async {
      serve('a', films[0]);
      app.rate(films[0], rating: 9);
      await connect();
      server.rejectWrites = true;
      await app.jellyfin.syncNow();
      expect(app.jellyfin.error, contains('retried'));
      server.rejectWrites = false;
      await sync();
      expect(server.data('a'), containsPair('Played', true));

      server.down = true;
      await app.jellyfin.syncNow();
      expect(app.jellyfin.error, contains('Could not reach'));
      expect(app.jellyfin.connected, isTrue);
      server
        ..down = false
        ..revoked = true;
      await app.jellyfin.syncNow();
      expect(app.jellyfin.connected, isFalse);
      expect(app.entries, hasLength(1));
    },
  );

  test('large libraries are paged', () async {
    for (var i = 0; i < JellyfinClient.pageSize + 20; i++) {
      server.add('n$i', 'Movie', 'Home video $i');
    }
    serve('last', films[0], played: true);
    await connect();
    await sync();
    expect(app.entries[films[0]], isNotNull);
  });
}
