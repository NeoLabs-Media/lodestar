import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

class JellyfinError implements Exception {
  final String message;
  final bool signedOut;
  JellyfinError(this.message, {this.signedOut = false});
  @override
  String toString() => message;
}

/// One movie, series or season on the server, with the signed-in user's state.
class JfItem {
  final String id, type, name; // type: Movie | Series | Season
  final String originalTitle;
  final int? year;
  final Map<String, String> providers; // lower-case provider name -> id
  final String? seriesId;
  bool played, favorite;
  double? rating;

  /// Series/season with some episodes watched or started, but not all.
  bool partial;
  JfItem({
    required this.id,
    required this.type,
    required this.name,
    this.originalTitle = '',
    this.year,
    this.providers = const {},
    this.seriesId,
    this.played = false,
    this.favorite = false,
    this.rating,
    this.partial = false,
  });

  factory JfItem.fromJson(Map j) {
    final u = (j['UserData'] as Map?) ?? const {};
    return JfItem(
      id: '${j['Id']}',
      type: '${j['Type']}',
      name: '${j['Name'] ?? ''}',
      originalTitle: '${j['OriginalTitle'] ?? ''}',
      year: (j['ProductionYear'] as num?)?.toInt(),
      providers: {
        for (final e in ((j['ProviderIds'] as Map?) ?? const {}).entries)
          if ('${e.value ?? ''}'.isNotEmpty)
            '${e.key}'.toLowerCase(): '${e.value}',
      },
      seriesId: j['SeriesId'] as String?,
      played: u['Played'] == true,
      favorite: u['IsFavorite'] == true,
      rating: (u['Rating'] as num?)?.toDouble(),
    );
  }
}

class JellyfinSession {
  final String token, userId, userName;
  JellyfinSession(this.token, this.userId, this.userName);
}

/// Turns what a user types (`192.168.1.5:8096`, a pasted web-player address…) into the server base URL.
String normalizeServerUrl(String input) {
  var s = input.trim();
  if (s.isEmpty) throw JellyfinError('Enter your server address.');
  if (!s.contains('://')) s = 'http://$s';
  final u = Uri.tryParse(s);
  if (u == null ||
      u.host.isEmpty ||
      !(u.scheme == 'http' || u.scheme == 'https')) {
    throw JellyfinError('That is not a valid server address.');
  }
  var path = u.path;
  final web = path.indexOf('/web');
  if (web >= 0 && (web + 4 == path.length || path[web + 4] == '/')) {
    path = path.substring(0, web);
  }
  path = path.replaceAll(RegExp(r'/+$'), '');
  return Uri(
    scheme: u.scheme,
    host: u.host,
    port: u.hasPort ? u.port : null,
    path: path,
  ).toString();
}

/// The part of the Jellyfin API (10.9 and newer) that sync needs. Requests go straight from this app
/// (on the web: from the user's browser) to the user's own server.
class JellyfinClient {
  final String baseUrl, deviceId, deviceName;
  String? token, userId;
  final http.Client _http;
  static const pageSize = 500;

  JellyfinClient(
    this.baseUrl, {
    required this.deviceId,
    this.deviceName = 'Lodestar',
    this.token,
    this.userId,
    http.Client? client,
  }) : _http = client ?? http.Client();

  void close() => _http.close();

  String get _authorization =>
      'MediaBrowser Client="Lodestar", Device="$deviceName", DeviceId="$deviceId", Version="1.0.0"'
      '${token == null ? '' : ', Token="$token"'}';

  Uri _uri(String path, [Map<String, String>? query]) {
    final u = Uri.parse('$baseUrl$path');
    return query == null ? u : u.replace(queryParameters: query);
  }

