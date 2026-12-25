import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'twitter_parse_settings.dart';

class TwitterVideoVariant {
  const TwitterVideoVariant({
    required this.url,
    required this.bitrate,
    required this.width,
    required this.height,
  });

  final String url;
  final int bitrate;
  final int width;
  final int height;

  String get qualityLabel {
    if (height >= 2160) return '4K';
    if (height >= 1440) return '2K';
    if (height > 0) return '${height}p';
    if (bitrate >= 8000000) return '4K';
    if (bitrate >= 4000000) return '2K';
    if (bitrate >= 2000000) return 'HD';
    return 'SD';
  }

  String get resolutionLabel =>
      width > 0 && height > 0 ? '$width × $height' : '';

  String get bitrateLabel =>
      bitrate > 0 ? '${(bitrate / 1000000).toStringAsFixed(2)} Mbps' : '';

  String get detailsLabel {
    final parts = [resolutionLabel, bitrateLabel]
      ..removeWhere((part) => part.isEmpty);
    return parts.join(' · ');
  }
}

class TwitterVideoMedia {
  const TwitterVideoMedia({
    required this.id,
    required this.thumbnailUrl,
    required this.durationSeconds,
    required this.variants,
  });

  final String id;
  final String thumbnailUrl;
  final double durationSeconds;
  final List<TwitterVideoVariant> variants;
}

class TwitterVideoInfo {
  const TwitterVideoInfo({
    required this.tweetId,
    required this.tweetUrl,
    required this.authorName,
    required this.authorUsername,
    required this.avatarUrl,
    required this.text,
    required this.media,
  });

  final String tweetId;
  final String tweetUrl;
  final String authorName;
  final String authorUsername;
  final String avatarUrl;
  final String text;
  final List<TwitterVideoMedia> media;
}

class TwitterParseException implements Exception {
  const TwitterParseException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 分享站点挂了 Cloudflare 人机验证。
///
/// [siteUrl] 是给用户打开的验证页，[host] 是拿到的 cookie 归属的域名。
/// 这两个站点在浏览器里能过验证，在应用里需要借助内嵌 WebView 过一次。
class CloudflareChallengeException extends TwitterParseException {
  const CloudflareChallengeException(
    super.message, {
    required this.siteUrl,
    required this.host,
  });

  final String siteUrl;
  final String host;
}

/// 此刻正在尝试的解析接口所处的阶段。
enum TwitterParsePhase { trying, succeeded, failed }

/// 解析接口的切换进度：界面据此显示"正在用哪个接口、换了哪个"。
class TwitterParseUpdate {
  const TwitterParseUpdate(this.source, this.phase, [this.detail = '']);

  /// 接口短名，见 [TwitterParseSource.id]。
  final String source;
  final TwitterParsePhase phase;

  /// 失败时的简短原因，例如"超时""无法连接""需要人机验证"。
  final String detail;
}

typedef TwitterParseListener = void Function(TwitterParseUpdate update);

class TwitterParser {
  TwitterParser({HttpClient? client, this.sourceOrder})
    : _client = client ?? HttpClient();

  final HttpClient _client;

  /// 读取用户设置的解析顺序；每次解析时现取，设置改动无需重建解析器。
  final List<TwitterParseSource> Function()? sourceOrder;

  /// 访问分享站点用的 UA。WebView 也必须用这串：`cf_clearance` 是按 UA 签发的，
  /// 换了 UA 验证就白过了。
  static const String defaultUserAgent =
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/126 Mobile Safari/537.36';

  /// 用户在 WebView 里过完验证后拿到的 cookie，按域名存着复用。
  final Map<String, String> _cookiesByHost = {};

  void applyChallengeCookies({
    required String host,
    required String cookieHeader,
  }) {
    if (cookieHeader.isEmpty) return;
    _cookiesByHost[host.toLowerCase()] = cookieHeader;
  }

  bool hasChallengeCookies(String host) =>
      (_cookiesByHost[host.toLowerCase()] ?? '').isNotEmpty;

  static bool looksLikeChallenge(String body) {
    final lower = body.toLowerCase();
    return lower.contains('<title>just a moment...</title>') ||
        lower.contains('cf-challenge') ||
        lower.contains('cf_chl') ||
        lower.contains('challenge-platform') ||
        lower.contains('turnstile');
  }

