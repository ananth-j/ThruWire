import 'package:flutter/foundation.dart';

import 'models/filter_preset.dart';

/// The user's saved filter presets, kept in shared preferences.
class FilterPresetStore extends ChangeNotifier {
  List<FilterPreset> _presets = const [];
  bool _isDisposed = false;

  List<FilterPreset> get presets => _presets;

  Future<void> load() async {
    final loaded = await loadFilterPresets();
    if (_isDisposed) return;
    _presets = loaded;
    notifyListeners();
  }

  /// Adds [preset], replacing one with the same name.
  Future<void> save(FilterPreset preset) =>
      _replace([..._presets.where((p) => p.name != preset.name), preset]);

  Future<void> delete(FilterPreset preset) =>
      _replace(_presets.where((p) => p.name != preset.name).toList());

  Future<void> _replace(List<FilterPreset> next) {
    _presets = next;
    notifyListeners();
    return saveFilterPresets(next);
  }

  @override
  void dispose() {
    _isDisposed = true;
    super.dispose();
  }
}
