import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../shell/controls.dart';

import 'coordinator.dart';
import 'journal.dart';
import 'review_view.dart';

class HistoryView extends StatefulWidget {
  const HistoryView({super.key, required this.coordinator});
  final Coordinator coordinator;
  @override
  State<HistoryView> createState() => _HistoryState();
}

class _HistoryState extends State<HistoryView> {
  Coordinator get c => widget.coordinator;
  late Future<List<String>> pending = c.recoverable();
  void refresh() {
    final future = c.recoverable();
    setState(() {
      pending = future;
    });
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: pending,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Center(
          child: TextButton.icon(
            onPressed: refresh,
            icon: const Icon(FLucideIcons.refreshCw, size: 16),
            label: const Text('无法读取还原记录，点击重试'),
          ),
        );
      }
      if (!snapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      final ids = {
        ...snapshot.requireData,
        ...c.history,
      }.toList(growable: false);
      if (ids.isEmpty) {
        return const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(FLucideIcons.history, size: 38, color: slate),
              SizedBox(height: 14),
              Text(
                '还没有应用记录',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: ink,
                ),
              ),
              SizedBox(height: 6),
              Text(
                '预览和保存方案不会更改系统，也不会生成还原记录。',
                textAlign: TextAlign.center,
                style: TextStyle(color: slate),
              ),
            ],
          ),
        );
      }
      final header = snapshot.requireData.isEmpty ? 0 : 1;
      return ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: ids.length + header,
        itemBuilder: (_, index) {
          if (index < header) {
            return Text('有 ${snapshot.requireData.length} 条记录尚未完成，请优先检查。');
          }
          final id = ids[index - header];
          return _Entry(key: ValueKey(id), id: id, c: c, refresh: refresh);
        },
      );
    },
  );
}

class _Entry extends StatefulWidget {
  const _Entry({
    super.key,
    required this.id,
    required this.c,
    required this.refresh,
  });
  final String id;
  final Coordinator c;
  final VoidCallback refresh;
  @override
  State<_Entry> createState() => _EntryState();
}

class _EntryState extends State<_Entry> with AutomaticKeepAliveClientMixin {
  bool expanded = false;
  @override
  bool get wantKeepAlive => expanded || busy;
  Coordinator get c => widget.c;
  String get id => widget.id;
  Future<JournalRecord>? record;
  final selected = <String>{}, overwrite = <String>{};
  Result? result;
  bool busy = false;
  void loadRecord() {
    final next = c.journal.load(id, recovery: true);
    setState(() {
      record = next;
    });
  }

  Future<void> run(bool remove) async {
    if (remove &&
        await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('移除还原记录？'),
                content: Text('将移除 $id 的历史和引用，无法再从此处恢复。已备份的文件保留。'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('取消'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('确认移除'),
                  ),
                ],
              ),
            ) !=
            true) {
      return;
    }
    if (!mounted) return;
    setState(() => busy = true);
    updateKeepAlive();
    final r = remove
        ? await c.forget(id)
        : await c.revert(
            id,
            selected,
            overwrite: overwrite,
            reviewed: result?.details,
          );
    if (!mounted) return;
    setState(() {
      busy = false;
      result = r;
      overwrite.clear();
      record = remove ? null : c.journal.load(id, recovery: true);
    });
    updateKeepAlive();
    widget.refresh();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final raw = c.journal.library.journalRead(id);
    final state = raw.state;
    final removable =
        state == 'restored' || state == 'failed' && raw.steps.isEmpty;
    return ExpansionTile(
      title: Text(id),
      subtitle: Text(switch (state) {
        'verified' => '已应用',
        'restored' => '已还原',
        'conflict' => '存在冲突',
        'failed' => '操作失败',
        _ => '待检查',
      }),
      onExpansionChanged: (open) {
        expanded = open;
        updateKeepAlive();
        if (open && !removable) {
          loadRecord();
        }
      },
      children: [
        if (removable)
          TextButton(
            onPressed: busy ? null : () => run(true),
            child: const Text('移除记录'),
          )
        else if (record != null)
          FutureBuilder(
            future: record,
            builder: (ctx, snapshot) {
              if (snapshot.hasError) {
                return TextButton(
                  onPressed: loadRecord,
                  child: const Text('备份不可用，请检查后重试'),
                );
              }
              if (!snapshot.hasData) return const LinearProgressIndicator();
              final r = snapshot.requireData;
              final owners = {
                for (final (i, s) in r.plan.steps.indexed)
                  if (r.steps[i].state != 'restored') ...c.owners(id, i, s),
              };
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final m in owners)
                    CheckboxListTile(
                      value: selected.contains(m),
                      title: Text(label(m)),
                      onChanged: busy
                          ? null
                          : (v) => setState(() {
                              overwrite.clear();
                              if (v == true) {
                                selected.add(m);
                              } else {
                                selected.remove(m);
                              }
                            }),
                    ),
                  for (final (i, s) in r.plan.steps.indexed)
                    if (r.steps[i].state != 'restored') ...[
                      Text(
                        !r.steps[i].readable
                            ? '${s.target.id} · 备份不可用'
                            : '${s.target.id} · 原值 ${r.steps[i].before.exists ? r.steps[i].before.content : "不存在"}',
                      ),
                      if (result?.details[s.target.id] case final detail?) ...[
                        Text(detail),
                        if (detail.startsWith('写后') && r.steps[i].before.exists)
                          CheckboxListTile(
                            title: const Text('覆盖此项后续更改，恢复原值'),
                            value: overwrite.contains(s.target.id),
                            onChanged: busy
                                ? null
                                : (v) => setState(() {
                                    if (v == true) {
                                      overwrite.add(s.target.id);
                                    } else {
                                      overwrite.remove(s.target.id);
                                    }
                                  }),
                          ),
                      ],
                    ],
                  if (result != null) Text(resultText(result!)),
                  FButton(
                    onPress: busy || owners.intersection(selected).isEmpty
                        ? null
                        : () => run(false),
                    child: Text(result == null ? '还原所选' : '重试还原'),
                  ),
                ],
              );
            },
          ),
      ],
    );
  }
}
