import 'dart:async';

import 'package:flutter/material.dart';

import 'cloudflare_challenge_view.dart';
import 'download_bridge.dart';
import 'glass_surface.dart';
import 'twitter_download_settings.dart';
import 'twitter_parser.dart';
import 'twitter_parse_settings.dart';

class TwitterHomeView extends StatefulWidget {
  const TwitterHomeView({super.key, this.parser});

  /// 测试时可替换成假的解析器。
  final TwitterParser? parser;

  @override
  State<TwitterHomeView> createState() => _TwitterHomeViewState();
}

class _TwitterHomeViewState extends State<TwitterHomeView> {
  final _urlController = TextEditingController();
  final _urlFocus = FocusNode();
  late final _parser =
      widget.parser ??
      TwitterParser(
        sourceOrder: () => TwitterParseSettingsStore.instance.order.value,
      );
  Timer? _autoParseTimer;
  TwitterVideoInfo? _videoInfo;
  String? _error;
  CloudflareChallengeException? _challenge;
  String? _lastParsedUrl;
  bool _loading = false;
  int _requestGeneration = 0;

  /// 解析接口状态：当前在试哪个、最终采用了哪个、上一批失败原因。
  String? _tryingSource;
  String? _usedSource;
  final List<String> _sourceFailures = [];
  TwitterDownloadRoute _downloadRoute =
      TwitterDownloadSettingsStore.instance.route.value;

  @override
  void initState() {
    super.initState();
    TwitterDownloadSettingsStore.instance.route.addListener(
      _onDownloadRouteChanged,
    );
    TwitterParseSettingsStore.instance.order.addListener(_onParseOrderChanged);
    unawaited(TwitterDownloadSettingsStore.instance.load());
    unawaited(TwitterParseSettingsStore.instance.load());
  }

  void _onDownloadRouteChanged() {
    if (!mounted) return;
    setState(() {
      _downloadRoute = TwitterDownloadSettingsStore.instance.route.value;
    });
  }

  void _onParseOrderChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void dispose() {
    _autoParseTimer?.cancel();
    TwitterDownloadSettingsStore.instance.route.removeListener(
      _onDownloadRouteChanged,
    );
    TwitterParseSettingsStore.instance.order.removeListener(
      _onParseOrderChanged,
    );
    _parser.close();
    _urlController.dispose();
    _urlFocus.dispose();
    super.dispose();
  }

  void _onUrlChanged(String value) {
    _autoParseTimer?.cancel();
    if (value.trim().isEmpty) {
      setState(() {
        _videoInfo = null;
        _error = null;
        _lastParsedUrl = null;
        _resetSourceStatus();
      });
      return;
    }
    if (TwitterParser.extractTweetId(value) == null) return;
    _autoParseTimer = Timer(
      const Duration(milliseconds: 500),
      () => _parse(value),
    );
  }

  void _clearInput() {
    _autoParseTimer?.cancel();
    _requestGeneration++;
    _urlController.clear();
    _urlFocus.requestFocus();
    setState(() {
      _videoInfo = null;
      _error = null;
      _challenge = null;
      _lastParsedUrl = null;
      _loading = false;
      _resetSourceStatus();
    });
  }

  void _resetSourceStatus() {
    _tryingSource = null;
    _usedSource = null;
    _sourceFailures.clear();
  }

  void _onParseProgress(TwitterParseUpdate update) {
    if (!mounted) return;
    setState(() {
      switch (update.phase) {
        case TwitterParsePhase.trying:
          _tryingSource = update.source;
        case TwitterParsePhase.succeeded:
          _usedSource = update.source;
          _tryingSource = null;
        case TwitterParsePhase.failed:
          _sourceFailures.add(
            update.detail.isEmpty
                ? update.source
                : '${update.source} ${update.detail}',
          );
      }
    });
  }

  /// 解析按钮下方那行"当前解析接口"。
  String? get _sourceStatus {
    if (_loading) {
      final current = _tryingSource;
      if (current == null) return '正在选择解析接口…';
      if (_sourceFailures.isEmpty) return '正在通过 $current 解析…';
      return '已切换到 $current 解析…（${_sourceFailures.join('、')}）';
    }
    if (_usedSource != null) {
      if (_sourceFailures.isEmpty) return '解析接口：$_usedSource';
      return '解析接口：$_usedSource（${_sourceFailures.join('、')}，已切换）';
    }
    if (_sourceFailures.isNotEmpty) {
      return '解析接口均不可用：${_sourceFailures.join('、')}';
    }
    return null;
  }

