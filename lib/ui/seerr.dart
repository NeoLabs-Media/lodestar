import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../app_state.dart';
import '../engine/catalog_data.dart';
import '../seerr/client.dart';

const _statusText = {
  SeerrStatus.pending: 'Already requested, waiting for approval.',
  SeerrStatus.processing: 'Already on its way.',
  SeerrStatus.available: 'Already in your library.',
  SeerrStatus.blocked: 'Blocked on your Seerr.',
};

/// "Request" button on a title. Hidden until a Seerr address is set.
class SeerrButton extends StatefulWidget {
  final AppState app;
  final Show title;
  const SeerrButton({super.key, required this.app, required this.title});
  @override
  State<SeerrButton> createState() => _SeerrButtonState();
}

class _SeerrButtonState extends State<SeerrButton> {
  bool busy = false;

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _press() async {
    final seerr = widget.app.seerr;
    if (!seerr.direct) {
      if (!await seerr.opener(seerr.pageFor(widget.title))) {
        _say('Could not open Seerr.');
      }
      return;
    }
    setState(() => busy = true);
    final client = seerr.client();
    try {
      final found = await seerr.find(client, widget.title);
      if (!mounted) return;
      if (found.isEmpty) return _say('Seerr found nothing for this title.');
      var media = found.first;
      if (found.length > 1) {
        final picked = await _pick(found);
        if (picked == null) return;
        media = picked;
      }
      final known = _statusText[media.status];
      if (known != null) return _say(known);
      // confirm, since a request can start a download
      final choice = await _confirm(media);
      if (choice == null) return;
      await client.request(media, seasons: choice == 'first' ? [1] : null);
      _say('Requested “${media.title}”.');
    } on SeerrError catch (e) {
      _say(e.message);
    } catch (e) {
      _say('Request failed: $e');
    } finally {
      client.close();
      if (mounted) setState(() => busy = false);
    }
  }

  Future<SeerrMedia?> _pick(List<SeerrMedia> options) => showDialog<SeerrMedia>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('Which one is it?'),
      children: [
        for (final m in options)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, m),
            child: Text(
              '${m.title}${m.year == null ? '' : ' (${m.year})'} · ${m.movie ? 'movie' : 'series'}',
            ),
          ),
      ],
    ),
  );

  Future<String?> _confirm(SeerrMedia m) => showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Request on Seerr?'),
      content: Text(
        '${m.title}${m.year == null ? '' : ' (${m.year})'}'
        '${m.status == SeerrStatus.partlyAvailable ? '\nParts of it are already in your library.' : ''}',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        if (!m.movie)
          TextButton(
            onPressed: () => Navigator.pop(context, 'first'),
            child: const Text('First season'),
          ),
        FilledButton(
          onPressed: () => Navigator.pop(context, 'all'),
          child: Text(m.movie ? 'Request' : 'All seasons'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.app.seerr,
    builder: (context, _) => !widget.app.seerr.configured
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(top: 10),
            child: OutlinedButton.icon(
              key: const ValueKey('seerr-request'),
              onPressed: busy ? null : _press,
              icon: busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.add_to_queue),
              label: Text(
                widget.app.seerr.direct ? 'Request' : 'Request on Seerr',
              ),
            ),
          ),
  );
}

/// The Seerr block on the settings page.
class SeerrSettings extends StatefulWidget {
  final AppState app;
  const SeerrSettings({super.key, required this.app});
  @override
  State<SeerrSettings> createState() => _SeerrSettingsState();
}

class _SeerrSettingsState extends State<SeerrSettings> {
  late final url = TextEditingController(text: widget.app.seerr.url);
  late final key = TextEditingController(text: widget.app.seerr.apiKey);
  String message = '';
  bool busy = false;

  @override
  void dispose() {
    url.dispose();
    key.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => busy = true);
    final said = await widget.app.seerr.save(url.text, key.text);
    if (mounted) {
      setState(() {
        busy = false;
        message = said;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final muted = TextStyle(color: cs.onSurfaceVariant, height: 1.35);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Queue a movie or series from its title page.', style: muted),
        const SizedBox(height: 10),
        TextField(
          key: const ValueKey('seerr-url'),
          controller: url,
          autocorrect: false,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            labelText: 'Seerr address',
            hintText: '192.168.1.20:5055',
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('seerr-key'),
          controller: key,
          obscureText: true,
          decoration: InputDecoration(
            labelText: 'API key (optional, for one-tap requests)',
            helperText:
                'This key has full control of Seerr. It is kept on this device only'
                '${kIsWeb ? ', unencrypted in this browser' : ''}.',
            helperMaxLines: 3,
            border: const OutlineInputBorder(),
            isDense: true,
          ),
        ),
        if (kIsWeb)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'In a browser, leave the key empty unless a proxy in front of Seerr allows this page (CORS).',
              style: muted.copyWith(fontSize: 12.5),
            ),
          ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          children: [
            FilledButton.tonal(
              key: const ValueKey('seerr-save'),
              onPressed: busy ? null : _save,
              child: const Text('Connect'),
            ),
            if (widget.app.seerr.configured)
              TextButton(
                onPressed: () {
                  widget.app.seerr.forget();
                  url.clear();
                  key.clear();
                  setState(() => message = '');
                },
                child: const Text('Remove'),
              ),
          ],
        ),
        if (message.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(message, style: muted),
          ),
      ],
    );
  }
}
