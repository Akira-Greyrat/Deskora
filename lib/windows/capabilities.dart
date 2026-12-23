import '../apply/module.dart';
import '../library/store.dart';

/// Evidence from an isolated Windows environment. Record the exact build,
/// platform and configuration only after application and restoration pass.
class WindowsCapabilityProfile {
  const WindowsCapabilityProfile({
    required this.build,
    required this.profile,
    required this.modules,
    this.capabilities = const {},
  });

  final int build;
  final String profile;
  final Set<String> modules;
  final Set<String> capabilities;
}

// No isolated Windows 11 environment has completed real application and
// restoration checks, including cursor animation, relogin and consecutive
// restore. Wallpaper also requires verified static mode and per-host
// monitor identities. Never put monitor IDs into shared build profiles.
// Only pair icons with icons.writable after isolated desktop system icon,
// folder and shortcut replacement, Shell refresh and restoration checks.
// Require colors.writable only after mixed mode, policy, contrast and
// Custom.theme stability checks. colors.policy or colors.contrast veto it.
// Require isolated sound playback, persistence and restore before sounds.writable.
const verifiedWindowsProfiles = <WindowsCapabilityProfile>[];

Host windowsHost({
  required PlatformAdapter platform,
  int? build,
  String? profile,
  bool canWrite = false,
  Map<String, Module Function()> modules = const {},
  Map<String, String> bindings = const {},
  Library? library,
  TargetRestriction? restrictTarget,
  Iterable<WindowsCapabilityProfile> verified = verifiedWindowsProfiles,
}) {
  final known = verified.toList();
  final matching = known
      .where((entry) => entry.build == build && entry.profile == profile)
      .toList();
  final moduleIds = matching.expand((entry) => entry.modules).toSet();

  return Host(
    platform: platform,
    build: build,
    profile: profile,
    modules: modules,
    bindings: bindings,
    library: library,
    capabilities: matching.expand((entry) => entry.capabilities).toSet(),
    restrictTarget: restrictTarget,
    restrictModule: (id) {
      if (known.isNotEmpty && !known.any((entry) => entry.build == build)) {
        return ManualReason.buildMismatch;
      }
      if (!moduleIds.contains(id)) return ManualReason.unverified;
      if (!canWrite) return ManualReason.permissionDenied;
      return null;
    },
  );
}

// Only explicit host observations count. A missing flag means unknown.
// No Windows profile has passed both IME restoration baselines.
class ImeConditions {
  ImeConditions(Host host)
    : build = host.build,
      missing = host.capabilities.contains('ime.pinyin.missing'),
      installed = host.capabilities.contains('ime.pinyin.installed'),
      legacy = host.capabilities.contains('ime.pinyin.legacy'),
      modern = host.capabilities.contains('ime.pinyin.modern');

  final int? build;
  final bool missing, installed, legacy, modern;

  Support get support => missing || legacy ? Support.preview : Support.assisted;

  List<String> get details => [
    'Windows 构建　${build ?? "未知"} · 未验证',
    '微软拼音　${missing
        ? "未安装"
        : installed
        ? "已安装"
        : "未知，请在语言选项中确认"}',
    '旧版兼容　${missing
        ? "不适用"
        : legacy
        ? "已启用"
        : modern
        ? "已关闭"
        : "未知，请在微软拼音设置中确认"}',
    '完整备份　不可用 · 仅记录可读原值',
  ];
}

Map<String, Support> imeSupport(Host host) {
  final support = ImeConditions(host).support;
  return {
    for (final key in ['image', 'fit', 'light', 'color', 'size', 'font'])
      key: support,
    'shade': Support.preview,
    'highlight': Support.preview,
  };
}
