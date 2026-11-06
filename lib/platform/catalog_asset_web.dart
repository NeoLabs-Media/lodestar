import 'dart:async';
import 'dart:typed_data' show BytesBuilder;
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/services.dart';
import 'package:web/web.dart' as web;

/// Network and storage have separate time budgets. A slow version check must
/// not prevent a returning user from opening their already cached catalog.
Future<Uint8List> loadCatalogAsset({
  void Function(String)? onStatus,
  Duration metadataTimeout = const Duration(seconds: 5),
  Duration storageTimeout = const Duration(seconds: 3),
  Duration downloadTimeout = const Duration(seconds: 45),
}) async {
  web.Cache? cache;
  try {
    cache = await web.window.caches
        .open('lodestar.catalog.v1')
        .toDart
        .timeout(storageTimeout);
  } catch (_) {}

  Future<Uint8List?> readCache([JSString? url]) async {
    if (cache == null) return null;
    try {
      return await (() async {
        final keys = url == null ? (await cache!.keys().toDart).toDart : null;
        if (url == null && keys!.isEmpty) return null;
        final response = await cache!.match(url ?? keys!.last).toDart;
        if (response == null) return null;
        onStatus?.call('Restoring your cached catalog…');
        return (await response.arrayBuffer().toDart).toDart.asUint8List();
      })().timeout(storageTimeout);
    } catch (_) {
      return null;
    }
  }

  onStatus?.call('Checking the catalog version…');
  String version;
  try {
    version =
        (await rootBundle
                .loadString('catalog.version')
                .timeout(metadataTimeout))
            .trim();
  } catch (_) {
    final previous = await readCache();
    if (previous != null) return previous;
    rethrow;
  }
  final url = Uri.base
      .resolve('assets/catalog.db')
      .replace(queryParameters: {'version': version})
      .toString()
      .toJS;
  final cached = await readCache(url);
  if (cached != null) return cached;

  onStatus?.call('Downloading the catalog…');
  Uint8List bytes;
  try {
    final supportsGzip = globalContext
        .hasProperty('DecompressionStream'.toJS)
        .toDart;
    if (supportsGzip) {
      try {
        bytes = await _downloadCompressed(version, downloadTimeout, onStatus);
      } on _MissingCompressedAsset {
        // Development servers and older deployments have only the raw asset.
        bytes = await _downloadRaw(downloadTimeout);
      }
    } else {
      bytes = await _downloadRaw(downloadTimeout);
    }
  } catch (_) {
    final previous = await readCache();
    if (previous != null) return previous;
    rethrow;
  }
  if (cache != null) unawaited(_save(cache, url, bytes));
  return bytes;
}

class _MissingCompressedAsset implements Exception {}

Future<Uint8List> _downloadRaw(Duration timeout) async {
  final raw = await rootBundle.load('catalog.db').timeout(timeout);
  return raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes);
}

Future<Uint8List> _downloadCompressed(
  String version,
  Duration timeout,
  void Function(String)? onStatus,
) async {
  final controller = web.AbortController();
  try {
    final url = Uri.base
        .resolve('assets/catalog.db.gz')
        .replace(queryParameters: {'version': version})
        .toString()
        .toJS;
    final response = await web.window
        .fetch(url, web.RequestInit(signal: controller.signal))
        .toDart
        .timeout(timeout);
    if (response.status == 404) throw _MissingCompressedAsset();
    if (!response.ok) {
      throw StateError('Catalog download failed (HTTP ${response.status})');
    }
    final total = int.tryParse(response.headers.get('content-length') ?? '');
    final reader =
        response.body!.getReader() as web.ReadableStreamDefaultReader;
    final compressed = BytesBuilder(copy: false);
    final progress = Stopwatch()..start();
    while (true) {
      // Bound inactivity, rather than total duration: an active download on a
      // slow connection should continue while visibly reporting progress.
      final chunk = await reader.read().toDart.timeout(timeout);
      if (chunk.done) break;
      compressed.add((chunk.value as JSUint8Array).toDart);
      if (progress.elapsedMilliseconds >= 100) {
        final amount = total == null || total <= 0
            ? '${(compressed.length / 1e6).toStringAsFixed(1)} MB'
            : '${(compressed.length * 100 / total).clamp(0, 100).round()}%';
        onStatus?.call('Downloading the catalog · $amount');
        progress.reset();
      }
    }
    onStatus?.call('Decompressing the catalog…');
    final decoder = web.DecompressionStream('gzip');
    final source = web.Response(compressed.takeBytes().toJS).body!;
    final stream = source.pipeThrough(
      web.ReadableWritablePair(
        readable: decoder.readable,
        writable: decoder.writable,
      ),
    );
    return (await web.Response(
      stream,
    ).arrayBuffer().toDart.timeout(timeout)).toDart.asUint8List();
  } on TimeoutException {
    controller.abort();
    throw TimeoutException(
      'The catalog download stalled. Check your connection and retry.',
      timeout,
    );
  } finally {
    controller.abort();
  }
}

Future<void> _save(web.Cache cache, JSString url, Uint8List bytes) async {
  try {
    await cache.put(url, web.Response(bytes.toJS)).toDart;
    final keys = (await cache.keys().toDart).toDart;
    for (final key in keys) {
      if (key.url != url.toDart) await cache.delete(key).toDart;
    }
  } catch (_) {}
}
