import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../engine/recommender.dart';
import '../engine/similar.dart';
import 'detail_page.dart';
import 'theme.dart';
import 'widgets.dart';

const _kindNames = {'anime': 'Anime', 'movie': 'Movies', 'tv': 'TV'};

/// Never offer what the user hid or turned down.
bool Function(int) _offerable(AppState app) => (i) {
  final status = app.entryOf(i)?.status;
  return status != EntryStatus.ignored &&
      status != EntryStatus.notInterested &&
      app.recommender.passes(i, Controls());
};

/// The first few matches, shown at the bottom of a title's page.
class MoreLikeThis extends StatefulWidget {
  final int idx;
  final Object? sim; // the detail record's list of related works
  const MoreLikeThis({super.key, required this.idx, this.sim});
  @override
  State<MoreLikeThis> createState() => _MoreLikeThisState();
}

class _MoreLikeThisState extends State<MoreLikeThis> {
  late final AppState app = context.read<AppState>();
  late final Similarity engine = app.recommender.similarity;
  late final Map<int, String> listed = engine.listed(widget.idx, widget.sim);
  late final List<SimilarHit> hits = engine.rank(
    widget.idx,
    kinds: {app.data.titles[widget.idx].kind},
    include: _offerable(app),
    listed: listed,
    count: 6,
  );

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final h in hits)
        SimilarRow(source: widget.idx, idx: h.idx, listed: listed),
      TextButton.icon(
        onPressed: () => openSimilar(context, widget.idx),
        icon: const Icon(Icons.hub_outlined, size: 18),
        label: const Text('See all similar'),
      ),
    ],
  );
}

void openSimilar(BuildContext context, int idx) => Navigator.of(
  context,
).push(MaterialPageRoute(builder: (_) => SimilarPage(idx: idx)));

class SimilarPage extends StatefulWidget {
  final int idx;
  const SimilarPage({super.key, required this.idx});
  @override
  State<SimilarPage> createState() => _SimilarPageState();
}

class _SimilarPageState extends State<SimilarPage> {
  late final AppState app = context.read<AppState>();
  late final Similarity engine = app.recommender.similarity;
  late String kind = app.data.titles[widget.idx].kind; // '' = every type
  bool hideWatched = false;

  /// The related-works list is a bonus signal: without it (offline) the ranking still works.
  late final Future<Map<int, String>> listed = app
      .detailAsync(widget.idx)
      .then((d) => engine.listed(widget.idx, d['sim']))
      .catchError((Object _) => <int, String>{});

  final _ranked = <String, List<SimilarHit>>{};

  @override
  Widget build(BuildContext context) {
    context.watch<AppState>(); // library marks can change while this is open
    final t = app.data.titles[widget.idx];
    final kinds = [
      for (final k in _kindNames.keys)
        if (app.data.kinds.contains(k)) k,
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text('Like ${t.display}', overflow: TextOverflow.ellipsis),
      ),
      body: FutureBuilder<Map<int, String>>(
        future: listed,
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final names = snapshot.data!;
          final hits = _ranked.putIfAbsent(
            kind,
            () => engine.rank(
              widget.idx,
              kinds: kind.isEmpty ? const {} : {kind},
              include: _offerable(app),
              listed: names,
              count: 60,
            ),
          );
          final offer = _offerable(app);
          bool visible(int i) =>
              offer(i) &&
              !(hideWatched && app.entryOf(i)?.status == EntryStatus.watched);
          final shown = [
            for (final h in hits)
              if (visible(h.idx)) h.idx,
          ];
          final series = engine.series(widget.idx, include: visible);
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 800),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (kinds.length > 1)
                        for (final k in [...kinds, ''])
                          ChoiceChip(
                            showCheckmark: false,
                            label: Text(_kindNames[k] ?? 'All types'),
                            selected: kind == k,
                            onSelected: (_) => setState(() => kind = k),
                          ),
                      FilterChip(
                        label: const Text('Hide watched'),
                        selected: hideWatched,
                        onSelected: (v) => setState(() => hideWatched = v),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (series.isNotEmpty) ...[
                    const _Heading('Same series'),
                    for (final i in series.take(12))
                      SimilarRow(source: widget.idx, idx: i, plain: true),
                    const SizedBox(height: 16),
                  ],
                  const _Heading('Closest matches'),
                  if (shown.isEmpty) const Text('Nothing close enough here.'),
                  for (final i in shown)
                    SimilarRow(source: widget.idx, idx: i, listed: names),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  final String text;
  const _Heading(this.text);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );
}

class SimilarRow extends StatelessWidget {
  final int source, idx;
  final Map<int, String> listed;
  final bool plain; // no explanation (other parts of the series)
  const SimilarRow({
    super.key,
    required this.source,
    required this.idx,
    this.listed = const {},
    this.plain = false,
  });

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppState>();
    final t = app.data.titles[idx];
    final cs = Theme.of(context).colorScheme;
    final status = app.entryOf(idx)?.status;
    final why = plain
        ? null
        : app.recommender.similarity.why(source, idx, listed: listed);
    final small = TextStyle(
      color: cs.onSurfaceVariant,
      fontSize: 12.5,
      height: 1.35,
    );
    final facts = [
      if (t.year != null) '${t.year}',
      _kindNames[t.kind] ?? t.kind,
      if (status == EntryStatus.watched) 'Watched',
      if (status == EntryStatus.planned) 'Planned',
    ].join(' · ');
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => DetailPage(idx: idx))),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Cover.show(t, width: 48, height: 70, radius: 6),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.display,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: cs.primary,
                    ),
                  ),
                  Text(facts, style: small),
                  if (why != null) ...[
                    if (why.note != null) Text(why.note!, style: small),
                    if (why.shared.isNotEmpty)
                      Text(
                        'Shares: ${why.shared.join(', ')}',
                        style: small.copyWith(color: Atlas.body),
                      ),
                    if (why.people != null) Text(why.people!, style: small),
                    if (why.fansAlsoLiked)
                      Text('Fans of this also liked it', style: small),
                    if (why.differs != null)
                      Text('Differs: ${why.differs}', style: small),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