  Future<dynamic> _send(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
  }) async {
    final req = http.Request(method, _uri(path, query));
    req.headers['Authorization'] = _authorization;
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
      throw JellyfinError('The server did not answer in time.');
    } catch (_) {
      throw JellyfinError(
        'Could not reach $baseUrl. Check the address and that the server is running.',
      );
    }
    if (r.statusCode == 401) {
      throw JellyfinError(
        token == null
            ? 'Wrong user name or password.'
            : 'Jellyfin signed this app out. Please connect again.',
        signedOut: token != null,
      );
    }
    if (r.statusCode < 200 || r.statusCode > 299) {
      throw JellyfinError('The server answered HTTP ${r.statusCode}.');
    }
    if (r.bodyBytes.isEmpty) return null;
    try {
      return jsonDecode(utf8.decode(r.bodyBytes));
    } on FormatException {
      throw JellyfinError('That address does not look like a Jellyfin server.');
    }
  }

  JellyfinSession _session(dynamic j) {
    final user = (j as Map)['User'] as Map;
    final s = JellyfinSession(
      '${j['AccessToken']}',
      '${user['Id']}',
      '${user['Name']}',
    );
    token = s.token;
    userId = s.userId;
    return s;
  }

  Future<JellyfinSession> signIn(String user, String password) async =>
      _session(
        await _send(
          'POST',
          '/Users/AuthenticateByName',
          body: {'Username': user, 'Pw': password},
        ),
      );

  /// Quick Connect: returns the code to approve in the Jellyfin web player and the secret to poll with.
  Future<({String code, String secret})> quickConnectStart() async {
    try {
      final j = await _send('POST', '/QuickConnect/Initiate') as Map;
      return (code: '${j['Code']}', secret: '${j['Secret']}');
    } on JellyfinError catch (e) {
      if (e.message.contains('password')) {
        throw JellyfinError(
          'Quick Connect is switched off on this server. Sign in with your password instead.',
        );
      }
      rethrow;
    }
  }

  /// Null until the user has approved the code.
  Future<JellyfinSession?> quickConnectPoll(String secret) async {
    final j =
        await _send('GET', '/QuickConnect/Connect', query: {'secret': secret})
            as Map;
    if (j['Authenticated'] != true) return null;
    return _session(
      await _send(
        'POST',
        '/Users/AuthenticateWithQuickConnect',
        body: {'Secret': secret},
      ),
    );
  }

  Future<List<Map>> _paged(Map<String, String> query) async {
    final out = <Map>[];
    for (var start = 0; ; start += pageSize) {
      final j =
          await _send(
                'GET',
                '/Items',
                query: {
                  'userId': userId!,
                  'recursive': 'true',
                  'enableImages': 'false',
                  'enableUserData': 'true',
                  'startIndex': '$start',
                  'limit': '$pageSize',
                  ...query,
                },
              )
              as Map;
      final items = ((j['Items'] as List?) ?? const []).cast<Map>();
      out.addAll(items);
      final total = (j['TotalRecordCount'] as num?)?.toInt() ?? 0;
      if (items.isEmpty || out.length >= total) return out;
    }
  }

  /// Movies, series and seasons, with partly watched series/seasons flagged from their episodes.
  Future<List<JfItem>> library() async {
    final items = [
      for (final j in await _paged({
        'includeItemTypes': 'Movie,Series,Season',
        'fields': 'ProviderIds,OriginalTitle',
      }))
        JfItem.fromJson(j),
    ];
    final started = <String>{};
    for (final filter in const ['IsPlayed', 'IsResumable']) {
      for (final ep in await _paged({
        'includeItemTypes': 'Episode',
        'filters': filter,
      })) {
        if (ep['SeriesId'] != null) started.add('${ep['SeriesId']}');
        if (ep['SeasonId'] != null) started.add('${ep['SeasonId']}');
      }
    }
    for (final i in items) {
      i.partial = !i.played && started.contains(i.id);
    }
    return items;
  }

  Future<void> setPlayed(String itemId, bool played, {DateTime? at}) => _send(
    played ? 'POST' : 'DELETE',
    '/UserPlayedItems/$itemId',
    query: {
      'userId': userId!,
      if (played && at != null) 'datePlayed': at.toUtc().toIso8601String(),
    },
  );

  Future<void> setFavorite(String itemId, bool favorite) => _send(
    favorite ? 'POST' : 'DELETE',
    '/UserFavoriteItems/$itemId',
    query: {'userId': userId!},
  );

  /// Jellyfin can set a rating but has no way to clear one.
  Future<void> setRating(String itemId, double rating) => _send(
    'POST',
    '/UserItems/$itemId/UserData',
    query: {'userId': userId!},
    body: {'Rating': rating},
  );
}
