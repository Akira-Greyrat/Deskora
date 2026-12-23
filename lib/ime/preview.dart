import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../shell/controls.dart';
import 'draft.dart';

Color parseHex(String hex) =>
    Color(0xff000000 | int.parse(hex.substring(1), radix: 16));

class ImePreview extends StatefulWidget {
  const ImePreview({
    super.key,
    required this.draft,
    this.background,
    this.name = '晴屿听潮',
  });
  final ImeDraft draft;
  final ImageProvider? background;
  final String name;
  @override
  State<ImePreview> createState() => _ImePreviewState();
}

class _ImePreviewState extends State<ImePreview> {
  int selected = 0, zoom = 100, sample = 0, page = 0;
  static const examples = [
    (
      '微风拂过',
      "hai'an",
      ['海岸', '海安', '海岸线', '海岸边', '海安县', '海岸带', '海岸城', '海岸村', '海岸路', '海岸街'],
    ),
    ('一起去看', 'xing', ['星', '行', '形', '型', '兴', '性', '醒', '姓', '幸', '星空']),
    ('窗外的', 'hua', ['花', '画', '话', '华', '化', '划', '滑', '桦', '哗', '花朵']),
  ];
  ImeDraft get d => widget.draft;
  Widget bar(List<Widget> children) => FittedBox(
    fit: .scaleDown,
    child: Row(mainAxisSize: .min, children: children),
  );
  @override
  Widget build(BuildContext context) {
    final (phrase, pinyin, words) = examples[sample];
    final image =
        widget.background ?? (d.builtin ? AssetImage(d.image!) : null);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: Colors.black12),
      ),
      child: LayoutBuilder(
        builder: (_, bounds) {
          final tight = bounds.maxHeight < 195;
          return Column(
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Stack(
                    fit: .expand,
                    children: [
                      Image.asset('assets/coast.jpg', fit: BoxFit.cover),
                      LayoutBuilder(
                        builder: (_, box) => SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: SizedBox(
                            width: max(
                              box.maxWidth,
                              min(box.maxWidth * .94, 560) * zoom / 100,
                            ),
                            child: Center(
                              child: SingleChildScrollView(
                                child: SizedBox(
                                  width:
                                      min(box.maxWidth * .94, 560) * zoom / 100,
                                  child: Column(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 10,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.white,
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                        ),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                '$phrase $pinyin│',
                                                style: TextStyle(
                                                  fontSize: 16 * zoom / 100,
                                                  color: ink,
                                                ),
                                              ),
                                            ),
                                            const Text(
                                              '拼',
                                              style: TextStyle(color: slate),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      Container(
                                        clipBehavior: Clip.antiAlias,
                                        decoration: BoxDecoration(
                                          color: Colors.white70,
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                          border: Border.all(
                                            color: Colors.white70,
                                          ),
                                          boxShadow: const [
                                            BoxShadow(
                                              blurRadius: 16,
                                              offset: Offset(0, 6),
                                              color: Colors.black26,
                                            ),
                                          ],
                                        ),
                                        child: Stack(
                                          children: [
                                            if (image != null)
                                              Positioned.fill(
                                                child: Image(
                                                  image: image,
                                                  fit: switch (d.fit) {
                                                    'contain' => BoxFit.contain,
                                                    'cover' => BoxFit.cover,
                                                    _ => BoxFit.fill,
                                                  },
                                                  color:
                                                      (d.light < 65
                                                              ? Colors.black
                                                              : Colors.white)
                                                          .withValues(
                                                            alpha: d.light < 65
                                                                ? (65 - d.light) /
                                                                      65
                                                                : (d.light -
                                                                          65) /
                                                                      35,
                                                          ),
                                                  colorBlendMode: .srcATop,
                                                  errorBuilder: (_, _, _) =>
                                                      const Text('背景不可用'),
                                                ),
                                              ),
                                            Positioned.fill(
                                              child: ColoredBox(
                                                color: Colors.white.withValues(
                                                  alpha: d.shade / 100,
                                                ),
                                              ),
                                            ),
                                            Padding(
                                              padding: EdgeInsets.symmetric(
                                                horizontal: 8,
                                                vertical:
                                                    (6 + d.size * 8) *
                                                    zoom /
                                                    100,
                                              ),
                                              child: Row(
                                                children: [
                                                  for (int i = 0; i < 5; i++)
                                                    Expanded(
                                                      child: TextButton(
                                                        onPressed: () =>
                                                            setState(
                                                              () =>
                                                                  selected = i,
                                                            ),
                                                        style: TextButton.styleFrom(
                                                          minimumSize:
                                                              Size.zero,
                                                          padding:
                                                              EdgeInsets.symmetric(
                                                                vertical:
                                                                    7 *
                                                                    zoom /
                                                                    100,
                                                              ),
                                                          backgroundColor:
                                                              i == selected
                                                              ? parseHex(
                                                                  d.highlight,
                                                                )
                                                              : null,
                                                          shape: RoundedRectangleBorder(
                                                            borderRadius:
                                                                BorderRadius.circular(
                                                                  7,
                                                                ),
                                                          ),
                                                        ),
                                                        child: FittedBox(
                                                          fit: .scaleDown,
                                                          child: Text(
                                                            ' ${i + 1} ${words[page * 5 + i]} ',
                                                            style: TextStyle(
                                                              fontSize:
                                                                  d.font *
                                                                  zoom /
                                                                  100,
                                                              color:
                                                                  i == selected
                                                                  ? (parseHex(
                                                                              d.highlight,
                                                                            ).computeLuminance() >
                                                                            .42
                                                                        ? ink
                                                                        : Colors
                                                                              .white)
                                                                  : parseHex(
                                                                      d.color,
                                                                    ),
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  Controls.action(
                                                    page == 0 ? '下一页' : '上一页',
                                                    page == 0
                                                        ? FLucideIcons
                                                              .chevronRight
                                                        : FLucideIcons
                                                              .chevronLeft,
                                                    () => setState(() {
                                                      page = 1 - page;
                                                      selected = 0;
                                                    }),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (!tight)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Row(
                    mainAxisAlignment: .spaceBetween,
                    children: [
                      Flexible(
                        child: SizedBox(
                          width: 182,
                          child: Controls.select(
                            {
                              for (int i = 0; i < examples.length; i++)
                                examples[i].$1 + examples[i].$3.first: i,
                            },
                            sample,
                            (i) => setState(() {
                              sample = i;
                              selected = page = 0;
                            }),
                          ),
                        ),
                      ),
                      Flexible(
                        child: bar([
                          Controls.action(
                            '缩小',
                            FLucideIcons.minus,
                            () => setState(() => zoom = max(60, zoom - 10)),
                          ),
                          Text('$zoom%'),
                          Controls.action(
                            '放大',
                            FLucideIcons.plus,
                            () => setState(() => zoom = min(180, zoom + 10)),
                          ),
                        ]),
                      ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