  Future<void> _parse([String? rawUrl, bool force = false]) async {
    final input = (rawUrl ?? _urlController.text).trim();
    final normalized = TwitterParser.extractTweetUrl(input);
    if (normalized == null) {
      setState(() {
        _error = '请输入有效的 Twitter/X 推文链接';
        _challenge = null;
        _videoInfo = null;
      });
      return;
    }
    if (!force && (_loading || normalized == _lastParsedUrl)) return;
    final generation = ++_requestGeneration;
    _lastParsedUrl = normalized;
    _urlFocus.unfocus();
    setState(() {
      _loading = true;
      _error = null;
      _challenge = null;
      _videoInfo = null;
      _resetSourceStatus();
    });
    try {
      final info = await _parser.parse(
        normalized,
        onProgress: _onParseProgress,
      );
      if (!mounted || generation != _requestGeneration) return;
      setState(() => _videoInfo = info);
    } catch (error) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _lastParsedUrl = null;
        _error = error is TwitterParseException ? error.message : '解析失败，请稍后重试';
        _challenge = error is CloudflareChallengeException ? error : null;
      });
    } finally {
      if (mounted && generation == _requestGeneration) {
        setState(() => _loading = false);
      }
    }
  }

  /// 拉起内嵌浏览器让用户过 Cloudflare 验证，成功后把 cookie 交给解析器。
  Future<bool> _openChallenge(CloudflareChallengeException challenge) async {
    final cookie = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => CloudflareChallengeView(
          siteUrl: challenge.siteUrl,
          host: challenge.host,
        ),
      ),
    );
    if (cookie == null || cookie.isEmpty) return false;
    _parser.applyChallengeCookies(host: challenge.host, cookieHeader: cookie);
    return true;
  }

  Future<void> _verifyAndRetry(CloudflareChallengeException challenge) async {
    final solved = await _openChallenge(challenge);
    if (!mounted) return;
    if (solved) {
      await _parse(null, true);
    } else {
      setState(() => _error = '没有拿到验证凭据，可以再试一次');
    }
  }

  Future<void> _confirmDownload(
    TwitterVideoInfo info,
    TwitterVideoVariant variant,
    int mediaIndex,
  ) async {
    final quality = variant.qualityLabel;
    final resolved = await _resolveDownload(info, variant);
    if (resolved == null || !mounted) return;
    final username = info.authorUsername.isEmpty
        ? 'twitter'
        : info.authorUsername;
    final suffix = info.media.length > 1 ? '_${mediaIndex + 1}' : '';
    final initialFileName = _safeFileName(
      '${username}_${info.tweetId}$suffix-$quality.mp4',
    );
    final controller = TextEditingController(text: initialFileName)
      ..selection = TextSelection(
        baseOffset: 0,
        extentOffset: initialFileName.toLowerCase().endsWith('.mp4')
            ? initialFileName.length - 4
            : initialFileName.length,
      );
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          icon: const Icon(Icons.download_for_offline_outlined),
          title: Text('下载 $quality 画质'),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _DownloadSummary(
                  variant: variant,
                  route: _downloadRoute,
                  contentLength: resolved.contentLength,
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: controller,
                  autofocus: true,
                  textInputAction: TextInputAction.done,
                  decoration: const InputDecoration(
                    labelText: '文件名',
                    prefixIcon: Icon(Icons.video_file_outlined),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(dialogContext, true),
              icon: const Icon(Icons.download_rounded),
              label: const Text('开始下载'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      var fileName = _safeFileName(controller.text.trim());
      if (fileName.isEmpty) fileName = 'twitter_${info.tweetId}-$quality.mp4';
      if (!fileName.toLowerCase().endsWith('.mp4')) fileName = '$fileName.mp4';
      await DownloadBridge.instance.startDownload(
        url: resolved.url,
        fileName: fileName,
        cookie: '',
        sourceUrl: info.tweetUrl,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$quality 画质已加入后台下载')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('无法启动下载：$error')));
    } finally {
      controller.dispose();
    }
  }

  Future<_ResolvedTwitterDownload?> _resolveDownload(
    TwitterVideoInfo info,
    TwitterVideoVariant variant, {
    bool retried = false,
  }) async {
    final dialogContext = Completer<BuildContext>();
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) {
          if (!dialogContext.isCompleted) dialogContext.complete(context);
          return const AlertDialog(
            content: Row(
              children: [
                CircularProgressIndicator(),
                SizedBox(width: 18),
                Expanded(child: Text('正在获取下载信息…')),
              ],
            ),
          );
        },
      ),
    );
    final progressContext = await dialogContext.future;
    var dialogClosed = false;
    void closeProgressDialog() {
      if (dialogClosed) return;
      dialogClosed = true;
      if (progressContext.mounted) Navigator.pop(progressContext);
    }

    try {
      final url = _downloadRoute == TwitterDownloadRoute.direct
          ? variant.url
          : await _parser.resolveSnapCdnDownloadUrl(
              tweetUrl: info.tweetUrl,
              directUrl: variant.url,
            );
      int? contentLength;
      try {
        contentLength = await _parser.probeContentLength(url);
      } catch (_) {
        // Some origins do not support a lightweight Range probe. The final
        // download remains valid; the dialog will simply show an unknown size.
      }
      return _ResolvedTwitterDownload(url: url, contentLength: contentLength);
    } on CloudflareChallengeException catch (challenge) {
      closeProgressDialog();
      if (!mounted || retried) return null;
      final solved = await _openChallenge(challenge);
      if (!solved || !mounted) return null;
      return _resolveDownload(info, variant, retried: true);
    } catch (error) {
      if (!mounted) return null;
      final message = error is TwitterParseException
          ? error.message
          : '无法获取 SnapCDN 中转链接';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$message；可在设置中切回 X 官方直连')));
      return null;
    } finally {
      closeProgressDialog();
    }
  }

  String _safeFileName(String input) => input
      .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 118),
          children: [
            const _HomeHeader(),
            const SizedBox(height: 18),
            _UrlInputCard(
              controller: _urlController,
              focusNode: _urlFocus,
              loading: _loading,
              sourceStatus: _sourceStatus,
              parseOrder: TwitterParseSettingsStore.instance.order.value,
              onChanged: _onUrlChanged,
              onClear: _clearInput,
              onParse: () => _parse(null, true),
            ),
            const SizedBox(height: 18),
            if (_loading) _ParsingCard(source: _tryingSource),
            if (!_loading && _error != null)
              _ParseErrorCard(
                message: _error!,
                onRetry: () => _parse(null, true),
                onVerify: _challenge == null
                    ? null
                    : () => _verifyAndRetry(_challenge!),
              ),
            if (!_loading && _videoInfo != null)
              _VideoResult(info: _videoInfo!, onDownload: _confirmDownload),
            if (!_loading && _error == null && _videoInfo == null)
              const _HomeGuide(),
          ],
        ),
      ),
    );
  }
}

