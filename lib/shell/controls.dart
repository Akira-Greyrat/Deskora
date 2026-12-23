import 'package:flutter/services.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import 'preferences.dart';

const paper = Color(0xffe7e7db);
const sky = Color(0xff7db4e4);
const slate = Color(0xff4c7298);
const ocean = Color(0xff2b558a);
const ink = Color(0xff121f39);

abstract final class Controls {
  static const settingsGap = 10.0;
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
      Row(
        children: [
          Expanded(child: Text(label, style: const TextStyle(fontSize: 14))),
          Semantics(
            label: label,
            child: SizedBox(
              width: 38,
              height: 32,
              child: FittedBox(
                fit: BoxFit.contain,
                child: FSwitch(value: value, onChange: change),
              ),
            ),
          ),
        ],
      );

  static Widget tip(String label, Widget child) => Builder(
    builder: (context) =>
        PreferenceScope.of(context)?.get(Preference.tips) == false
        ? child
        : Tooltip(
            message: label,
            excludeFromSemantics: true,
            waitDuration: const Duration(milliseconds: 550),
            decoration: BoxDecoration(
              color: ink,
              borderRadius: BorderRadius.circular(5),
            ),
            textStyle: const TextStyle(
              fontSize: 12,
              color: Colors.white,
              fontFamily: 'Microsoft YaHei UI',
            ),
            child: child,
          ),
  );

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
          title: Builder(
            builder: (context) => Row(
              children: [
                Icon(
                  group.icon,
                  size: 17,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    group.title,
                    maxLines: 1,
                    overflow: .ellipsis,
                    style: const TextStyle(fontSize: 14, fontWeight: .bold),
                  ),
                ),
              ],
            ),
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
