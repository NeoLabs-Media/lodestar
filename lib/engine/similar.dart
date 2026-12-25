// "More like this" for one title. Independent of the user's taste: it answers "what is close to X",
// not "what would I like". Weights were tuned on the catalog: anime against held-out "fans also
// liked" links, movies and series against the per-title lists of related works.
import 'dart:math' as math;
import 'dart:typed_data';

import 'catalog_data.dart';
import 'labels.dart';

/// Tag groups compared separately, so that a few precise tags are not drowned by many broad ones.
const _groups = <List<String>>[
  ['anilist_tag', 'keyword'],
  [
    'themes',
    'setting_types',
    'narrative_devices',
    'story_structures',
    'archetypes',
    'character_arc_types',
  ],
  ['moods', 'comedy_styles', 'appeal_factors'],
  ['genre'],
];

class _Weights {
  final double text, tags, ideas, mood, genre, tone, era, popularity, quality;
  const _Weights({
    required this.text,
    required this.tags,
    required this.ideas,
    required this.mood,
    required this.genre,
    required this.tone,
    required this.era,
    required this.popularity,
    required this.quality,
  });
  List<double> get groups => [tags, ideas, mood, genre];
  double get total =>
      text + tags + ideas + mood + genre + tone + era + popularity + quality;
}

/// Anime has precise AniList tags; movies and series do not, so text and tone carry more there.
const _anime = _Weights(
  text: 2.0,
  tags: 1.0,
  ideas: 0.3,
  mood: 0.16,
  genre: 0.2,
  tone: 1.3,
  era: 0.16,
  popularity: 0.35,
  quality: 0.05,
);
const _general = _Weights(
  text: 3.0,
  tags: 0.3,
  ideas: 0.3,
  mood: 0.1,
  genre: 0.16,
  tone: 1.6,
  era: 0.08,
  popularity: 0.35,
  quality: 0.25,
);

/// Bonus for a title named in the source's own list of related works.
const _listedBonus = 0.6;

class SimilarHit {
  final int idx;
  final double score;

  /// 0..1, only meaningful for ordering one result list.
  final double similarity;
  SimilarHit(this.idx, this.score, this.similarity);
}

class SimilarWhy {
  /// Short labels of what both titles have, rarest first.
  final List<String> shared;

  /// "Same director: …" (null when nobody is shared).
  final String? people;

  /// How it differs most in tone (null when it does not differ much).
  final String? differs;
  final bool fansAlsoLiked;

  /// The catalog's own one-line reason, when the title is on the source's related list.
  final String? note;
  SimilarWhy(
    this.shared,
    this.people,
    this.differs,
    this.fansAlsoLiked,
    this.note,
  );
}

class Similarity {
  final CatalogData c;
  Similarity(this.c);

  late final Int8List _group = () {
    final g = Int8List(c.vocab.length)..fillRange(0, c.vocab.length, -1);
    for (final f in c.vocab) {
      for (var k = 0; k < _groups.length; k++) {
        if (_groups[k].contains(f.kind)) g[f.fid] = k;
      }
    }
    return g;
  }();

  /// Length of each title's idf-weighted tag vector, per group.
  late final Float32List _norm = () {
    final out = Float32List(c.n * _groups.length);
    for (var i = 0; i < c.n; i++) {
      for (var k = c.facetOff[i]; k < c.facetOff[i + 1]; k++) {
        final fid = c.facetIds[k];
        final g = _group[fid];
        if (g < 0) continue;
        final v = c.facetW[k] / 250.0 * c.facetIdf[fid];
        out[i * _groups.length + g] += v * v;
      }
    }
    for (var i = 0; i < out.length; i++) {
      out[i] = math.sqrt(out[i]);
    }
    return out;
  }();

  late final Map<String, int> _byName = () {
    final order = List<int>.generate(
      c.n,
      (i) => i,
    )..sort((a, b) => c.titles[b].popularity.compareTo(c.titles[a].popularity));
    final out = <String, int>{};
    for (final i in order) {
      final t = c.titles[i];
      for (final name in [t.title, t.titleEn]) {
        final key = _plain(name ?? '');
        if (key.isNotEmpty) out.putIfAbsent('${t.kind}|$key', () => i);
      }
    }
    return out;
  }();