class _HomeHeader extends StatelessWidget {
  const _HomeHeader();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          color: colors.primary,
          borderRadius: BorderRadius.circular(17),
        ),
        alignment: Alignment.center,
        child: const Text(
          '𝕏',
          style: TextStyle(
            color: Colors.white,
            fontSize: 29,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _UrlInputCard extends StatelessWidget {
  const _UrlInputCard({
    required this.controller,
    required this.focusNode,
    required this.loading,
    required this.sourceStatus,
    required this.parseOrder,
    required this.onChanged,
    required this.onClear,
    required this.onParse,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool loading;

  /// 解析接口状态文本；为空表示还没解析，显示默认说明。
  final String? sourceStatus;

  /// 当前设置里配置的解析接口顺序，空闲时提示用。
  final List<TwitterParseSource> parseOrder;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;
  final VoidCallback onParse;

  @override
  Widget build(BuildContext context) {
    return AppSurface(
      borderRadius: 22,
      elevated: true,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: controller,
            focusNode: focusNode,
            onChanged: onChanged,
            onSubmitted: (_) => onParse(),
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.go,
            autocorrect: false,
            maxLines: 2,
            minLines: 1,
            decoration: InputDecoration(
              labelText: 'Twitter/X 推文 URL',
              hintText: 'https://x.com/user/status/…',
              prefixIcon: const Icon(Icons.link_rounded),
              suffixIcon: IconButton(
                tooltip: '清空',
                onPressed: onClear,
                icon: const Icon(Icons.clear_rounded),
              ),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: loading ? null : onParse,
            icon: loading
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.auto_awesome_rounded),
            label: Text(loading ? '正在解析…' : '解析视频'),
          ),
          const SizedBox(height: 8),
          _SourceStatusLine(status: sourceStatus, parseOrder: parseOrder),
        ],
      ),
    );
  }
}

/// 按钮下方那行：解析时显示当前接口与切换情况，空闲时说明接口顺序。
class _SourceStatusLine extends StatelessWidget {
  const _SourceStatusLine({required this.status, required this.parseOrder});

  final String? status;

  /// 设置里配置的解析顺序；空闲时按它提示。
  final List<TwitterParseSource> parseOrder;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final labelStyle = Theme.of(context).textTheme.labelMedium;
    final active = status != null;
    if (!active) {
      final orderLabel = parseOrder.map((source) => source.id).join(' → ');
      return Column(
        children: [
          Text(
            '检测到有效链接后会自动解析',
            textAlign: TextAlign.center,
            style: labelStyle?.copyWith(color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          Text(
            '解析接口：$orderLabel',
            textAlign: TextAlign.center,
            style: labelStyle?.copyWith(
              color: colors.onSurfaceVariant.withValues(alpha: 0.78),
              fontSize: 11,
            ),
          ),
        ],
      );
    }
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(Icons.hub_outlined, size: 14, color: colors.primary),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            status!,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: labelStyle?.copyWith(
              color: colors.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _ParsingCard extends StatelessWidget {
  const _ParsingCard({this.source});

  /// 正在尝试的解析接口。
  final String? source;

  @override
  Widget build(BuildContext context) {
    return AppSurface(
      padding: const EdgeInsets.all(22),
      child: Row(
        children: [
          const CircularProgressIndicator(),
          const SizedBox(width: 18),
          Expanded(
            child: Text(
              source == null ? '正在获取推文信息和可用画质…' : '正在通过 $source 获取推文信息…',
            ),
          ),
        ],
      ),
    );
  }
}

class _ParseErrorCard extends StatelessWidget {
  const _ParseErrorCard({
    required this.message,
    required this.onRetry,
    this.onVerify,
  });

  final String message;
  final VoidCallback onRetry;

  /// 命中 Cloudflare 验证时给一个入口，去内嵌浏览器里过验证
  final VoidCallback? onVerify;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AppSurface(
      padding: const EdgeInsets.all(18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, color: colors.error),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(message),
                if (onVerify != null) ...[
                  const SizedBox(height: 10),
                  FilledButton.tonalIcon(
                    onPressed: onVerify,
                    icon: const Icon(Icons.verified_user_outlined, size: 18),
                    label: const Text('去完成验证'),
                  ),
                ],
              ],
            ),
          ),
          TextButton(onPressed: onRetry, child: const Text('重试')),
        ],
      ),
    );
  }
}

