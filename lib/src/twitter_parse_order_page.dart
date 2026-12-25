import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import 'glass_surface.dart';
import 'twitter_parse_settings.dart';

/// 解析接口顺序设置页：拖动右侧把手调整，改动立即生效。
class TwitterParseOrderPage extends StatefulWidget {
  const TwitterParseOrderPage({super.key});

  @override
  State<TwitterParseOrderPage> createState() => _TwitterParseOrderPageState();
}

class _TwitterParseOrderPageState extends State<TwitterParseOrderPage> {
  List<TwitterParseSource> _order = List.of(defaultTwitterParseOrder);
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final order = await TwitterParseSettingsStore.instance.load();
    if (!mounted) return;
    setState(() {
      _order = List.of(order);
      _loading = false;
    });
  }

  /// [onReorderItem] 已按"移出后的列表"校正过 newIndex，直接插入即可。
  void _onReorder(int oldIndex, int newIndex) {
    final next = List.of(_order);
    next.insert(newIndex, next.removeAt(oldIndex));
    setState(() => _order = next);
    unawaited(TwitterParseSettingsStore.instance.save(next));
  }

  Future<void> _reset() async {
    await TwitterParseSettingsStore.instance.reset();
    if (!mounted) return;
    setState(() => _order = List.of(defaultTwitterParseOrder));
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('已恢复默认解析顺序')));
  }

  @override
  Widget build(BuildContext context) {
    final isDefault = listEquals(_order, defaultTwitterParseOrder);
    return Scaffold(
      appBar: AppBar(
        title: const Text('解析接口顺序'),
        actions: [
          TextButton(
            onPressed: _loading || isDefault ? null : _reset,
            child: const Text('恢复默认'),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ReorderableListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              buildDefaultDragHandles: false,
              itemCount: _order.length,
              onReorderItem: _onReorder,
              // 列表项自带圆角卡片，拖动时不需要 Material 再垫一层底色
              proxyDecorator: (child, index, animation) => Material(
                color: Colors.transparent,
                elevation: 0,
                child: child,
              ),
              header: _OrderIntro(order: _order),
              itemBuilder: (context, index) {
                final source = _order[index];
                return Padding(
                  key: ValueKey('parse-order-${source.id}'),
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _ParseSourceCard(source: source, index: index),
                );
              },
            ),
    );
  }
}

class _OrderIntro extends StatelessWidget {
  const _OrderIntro({required this.order});

  final List<TwitterParseSource> order;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: AppSurface(
        borderRadius: 20,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.swap_vert_rounded, color: colors.primary, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '解析会按下面的顺序依次尝试接口，当前接口失败或超时才切换到下一个。'
                    '把在你网络下最快的接口排到最前面，就不用每次先等它超时。',
                    style: text.bodyMedium?.copyWith(height: 1.4),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (var i = 0; i < order.length; i++) ...[
                  if (i > 0)
                    Icon(
                      Icons.arrow_forward_rounded,
                      size: 14,
                      color: colors.onSurfaceVariant,
                    ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: i == 0
                          ? colors.primaryContainer
                          : colors.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      order[i].id,
                      style: text.labelMedium?.copyWith(
                        color: i == 0
                            ? colors.onPrimaryContainer
                            : colors.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 10),
            Text(
              '按住右侧把手拖动调整；通过 Cloudflare 验证的接口会在本次运行内临时提前。',
              style: text.bodySmall?.copyWith(color: colors.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class _ParseSourceCard extends StatelessWidget {
  const _ParseSourceCard({required this.source, required this.index});

  final TwitterParseSource source;
  final int index;

  IconData get _icon => switch (source) {
    TwitterParseSource.fxTwitter => Icons.bolt_rounded,
    TwitterParseSource.saveTwitter => Icons.travel_explore_rounded,
    TwitterParseSource.snapVid => Icons.public_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final first = index == 0;
    return AppSurface(
      borderRadius: 20,
      elevated: first,
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: first ? colors.primary : colors.surfaceContainerHighest,
              shape: BoxShape.circle,
            ),
            child: Text(
              '${index + 1}',
              style: text.titleSmall?.copyWith(
                color: first ? colors.onPrimary : colors.onSurfaceVariant,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      _icon,
                      size: 18,
                      color: first ? colors.primary : colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        source.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (first) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colors.primaryContainer,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '优先',
                          style: text.labelSmall?.copyWith(
                            color: colors.onPrimaryContainer,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  source.host,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  source.description,
                  style: text.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
          ReorderableDragStartListener(
            index: index,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
              child: Icon(
                Icons.drag_handle_rounded,
                color: colors.onSurfaceVariant,
                semanticLabel: '拖动调整 ${source.title} 的顺序',
              ),
            ),
          ),
        ],
      ),
    );
  }
}
