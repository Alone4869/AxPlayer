import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 解析 X 推文时可用的接口。
enum TwitterParseSource { fxTwitter, saveTwitter, snapVid }

extension TwitterParseSourceInfo on TwitterParseSource {
  /// 展示与解析进度里用的短名，同时也是持久化时写入的标识。
  String get id => switch (this) {
    TwitterParseSource.fxTwitter => 'fxtwitter',
    TwitterParseSource.saveTwitter => 'savetwitter',
    TwitterParseSource.snapVid => 'snapvid',
  };

  String get title => id;

  /// 请求归属的域名，Cloudflare 验证拿到的 cookie 按它保存和复用。
  String get host => switch (this) {
    TwitterParseSource.fxTwitter => 'api.fxtwitter.com',
    TwitterParseSource.saveTwitter => 'savetwitter.net',
    TwitterParseSource.snapVid => 'snapvid.net',
  };

  /// 网页解析站点的下载页地址，既作 Referer，也充当验证页。
  /// fxtwitter 走 JSON 接口，没有网页结果可解析。
  String? get siteUrl => switch (this) {
    TwitterParseSource.fxTwitter => null,
    TwitterParseSource.saveTwitter => 'https://savetwitter.net/zh-cn3',
    TwitterParseSource.snapVid =>
      'https://snapvid.net/zh-cn1/twitter-downloader',
  };

  /// 网页解析站点接收 POST 的 ajaxSearch 接口；fxtwitter 为 null。
  String? get searchEndpoint => switch (this) {
    TwitterParseSource.fxTwitter => null,
    TwitterParseSource.saveTwitter => 'https://savetwitter.net/api/ajaxSearch',
    TwitterParseSource.snapVid => 'https://snapvid.net/api/ajaxSearch',
  };

  String get description => switch (this) {
    TwitterParseSource.fxTwitter => '官方风格的 JSON 接口，返回标题、作者和各档画质，通常最快',
    TwitterParseSource.saveTwitter => '网页解析站点，从下载列表提取 MP4，部分网络下更稳定',
    TwitterParseSource.snapVid => '网页解析站点，结果与 savetwitter 同源，适合作为兜底',
  };
}

const List<TwitterParseSource> defaultTwitterParseOrder = [
  TwitterParseSource.fxTwitter,
  TwitterParseSource.saveTwitter,
  TwitterParseSource.snapVid,
];

/// 规范化接口顺序：按出现顺序去重，未知值忽略，缺少的接口按默认顺序补在末尾。
List<TwitterParseSource> normalizeTwitterParseOrder(Iterable<Object?>? raw) {
  final result = <TwitterParseSource>[];
  if (raw != null) {
    for (final item in raw) {
      final TwitterParseSource? source = switch (item) {
        TwitterParseSource() => item,
        String() => _sourceFromId(item),
        _ => null,
      };
      if (source != null && !result.contains(source)) result.add(source);
    }
  }
  for (final source in defaultTwitterParseOrder) {
    if (!result.contains(source)) result.add(source);
  }
  return result;
}

TwitterParseSource? _sourceFromId(String value) {
  final id = value.trim().toLowerCase();
  if (id.isEmpty) return null;
  for (final source in TwitterParseSource.values) {
    if (source.id == id || source.name.toLowerCase() == id) return source;
  }
  return null;
}

class TwitterParseSettingsStore {
  TwitterParseSettingsStore._();

  static final TwitterParseSettingsStore instance =
      TwitterParseSettingsStore._();
  static const _orderKey = 'twitter.parseOrder';

  /// 解析时依次尝试的接口顺序，设置页调整后立即生效。
  final ValueNotifier<List<TwitterParseSource>> order = ValueNotifier(
    List.unmodifiable(defaultTwitterParseOrder),
  );

  Future<List<TwitterParseSource>> load() async {
    final preferences = await SharedPreferences.getInstance();
    final value = normalizeTwitterParseOrder(
      preferences.getStringList(_orderKey),
    );
    _set(value);
    return value;
  }

  Future<void> save(List<TwitterParseSource> value) async {
    final normalized = normalizeTwitterParseOrder(value);
    final preferences = await SharedPreferences.getInstance();
    await preferences.setStringList(_orderKey, [
      for (final source in normalized) source.id,
    ]);
    _set(normalized);
  }

  Future<void> reset() => save(defaultTwitterParseOrder);

  void _set(List<TwitterParseSource> value) {
    if (listEquals(order.value, value)) return;
    order.value = List.unmodifiable(value);
  }
}
