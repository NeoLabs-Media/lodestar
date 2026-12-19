import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../app_state.dart';
import '../engine/catalog_data.dart';
import 'client.dart';
import 'sync.dart';

/// Connection, settings and scheduling of the Jellyfin sync. The access token and the sync memory
/// live in the user store (never in backups); the password is never stored.
class JellyfinSync extends ChangeNotifier {
  final AppState app;
  JellyfinSync(this.app);

  static const _configKey = 'jellyfin', _baseKey = 'jellyfin_base';

  /// An automatic sync that would remove or unmark more than this waits for the user.
  static const maxAutoRemovals = 10;
  static const debounce = Duration(seconds: 4),
      interval = Duration(minutes: 10);

  /// Replaced in tests.
  http.Client Function() httpFactory = http.Client.new;
  Duration pollEvery = const Duration(seconds: 3);

  Map<String, dynamic> _config = {};
  bool syncing = false;
  String status = '';
  String? error;
  String? quickConnectCode;
  List<String> unmatched = const [];

  /// Set when an automatic sync held back because it would remove too much.
  bool needsReview = false;

  Timer? _debounce, _periodic;
  bool _again = false;
  int _generation = 0; // bumped on connect/disconnect so stale runs stop
  int _login = 0;
  JellyfinMatcher? _matcher;
  CatalogData? _matcherData;

  String get serverUrl => _config['url'] as String? ?? '';
  String get userName => _config['user'] as String? ?? '';
  bool get connected => _config['token'] != null;
  bool get auto => _config['auto'] != false;
  bool get favorites => _config['favorites'] != false;
  bool get started => _config['started'] != false;

  /// True once the user has seen a preview and applied it; automatic sync waits for that.
  bool get reviewed => _config['reviewed'] == true;
  String get lastSummary => _config['summary'] as String? ?? '';
  DateTime? get lastSync => DateTime.tryParse(_config['at'] as String? ?? '');

  void load() {
    try {
      _config = (jsonDecode(app.users.setting(_configKey) ?? '{}') as Map)
          .cast<String, dynamic>();
    } catch (_) {
      _config = {};
    }
    _schedule();
    if (_automatic) unawaited(syncNow(automatic: true));
  }

  bool get _automatic => connected && auto && reviewed;

  void _schedule() {
    _periodic?.cancel();
    _periodic = _automatic
        ? Timer.periodic(interval, (_) => syncNow(automatic: true))
        : null;
  }

  void _save() {
    app.users.setSetting(_configKey, jsonEncode(_config));
    notifyListeners();
  }

  /// Call after any change to the library.
  void localChanged() {
    if (!_automatic) return;
    _debounce?.cancel();
    _debounce = Timer(debounce, () => syncNow(automatic: true));
  }

  /// Forget what was synced, so the next sync only adds (used after restoring a backup).
  void forget() {
    app.users.setSetting(_baseKey, '');
    if (!connected) return;
    _config['reviewed'] = false;
    _generation++;
    _schedule();
    _save();
  }

  void setOption({bool? auto, bool? favorites, bool? started}) {
    if (auto != null) _config['auto'] = auto;
    if (favorites != null) _config['favorites'] = favorites;
    if (started != null) _config['started'] = started;
    // a different mapping makes the old memory meaningless
    if (favorites != null || started != null) forget();
    _schedule();
    _save();
  }

  Map<String, SyncBase> _loadBase() {
    try {
      final raw = app.users.setting(_baseKey);
      if (raw == null || raw.isEmpty) return {};
      return {
        for (final e in (jsonDecode(raw) as Map).entries)
          '${e.key}': SyncBase.fromJson(e.value as Map),
      };
    } catch (_) {
      return {};
    }
  }

  // ---- connecting ----

