import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:axplayer/src/twitter_parser.dart';
import 'package:axplayer/src/twitter_parse_settings.dart';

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

  test('asks for verification when the JSON API is challenged', () async {
    final client = _FakeHttpClient((method, uri, headers) {
      if (method == 'GET') {
        return _FakeResponse(
          403,
          '<html><head><title>Just a moment...</title></head>'
          '<body><div id="challenge-platform"></div></body></html>',
          _FakeHeaders({'cf-mitigated': 'challenge'}),
        );
      }
      return _FakeResponse(403, 'forbidden', _FakeHeaders());
    });
    final parser = TwitterParser(client: client);

    await expectLater(
      parser.parse('https://x.com/example/status/1790637656616943991'),
      throwsA(
        isA<CloudflareChallengeException>()
            .having((error) => error.host, 'host', 'api.fxtwitter.com')
            .having(
              (error) => error.siteUrl,
              'siteUrl',
              contains('api.fxtwitter.com/status/1790637656616943991'),
            ),
      ),
    );
    parser.close();
  });

  test('sends stored challenge cookies to the JSON API', () async {
    final client = _FakeHttpClient((method, uri, headers) {
      final cookie = headers.value(HttpHeaders.cookieHeader) ?? '';
      if (method == 'GET' && cookie.contains('cf_clearance=ok')) {
        return _FakeResponse(200, jsonEncode(_fxPayload()), _FakeHeaders());
      }
      return _FakeResponse(
        403,
        '<title>Just a moment...</title>',
        _FakeHeaders({'cf-mitigated': 'challenge'}),
      );
    });
    final parser = TwitterParser(client: client);
    parser.applyChallengeCookies(
      host: 'api.fxtwitter.com',
      cookieHeader: 'cf_clearance=ok',
    );

    final info = await parser.parse(
      'https://x.com/example/status/1790637656616943991',
    );

    expect(info.media.single.variants, hasLength(1));
    expect(client.urls.first.host, 'api.fxtwitter.com');
    expect(client.cookieHeaders.first, contains('cf_clearance=ok'));
    parser.close();
  });

  test('follows the configured parse order', () async {
    final client = _FakeHttpClient((method, uri, headers) {
      if (method == 'POST' && uri.host == 'savetwitter.net') {
        return _FakeResponse(
          200,
          jsonEncode({'status': 'ok', 'data': _ajaxHtml()}),
          _FakeHeaders(),
        );
      }
      return _FakeResponse(403, 'forbidden', _FakeHeaders());
    });
    final parser = TwitterParser(
      client: client,
      sourceOrder: () => const [
        TwitterParseSource.saveTwitter,
        TwitterParseSource.snapVid,
        TwitterParseSource.fxTwitter,
      ],
    );

    final info = await parser.parse(
      'https://x.com/example/status/1790637656616943991',
    );

    expect(info.media, hasLength(1));
    expect(client.urls.map((uri) => uri.host), ['savetwitter.net']);
    parser.close();
  });

  test('puts a verified source first within the configured order', () async {
    final client = _FakeHttpClient((method, uri, headers) {
      final cookie = headers.value(HttpHeaders.cookieHeader) ?? '';
      if (method == 'GET' && cookie.contains('cf_clearance=ok')) {
        return _FakeResponse(200, jsonEncode(_fxPayload()), _FakeHeaders());
      }
      return _FakeResponse(403, 'forbidden', _FakeHeaders());
    });
    final parser = TwitterParser(
      client: client,
      sourceOrder: () => const [
        TwitterParseSource.saveTwitter,
        TwitterParseSource.fxTwitter,
        TwitterParseSource.snapVid,
      ],
    );
    parser.applyChallengeCookies(
      host: 'api.fxtwitter.com',
      cookieHeader: 'cf_clearance=ok',
    );

    final info = await parser.parse(
      'https://x.com/example/status/1790637656616943991',
    );

    expect(info.media.single.variants, hasLength(1));
    expect(client.urls.first.host, 'api.fxtwitter.com');
    parser.close();
  });
}

String _ajaxHtml() {
  String token(String directUrl, String filename) {
    final payload = base64Url
        .encode(
          utf8.encode(jsonEncode({'url': directUrl, 'filename': filename})),
        )
        .replaceAll('=', '');
    return 'header.$payload.signature';
  }

  final link =
      'https://dl.snapcdn.app/get?token=${token('https://video.twimg.com/vid/avc1/728x720/high.mp4?tag=14', 'SaveTwitter.Net_high_(720p).mp4')}';
  return '<div class="tw-video"><div class="tw-right">'
      '<p><a href="$link">下载 MP4 (720p)</a></p>'
      '</div><h3>Hello</h3><p>0:15</p></div>';
}

Map<String, dynamic> _fxPayload() => {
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
          ],
        },
      ],
    },
  },
};

class _FakeHeaders implements HttpHeaders {
  _FakeHeaders([Map<String, String>? initial]) {
    if (initial != null) values.addAll(initial);
  }

  final Map<String, String> values = {};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = '$value';
  }

  @override
  String? value(String name) => values[name.toLowerCase()];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeResponse extends Stream<List<int>> implements HttpClientResponse {
  _FakeResponse(this.statusCode, this.body, this.headers);

  @override
  final int statusCode;

  final String body;

  @override
  final _FakeHeaders headers;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(utf8.encode(body)).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRequest implements HttpClientRequest {
  _FakeRequest(this.headers, this._respond);

  @override
  final _FakeHeaders headers;

  final _FakeResponse Function() _respond;

  @override
  Future<HttpClientResponse> close() async => _respond();

  @override
  void write(Object? object) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClient implements HttpClient {
  _FakeHttpClient(this.handler);

  final _FakeResponse Function(String method, Uri uri, _FakeHeaders headers)
  handler;

  final List<Uri> urls = [];
  final List<String> cookieHeaders = [];

  Future<HttpClientRequest> _request(String method, Uri url) async {
    urls.add(url);
    final headers = _FakeHeaders();
    return _FakeRequest(headers, () {
      cookieHeaders.add(headers.value(HttpHeaders.cookieHeader) ?? '');
      return handler(method, url, headers);
    });
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => _request('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => _request('POST', url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