  static String _plain(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

  /// The `sim` list of a title's detail record ({t: name, w: reason}) resolved against the catalog,
  /// preferring the same media type. Names that are not in the catalog are skipped.
  Map<int, String> listed(int idx, Object? sim) {
    final out = <int, String>{};
    if (sim is! List) return out;
    final own = c.titles[idx].kind;
    for (final s in sim) {
      if (s is! Map) continue;
      final key = _plain('${s['t'] ?? ''}');
      if (key.isEmpty) continue;
      for (final kind in [own, ...c.kinds.where((k) => k != own)]) {
        final hit = _byName['$kind|$key'];
        if (hit == null) continue;
        if (hit != idx) out[hit] = '${s['w'] ?? ''}';
        break;
      }
    }
    return out;
  }

  Set<String> _people(int i) {
    final t = c.titles[i];
    return {...t.directors, ...t.creators};
  }

  static final _sequelTail = RegExp(
    r'(\s*[:–—]\s.*|\s+-\s.*|\s+(part\s+)?(\d{1,2}|ii|iii|iv|vi{0,3}))$',
  );

  static String _stem(String title) =>
      _plain(title.toLowerCase().replaceFirst(_sequelTail, ''));

  /// Sequels, prequels, spin-offs and remakes. Anime has explicit relations; for the rest, a shared
  /// title stem counts when the makers or the text agree too.
  bool sameSeries(int a, int b) {
    if (c.franchise[a] == c.franchise[b]) return true;
    final x = c.titles[a], y = c.titles[b];
    if (x.kind != y.kind) return false;
    final stem = _stem(x.display);
    final other = _stem(y.display);
    if (stem.length >= 4 && stem == other) {
      return _people(a).intersection(_people(b)).isNotEmpty ||
          c.cosine(a, b) >= 0.8;
    }
    // "Paddington" and "Paddington in Peru"
    bool continues(String long, String short) =>
        short.length >= 5 &&
        long.toLowerCase().startsWith('${short.toLowerCase()} ');
    return (continues(x.display, y.display) ||
            continues(y.display, x.display)) &&
        c.cosine(a, b) >= 0.85;
  }

  /// Other parts of the same series, in release order.
  List<int> series(int idx, {bool Function(int)? include}) {
    final out = [
      for (var i = 0; i < c.n; i++)
        if (i != idx && sameSeries(idx, i) && (include?.call(i) ?? true)) i,
    ];
    out.sort(
      (a, b) => (c.titles[a].year ?? 9999).compareTo(c.titles[b].year ?? 9999),
    );
    return out;
  }

  /// The closest titles to [idx], best first. Parts of its own series are left out and every other
  /// series appears once. [kinds] restricts the results (empty = every media type).
  List<SimilarHit> rank(
    int idx, {
    Set<String> kinds = const {},
    bool Function(int)? include,
    Map<int, String> listed = const {},
    int count = 40,
  }) {
    final source = c.titles[idx];
    final w = source.isAnime && kinds.length == 1 && kinds.first == 'anime'
        ? _anime
        : _general;
    final groupWeights = w.groups;
    final nG = _groups.length;

    final own = Float32List(c.vocab.length);
    for (var k = c.facetOff[idx]; k < c.facetOff[idx + 1]; k++) {
      final fid = c.facetIds[k];
      own[fid] = c.facetW[k] / 250.0 * c.facetIdf[fid];
    }

    // tone: what is extreme about the source counts more than what is average about it
    const dims = CatalogData.dimCount;
    final level = Float32List(dims), salience = Float32List(dims);
    var salienceSum = 0.0;
    for (var d = 0; d < dims; d++) {
      level[d] = c.dim(idx, d);
      salience[d] = 1 + math.min(2.5, c.dimZ[idx * dims + d].abs());
      salienceSum += salience[d];
    }

    final fans = <int, int>{};
    for (final (o, rating) in c.recs[idx]) {
      if (rating > 0) fans[o] = math.max(rating, fans[o] ?? 0);
    }

    final dot = Float64List(nG);
    final scored = <(int, double)>[];
    for (var i = 0; i < c.n; i++) {
      final t = c.titles[i];
      if (i == idx || (kinds.isNotEmpty && !kinds.contains(t.kind))) continue;
      if (include != null && !include(i)) continue;

      dot.fillRange(0, nG, 0);
      for (var k = c.facetOff[i]; k < c.facetOff[i + 1]; k++) {
        final fid = c.facetIds[k];
        if (own[fid] == 0) continue;
        final g = _group[fid];
        if (g >= 0) dot[g] += own[fid] * c.facetW[k] / 250.0 * c.facetIdf[fid];
      }
      var score = w.text * c.cosine(idx, i);
      for (var g = 0; g < nG; g++) {
        final len = _norm[idx * nG + g] * _norm[i * nG + g];
        if (len > 0) score += groupWeights[g] * dot[g] / len;
      }
      var gap = 0.0;
      for (var d = 0; d < dims; d++) {
        gap += salience[d] * (level[d] - c.dim(i, d)).abs();
      }
      score += w.tone * (1 - gap / salienceSum / 10);
      if (source.year != null && t.year != null) {
        score += w.era * math.exp(-(source.year! - t.year!).abs() / 10);
      }
      score += w.popularity * (1 - c.obscurity[i]) + w.quality * c.qual[i];
      final fan = fans[i];
      if (fan != null) score += math.min(1.0, 0.4 + 0.12 * math.log(1 + fan));
      if (listed.containsKey(i)) score += _listedBonus;
      scored.add((i, score));
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));

    final out = <SimilarHit>[];
    final best = w.total + _listedBonus + 1.0;
    for (final (i, score) in scored) {
      if (out.length >= count) break;
      if (sameSeries(idx, i) || out.any((h) => sameSeries(h.idx, i))) continue;
      out.add(SimilarHit(i, score, (score / best).clamp(0.0, 1.0)));
    }
    return out;
  }

