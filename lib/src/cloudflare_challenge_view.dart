import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'twitter_parser.dart';

/// 让用户在应用内通过分享站点的 Cloudflare 人机验证。
///
/// 页面用 WebView 打开，UA 与 [TwitterParser] 的请求保持一致——`cf_clearance`
/// 按 IP + UA 签发，两边 UA 不同的话验证过了也用不上。用户通过后把 cookie
/// 一次性带回给解析器复用。
class CloudflareChallengeView extends StatefulWidget {
  const CloudflareChallengeView({
    super.key,
    required this.siteUrl,
    required this.host,
  });

  /// 要打开的验证页，也用来读取该域名下的 cookie。
  final String siteUrl;

  /// cookie 归属的域名，回到解析器后按它匹配请求。
  final String host;

  @override
  State<CloudflareChallengeView> createState() =>
      _CloudflareChallengeViewState();
}

class _CloudflareChallengeViewState extends State<CloudflareChallengeView> {
  Timer? _timer;
  bool _passed = false;
  bool _initialReady = false;
  String? _initialClearance;
  double _progress = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_captureInitial());
    _timer = Timer.periodic(
      const Duration(milliseconds: 800),
      (_) => unawaited(_checkClearance()),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// 记住进页面之前已有的 `cf_clearance`：它可能早就过期了，不能当成刚通过的凭据。
  Future<void> _captureInitial() async {
    _initialClearance = await _clearance();
    _initialReady = true;
  }

  Future<String?> _clearance() async {
    final cookies = await CookieManager.instance().getCookies(
      url: WebUri(widget.siteUrl),
    );
    for (final cookie in cookies) {
      final value = '${cookie.value ?? ''}';
      if (cookie.name == 'cf_clearance' && value.isNotEmpty) return value;
    }
    return null;
  }

  Future<String> _cookieHeader() async {
    final cookies = await CookieManager.instance().getCookies(
      url: WebUri(widget.siteUrl),
    );
    return cookies
        .where((cookie) => '${cookie.value ?? ''}'.isNotEmpty)
        .map((cookie) => '${cookie.name}=${cookie.value}')
        .join('; ');
  }

  Future<void> _checkClearance() async {
    if (_passed || !_initialReady || !mounted) return;
    final clearance = await _clearance();
    if (clearance == null || clearance == _initialClearance) return;
    _passed = true;
    setState(() {});
    // 稍微停一下让用户看到"已通过"，再带着 cookie 回去继续解析
    await Future<void>.delayed(const Duration(milliseconds: 700));
    if (!mounted) return;
    final header = await _cookieHeader();
    if (!mounted) return;
    Navigator.of(context).pop(header);
  }

  Future<void> _finishManually() async {
    final header = await _cookieHeader();
    if (!mounted) return;
    if (header.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('还没拿到站点 cookie，请等验证页面加载完成')));
      return;
    }
    Navigator.of(context).pop(header);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('完成验证'),
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        actions: [
          TextButton(
            onPressed: _passed ? null : _finishManually,
            child: const Text('验证完成'),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          if (!_passed && _progress < 1)
            LinearProgressIndicator(value: _progress == 0 ? null : _progress),
          Container(
            width: double.infinity,
            color: colors.surfaceContainerHighest,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Icon(
                  _passed ? Icons.verified_user_rounded : Icons.shield_outlined,
                  size: 18,
                  color: _passed ? colors.primary : colors.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _passed ? '验证已通过，正在返回解析…' : '站点要求完成一次人机验证，通过后会自动回到解析。',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: InAppWebView(
              initialUrlRequest: URLRequest(url: WebUri(widget.siteUrl)),
              initialSettings: InAppWebViewSettings(
                userAgent: TwitterParser.defaultUserAgent,
                javaScriptEnabled: true,
                domStorageEnabled: true,
                databaseEnabled: true,
                cacheEnabled: true,
                useShouldOverrideUrlLoading: true,
                mediaPlaybackRequiresUserGesture: false,
              ),
              onProgressChanged: (controller, progress) {
                if (!mounted) return;
                setState(() => _progress = progress / 100);
              },
            ),
          ),
        ],
      ),
    );
  }
}