  String _deviceId() {
    final r = Random.secure();
    return _config['device'] ??= List.generate(
      16,
      (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  JellyfinClient _client(String url) => JellyfinClient(
    url,
    deviceId: _deviceId(),
    deviceName: kIsWeb ? 'Lodestar (browser)' : 'Lodestar',
    client: httpFactory(),
  );

  void _connected(String url, JellyfinSession s) {
    final sameAccount = url == serverUrl && s.userId == _config['userId'];
    if (!sameAccount) app.users.setSetting(_baseKey, '');
    _config.addAll({
      'url': url,
      'token': s.token,
      'userId': s.userId,
      'user': s.userName,
      'reviewed': false,
      'summary': '',
      'at': '',
    });
    _generation++;
    error = null;
    needsReview = false;
    unmatched = const [];
    _schedule();
    _save();
  }

  Future<bool> signIn(String server, String user, String password) async {
    final attempt = ++_login;
    error = null;
    quickConnectCode = null;
    status = 'Signing in…';
    notifyListeners();
    JellyfinClient? client;
    try {
      final url = normalizeServerUrl(server);
      client = _client(url);
      final session = await client.signIn(user.trim(), password);
      if (attempt != _login) return false;
      _connected(url, session);
      return true;
    } on JellyfinError catch (e) {
      if (attempt == _login) error = e.message;
      return false;
    } finally {
      client?.close();
      if (attempt == _login) status = '';
      notifyListeners();
    }
  }

  /// Shows a code and waits (up to 5 minutes) for it to be approved in Jellyfin.
  Future<bool> quickConnect(String server) async {
    final attempt = ++_login;
    error = null;
    status = '';
    quickConnectCode = null;
    notifyListeners();
    JellyfinClient? client;
    try {
      final url = normalizeServerUrl(server);
      client = _client(url);
      final qc = await client.quickConnectStart();
      if (attempt != _login) return false;
      quickConnectCode = qc.code;
      notifyListeners();
      final until = DateTime.now().add(const Duration(minutes: 5));
      while (DateTime.now().isBefore(until)) {
        await Future<void>.delayed(pollEvery);
        if (attempt != _login) return false;
        final session = await client.quickConnectPoll(qc.secret);
        if (attempt != _login) return false;
        if (session != null) {
          _connected(url, session);
          return true;
        }
      }
      error = 'The code expired. Please try again.';
      return false;
    } on JellyfinError catch (e) {
      if (attempt == _login) error = e.message;
      return false;
    } finally {
      client?.close();
      if (attempt == _login) quickConnectCode = null;
      notifyListeners();
    }
  }

  void cancelSignIn() {
    abandonSignIn();
    notifyListeners();
  }

  /// [cancelSignIn] for a page that is being torn down and must not be notified.
  void abandonSignIn() {
    if (quickConnectCode == null && status != 'Signing in…') return;
    _login++;
    quickConnectCode = null;
    status = '';
  }

  /// Keeps the address and the library; drops the token and the sync memory.
  void disconnect() {
    _generation++;
    cancelSignIn();
    for (final k in ['token', 'userId', 'user', 'reviewed', 'summary', 'at']) {
      _config.remove(k);
    }
    app.users.setSetting(_baseKey, '');
    error = null;
    needsReview = false;
    unmatched = const [];
    _debounce?.cancel();
    _schedule();
    _save();
  }

  // ---- syncing ----

  SyncPlan _plan(List<JfItem> items, Map<String, SyncBase> base) {
    if (!identical(_matcherData, app.data)) {
      _matcherData = app.data;
      _matcher = JellyfinMatcher(app.data);
    }
    return planSync(
      catalog: app.data,
      items: items,
      entries: app.entries,
      base: base,
      options: SyncOptions(favorites: favorites, started: started),
      matcher: _matcher,
    );
  }

  JellyfinClient _signedIn() => _client(serverUrl)
    ..token = _config['token'] as String
    ..userId = _config['userId'] as String;

  /// What a sync would do, without changing anything. Null on failure (see [error]).
  Future<SyncPlan?> preview() async {
    if (!connected || syncing) return null;
    final run = _generation;
    syncing = true;
    error = null;
    status = 'Reading your Jellyfin library…';
    notifyListeners();
    final client = _signedIn();
    try {
      final items = await client.library();
      if (run != _generation) return null;
      final plan = _plan(items, _loadBase());
      unmatched = plan.unmatched;
      return plan;
    } on JellyfinError catch (e) {
      if (run == _generation) _fail(e);
      return null;
    } finally {
      client.close();
      syncing = false;
      status = '';
      notifyListeners();
    }
  }

  void _fail(JellyfinError e) {
    error = e.message;
    if (e.signedOut) {
      _config.remove('token');
      _schedule();
      _save();
    }
  }

  /// Runs a sync. [approvedRemovals] is what the user accepted in the preview; a run that would remove
  /// more than that (or more than [maxAutoRemovals] unattended) stops and asks for a new review.
  Future<void> syncNow({bool automatic = false, int? approvedRemovals}) async {
    if (!connected || !app.ready) return;
    if (syncing) {
      _again = true;
      return;
    }
    final run = _generation;
    syncing = true;
    error = null;
    status = 'Syncing with Jellyfin…';
    notifyListeners();
    final client = _signedIn();
    try {
      final items = await client.library();
      if (run != _generation || !app.ready) return;
      final base = _loadBase();
      // plan and apply to Lodestar without awaiting in between, so no edit can slip through
      final plan = _plan(items, base);
      unmatched = plan.unmatched;
      final limit = approvedRemovals ?? maxAutoRemovals;
      if (plan.destructiveCount > limit) {
        needsReview = true;
        return;
      }
      needsReview = false;
      app.applySync({for (final c in plan.toLocal) c.idx: c.local});

      var sent = 0, failed = 0;
      JellyfinError? firstError;
      for (final change in plan.changes) {
        var ok = true;
        for (final p in change.pushes) {
          if (run != _generation) return;
          // stop hammering a server that has gone away
          if (failed >= 5) {
            ok = false;
            break;
          }
          try {
            switch (p.kind) {
              case PushKind.played:
                await client.setPlayed(p.itemId, true, at: p.at);
              case PushKind.unplayed:
                await client.setPlayed(p.itemId, false);
              case PushKind.favorite:
                await client.setFavorite(p.itemId, true);
              case PushKind.unfavorite:
                await client.setFavorite(p.itemId, false);
              case PushKind.rating:
                await client.setRating(p.itemId, p.rating!);
            }
          } on JellyfinError catch (e) {
            if (e.signedOut) rethrow;
            firstError ??= e;
            failed++;
            ok = false;
          }
        }
        // a failed title keeps its old memory and is retried next time
        if (ok) {
          base[change.key] = change.base;
          if (change.pushes.isNotEmpty) sent++;
        }
        if (change.pushes.isNotEmpty) {
          status = 'Updating Jellyfin… $sent titles';
          notifyListeners();
        }
      }
      if (run != _generation) return;
      app.users.setSetting(
        _baseKey,
        jsonEncode({for (final e in base.entries) e.key: e.value.toJson()}),
      );
      _config['reviewed'] = true;
      _config['at'] = DateTime.now().toIso8601String();
      _config['summary'] =
          '${plan.matched} titles matched · ${plan.toLocal.length} updated in Lodestar · $sent updated in Jellyfin';
      if (firstError != null) {
        error =
            'Some changes could not be sent and will be retried: ${firstError.message}';
      }
      _schedule();
      _save();
    } on JellyfinError catch (e) {
      if (run == _generation) _fail(e);
    } catch (e) {
      if (run == _generation) error = 'Sync failed: $e';
    } finally {
      client.close();
      syncing = false;
      status = '';
      notifyListeners();
      if (_again) {
        _again = false;
        localChanged();
      }
    }
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }

  void stop() {
    _generation++;
    _login++;
    _debounce?.cancel();
    _periodic?.cancel();
  }
}
