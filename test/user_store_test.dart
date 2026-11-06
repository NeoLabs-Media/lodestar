import 'package:flutter_test/flutter_test.dart';
import 'package:lodestar/data/user_store.dart';
import 'package:lodestar/engine/recommender.dart';

void main() {
  test(
    'bulk relinking preserves swaps, ratings, notes, and unrelated entries',
    () {
      final users = UserStore.open(':memory:');
      addTearDown(users.close);
      users.putAll([
        UserEntry(
          id: 1,
          key: 'anilist:100',
          status: EntryStatus.watched,
          rating: 9,
          note: 'First',
        ),
        UserEntry(
          id: 2,
          key: 'anilist:200',
          status: EntryStatus.watched,
          rating: 6,
          note: 'Second',
        ),
        UserEntry(id: 3, key: 'anilist:300', status: EntryStatus.planned),
      ]);
      users.relinkAll({1: 2, 2: 1});
      final entries = {for (final e in users.all()) e.id: e};
      expect(entries[2]!.key, 'anilist:100');
      expect(entries[2]!.rating, 9);
      expect(entries[2]!.note, 'First');
      expect(entries[1]!.key, 'anilist:200');
      expect(entries[1]!.rating, 6);
      expect(entries[1]!.note, 'Second');
      expect(entries[3]!.status, EntryStatus.planned);
    },
  );
}
