/// Pure sync logic: matching server items to catalog titles and a three-way merge. No I/O.
library;

import '../engine/catalog_data.dart';
import '../engine/recommender.dart';
import '../engine/search.dart';
import 'client.dart';

/// What one side says about a title.
class SyncState {
  final bool watched, planned;
  final double? rating;
  const SyncState({this.watched = false, this.planned = false, this.rating});

  List<Object?> toJson() => [watched ? 1 : 0, planned ? 1 : 0, rating];
  factory SyncState.fromJson(List j) => SyncState(
    watched: j[0] == 1,
    planned: j[1] == 1,
    rating: (j[2] as num?)?.toDouble(),
  );
}

/// Both sides as they were after the last sync, so the next one can tell who changed what.
class SyncBase {
  final List<String> itemIds;
  final SyncState local, remote;
  const SyncBase(this.itemIds, this.local, this.remote);
  Map<String, dynamic> toJson() => {
    'i': itemIds,
    'l': local.toJson(),
    'r': remote.toJson(),
  };
  factory SyncBase.fromJson(Map j) => SyncBase(
    (j['i'] as List).cast<String>(),
    SyncState.fromJson(j['l'] as List),
    SyncState.fromJson(j['r'] as List),
  );
}

class SyncOptions {
  /// Jellyfin favourites that are not yet watched = "planned".
  final bool favorites;

  /// A series with only some episodes watched counts as watched in Lodestar.
  final bool started;
  const SyncOptions({this.favorites = true, this.started = true});
}

enum PushKind { played, unplayed, favorite, unfavorite, rating }

class Push {
  final PushKind kind;
  final String itemId;
  final double? rating;
  final DateTime? at;
  Push(this.kind, this.itemId, {this.rating, this.at});
}

/// Everything one title needs.
class TitleChange {
  final int idx;
  final String key;

  /// Whether Lodestar's entry changes; [local] is the new entry (null = remove it).
  bool changesLocal = false;
  UserEntry? local;
  final List<Push> pushes = [];
  SyncBase base;

  /// Removes or unmarks something the user would miss.
  bool destructive = false;
  TitleChange(this.idx, this.key, this.base);
}

class SyncPlan {
  final List<TitleChange> changes =
      []; // every matched title (also unchanged ones)
  final List<String> unmatched = []; // server titles not found in the catalog
  int matched = 0;

  Iterable<TitleChange> get toLocal => changes.where((c) => c.changesLocal);
  Iterable<TitleChange> get toServer =>
      changes.where((c) => c.pushes.isNotEmpty);
  int get destructiveCount => changes.where((c) => c.destructive).length;
  bool get isEmpty => toLocal.isEmpty && toServer.isEmpty;
}

/// Strict matching: provider ids, then an exact title of the same media type and year. A wrong match
/// would mark the wrong thing as watched, so anything ambiguous stays unmatched.
class JellyfinMatcher {
  final CatalogData c;
  final Map<String, int> _imdb = {}, _mal = {};
  final Map<String, Set<int>> _names = {};

  JellyfinMatcher(this.c) {
    for (final t in c.titles) {
      if (t.imdb != null && t.imdb!.isNotEmpty) _imdb[t.imdb!] = t.idx;
      if (t.mal != null) _mal['${t.mal}'] = t.idx;
      for (final s in [t.title, t.titleEn, ...t.synonyms]) {
        if (s == null || s.isEmpty) continue;
        final n = normalizeTitle(s);
        if (n.isNotEmpty) (_names[n] ??= {}).add(t.idx);
      }
    }
  }

  int? _byAnimeId(JfItem i) {
    final al = int.tryParse(i.providers['anilist'] ?? '');
    if (al != null && c.anilistToIdx[al] != null) return c.anilistToIdx[al];
    return _mal[i.providers['myanimelist'] ?? i.providers['mal'] ?? ''];
  }

  bool _fits(int idx, bool movie) {
    final t = c.titles[idx];
    if (t.kind == 'anime') return (t.format == 'MOVIE') == movie;
    return t.kind == (movie ? 'movie' : 'tv');
  }