class _HomeGuide extends StatelessWidget {
  const _HomeGuide();

  @override
  Widget build(BuildContext context) {
    return AppSurface(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '使用方法',
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          const _GuideStep(
            number: '1',
            title: '复制推文链接',
            subtitle: '在 X 的分享菜单中选择“复制链接”',
          ),
          const _GuideStep(
            number: '2',
            title: '粘贴并自动解析',
            subtitle: '应用会读取视频缩略图和全部可用画质',
          ),
          const _GuideStep(
            number: '3',
            title: '选择画质下载',
            subtitle: '确认文件名后加入后台高速下载',
          ),
        ],
      ),
    );
  }
}

class _GuideStep extends StatelessWidget {
  const _GuideStep({
    required this.number,
    required this.title,
    required this.subtitle,
  });

  final String number;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: CircleAvatar(
        backgroundColor: colors.primaryContainer,
        foregroundColor: colors.onPrimaryContainer,
        child: Text(
          number,
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Text(subtitle),
    );
  }
}

typedef _DownloadCallback =
    Future<void> Function(
      TwitterVideoInfo info,
      TwitterVideoVariant variant,
      int mediaIndex,
    );

class _VideoResult extends StatelessWidget {
  const _VideoResult({required this.info, required this.onDownload});

  final TwitterVideoInfo info;
  final _DownloadCallback onDownload;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSurface(
          borderRadius: 22,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _NetworkAvatar(url: info.avatarUrl),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          info.authorName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                        if (info.authorUsername.isNotEmpty)
                          Text(
                            '@${info.authorUsername}',
                            style: TextStyle(
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text('${info.media.length} 个视频'),
                  ),
                ],
              ),
              if (info.text.isNotEmpty) ...[
                const SizedBox(height: 14),
                SelectableText(
                  info.text,
                  style: Theme.of(context).textTheme.bodyLarge,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        for (int index = 0; index < info.media.length; index++) ...[
          _MediaCard(
            media: info.media[index],
            index: index,
            count: info.media.length,
            onDownload: (variant) => onDownload(info, variant, index),
          ),
          if (index != info.media.length - 1) const SizedBox(height: 14),
        ],
      ],
    );
  }
}

