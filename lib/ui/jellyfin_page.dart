import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../jellyfin/controller.dart';
import '../jellyfin/sync.dart';
import 'theme.dart';

/// Connect to a Jellyfin server, preview what a sync would change, then keep both in step.
class JellyfinPage extends StatefulWidget {
  const JellyfinPage({super.key});
  @override
  State<JellyfinPage> createState() => _JellyfinPageState();
}

class _JellyfinPageState extends State<JellyfinPage> {
  late final AppState app = context.read<AppState>();
  late final JellyfinSync jf = app.jellyfin;
  late final server = TextEditingController(text: jf.serverUrl);
  final user = TextEditingController(), password = TextEditingController();
  SyncPlan? plan;
  bool withPassword = false;

  @override
  void dispose() {
    jf.abandonSignIn();
    server.dispose();
    user.dispose();
    password.dispose();
    super.dispose();
  }

  Future<void> _preview() async {
    setState(() => plan = null);
    final p = await jf.preview();
    if (mounted) setState(() => plan = p);
  }

  Future<void> _apply() async {
    final removals = plan!.destructiveCount;
    setState(() => plan = null);
    await jf.syncNow(approvedRemovals: removals);
    if (mounted && jf.needsReview) await _preview();
  }

  Future<void> _connect(Future<bool> Function() signIn) async {
    if (await signIn()) {
      password.clear();
      if (mounted) await _preview();
    }
  }

