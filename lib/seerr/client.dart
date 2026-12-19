import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

class SeerrError implements Exception {
  final String message;
  SeerrError(this.message);
  @override
  String toString() => message;
}

/// Seerr's media status numbers (server/constants/media.ts).
enum SeerrStatus {
  notRequested,
  pending,
  processing,
  partlyAvailable,
  available,
  blocked;

  static SeerrStatus of(Object? mediaInfo) =>
      switch ((mediaInfo as Map?)?['status']) {
        2 => pending,
        3 => processing,
        4 => partlyAvailable,
        5 => available,
        6 => blocked,
        _ => notRequested, // 1 unknown, 7 deleted
      };
}

/// A movie or series as Seerr (TMDB) knows it.
class SeerrMedia {
  final int tmdbId;
  final bool movie;
  final String title, originalTitle;
  final int? year;
  final SeerrStatus status;
  SeerrMedia({
    required this.tmdbId,
    required this.movie,
    required this.title,
    this.originalTitle = '',
    this.year,
    this.status = SeerrStatus.notRequested,
  });

  factory SeerrMedia.fromJson(Map j, {required bool movie}) {
    final date = '${j[movie ? 'releaseDate' : 'firstAirDate'] ?? ''}';
    return SeerrMedia(
      tmdbId: (j['id'] as num).toInt(),
      movie: movie,
      title: '${j[movie ? 'title' : 'name'] ?? ''}',
      originalTitle: '${j[movie ? 'originalTitle' : 'originalName'] ?? ''}',
      year: date.length >= 4 ? int.tryParse(date.substring(0, 4)) : null,
      status: SeerrStatus.of(j['mediaInfo']),
    );
  }
}

/// Seerr's API with an API key. A browser can only use this when something in front of Seerr adds
/// CORS headers; Seerr itself sends none.
class SeerrClient {
  final String baseUrl, apiKey;
  final http.Client _http;
  SeerrClient(this.baseUrl, this.apiKey, {http.Client? client})
    : _http = client ?? http.Client();

  void close() => _http.close();

  Future<dynamic> _send(String method, String path, [Object? body]) async {
    final req = http.Request(method, Uri.parse('$baseUrl/api/v1$path'));
    req.headers['X-Api-Key'] = apiKey;
    req.headers['Accept'] = 'application/json';
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    final http.Response r;
    try {
      r = await http.Response.fromStream(
        await _http.send(req).timeout(const Duration(seconds: 30)),
      );
    } on TimeoutException {
      throw SeerrError('Seerr did not answer in time.');
    } catch (_) {
      throw SeerrError('Could not reach Seerr at $baseUrl.');
    }
    dynamic json;
    try {
      json = r.bodyBytes.isEmpty ? null : jsonDecode(utf8.decode(r.bodyBytes));
    } on FormatException {
      if (r.statusCode < 300) {
        throw SeerrError('That address does not look like Seerr.');
      }
    }
    final said = json is Map ? '${json['message'] ?? json['error'] ?? ''}' : '';
    // 202 means "nothing left to request"
    if (r.statusCode == 202 || r.statusCode > 299) {
      throw SeerrError(switch (r.statusCode) {
        202 => 'Nothing left to request: it is already there or on its way.',
        401 => 'Seerr did not accept the API key.',
        409 => 'Already requested.',
        _ =>
          said.isNotEmpty
              ? 'Seerr: $said'
              : 'Seerr answered HTTP ${r.statusCode}.',
      });
    }
    return json;
  }

  /// Name of the account the key acts as.
  Future<String> me() async {
    final j = await _send('GET', '/auth/me');
    if (j is! Map) throw SeerrError('That address does not look like Seerr.');
    return '${j['displayName'] ?? j['email'] ?? j['id']}';
  }

  Future<SeerrMedia> details(int tmdbId, {required bool movie}) async =>
      SeerrMedia.fromJson(
        await _send('GET', '/${movie ? 'movie' : 'tv'}/$tmdbId') as Map,
        movie: movie,
      );

  Future<List<SeerrMedia>> search(String query) async {
    final j = await _send('GET', '/search?query=${encodeQuery(query)}') as Map;
    return [
      for (final r in ((j['results'] as List?) ?? const []).cast<Map>())
        if (r['mediaType'] == 'movie' || r['mediaType'] == 'tv')
          SeerrMedia.fromJson(r, movie: r['mediaType'] == 'movie'),
    ];
  }

  /// [seasons] applies to series: null asks for all of them.
  Future<void> request(SeerrMedia m, {List<int>? seasons}) =>
      _send('POST', '/request', {
        'mediaType': m.movie ? 'movie' : 'tv',
        'mediaId': m.tmdbId,
        if (!m.movie) 'seasons': seasons ?? 'all',
      });
}

/// Seerr rejects reserved characters that are not percent-encoded.
String encodeQuery(String q) => Uri.encodeComponent(q).replaceAllMapped(
  RegExp(r"[!'()*]"),
  (m) => '%${m[0]!.codeUnitAt(0).toRadixString(16).toUpperCase()}',
);