  static final RegExp _tweetPattern = RegExp(
    r'(?:https?://)?(?:www\.|mobile\.|m\.)?(?:x|twitter)\.com/(?:[^\s/]+/)*?status(?:es)?/(\d+)',
    caseSensitive: false,
  );

  static String? extractTweetId(String input) =>
      _tweetPattern.firstMatch(input)?.group(1);

  static String? extractTweetUrl(String input) {
    final match = _tweetPattern.firstMatch(input);
    if (match == null) return null;
    return 'https://x.com/i/status/${match.group(1)}';
  }

  Future<int?> probeContentLength(String url) async {
    final request = await _client
        .getUrl(Uri.parse(url))
        .timeout(const Duration(seconds: 10));
    request
      ..persistentConnection = false
      ..headers.set(HttpHeaders.rangeHeader, 'bytes=0-0')
      ..headers.set(HttpHeaders.acceptHeader, '*/*')
      ..headers.set(HttpHeaders.userAgentHeader, defaultUserAgent);
    final response = await request.close().timeout(const Duration(seconds: 15));
    final contentRange = response.headers.value(HttpHeaders.contentRangeHeader);
    final rangeLength = contentLengthFromRange(contentRange);
    final contentLength = response.contentLength;
    final statusCode = response.statusCode;
    final subscription = response.listen((_) {});
    await subscription.cancel();
    if (statusCode == HttpStatus.partialContent) return rangeLength;
    if (statusCode == HttpStatus.ok && contentLength > 0) return contentLength;
    return null;
  }

  static int? contentLengthFromRange(String? contentRange) {
    if (contentRange == null) return null;
    final total = RegExp(r'/(\d+)$').firstMatch(contentRange)?.group(1);
    final length = int.tryParse(total ?? '');
    return length != null && length > 0 ? length : null;
  }

  /// 按 [_sourceOrder] 给出的顺序依次尝试各解析接口，默认
  /// fxtwitter → savetwitter → snapvid。vxtwitter 长期被 Cloudflare 403，
  /// 不在链里。
  Future<TwitterVideoInfo> parse(
    String input, {
    TwitterParseListener? onProgress,
  }) async {
    final tweetId = extractTweetId(input);
    if (tweetId == null) {
      throw const TwitterParseException('请输入有效的 Twitter/X 推文链接');
    }
    final sourceUrl = extractTweetUrl(input)!;

    _ParseAttempt attemptFor(TwitterParseSource source) => _ParseAttempt(
      source.id,
      () => switch (source) {
        TwitterParseSource.fxTwitter => _parseViaFx(tweetId, sourceUrl),
        TwitterParseSource.saveTwitter => _parseViaAjax(
          source: source,
          tweetId: tweetId,
          sourceUrl: sourceUrl,
        ),
        TwitterParseSource.snapVid => _parseViaAjax(
          source: source,
          tweetId: tweetId,
          sourceUrl: sourceUrl,
        ),
      },
    );

    final order = _effectiveOrder();
    final attempts = <_ParseAttempt>[
      // 本次会话刚过验证（已有 cookie）的站点排前面：验证完重试时别再先等
      // 排在前面的接口超时。其余严格按用户设置的顺序。
      for (final source in order)
        if (hasChallengeCookies(source.host)) attemptFor(source),
      for (final source in order)
        if (!hasChallengeCookies(source.host)) attemptFor(source),
    ];

    Object? firstError;
    CloudflareChallengeException? challenge;
    for (final attempt in attempts) {
      onProgress?.call(
        TwitterParseUpdate(attempt.source, TwitterParsePhase.trying),
      );
      try {
        final info = await attempt.run();
        onProgress?.call(
          TwitterParseUpdate(attempt.source, TwitterParsePhase.succeeded),
        );
        return info;
      } on CloudflareChallengeException catch (error) {
        onProgress?.call(
          TwitterParseUpdate(
            attempt.source,
            TwitterParsePhase.failed,
            '需要人机验证',
          ),
        );
        challenge ??= error;
        firstError ??= error;
      } catch (error) {
        onProgress?.call(
          TwitterParseUpdate(
            attempt.source,
            TwitterParsePhase.failed,
            _describeError(error),
          ),
        );
        firstError ??= error;
      }
    }
    if (challenge != null) throw challenge;
    throw TwitterParseException(
      firstError is TwitterParseException
          ? firstError.message
          : '无法连接解析服务，请检查网络后重试',
    );
  }