  /// The traits a viewer notices first; a gap elsewhere is not worth pointing out.
  static const _contrast = {
    'comedy',
    'action_intensity',
    'psychological_darkness',
    'violence_gore',
    'horror_dread',
    'romance_centrality',
    'pacing_speed',
    'tension_suspense',
    'optimism',
    'slice_of_life',
  };

  /// What [other] has in common with [idx] and where it differs. Plot-revealing tags are left out.
  SimilarWhy why(int idx, int other, {Map<int, String> listed = const {}}) {
    final own = {
      for (final (fid, w) in c.facetsOf(idx))
        if (w >= 4) fid: w,
    };
    final common = <(double, String)>[];
    for (final (fid, w) in c.facetsOf(other)) {
      final mine = own[fid];
      final g = _group[fid];
      if (mine == null || w < 4 || g < 0 || _groups[g].first == 'genre') {
        continue;
      }
      final f = c.vocab[fid];
      if (isSpoilerFacet(f.kind, f.value)) continue;
      common.add((
        math.min(mine, w) * c.facetIdf[fid],
        facetChipLabel(f.kind, f.value),
      ));
    }
    common.sort((a, b) => b.$1.compareTo(a.$1));
    final shared = <String>[];
    final used = <String>{};
    for (final (_, label) in common) {
      if (shared.length >= 4) break;
      if (used.add(label.toLowerCase())) shared.add(label);
    }

    final a = c.titles[idx], b = c.titles[other];
    String? sameOf(String role, List<String> x, List<String> y) {
      final both = x.where(y.contains);
      return both.isEmpty ? null : 'Same $role: ${both.first}';
    }

    final people =
        sameOf('director', a.directors, b.directors) ??
        sameOf('creator', a.creators, b.creators) ??
        sameOf('studio', a.studios, b.studios);

    String? differs;
    var widest = 3.5; // out of 10
    for (var d = 0; d < CatalogData.dimCount; d++) {
      final name = c.dimNames[d];
      if (!_contrast.contains(name)) continue;
      final delta = c.dim(other, d) - c.dim(idx, d);
      final phrase = dimPhrases[name];
      if (phrase == null || delta.abs() <= widest) continue;
      widest = delta.abs();
      differs = delta > 0 ? phrase.$1 : phrase.$2;
    }

    final note = listed[other];
    return SimilarWhy(
      shared,
      people,
      differs,
      c.recs[idx].any((r) => r.$1 == other && r.$2 > 0),
      note == null || note.isEmpty ? null : note,
    );
  }
}
