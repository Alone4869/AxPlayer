import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:axplayer/src/twitter_parser.dart';

void main() {
  test('extracts and normalizes an X status URL from shared text', () {
    const input =
        '看看这个 https://twitter.com/example/status/1790637656616943991?s=20';

    expect(TwitterParser.extractTweetId(input), '1790637656616943991');
    expect(
      TwitterParser.extractTweetUrl(input),
      'https://x.com/i/status/1790637656616943991',
    );
  });

  test('parses and sorts all MP4 quality variants from FxTwitter', () {
    final info = TwitterParser.parseFxResponse({
      'tweet': {
        'id': '1790637656616943991',
        'url': 'https://x.com/example/status/1790637656616943991',
        'text': 'Video tweet',
        'author': {
          'name': 'Example',
          'screen_name': 'example',
          'avatar_url': 'https://example.com/avatar.jpg',
        },
        'media': {
          'all': [
            {
              'id': 'video-1',
              'type': 'video',
              'thumbnail_url': 'https://example.com/thumb.jpg',
              'duration': 12.5,
              'formats': [
                {
                  'url': 'https://video.twimg.com/vid/272x270/low.mp4',
                  'bitrate': 288000,
                  'container': 'mp4',
                },
                {
                  'url': 'https://video.twimg.com/vid/728x720/high.mp4',
                  'bitrate': 2176000,
                  'container': 'mp4',
                },
                {
                  'url': 'https://video.twimg.com/video/master.m3u8',
                  'container': 'm3u8',
                },
              ],
            },
          ],
        },
      },
    }, sourceUrl: 'https://x.com/i/status/1790637656616943991');

    expect(info.authorUsername, 'example');
    expect(info.media, hasLength(1));
    expect(info.media.single.variants, hasLength(2));
    expect(info.media.single.variants.first.qualityLabel, '720p');
    expect(info.media.single.variants.first.resolutionLabel, '728 × 720');
    expect(info.media.single.variants.first.bitrateLabel, '2.18 Mbps');
    expect(info.media.single.variants.last.qualityLabel, '270p');
    expect(info.media.single.variants.first.bitrate, 2176000);
  });

  test('matches a SnapCDN relay token to its original quality URL', () {
    const directUrl =
        'https://video.twimg.com/video/vid/avc1/1920x1080/video.mp4?tag=12';
    final payload = base64Url
        .encode(
          utf8.encode(
            jsonEncode({'url': directUrl, 'filename': 'video-1080p.mp4'}),
          ),
        )
        .replaceAll('=', '');
    final relayUrl =
        'https://dl.snapcdn.app/get?token=header.$payload.signature';

    expect(
      TwitterParser.parseSnapCdnResponse({
        'status': 'ok',
        'data': '<a href="$relayUrl">下载 MP4 (1080p)</a>',
      }, directUrl: directUrl),
      relayUrl,
    );
  });

  test('accepts the i/web and statuses link shapes', () {
    expect(
      TwitterParser.extractTweetId(
        'https://x.com/i/web/status/1790637656616943991?s=46',
      ),
      '1790637656616943991',
    );
    expect(
      TwitterParser.extractTweetId(
        'https://twitter.com/statuses/1790637656616943991',
      ),
      '1790637656616943991',
    );
    expect(
      TwitterParser.extractTweetId('https://x.com/user/status/123/video/1'),
      '123',
    );
  });

  test('parses the ajaxSearch HTML when the JSON APIs are unreachable', () {
    String token(String directUrl, String filename) {
      final payload = base64Url
          .encode(
            utf8.encode(jsonEncode({'url': directUrl, 'filename': filename})),
          )
          .replaceAll('=', '');
      return 'header.$payload.signature';
    }

    final html =
        '<div class="tw-video"><div class="tw-left"><div class="thumbnail">'
        '<img src="https://pbs.twimg.com/thumb.jpg"></div></div>'
        '<div class="tw-right"><div class="dl-action">'
        '<p><a href="https://dl.snapcdn.app/get?token=${token('https://video.twimg.com/vid/avc1/728x720/high.mp4?tag=14', 'SaveTwitter.Net_high_(720p).mp4')}" class="tw-button-dl">下载 MP4 (720p)</a></p>'
        '<p><a href="https://dl.snapcdn.app/get?token=${token('https://video.twimg.com/vid/avc1/272x270/low.mp4?tag=14', 'SaveTwitter.Net_low_(270p).mp4')}" class="tw-button-dl">下载 MP4 (270p)</a></p>'
        '<p><a href="https://dl.snapcdn.app/get?token=${token('https://pbs.twimg.com/thumb.jpg', 'SaveTwitter.Net_thumb.jpg')}" class="tw-button-dl">下载图片</a></p>'
        '</div></div><div class="tw-middle"><div class="content">'
        '<h3>Hello &amp; welcome</h3><p>0:15</p></div></div></div>';

    final info = TwitterParser.parseAjaxSearchResponse(
      {'status': 'ok', 'data': html},
      tweetId: '1790637656616943991',
      sourceUrl: 'https://x.com/i/status/1790637656616943991',
    );

    expect(info.text, 'Hello & welcome');
    expect(info.media, hasLength(1));
    final media = info.media.single;
    expect(media.thumbnailUrl, 'https://pbs.twimg.com/thumb.jpg');
    expect(media.durationSeconds, 15);
    expect(media.variants, hasLength(2));
    expect(media.variants.first.height, 720);
    expect(media.variants.first.qualityLabel, '720p');
    expect(media.variants.last.height, 270);
  });

  test('detects a Cloudflare challenge page', () {
    expect(
      TwitterParser.looksLikeChallenge(
        '<!DOCTYPE html><html><head><title>Just a moment...</title></head>'
        '<body><div id="challenge-platform"></div></body></html>',
      ),
      isTrue,
    );
    expect(
      TwitterParser.looksLikeChallenge('{"status":"ok","data":"<div>"}'),
      isFalse,
    );
  });

  test('keeps challenge cookies per host', () {
    final parser = TwitterParser();
    parser.applyChallengeCookies(
      host: 'SaveTwitter.net',
      cookieHeader: 'cf_clearance=abc',
    );
    expect(parser.hasChallengeCookies('savetwitter.net'), isTrue);
    expect(parser.hasChallengeCookies('snapvid.net'), isFalse);
    parser.close();
  });

  test('reads the real file length from a partial response', () {
    expect(TwitterParser.contentLengthFromRange('bytes 0-0/1404023'), 1404023);
    expect(TwitterParser.contentLengthFromRange('bytes */*'), isNull);
    expect(TwitterParser.contentLengthFromRange(null), isNull);
  });
}
