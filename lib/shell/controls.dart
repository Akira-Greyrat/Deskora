import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';
import 'package:flutter/services.dart';

const paper = Color(0xffe7e7db);
const sky = Color(0xff7db4e4);
const slate = Color(0xff4c7298);
const ocean = Color(0xff2b558a);
const ink = Color(0xff121f39);

abstract final class Controls {
  static Widget select<T extends Object>(
    Map<String, T> items,
    T value,
    ValueChanged<T> change,
  ) => FSelect<T>(
    items: items,
    control: .lifted(
      value: value,
      onChange: (v) {
        if (v != null) change(v);
      },
    ),
  );

  static Widget slider(double fraction, ValueChanged<double> change) => FSlider(
    control: .liftedContinuous(
      value: FSliderValue(max: fraction),
      onChange: (v) => change(v.max),
    ),
  );

  static Widget toggle(String label, bool value, ValueChanged<bool> change) =>
      FSwitch(
        label: Text(label),
        leadingLabel: true,
        value: value,
        onChange: change,
      );

  static Widget tip(String label, Widget child) =>
      FTooltip(tipBuilder: (_, _) => Text(label), child: child);

  static Widget action(
    String label,
    IconData icon,
    VoidCallback press, {
    FocusNode? focusNode,
    VoidCallback? onEscape,
  }) => tip(
    label,
    CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): ?onEscape},
      child: IconButton(
        focusNode: focusNode,
        icon: Icon(icon, size: 18, semanticLabel: label),
        onPressed: press,
      ),
    ),
  );

  static Widget popover(
    Widget content,
    Widget Function(VoidCallback toggle) trigger,
  ) => FPopover(
    popoverBuilder: (_, _) => content,
    builder: (_, controller, _) => trigger(controller.toggle),
  );

  static Future<T?> dialog<T>(BuildContext context, WidgetBuilder builder) =>
      showFDialog<T>(
        context: context,
        builder: (_, _, _) =>
            FDialog(builder: (context, _) => builder(context)),
      );

  static Widget sections(
    List<SettingGroup> groups,
    Set<String> closed,
    void Function(String, bool) change,
  ) => FAccordion(
    control: .lifted(
      expanded: (i) => !closed.contains(groups[i].title),
      onChange: (i, open) => change(groups[i].title, open),
    ),
    children: [
      for (final group in groups)
        FAccordionItem(
          title: Row(
            children: [
              Icon(group.icon, size: 17, color: slate),
              const SizedBox(width: 10),
              Expanded(
                child: Text(group.title, maxLines: 1, overflow: .ellipsis),
              ),
            ],
          ),
          child: group.child,
        ),
    ],
  );
}

class SettingGroup {
  final String title;
  final IconData icon;
  final Widget child;
  const SettingGroup(this.title, this.icon, this.child);
}
