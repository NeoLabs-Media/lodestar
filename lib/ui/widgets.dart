import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/catalog_data.dart';
import 'theme.dart';

class Cover extends StatelessWidget {
  /// Tests set this to render placeholders instead of loading network images.
  static bool offline = false;
  final String url;
  final List<String> alternatives;
  final double width, height;
  final double radius;
  const Cover(
    this.url, {
    super.key,
    this.alternatives = const [],
    this.width = 90,
    this.height = 130,
    this.radius = 12,
  });

  Cover.show(
    Show title, {
    super.key,
    this.width = 90,
    this.height = 130,
    this.radius = 12,
  }) : url = title.cover,
       alternatives = title.coverCandidates.skip(1).toList();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ph = Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        color: cs.surfaceContainerHigh,
      ),
      child: Icon(
        Icons.movie_outlined,
        color: cs.onSurfaceVariant.withValues(alpha: .5),
      ),
    );
    final urls = {
      url.trim(),
      ...alternatives.map((u) => u.trim()),
    }.where((u) => u.isNotEmpty).toList();
    if (urls.isEmpty || offline) return ph;
    Widget image(int index) {
      Widget next() => index + 1 < urls.length ? image(index + 1) : ph;
      if (kIsWeb) {
        // A real DOM <img> can display public CDN images without CORS headers.
        // cached_network_image's HtmlImage path still decodes into a canvas.
        return Image.network(
          urls[index],
          key: ValueKey(urls[index]),
          webHtmlElementStrategy: WebHtmlElementStrategy.prefer,
          width: width,
          height: height,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => next(),
        );
      }
      return CachedNetworkImage(
        imageUrl: urls[index],
        width: width,
        height: height,
        fit: BoxFit.cover,
        fadeInDuration: const Duration(milliseconds: 180),
        placeholder: (_, __) => ph,
        errorWidget: (_, __, ___) => next(),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: image(0),
    );
  }
}

String metaLine(Show t) {
  final parts = <String>[];
  if (t.year != null) parts.add('${t.year}');
  if (t.kind == 'movie') {
    if (t.runtime != null && t.runtime! > 0) parts.add('${t.runtime} min');
  } else if (t.kind == 'tv') {
    if (t.seasons != null && t.seasons! > 0) {
      parts.add('${t.seasons} season${t.seasons == 1 ? '' : 's'}');
    } else if (t.episodes != null && t.episodes! > 0) {
      parts.add('${t.episodes} ep');
    }
  } else {
    if (t.format != null) parts.add(formatLabel(t.format!));
    if (t.episodes != null && t.episodes! > 0 && t.format != 'MOVIE') {
      parts.add('${t.episodes} ep');
    }
  }
  return parts.join(' · ');
}

String formatLabel(String f) => switch (f) {
  'TV' => 'TV',
  'TV_SHORT' => 'Short',
  'MOVIE' => 'Movie',
  'OVA' => 'OVA',
  'ONA' => 'ONA',
  'SPECIAL' => 'Special',
  _ => f,
};

String members(int pop) {
  if (pop >= 1000000) return '${(pop / 1e6).toStringAsFixed(1)}M';
  if (pop >= 1000)
    return '${(pop / 1000).toStringAsFixed(pop >= 10000 ? 0 : 1)}k';
  return '$pop';
}

class MatchBadge extends StatelessWidget {
  final double match;
  const MatchBadge(this.match, {super.key});
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hi = match >= 85;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: hi ? cs.primary : cs.secondaryContainer,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        '${match.round()}% match',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: hi ? cs.onPrimary : cs.onSecondaryContainer,
        ),
      ),
    );
  }
}

class GemBadge extends StatelessWidget {
  final String text;
  const GemBadge(this.text, {super.key});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 4, 10, 4),
      decoration: BoxDecoration(
        color: const Color(0xCC0D0D0C),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.diamond_outlined,
            size: 11,
            color: Color(0xFF9ED8B5),
          ),
          const SizedBox(width: 5),
          Text(
            text.toUpperCase(),
            style: const TextStyle(
              fontSize: 10,
              letterSpacing: .9,
              color: Color(0xFF9ED8B5),
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

/// Copies [text] and confirms with a snackbar.
Future<void> copyText(BuildContext context, String text, {String? what}) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        content: Text('Copied ${what ?? '“$text”'}'),
      ),
    );
}

/// Display title plus romaji when it differs, e.g. "Frieren: Beyond Journey's End (Sousou no Frieren)".
String copyableTitle(Show t) =>
    (t.titleEn != null && t.titleEn!.isNotEmpty && t.titleEn != t.title)
    ? '${t.titleEn} (${t.title})'
    : t.title;

String kindLabel(String kind) => switch (kind) {
  'anime' => 'Anime',
  'movie' => 'Movie',
  'tv' => 'TV',
  _ => kind,
};

/// Small outlined "ANIME / MOVIE / TV" tag; shown only when the catalog mixes media kinds.
class KindBadge extends StatelessWidget {
  final String kind;
  const KindBadge(this.kind, {super.key});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xCC0D0D0C),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0x66ECE7DC)),
      ),
      child: Text(
        kindLabel(kind).toUpperCase(),
        style: const TextStyle(
          fontSize: 9.5,
          letterSpacing: 1.1,
          fontWeight: FontWeight.w600,
          color: Color(0xFFECE7DC),
        ),
      ),
    );
  }
}

const mediaKinds = ['movie', 'tv', 'anime'];
const _kindPlural = {'anime': 'Anime', 'movie': 'Movies', 'tv': 'TV'};

/// Explains (instead of silently doing nothing) why a media type cannot be picked.
void explainMissingKind(BuildContext context, String kind) {
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(
          '${_kindPlural[kind]} are not in your catalog yet. Open Settings → Catalog and check for an update to get them.',
        ),
      ),
    );
}

/// A media-type chip that is always there: greyed out (with a tooltip) when the loaded catalog has no titles
/// of that type, and tapping it says how to get them.
class KindChip extends StatelessWidget {
  final String kind;
  final bool available;
  final bool selected;
  final void Function(bool) onSelected;
  final bool choice; // ChoiceChip (feed strip) or FilterChip (filter sheet)
  const KindChip({
    super.key,
    required this.kind,
    required this.available,
    required this.selected,
    required this.onSelected,
    this.choice = false,
  });

  @override
  Widget build(BuildContext context) {
    final label = Text(
      _kindPlural[kind]!,
      style: available ? null : const TextStyle(color: Atlas.faint),
    );
    void tap(bool v) =>
        available ? onSelected(v) : explainMissingKind(context, kind);
    final chip = choice
        ? ChoiceChip(
            showCheckmark: false,
            label: label,
            selected: available && selected,
            onSelected: tap,
          )
        : FilterChip(
            label: label,
            selected: available && selected,
            onSelected: tap,
          );
    return available
        ? chip
        : Tooltip(
            message: 'Not in your catalog yet — update the catalog',
            child: Opacity(opacity: .6, child: chip),
          );
  }
}