  /// A browser refuses plain http from an https page, except to private addresses in some browsers.
  String? get _mixedContentNote {
    if (!kIsWeb || Uri.base.scheme != 'https') return null;
    final text = server.text.trim();
    if (text.startsWith('https://')) return null;
    return 'This page is loaded over https. An http:// server only works in Chrome or Edge, '
        'by its local IP (like 192.168.1.20:8096) or .local name, after you allow local network access. '
        'Safari and Firefox need an https:// server address.';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final muted = TextStyle(color: cs.onSurfaceVariant, height: 1.4);
    return Scaffold(
      appBar: AppBar(title: const Text('Jellyfin sync')),
      body: ListenableBuilder(
        listenable: jf,
        builder: (context, _) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
              children: [
                if (jf.connected)
                  ..._connectedView(cs, muted)
                else
                  ..._signInView(muted),
                if (jf.error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: Text(jf.error!, style: TextStyle(color: cs.error)),
                  ),
                if (jf.status.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  const LinearProgressIndicator(minHeight: 2),
                  const SizedBox(height: 8),
                  Text(jf.status, style: muted),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _signInView(TextStyle muted) {
    final code = jf.quickConnectCode;
    final note = _mixedContentNote;
    return [
      Text(
        'Your ${kIsWeb ? 'browser' : 'device'} talks straight to your server. Nothing goes through anyone else. '
        'Needs Jellyfin 10.9 or newer.',
        style: muted,
      ),
      const SizedBox(height: 18),
      TextField(
        key: const ValueKey('jf-server'),
        controller: server,
        keyboardType: TextInputType.url,
        autocorrect: false,
        onChanged: (_) => setState(() {}),
        decoration: const InputDecoration(
          labelText: 'Server address',
          hintText: '192.168.1.20:8096 or https://jellyfin.example.com',
          border: OutlineInputBorder(),
        ),
      ),
      if (note != null) ...[
        const SizedBox(height: 8),
        Text(note, style: muted.copyWith(fontSize: 12.5)),
      ],
      const SizedBox(height: 16),
      if (code != null) ...[
        Text(
          'In Jellyfin, open your user menu → Quick Connect and enter:',
          style: muted,
        ),
        const SizedBox(height: 8),
        SelectableText(code, style: Atlas.serif(size: 40, color: Atlas.accent)),
        const SizedBox(height: 8),
        TextButton(onPressed: jf.cancelSignIn, child: const Text('Cancel')),
      ] else if (!withPassword) ...[
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            FilledButton(
              onPressed: () => _connect(() => jf.quickConnect(server.text)),
              child: const Text('Connect with Quick Connect'),
            ),
            TextButton(
              onPressed: () => setState(() => withPassword = true),
              child: const Text('Use a password'),
            ),
          ],
        ),
      ] else ...[
        TextField(
          key: const ValueKey('jf-user'),
          controller: user,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: 'User name',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          key: const ValueKey('jf-password'),
          controller: password,
          obscureText: true,
          decoration: const InputDecoration(
            labelText: 'Password',
            helperText: 'Used once to sign in. It is not stored.',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          children: [
            FilledButton(
              onPressed: () => _connect(
                () => jf.signIn(server.text, user.text, password.text),
              ),
              child: const Text('Sign in'),
            ),
            TextButton(
              onPressed: () => setState(() => withPassword = false),
              child: const Text('Use Quick Connect'),
            ),
          ],
        ),
      ],
    ];
  }

  List<Widget> _connectedView(ColorScheme cs, TextStyle muted) {
    final at = jf.lastSync?.toLocal().toString().substring(0, 16);
    final p = plan;
    return [
      Text(jf.userName, style: Atlas.serif(size: 26)),
      Text(jf.serverUrl, style: muted),
      const SizedBox(height: 14),
      if (at != null) Text('Last sync $at · ${jf.lastSummary}', style: muted),
      if (jf.needsReview)
        Text(
          'Automatic sync paused: it would remove or unmark several titles. Review it first.',
          style: TextStyle(color: cs.error),
        ),
      const SizedBox(height: 12),
      if (p == null)
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: jf.syncing
                  ? null
                  : (jf.reviewed && !jf.needsReview
                        ? () => jf.syncNow()
                        : _preview),
              icon: const Icon(Icons.sync),
              label: Text(
                jf.reviewed && !jf.needsReview ? 'Sync now' : 'Preview sync',
              ),
            ),
            if (jf.reviewed && !jf.needsReview)
              OutlinedButton(
                onPressed: jf.syncing ? null : _preview,
                child: const Text('Preview'),
              ),
          ],
        )
      else
        ..._planView(p, muted),
      const SizedBox(height: 18),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Sync automatically'),
        subtitle: const Text(
          'When the app opens, after you change something, and every 10 minutes. Starts after your first sync.',
        ),
        value: jf.auto,
        onChanged: (v) => jf.setOption(auto: v),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Favourites are my watchlist'),
        subtitle: const Text('Unwatched favourites ⇄ Planned'),
        value: jf.favorites,
        onChanged: (v) {
          setState(() => plan = null);
          jf.setOption(favorites: v);
        },
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Started series count as watched'),
        subtitle: const Text(
          'Episode progress on the server is never overwritten either way.',
        ),
        value: jf.started,
        onChanged: (v) {
          setState(() => plan = null);
          jf.setOption(started: v);
        },
      ),
      const SizedBox(height: 6),
      Text(
        'Jellyfin does not show your personal rating in its web player, but stores it. '
        '“Not for me” and “Ignore” stay in Lodestar. The sign-in token is kept on this device only.',
        style: muted.copyWith(fontSize: 12.5),
      ),
      if (jf.unmatched.isNotEmpty)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text(
            '${jf.unmatched.length} server ${jf.unmatched.length == 1 ? 'title' : 'titles'} not matched',
          ),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Text(jf.unmatched.take(200).join('\n'), style: muted),
            ),
          ],
        ),
      const SizedBox(height: 10),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          onPressed: () {
            setState(() => plan = null);
            jf.disconnect();
          },
          child: const Text('Disconnect'),
        ),
      ),
    ];
  }

  List<Widget> _planView(SyncPlan p, TextStyle muted) {
    String title(TitleChange c) => app.data.titles[c.idx].title;
    String toLocal(TitleChange c) =>
        '${title(c)}: ${c.local == null ? 'remove' : '${c.local!.status.name}${c.local!.rating == null ? '' : ' ${c.local!.rating}'}'}';
    String toServer(TitleChange c) =>
        '${title(c)}: ${c.pushes.map((x) => switch (x.kind) {
          PushKind.played => 'mark watched',
          PushKind.unplayed => 'mark unwatched',
          PushKind.favorite => 'add favourite',
          PushKind.unfavorite => 'remove favourite',
          PushKind.rating => 'rate ${x.rating}',
        }).toSet().join(', ')}';
    Widget section(String head, List<String> lines) => ExpansionTile(
      tilePadding: EdgeInsets.zero,
      initiallyExpanded: lines.length <= 8,
      title: Text('$head (${lines.length})'),
      children: [
        for (final l in lines.take(200))
          Align(
            alignment: Alignment.centerLeft,
            child: Text(l, style: muted),
          ),
      ],
    );
    return [
      Text(
        p.isEmpty
            ? '${p.matched} titles matched. Both sides already agree.'
            : '${p.matched} titles matched. Nothing changes until you apply.',
        style: muted,
      ),
      if (!p.isEmpty) ...[
        section('Changes in Lodestar', [for (final c in p.toLocal) toLocal(c)]),
        section('Changes in Jellyfin', [
          for (final c in p.toServer) toServer(c),
        ]),
      ],
      const SizedBox(height: 8),
      Wrap(
        spacing: 10,
        children: [
          FilledButton(
            key: const ValueKey('jf-apply'),
            onPressed: jf.syncing ? null : _apply,
            child: Text(p.isEmpty ? 'Turn on sync' : 'Apply'),
          ),
          TextButton(
            onPressed: () => setState(() => plan = null),
            child: const Text('Cancel'),
          ),
        ],
      ),
    ];
  }
}