  Future<TwitterVideoInfo> _parseViaFx(String tweetId, String sourceUrl) async {
    final json = await _getJson(
      Uri.parse('https://api.fxtwitter.com/status/$tweetId'),
    );
    return parseFxResponse(json, sourceUrl: sourceUrl);
  }

  List<TwitterParseSource> _effectiveOrder() =>
      normalizeTwitterParseOrder(sourceOrder?.call());

  Future<TwitterVideoInfo> _parseViaAjax({
    required TwitterParseSource source,
    required String tweetId,
    required String sourceUrl,
  }) async {
    final endpoint = source.searchEndpoint;
    final referer = source.siteUrl;
    if (endpoint == null || referer == null) {
      throw TwitterParseException('${source.title} 不支持网页解析');
    }
    final result = await _requestSnapCdnProvider(
      endpoint: endpoint,
      referer: referer,
      tweetUrl: sourceUrl,
    );
    return parseAjaxSearchResponse(
      result,
      tweetId: tweetId,
      sourceUrl: sourceUrl,
    );
  }

  static String _describeError(Object error) {
    if (error is TimeoutException) return '超时';
    if (error is SocketException) return '无法连接';
    if (error is HandshakeException) return 'TLS 握手失败';
    if (error is HttpException) return '连接中断';
    if (error is FormatException) return '返回数据异常';
    if (error is TwitterParseException) return error.message;
    return '请求失败';
  }

  /// 解析 ajaxSearch 返回的 HTML 片段，和 snapvid / savetwitter 页面展示的内容同源。
  static TwitterVideoInfo parseAjaxSearchResponse(
    Map<String, dynamic> root, {
    required String tweetId,
    required String sourceUrl,
  }) {
    final html = root['data'];
    if (root['status'] != 'ok' || html is! String || html.trim().isEmpty) {
      throw const TwitterParseException('解析站点没有返回该推文的内容');
    }
    final blocks = html.split(RegExp(r'<div[^>]+class="tw-video"'));
    final sections = blocks.length > 1 ? blocks.skip(1) : [html];

    final media = <TwitterVideoMedia>[];
    var text = '';
    for (final section in sections) {
      final variants = _variantsFromRelayLinks(section);
      if (variants.isEmpty) continue;
      if (text.isEmpty) {
        text = _htmlText(
          RegExp(r'<h3[^>]*>([\s\S]*?)</h3>').firstMatch(section)?.group(1),
        );
      }
      media.add(
        TwitterVideoMedia(
          id: '${media.length + 1}',
          thumbnailUrl:
              RegExp(r'<img[^>]+src="([^"]+)"').firstMatch(section)?.group(1) ??
              '',
          durationSeconds: _parseClockSeconds(
            RegExp(
              r'<p>\s*(\d{1,2}:\d{2}(?::\d{2})?)\s*</p>',
            ).firstMatch(section)?.group(1),
          ),
          variants: variants,
        ),
      );
    }
    if (media.isEmpty) {
      throw const TwitterParseException('该推文中没有可下载的视频');
    }
    return TwitterVideoInfo(
      tweetId: tweetId,
      tweetUrl: sourceUrl,
      authorName: 'X 用户',
      authorUsername: '',
      avatarUrl: '',
      text: text,
      media: media,
    );
  }

  static List<TwitterVideoVariant> _variantsFromRelayLinks(String html) {
    final result = <TwitterVideoVariant>[];
    final seen = <String>{};
    final links = RegExp(
      r'href="(https://dl\.snapcdn\.app/get\?token=[^"]+)"',
      caseSensitive: false,
    ).allMatches(html);
    for (final match in links) {
      final relayUrl = match.group(1)!.replaceAll('&amp;', '&');
      final token = Uri.tryParse(relayUrl)?.queryParameters['token'];
      final payload = _snapCdnPayload(token);
      final source = payload?['url'] as String?;
      // 图片和 m3u8 跳过，应用只下 mp4
      if (source == null || !source.contains('.mp4')) continue;
      if (!seen.add(source)) continue;
      final filename = '${payload?['filename'] ?? ''}';
      final resolution = RegExp(r'/(\d+)x(\d+)/').firstMatch(source);
      final heightFromName = RegExp(
        r'\((\d{3,4})p\)',
      ).firstMatch(filename)?.group(1);
      result.add(
        TwitterVideoVariant(
          url: source,
          bitrate: 0,
          width: int.tryParse(resolution?.group(1) ?? '') ?? 0,
          height:
              int.tryParse(resolution?.group(2) ?? heightFromName ?? '') ?? 0,
        ),
      );
    }
    result.sort((a, b) => b.height.compareTo(a.height));
    return result;
  }

