import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:axplayer/src/twitter_home_view.dart';
import 'package:axplayer/src/twitter_parser.dart';
import 'package:axplayer/src/twitter_parse_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ChallengeParser extends TwitterParser {
  @override
  Future<TwitterVideoInfo> parse(
    String input, {
    TwitterParseListener? onProgress,
  }) async {
    onProgress?.call(
      const TwitterParseUpdate('fxtwitter', TwitterParsePhase.trying),
    );
    onProgress?.call(
      const TwitterParseUpdate('fxtwitter', TwitterParsePhase.failed, '超时'),
    );
    onProgress?.call(
      const TwitterParseUpdate('savetwitter', TwitterParsePhase.trying),
    );
    onProgress?.call(
      const TwitterParseUpdate(
        'savetwitter',
        TwitterParsePhase.failed,
        '需要人机验证',
      ),
    );
    throw const CloudflareChallengeException(
      '解析站点要求完成人机验证',
      siteUrl: 'https://savetwitter.net/zh-cn3',
      host: 'savetwitter.net',
    );
  }
}

void main() {
  testWidgets('Twitter home shows URL input and usage guide', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: TwitterHomeView()));

    expect(find.text('𝕏'), findsOneWidget);
    expect(find.text('X 视频下载'), findsNothing);
    expect(find.text('粘贴推文链接，选择需要的画质'), findsNothing);
    expect(find.text('Twitter/X 推文 URL'), findsOneWidget);
    expect(find.text('解析视频'), findsOneWidget);
    expect(find.text('使用方法'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('offers in-app verification when the parse hits a challenge', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(home: TwitterHomeView(parser: _ChallengeParser())),
    );

    await tester.enterText(
      find.byType(TextField),
      'https://x.com/example/status/1790637656616943991',
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('解析站点要求完成人机验证'), findsOneWidget);
    expect(find.text('去完成验证'), findsOneWidget);
    expect(
      find.textContaining('fxtwitter 超时、savetwitter 需要人机验证'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('idle hint follows the configured parse order', (tester) async {
    SharedPreferences.setMockInitialValues({
      'twitter.parseOrder': ['snapvid', 'fxtwitter', 'savetwitter'],
    });
    await TwitterParseSettingsStore.instance.load();

    await tester.pumpWidget(const MaterialApp(home: TwitterHomeView()));
    await tester.pumpAndSettle();

    expect(find.text('解析接口：snapvid → fxtwitter → savetwitter'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
