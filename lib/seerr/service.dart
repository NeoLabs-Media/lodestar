import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../app_state.dart';
import '../engine/catalog_data.dart';
import '../engine/search.dart';
import '../jellyfin/client.dart' show JellyfinError, normalizeServerUrl;
import 'client.dart';

/// The user's Seerr: an address (enough to open title pages) and optionally an API key (to request
/// from inside Lodestar). Kept in the user store, never in backups.
class SeerrService extends ChangeNotifier {
  final AppState app;
  SeerrService(this.app);

  static const _key = 'seerr';

  /// Replaced in tests.
  http.Client Function() httpFactory = http.Client.new;
  Future<bool> Function(Uri) opener = (u) =>
      launchUrl(u, mode: LaunchMode.externalApplication);

  Map<String, dynamic> get _config {
    try {
      return (jsonDecode(app.users.setting(_key) ?? '{}') as Map)
          .cast<String, dynamic>();
    } catch (_) {
      return {};
    }
  }

  String get url => _config['url'] as String? ?? '';
  String get apiKey => _config['apiKey'] as String? ?? '';
  bool get configured => url.isNotEmpty;

  /// True when requests can be made from inside the app.
  bool get direct => configured && apiKey.isNotEmpty;

  SeerrClient client() => SeerrClient(url, apiKey, client: httpFactory());

  void _write(Map<String, dynamic> config) {
    app.users.setSetting(_key, jsonEncode(config));
    notifyListeners();
  }

  void forget() => _write({});

  /// Saves the address and tries the key. Returns what to tell the user. A key that does not work
  /// here is not kept, so the button falls back to opening Seerr.
  Future<String> save(String address, String key) async {
    final String base;
    try {
      base = normalizeServerUrl(address);
    } on JellyfinError catch (e) {
      return e.message;
    }
    _write({'url': base});
    final k = key.trim();
    if (k.isEmpty) {
      return 'Saved. The button on a title opens it in your Seerr.';
    }
    final c = SeerrClient(base, k, client: httpFactory());
    try {
      final name = await c.me();
      _write({'url': base, 'apiKey': k});
      return 'Connected as $name. You can now request from inside Lodestar.';
    } on SeerrError catch (e) {
      final blocked = kIsWeb && e.message.startsWith('Could not reach')
          ? ' A browser cannot call Seerr unless a proxy in front of it allows this page (CORS).'
          : '';
      return '${e.message}$blocked The key was not saved; the button will open Seerr instead.';
    } finally {
      c.close();
    }
  }

  static bool isMovie(Show t) =>
      t.kind == 'movie' || (t.kind == 'anime' && t.format == 'MOVIE');

  static int? tmdbId(Show t) =>
      t.tmdb ??
      (t.key.startsWith('tmdb:') ? int.tryParse(t.key.split(':').last) : null);

  /// TMDB files all seasons under one show, so drop "Season 2"-style endings before searching.
  static String searchTerm(Show t) {
    final name = t.titleEn?.isNotEmpty == true ? t.titleEn! : t.title;
    if (t.kind != 'anime') return name;
    final cut = name
        .replaceAll(
          RegExp(
            r'[\s:\-]+((the )?final season|season \d+|\d+(st|nd|rd|th) season|part \d+|cour \d+)\b.*$',
            caseSensitive: false,
          ),
          '',
        )
        .trim();
    return cut.isEmpty ? name : cut;
  }

  /// The page in the Seerr web app: the title itself when its TMDB id is known, else a search.
  Uri pageFor(Show t) {
    final id = tmdbId(t);
    return Uri.parse(
      id == null
          ? '$url/search?query=${encodeQuery(searchTerm(t))}'
          : '$url/${isMovie(t) ? 'movie' : 'tv'}/$id',
    );
  }

  /// Seerr's entry for [t]: one element when certain, several for the user to choose from.
  Future<List<SeerrMedia>> find(SeerrClient c, Show t) async {
    final id = tmdbId(t);
    if (id != null) return [await c.details(id, movie: isMovie(t))];
    final term = searchTerm(t);
    final results = await c.search(term);
    final wanted = {term, t.title, t.titleEn ?? ''}.map(normalizeTitle).toSet()
      ..remove('');
    // a later season has a later year than its show, so the year only has to be no earlier
    final exact = results.where(
      (m) =>
          m.movie == isMovie(t) &&
          (wanted.contains(normalizeTitle(m.title)) ||
              wanted.contains(normalizeTitle(m.originalTitle))) &&
          (t.year == null ||
              m.year == null ||
              (m.movie || term == (t.titleEn ?? t.title)
                  ? (m.year! - t.year!).abs() <= 1
                  : m.year! <= t.year!)),
    );
    return exact.length == 1 ? [exact.first] : results.take(8).toList();
  }
}
