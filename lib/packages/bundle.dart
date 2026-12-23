class Bundle {
  Bundle({
    required this.kind,
    required this.name,
    required Map<String, Map<String, Object?>> modules,
    required Set<String> assets,
    Map<String, List<String>> requires = const {},
    Map<String, int> skippedModules = const {},
    this.legacy = false,
  }) : modules = Map.unmodifiable({
         for (final entry in modules.entries)
           entry.key: Map<String, Object?>.unmodifiable(entry.value),
       }),
       assets = Set.unmodifiable(assets),
       requires = Map.unmodifiable({
         for (final entry in requires.entries)
           entry.key: List<String>.unmodifiable(entry.value),
       }),
       skippedModules = Map.unmodifiable(skippedModules);

  final String kind;
  final String name;
  final Map<String, Map<String, Object?>> modules;
  final Set<String> assets;

  /// Declared capability requirements. These declarations do not verify the
  /// receiving system. Legacy packages have no verified capability data.
  final Map<String, List<String>> requires;
  final bool legacy;

  /// Module IDs and versions present in the manifest that cannot be opened.
  final Map<String, int> skippedModules;
}
