@TestOn('browser')
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lodestar/engine/catalog_data.dart';
import 'package:lodestar/ui/widgets.dart';

void main() {
  testWidgets('broken primary image falls back to the next catalog URL', (
    tester,
  ) async {
    const valid =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aX1sAAAAASUVORK5CYII=';
    const broken = 'data:image/png;base64,aW52YWxpZA==';
    Cover.offline = false;
    final title = Show(
      idx: 0,
      id: 1,
      key: 'test:1',
      title: 'Image test',
      coverUrl: broken,
      pic: valid,
    );
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: Cover.show(title))),
    );
    for (
      var i = 0;
      i < 100 && find.byKey(const ValueKey(valid)).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(find.byKey(const ValueKey(valid)), findsOneWidget);
    final image = tester.widget<Image>(find.byKey(const ValueKey(valid)));
    expect(
      (image.image as NetworkImage).webHtmlElementStrategy,
      WebHtmlElementStrategy.prefer,
    );
    expect(tester.takeException(), isNull);
  });
}
