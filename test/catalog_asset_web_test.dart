@TestOn('browser')
library;

import 'dart:convert';
import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lodestar/platform/catalog_asset_web.dart';
import 'package:web/web.dart' as web;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'downloads gzip once, reuses cache, invalidates by version, falls back',
    () async {
      final originalFetch = globalContext.getProperty<JSFunction>('fetch'.toJS);
      final payload = Uint8List.fromList(
        utf8.encode('catalog bytes for cache test'),
      );
      final compressed = Uint8List.fromList(GZipEncoder().encode(payload));
      var version = 'cache-test-1';
      var downloads = 0;
      var unavailable = false;
      final requested = <String>[];
      await web.window.caches.delete('lodestar.catalog.v1').toDart;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', (message) async {
            final name = utf8.decode(
              message!.buffer.asUint8List(
                message.offsetInBytes,
                message.lengthInBytes,
              ),
            );
            return switch (name) {
              'catalog.version' => ByteData.sublistView(
                Uint8List.fromList(utf8.encode(version)),
              ),
              'catalog.db' => ByteData.sublistView(payload),
              _ => null,
            };
          });
      globalContext.setProperty(
        'fetch'.toJS,
        ((JSAny input, [JSAny? options]) {
          downloads++;
          requested.add((input as JSString).toDart);
          return Future.value(
            web.Response(
              compressed.toJS,
              web.ResponseInit(status: unavailable ? 404 : 200),
            ),
          ).toJS;
        }).toJS,
      );
      try {
        expect(await loadCatalogAsset(), payload);
        // Cache writes run in the background; wait for completion before reload.
        final cache = await web.window.caches
            .open('lodestar.catalog.v1')
            .toDart;
        final firstUrl = Uri.base
            .resolve('assets/catalog.db')
            .replace(queryParameters: {'version': version})
            .toString()
            .toJS;
        for (
          var i = 0;
          i < 100 && await cache.match(firstUrl).toDart == null;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(await cache.match(firstUrl).toDart, isNotNull);
        expect(await loadCatalogAsset(), payload);
        expect(downloads, 1);
        version = 'cache-test-2';
        rootBundle.evict('catalog.version');
        expect(await loadCatalogAsset(), payload);
        expect(downloads, 2);
        expect(Uri.parse(requested.last).queryParameters['version'], version);
        version = 'cache-test-3';
        unavailable = true;
        rootBundle.evict('catalog.version');
        expect(await loadCatalogAsset(), payload);
        expect(downloads, 3);
      } finally {
        globalContext.setProperty('fetch'.toJS, originalFetch);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMessageHandler('flutter/assets', null);
        await web.window.caches.delete('lodestar.catalog.v1').toDart;
      }
    },
  );
  test('a stalled version request opens the cached catalog', () async {
    final payload = Uint8List.fromList(utf8.encode('cached catalog'));
    await web.window.caches.delete('lodestar.catalog.v1').toDart;
    final cache = await web.window.caches.open('lodestar.catalog.v1').toDart;
    await cache
        .put(
          Uri.base.resolve('assets/catalog.db?version=cached').toString().toJS,
          web.Response(payload.toJS),
        )
        .toDart;
    rootBundle.evict('catalog.version');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(
          'flutter/assets',
          (_) => Completer<ByteData?>().future,
        );
    try {
      expect(
        await loadCatalogAsset(
          metadataTimeout: const Duration(milliseconds: 20),
        ),
        payload,
      );
    } finally {
      rootBundle.evict('catalog.version');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', null);
      await web.window.caches.delete('lodestar.catalog.v1').toDart;
    }
  });

  test(
    'a stalled download is aborted and does not retry the larger raw asset',
    () async {
      final originalFetch = globalContext.getProperty<JSFunction>('fetch'.toJS);
      await web.window.caches.delete('lodestar.catalog.v1').toDart;
      rootBundle.evict('catalog.version');
      var rawRequests = 0;
      web.AbortSignal? signal;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', (message) async {
            final name = utf8.decode(
              message!.buffer.asUint8List(
                message.offsetInBytes,
                message.lengthInBytes,
              ),
            );
            if (name == 'catalog.db') rawRequests++;
            return ByteData.sublistView(
              Uint8List.fromList(utf8.encode('timeout-version')),
            );
          });
      globalContext.setProperty(
        'fetch'.toJS,
        ((JSAny input, [JSAny? options]) {
          signal = (options as web.RequestInit).signal;
          return Completer<web.Response>().future.toJS;
        }).toJS,
      );
      try {
        await expectLater(
          loadCatalogAsset(downloadTimeout: const Duration(milliseconds: 20)),
          throwsA(isA<TimeoutException>()),
        );
        expect(signal!.aborted, isTrue);
        expect(rawRequests, 0);
      } finally {
        globalContext.setProperty('fetch'.toJS, originalFetch);
        rootBundle.evict('catalog.version');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMessageHandler('flutter/assets', null);
        await web.window.caches.delete('lodestar.catalog.v1').toDart;
      }
    },
  );
  test(
    'active slow downloads keep progressing beyond the inactivity timeout',
    () async {
      final originalFetch = globalContext.getProperty<JSFunction>('fetch'.toJS);
      await web.window.caches.delete('lodestar.catalog.v1').toDart;
      rootBundle.evict('catalog.version');
      final payload = Uint8List.fromList(
        utf8.encode('streamed catalog payload'),
      );
      final compressed = Uint8List.fromList(GZipEncoder().encode(payload));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler(
            'flutter/assets',
            (_) async => ByteData.sublistView(
              Uint8List.fromList(utf8.encode('streamed-version')),
            ),
          );
      globalContext.setProperty(
        'fetch'.toJS,
        ((JSAny input, [JSAny? options]) {
          final source = JSObject();
          source.setProperty(
            'start'.toJS,
            ((web.ReadableStreamDefaultController controller) {
              final size = (compressed.length / 4).ceil();
              for (var i = 0; i < 4; i++) {
                Timer(Duration(milliseconds: 80 * (i + 1)), () {
                  final end = ((i + 1) * size).clamp(0, compressed.length);
                  controller.enqueue(compressed.sublist(i * size, end).toJS);
                  if (i == 3) controller.close();
                });
              }
            }).toJS,
          );
          final headers = web.Headers()
            ..set('content-length', '${compressed.length}');
          return Future.value(
            web.Response(
              web.ReadableStream(source),
              web.ResponseInit(headers: headers),
            ),
          ).toJS;
        }).toJS,
      );
      final statuses = <String>[];
      try {
        expect(
          await loadCatalogAsset(
            downloadTimeout: const Duration(milliseconds: 200),
            onStatus: statuses.add,
          ),
          payload,
        );
        expect(statuses.any((status) => status.contains('%')), isTrue);
      } finally {
        globalContext.setProperty('fetch'.toJS, originalFetch);
        rootBundle.evict('catalog.version');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMessageHandler('flutter/assets', null);
        await web.window.caches.delete('lodestar.catalog.v1').toDart;
      }
    },
  );
}
