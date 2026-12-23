import '../apply/module.dart';
import '../windows/capabilities.dart';
import 'draft.dart';

class ImeModule implements Module {
  Map<String, Object?> _config = const {};
  @override
  String get id => 'ime';
  @override
  Support detect(Host host) => ImeConditions(host).support;
  @override
  Map<String, Object?> parse(Map<String, Object?> data) =>
      _config = Map.unmodifiable(ImeDraft.fromMap(data).toMap());
  @override
  Map<String, Object?> export() => _config;
  @override
  List<Target> targets(Host host, Map<String, Object?> data) => const [];
}
