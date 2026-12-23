import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../packages/format.dart';
import '../shell/window.dart';
import 'coordinator.dart';
import 'journal.dart';
import 'module.dart';
import 'planner.dart' hide Step;
import 'summaries.dart';

const moduleNames = {
  'ime': '输入法皮肤',
  'colors': '系统配色',
  'cursor': '鼠标指针',
  'icons': '图标',
  'sounds': '声音',
  'wallpaper': '壁纸',
};
String label(String id) => moduleNames[id] ?? id;
const reasons = {
  ManualReason.unverified: '系统环境未验证，仅供预览',
  ManualReason.unsupported: '未接入自动应用，仅供预览',
  ManualReason.permissionDenied: '没有写入权限',
  ManualReason.buildMismatch: '系统版本不匹配',
  ManualReason.assisted: '需要手动设置',
  ManualReason.unbound: '待绑定本机目标',
  ManualReason.preview: '仅供预览',
  ManualReason.invalidConfig: '配置无效',
  ManualReason.missingAsset: '缺少资源',
  ManualReason.unselected: '未选择',
};
String resultText(Result r) => switch (r.status) {
  'changed' => '预检结果有变化，请重新确认',
  'verified' => '已应用并核验',
  'busy' => '另一项操作正在进行，请稍后重试',
  'rolledBack' => '应用失败，已撤销本次更改',
  'restored' => '所选项目已还原并核验',
  'removed' => '记录已移除',
  'partial' => '尚未还原 · ${r.remaining.join("、")}',
  _ => '操作未完成，请检查备份和权限后重试',
};

class ReviewView extends StatefulWidget {
  const ReviewView({
    super.key,
    required this.bundle,
    required this.coordinator,
    this.selected,
    this.localHost,
  });
  final Bundle bundle;
  final Coordinator coordinator;
  final Set<String>? selected;
  final Host Function()? localHost;
  @override
  State<ReviewView> createState() => _ReviewState();
}

class _ReviewState extends State<ReviewView> {
  late final selected = {...(widget.selected ?? widget.bundle.modules.keys)};
  bool busy = false;
  String? message;
  Coordinator current() {
    final base = widget.coordinator;
    final local = widget.localHost?.call();
    return local == null
        ? base
        : Coordinator(Journal(base.journal.library, local));
  }

  Plan check() => prepare(widget.bundle, selected, current().host);
  late Plan plan = check();
  @override
  Widget build(BuildContext context) {
    final b = widget.bundle;
    return SecondaryPage(
      child: Scaffold(
        appBar: AppBar(
          title: Text('确认变更 · ${b.name}', overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(
              tooltip: '重新预检',
              icon: const Icon(FLucideIcons.refreshCw),
              onPressed: busy
                  ? null
                  : () => setState(() {
                      plan = check();
                      message = null;
                    }),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Text('选择模块，核对预期设置。只会自动应用通过预检的项目。'),
            for (final id in {...b.modules.keys, ...b.skippedModules.keys})
              CheckboxListTile(
                value: selected.contains(id),
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                onChanged: busy || !b.modules.containsKey(id)
                    ? null
                    : (v) => setState(() {
                        if (v == true) {
                          selected.add(id);
                        } else {
                          selected.remove(id);
                        }
                        plan = check();
                        message = null;
                      }),
                title: Text(label(id)),
                subtitle: Text(moduleSummary(id, b.modules[id])),
              ),
            const Divider(),
            Text('自动变更 · ${plan.steps.length} 项'),
            for (final s in plan.steps)
              ListTile(
                dense: true,
                leading: const Icon(FLucideIcons.check),
                title: Text(targetSummary(s.target)),
                subtitle: Text(
                  '${s.modules.map(label).join("、")} · 关联文件 ${s.target.fileRefs.length} 项',
                ),
              ),
            if (selected.contains('colors'))
              const Text('配色可能同时影响输入面板、指针和系统主题。'),
            for (final key in plan.conflicts) Text('目标冲突 · ${targetName(key)}'),
            if (plan.manual.isNotEmpty) const Text('辅助与跳过项'),
            for (final m in plan.manual)
              Text(
                [
                  label(m.moduleId),
                  if (m.field case final String field)
                    if (field.startsWith('screen'))
                      '屏幕 ${field.substring(6)}'
                    else if (m.moduleId != 'colors')
                      field,
                  reasons[m.reason]!,
                ].join(' · '),
              ),
            const SizedBox(height: 20),
            if (message != null) Text(message!),
            FButton(
              onPress: busy || !plan.canApply
                  ? null
                  : () async {
                      setState(() => busy = true);
                      final result = await current().apply(plan);
                      if (mounted) {
                        setState(() {
                          busy = false;
                          message = resultText(result);
                          plan = check();
                        });
                      }
                    },
              child: Text(busy ? '正在核验…' : '应用所选'),
            ),
          ],
        ),
      ),
    );
  }
}