  int? match(JfItem i) {
    // Season names are too vague to match by title.
    if (i.type == 'Season') return _byAnimeId(i);
    final movie = i.type == 'Movie';
    final anime = _byAnimeId(i);
    if (anime != null) return anime;
    final tmdb = i.providers['tmdb'];
    if (tmdb != null) {
      final j = c.keyToIdx['tmdb:${movie ? 'movie' : 'tv'}:$tmdb'];
      if (j != null) return j;
    }
    final imdb = _imdb[i.providers['imdb'] ?? ''];
    if (imdb != null && _fits(imdb, movie)) return imdb;
    for (final name in [i.name, i.originalTitle]) {
      final all = _names[normalizeTitle(name)];
      if (all == null) continue;
      var hits = all.where((j) => _fits(j, movie)).toList();
      if (i.year != null) {
        for (final slack in const [0, 1]) {
          final near = [
            for (final j in hits)
              if (c.titles[j].year != null &&
                  (c.titles[j].year! - i.year!).abs() <= slack)
                j,
          ];
          if (near.isNotEmpty || slack == 1) {
            hits = near;
            break;
          }
        }
      }
      if (hits.length == 1) return hits.first;
    }
    return null;
  }

  /// Server items grouped by catalog title (the same film can sit in two libraries).
  (Map<int, List<JfItem>>, List<String>) group(List<JfItem> items) {
    final out = <int, List<JfItem>>{};
    final unmatched = <String>{};
    final bySeason = <String>{}; // series that are tracked season by season
    for (final i in items.where((i) => i.type == 'Season')) {
      final j = match(i);
      if (j == null) continue;
      (out[j] ??= []).add(i);
      if (i.seriesId != null) bySeason.add(i.seriesId!);
    }
    for (final i in items.where((i) => i.type != 'Season')) {
      if (bySeason.contains(i.id)) continue;
      final j = match(i);
      if (j == null) {
        unmatched.add(i.year == null ? i.name : '${i.name} (${i.year})');
      } else {
        (out[j] ??= []).add(i);
      }
    }
    return (out, unmatched.toList()..sort());
  }
}

SyncState _remoteState(List<JfItem> items, SyncOptions o) {
  final watched = items.any((i) => i.played || (o.started && i.partial));
  return SyncState(
    watched: watched,
    planned: o.favorites && !watched && items.any((i) => i.favorite),
    rating: items.map((i) => i.rating).whereType<double>().firstOrNull,
  );
}

SyncState _localState(UserEntry? e, SyncOptions o) => SyncState(
  watched: e?.status == EntryStatus.watched,
  planned: o.favorites && e?.status == EntryStatus.planned,
  rating: e?.status == EntryStatus.watched ? e?.rating : null,
);