  static String _htmlText(String? raw) {
    if (raw == null) return '';
    return raw
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&#39;', "'")
        .replaceAll('&quot;', '"')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static double _parseClockSeconds(String? text) {
    if (text == null) return 0;
    var total = 0;
    for (final part in text.split(':')) {
      total = total * 60 + (int.tryParse(part.trim()) ?? 0);
    }
    return total.toDouble();
  }

  Future<String> resolveSnapCdnDownloadUrl({
    required String tweetUrl,
    required String directUrl,
  }) async {
    Object? firstError;
    CloudflareChallengeException? challenge;
    for (final source in _effectiveOrder()) {
      final endpoint = source.searchEndpoint;
      final referer = source.siteUrl;
      // fxtwitter 只提供 JSON 解析结果，不提供 SnapCDN 中转。
      if (endpoint == null || referer == null) continue;
      try {
        final result = await _requestSnapCdnProvider(
          endpoint: endpoint,
          referer: referer,
          tweetUrl: tweetUrl,
        );
        return parseSnapCdnResponse(result, directUrl: directUrl);
      } on CloudflareChallengeException catch (error) {
        challenge ??= error;
        firstError ??= error;
      } catch (error) {
        firstError ??= error;
      }
    }
    if (challenge != null) throw challenge;
    throw TwitterParseException(
      firstError is TwitterParseException
          ? firstError.message
          : '暂时无法获取 SnapCDN 中转链接，请稍后重试',
    );
  }

  Future<Map<String, dynamic>> _requestSnapCdnProvider({
    required String endpoint,
    required String referer,
    required String tweetUrl,
  }) async {
    final endpointUri = Uri.parse(endpoint);
    final request = await _client
        .postUrl(endpointUri)
        .timeout(const Duration(seconds: 4));
    request.headers
      ..set(
        HttpHeaders.contentTypeHeader,
        'application/x-www-form-urlencoded; charset=UTF-8',
      )
      ..set(HttpHeaders.acceptHeader, 'application/json')
      ..set('X-Requested-With', 'XMLHttpRequest')
      ..set(HttpHeaders.refererHeader, referer)
      ..set(HttpHeaders.userAgentHeader, defaultUserAgent);
    final cookie = _cookiesByHost[endpointUri.host.toLowerCase()];
    if (cookie != null && cookie.isNotEmpty) {
      request.headers.set(HttpHeaders.cookieHeader, cookie);
    }
    request.write(
      'q=${Uri.encodeQueryComponent(tweetUrl)}&lang=zh-cn&cftoken=',
    );
    final response = await request.close().timeout(const Duration(seconds: 12));
    final body = await utf8.decoder
        .bind(response)
        .join()
        .timeout(const Duration(seconds: 12));
    if (response.statusCode != HttpStatus.ok) {
      if (response.headers.value('cf-mitigated') == 'challenge' ||
          looksLikeChallenge(body)) {
        throw CloudflareChallengeException(
          '解析站点要求完成人机验证',
          siteUrl: referer,
          host: endpointUri.host.toLowerCase(),
        );
      }
      throw TwitterParseException('中转服务响应异常 (${response.statusCode})，请稍后重试');
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const TwitterParseException('中转服务返回了无法识别的数据');
    }
    return decoded;
  }

  static String parseSnapCdnResponse(
    Map<String, dynamic> root, {
    required String directUrl,
  }) {
    final html = root['data'];
    if (root['status'] != 'ok' || html is! String) {
      throw const TwitterParseException('SaveTwitter 暂时无法生成中转链接');
    }
    final links = RegExp(
      r'href="(https://dl\.snapcdn\.app/get\?token=[^"]+)"',
      caseSensitive: false,
    ).allMatches(html);
    final directUri = Uri.tryParse(directUrl);
    for (final link in links) {
      final relayUrl = link.group(1)!.replaceAll('&amp;', '&');
      final token = Uri.tryParse(relayUrl)?.queryParameters['token'];
      final source = _snapCdnSourceUrl(token);
      if (source == null) continue;
      if (source == directUrl) return relayUrl;
      final sourceUri = Uri.tryParse(source);
      if (sourceUri != null &&
          directUri != null &&
          sourceUri.replace(query: '').toString() ==
              directUri.replace(query: '').toString()) {
        return relayUrl;
      }
    }
    throw const TwitterParseException('中转服务没有返回该画质的下载链接');
  }

  static String? _snapCdnSourceUrl(String? token) =>
      _snapCdnPayload(token)?['url'] as String?;

  /// SnapCDN 的 token 是 `header.base64payload.signature`，base64 里是原始直链和文件名。
  static Map<String, dynamic>? _snapCdnPayload(String? token) {
    if (token == null) return null;
    final parts = token.split('.');
    if (parts.length < 2) return null;
    try {
      final decoded = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
      );
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> _getJson(Uri uri) async {
    final request = await _client
        .getUrl(uri)
        // 连接/请求要快失败：主接口连不上时不能干等十几秒，备用接口已经在等着了
        .timeout(const Duration(seconds: 4));
    request.headers
      ..set(HttpHeaders.acceptHeader, 'application/json')
      ..set(HttpHeaders.userAgentHeader, defaultUserAgent);
    final cookie = _cookiesByHost[uri.host.toLowerCase()];
    if (cookie != null && cookie.isNotEmpty) {
      request.headers.set(HttpHeaders.cookieHeader, cookie);
    }
    final response = await request.close().timeout(const Duration(seconds: 8));
    final body = await utf8.decoder
        .bind(response)
        .join()
        .timeout(const Duration(seconds: 8));
    if (response.statusCode != HttpStatus.ok) {
      // fxtwitter 同样挂在 Cloudflare 后面，被限流或判定为自动化时返回的就是
      // 403 + 挑战页；之前这里只报"响应异常"，界面拿不到验证入口。
      if (response.headers.value('cf-mitigated') == 'challenge' ||
          looksLikeChallenge(body)) {
        throw CloudflareChallengeException(
          '解析接口要求完成人机验证',
          siteUrl: uri.toString(),
          host: uri.host.toLowerCase(),
        );
      }
      throw TwitterParseException(
        response.statusCode == HttpStatus.notFound
            ? '没有找到该推文，可能已删除或不是公开推文'
            : '解析服务响应异常 (${response.statusCode})',
      );
    }
    // 少数挑战页以 200 返回 HTML，先认出来，别让 jsonDecode 报成"数据异常"
    if (looksLikeChallenge(body)) {
      throw CloudflareChallengeException(
        '解析接口要求完成人机验证',
        siteUrl: uri.toString(),
        host: uri.host.toLowerCase(),
      );
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const TwitterParseException('解析服务返回了无法识别的数据');
    }
    return decoded;
  }

  static TwitterVideoInfo parseFxResponse(
    Map<String, dynamic> root, {
    required String sourceUrl,
  }) {
    final tweet = _asMap(root['tweet']);
    if (tweet == null) throw const TwitterParseException('没有找到该推文');
    final mediaRoot = _asMap(tweet['media']);
    final mediaItems = _asList(mediaRoot?['all']);
    final parsedMedia = <TwitterVideoMedia>[];

    for (final raw in mediaItems) {
      final media = _asMap(raw);
      if (media == null) continue;
      final type = '${media['type']}'.toLowerCase();
      if (type != 'video' && type != 'gif' && type != 'animated_gif') continue;
      final variants = _parseFxVariants(media);
      if (variants.isEmpty) continue;
      parsedMedia.add(
        TwitterVideoMedia(
          id: '${media['id'] ?? parsedMedia.length + 1}',
          thumbnailUrl: '${media['thumbnail_url'] ?? ''}',
          durationSeconds: _asDouble(media['duration']),
          variants: variants,
        ),
      );
    }

    if (parsedMedia.isEmpty) {
      throw const TwitterParseException('该推文中没有可下载的视频');
    }
    final author = _asMap(tweet['author']);
    return TwitterVideoInfo(
      tweetId: '${tweet['id'] ?? extractTweetId(sourceUrl) ?? ''}',
      tweetUrl: '${tweet['url'] ?? sourceUrl}',
      authorName: '${author?['name'] ?? 'X 用户'}',
      authorUsername: '${author?['screen_name'] ?? ''}',
      avatarUrl: '${author?['avatar_url'] ?? ''}',
      text: '${tweet['text'] ?? ''}',
      media: parsedMedia,
    );
  }

  static List<TwitterVideoVariant> _parseFxVariants(
    Map<String, dynamic> media,
  ) {
    final result = <TwitterVideoVariant>[];
    final seen = <String>{};
    final formats = _asList(media['formats']).isNotEmpty
        ? _asList(media['formats'])
        : _asList(media['variants']);
    for (final raw in formats) {
      final format = _asMap(raw);
      if (format == null) continue;
      final url = '${format['url'] ?? ''}';
      final container =
          '${format['container'] ?? format['content_type'] ?? ''}';
      if (url.isEmpty ||
          (!url.contains('.mp4') && !container.contains('mp4'))) {
        continue;
      }
      if (!seen.add(url)) continue;
      final resolution = RegExp(r'/(\d+)x(\d+)/').firstMatch(url);
      result.add(
        TwitterVideoVariant(
          url: url,
          bitrate: _asInt(format['bitrate']),
          width: int.tryParse(resolution?.group(1) ?? '') ?? 0,
          height: int.tryParse(resolution?.group(2) ?? '') ?? 0,
        ),
      );
    }
    if (result.isEmpty) {
      final url = '${media['url'] ?? ''}';
      if (url.contains('.mp4')) {
        final size = _asMap(media['size']);
        result.add(
          TwitterVideoVariant(
            url: url,
            bitrate: 0,
            width: _asInt(size?['width'] ?? media['width']),
            height: _asInt(size?['height'] ?? media['height']),
          ),
        );
      }
    }
    result.sort((a, b) {
      final height = b.height.compareTo(a.height);
      return height != 0 ? height : b.bitrate.compareTo(a.bitrate);
    });
    return result;
  }

  static TwitterVideoInfo parseVxResponse(
    Map<String, dynamic> root, {
    required String sourceUrl,
  }) {
    final mediaItems = _asList(root['media_extended']);
    final parsedMedia = <TwitterVideoMedia>[];
    for (final raw in mediaItems) {
      final media = _asMap(raw);
      if (media == null) continue;
      final type = '${media['type']}'.toLowerCase();
      final url = '${media['url'] ?? ''}';
      if ((type != 'video' && type != 'gif') || !url.contains('.mp4')) continue;
      final size = _asMap(media['size']);
      parsedMedia.add(
        TwitterVideoMedia(
          id: '${media['id_str'] ?? parsedMedia.length + 1}',
          thumbnailUrl: '${media['thumbnail_url'] ?? ''}',
          durationSeconds: _asDouble(media['duration_millis']) / 1000,
          variants: [
            TwitterVideoVariant(
              url: url,
              bitrate: 0,
              width: _asInt(size?['width']),
              height: _asInt(size?['height']),
            ),
          ],
        ),
      );
    }
    if (parsedMedia.isEmpty) {
      throw const TwitterParseException('该推文中没有可下载的视频');
    }
    return TwitterVideoInfo(
      tweetId: '${root['tweetID'] ?? extractTweetId(sourceUrl) ?? ''}',
      tweetUrl: '${root['tweetURL'] ?? sourceUrl}',
      authorName: '${root['user_name'] ?? 'X 用户'}',
      authorUsername: '${root['user_screen_name'] ?? ''}',
      avatarUrl: '${root['user_profile_image_url'] ?? ''}',
      text: '${root['text'] ?? ''}',
      media: parsedMedia,
    );
  }

  void close() => _client.close(force: true);

  static Map<String, dynamic>? _asMap(Object? value) =>
      value is Map<String, dynamic> ? value : null;

  static List<dynamic> _asList(Object? value) =>
      value is List ? value : const [];

  static int _asInt(Object? value) => switch (value) {
    int number => number,
    num number => number.toInt(),
    String text => int.tryParse(text) ?? 0,
    _ => 0,
  };

  static double _asDouble(Object? value) => switch (value) {
    num number => number.toDouble(),
    String text => double.tryParse(text) ?? 0,
    _ => 0,
  };
}

class _ParseAttempt {
  const _ParseAttempt(this.source, this.run);

  final String source;
  final Future<TwitterVideoInfo> Function() run;
}
