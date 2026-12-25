import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:axplayer/src/twitter_parse_order_page.dart';
import 'package:axplayer/src/twitter_parse_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('normalizes the stored order and fills in missing sources', () async {
    SharedPreferences.setMockInitialValues({
      'twitter.parseOrder': ['snapvid', 'unknown', 'savetwitter'],
    });
    final store = TwitterParseSettingsStore.instance;

    final loaded = await store.load();

    expect(loaded, [
      TwitterParseSource.snapVid,
      TwitterParseSource.saveTwitter,
      TwitterParseSource.fxTwitter,
    ]);
    expect(store.order.value, loaded);
  });

  test('persists the chosen order and resets to default', () async {
    SharedPreferences.setMockInitialValues({});
    final store = TwitterParseSettingsStore.instance;
    await store.load();

    await store.save([
      TwitterParseSource.saveTwitter,
      TwitterParseSource.fxTwitter,
    ]);

    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getStringList('twitter.parseOrder'), [
      'savetwitter',
      'fxtwitter',
      'snapvid',
    ]);
    expect(store.order.value, [
      TwitterParseSource.saveTwitter,
      TwitterParseSource.fxTwitter,
      TwitterParseSource.snapVid,
    ]);

    await store.reset();
    expect(store.order.value, defaultTwitterParseOrder);
    expect(preferences.getStringList('twitter.parseOrder'), [
      'fxtwitter',
      'savetwitter',
      'snapvid',
    ]);
  });

  testWidgets('lists sources and reorders them by dragging the handle', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final store = TwitterParseSettingsStore.instance;
    await store.load();

    await tester.pumpWidget(const MaterialApp(home: TwitterParseOrderPage()));
    await tester.pumpAndSettle();

    final first = find.byKey(const ValueKey('parse-order-fxtwitter'));
    final second = find.byKey(const ValueKey('parse-order-savetwitter'));
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    expect(find.byKey(const ValueKey('parse-order-snapvid')), findsOneWidget);

    final distance = tester.getCenter(second).dy - tester.getCenter(first).dy;
    await tester.timedDrag(
      find.byIcon(Icons.drag_handle_rounded).first,
      Offset(0, distance + 16),
      const Duration(milliseconds: 600),
    );
    await tester.pumpAndSettle();

    expect(store.order.value, [
      TwitterParseSource.saveTwitter,
      TwitterParseSource.fxTwitter,
      TwitterParseSource.snapVid,
    ]);
    expect(tester.takeException(), isNull);
  });
}