/// Three-way merge. First sync of a title only adds (union); later ones follow whichever side changed
/// since the last sync, and Lodestar wins when both did.
SyncPlan planSync({
  required CatalogData catalog,
  required List<JfItem> items,
  required Map<int, UserEntry> entries,
  required Map<String, SyncBase> base,
  SyncOptions options = const SyncOptions(),
  JellyfinMatcher? matcher,
  DateTime? now,
}) {
  final plan = SyncPlan();
  final stamp = (now ?? DateTime.now()).millisecondsSinceEpoch;
  final (groups, unmatched) = (matcher ?? JellyfinMatcher(catalog)).group(
    items,
  );
  plan.unmatched.addAll(unmatched);
  plan.matched = groups.length;

  for (final MapEntry(key: idx, value: group) in groups.entries) {
    final t = catalog.titles[idx];
    final entry = entries[idx];
    final local = _localState(entry, options);
    final remote = _remoteState(group, options);
    final ids = [for (final i in group) i.id]..sort();
    var last = base[t.key];
    // items that were removed and re-added have new ids and empty user data: start over
    if (last != null && !last.itemIds.any(ids.contains)) last = null;
    // "not for me" and "ignored" are Lodestar-only; the server never overrides them
    final blocked =
        entry?.status == EntryStatus.notInterested ||
        entry?.status == EntryStatus.ignored;

    bool? pushWatched, pullWatched, pushPlanned, pullPlanned;
    double? pushRating, pullRating;
    if (last == null) {
      if (!blocked) {
        if (local.watched && !remote.watched) pushWatched = true;
        if (remote.watched && !local.watched) pullWatched = true;
        if (!local.watched && !remote.watched) {
          if (local.planned && !remote.planned) pushPlanned = true;
          if (remote.planned && !local.planned) pullPlanned = true;
        }
        if (local.rating != null && local.rating != remote.rating) {
          pushRating = local.rating;
        } else if (local.rating == null &&
            remote.rating != null &&
            (local.watched || remote.watched)) {
          pullRating = remote.rating;
        }
      }
    } else {
      if (local.watched != last.local.watched) {
        if (!blocked) pushWatched = local.watched;
      } else if (remote.watched != last.remote.watched && !blocked) {
        pullWatched = remote.watched;
      }
      if (local.planned != last.local.planned) {
        pushPlanned = local.planned;
      } else if (remote.planned != last.remote.planned && !blocked) {
        pullPlanned = remote.planned;
      }
      if (local.rating != last.local.rating && local.rating != null) {
        pushRating = local.rating;
      } else if (remote.rating != last.remote.rating &&
          remote.rating != null &&
          !blocked) {
        pullRating = remote.rating;
      }
    }

    final change = TitleChange(idx, t.key, SyncBase(ids, local, remote));

    // ---- Lodestar side ----
    var next = entry;
    UserEntry make(EntryStatus s, double? rating) => UserEntry(
      id: t.id,
      key: t.key,
      status: s,
      rating: rating,
      reasons: s == next?.status ? next!.reasons : const {},
      note: next?.note ?? '',
      updatedAt: stamp,
    );
    if (pullWatched == true && next?.status != EntryStatus.watched) {
      next = make(EntryStatus.watched, remote.rating?.clamp(1, 10).toDouble());
    } else if (pullWatched == false &&
        next?.status == EntryStatus.watched &&
        next!.rating == null &&
        next.reasons.isEmpty &&
        next.note.isEmpty) {
      next = null; // never drop anything the user typed
    }
    if (pullPlanned == true && next == null) {
      next = make(EntryStatus.planned, null);
    } else if (pullPlanned == false && next?.status == EntryStatus.planned) {
      next = null;
    }
    if (pullRating != null && next?.status == EntryStatus.watched) {
      final r = pullRating.clamp(1, 10).toDouble();
      if (next!.rating != r) next = make(EntryStatus.watched, r);
    }
    if (!identical(next, entry)) {
      change.changesLocal = true;
      change.local = next;
    }

    // ---- server side ----
    final played = {for (final i in group) i.id: i.played};
    final favorite = {for (final i in group) i.id: i.favorite};
    final rating = {for (final i in group) i.id: i.rating};
    final partlyWatched = group.any((i) => i.partial);
    for (final i in group) {
      // marking a partly watched series would wipe out which episodes were seen
      if (pushWatched == true && !i.played && !partlyWatched) {
        final at = entry?.updatedAt ?? 0;
        change.pushes.add(
          Push(
            PushKind.played,
            i.id,
            at: at > 0 ? DateTime.fromMillisecondsSinceEpoch(at) : null,
          ),
        );
        played[i.id] = true;
      }
      // "unplayed" on a series would erase every episode's history, so only films
      if (pushWatched == false && i.played && i.type == 'Movie') {
        change.pushes.add(Push(PushKind.unplayed, i.id));
        played[i.id] = false;
      }
      if (pushPlanned == true && !i.favorite) {
        change.pushes.add(Push(PushKind.favorite, i.id));
        favorite[i.id] = true;
      }
      if (pushPlanned == false && i.favorite) {
        change.pushes.add(Push(PushKind.unfavorite, i.id));
        favorite[i.id] = false;
      }
      if (pushRating != null && i.rating != pushRating) {
        change.pushes.add(Push(PushKind.rating, i.id, rating: pushRating));
        rating[i.id] = pushRating;
      }
    }

    // what both sides will look like once this is applied
    final after = [
      for (final i in group)
        JfItem(
          id: i.id,
          type: i.type,
          name: i.name,
          played: played[i.id]!,
          favorite: favorite[i.id]!,
          rating: rating[i.id],
          partial: i.partial && !played[i.id]!,
        ),
    ];
    // dropping a finished title from the watchlist is housekeeping, not a loss
    change.destructive =
        (change.changesLocal && next == null) ||
        change.pushes.any(
          (p) =>
              p.kind == PushKind.unplayed ||
              (p.kind == PushKind.unfavorite &&
                  next?.status != EntryStatus.watched),
        );
    change.base = SyncBase(
      ids,
      _localState(next, options),
      _remoteState(after, options),
    );
    plan.changes.add(change);
  }
  return plan;
}