class _MediaCard extends StatelessWidget {
  const _MediaCard({
    required this.media,
    required this.index,
    required this.count,
    required this.onDownload,
  });

  final TwitterVideoMedia media;
  final int index;
  final int count;
  final ValueChanged<TwitterVideoVariant> onDownload;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AppSurface(
      borderRadius: 22,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (media.thumbnailUrl.isNotEmpty)
            ClipRRect(
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(21),
              ),
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: Image.network(
                  media.thumbnailUrl,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => ColoredBox(
                    color: colors.surfaceContainerHighest,
                    child: const Icon(Icons.movie_outlined, size: 54),
                  ),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 15, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    count > 1 ? '视频 ${index + 1} · 选择画质' : '选择下载画质',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                Text(
                  '${media.variants.length} 档',
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
              ],
            ),
          ),
          for (final variant in media.variants)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
              child: Material(
                color: colors.surfaceContainerLow,
                borderRadius: BorderRadius.circular(16),
                child: ListTile(
                  horizontalTitleGap: 12,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  leading: Container(
                    width: 68,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: colors.primaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      variant.qualityLabel,
                      style: TextStyle(
                        color: colors.onPrimaryContainer,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  title: Text(
                    variant.bitrateLabel.isEmpty
                        ? 'MP4 视频'
                        : variant.bitrateLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    variant.resolutionLabel.isEmpty
                        ? 'MP4'
                        : '${variant.resolutionLabel} · MP4',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                  trailing: const Icon(Icons.download_rounded),
                  onTap: () => onDownload(variant),
                ),
              ),
            ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }
}

class _NetworkAvatar extends StatelessWidget {
  const _NetworkAvatar({required this.url});

  final String url;

  @override
  Widget build(BuildContext context) {
    final fallback = Icon(
      Icons.person_rounded,
      color: Theme.of(context).colorScheme.onPrimaryContainer,
    );
    return CircleAvatar(
      radius: 23,
      backgroundColor: Theme.of(context).colorScheme.primaryContainer,
      foregroundImage: url.isEmpty ? null : NetworkImage(url),
      child: fallback,
    );
  }
}

class _DownloadSummary extends StatelessWidget {
  const _DownloadSummary({
    required this.variant,
    required this.route,
    required this.contentLength,
  });

  final TwitterVideoVariant variant;
  final TwitterDownloadRoute route;
  final int? contentLength;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(
            Icons.high_quality_rounded,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  variant.detailsLabel.isEmpty
                      ? variant.qualityLabel
                      : '${variant.qualityLabel} · ${variant.detailsLabel}',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                Text(
                  contentLength == null
                      ? '${route.title} · 实际大小未知'
                      : '${route.title} · 实际大小 ${_formatFileSize(contentLength!)}',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ResolvedTwitterDownload {
  const _ResolvedTwitterDownload({
    required this.url,
    required this.contentLength,
  });

  final String url;
  final int? contentLength;
}

String _formatFileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kilobytes = bytes / 1024;
  if (kilobytes < 1024) return '${kilobytes.toStringAsFixed(1)} KB';
  final megabytes = kilobytes / 1024;
  if (megabytes < 1024) return '${megabytes.toStringAsFixed(2)} MB';
  return '${(megabytes / 1024).toStringAsFixed(2)} GB';
}
