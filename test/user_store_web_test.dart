@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter_test/flutter_test.dart';
import 'package:lodestar/data/user_store_web.dart';
import 'package:lodestar/engine/recommender.dart';
import 'package:web/web.dart' as web;

void main() {
  test(
    'large-library migration writes once and settings do not rewrite ratings',
    () {
      final prototype = globalContext
          .getProperty<JSObject>('Storage'.toJS)
          .getProperty<JSObject>('prototype'.toJS);
      final original = prototype.getProperty<JSFunction>('setItem'.toJS);
      final originalEntries = web.window.localStorage.getItem(
        'atlas.entries.v1',
      );
      final originalSettings = web.window.localStorage.getItem(
        'atlas.settings.v1',
      );
      final writes = <String>[];
      prototype.setProperty(
        'setItem'.toJS,
        ((JSString key, JSString value) {
          writes.add(key.toDart);
          original.callAsFunction(web.window.localStorage, key, value);
        }).toJS,
      );
      try {
        final users = WebUserStore();
        users.clear();
        users.putAll([
          for (var i = 0; i < 1000; i++)
            UserEntry(
              id: i,
              key: 'anilist:$i',
              status: EntryStatus.watched,
              rating: (i % 10 + 1).toDouble(),
            ),
        ]);
        writes.clear();
        users.relinkAll({for (var i = 0; i < 1000; i++) i: 1000 + i});
        expect(writes, ['atlas.entries.v1']);
        final restored = WebUserStore().all();
        expect(restored.length, 1000);
        for (final entry in restored) {
          expect(entry.id, greaterThanOrEqualTo(1000));
          expect(entry.key, 'anilist:${entry.id - 1000}');
          expect(entry.rating, (entry.id % 10 + 1).toDouble());
        }
        writes.clear();
        users.setSetting('filters', '{}');
        expect(writes, ['atlas.settings.v1']);
      } finally {
        prototype.setProperty('setItem'.toJS, original);
        for (final entry in {
          'atlas.entries.v1': originalEntries,
          'atlas.settings.v1': originalSettings,
        }.entries) {
          if (entry.value == null) {
            web.window.localStorage.removeItem(entry.key);
          } else {
            web.window.localStorage.setItem(entry.key, entry.value!);
          }
        }
      }
    },
  );
}
