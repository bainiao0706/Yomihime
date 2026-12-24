import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/foundation/app.dart';

enum InputAction {
  // Reader actions
  nextPage,
  prevPage,
  scrollDown,
  scrollUp,
  nextChapter,
  prevChapter,
  toggleToolbar,
  toggleFullscreen,
  zoomIn,
  zoomOut,
  resetZoom,
  openChapters,
  exitReader,

  // Global / App actions
  quickSwitcher,
  refreshCurrent,
  navigateBack,
  nextTab,
  prevTab,
}

extension InputActionMeta on InputAction {
  String get label {
    switch (this) {
      case InputAction.nextPage:
        return '下一页';
      case InputAction.prevPage:
        return '上一页';
      case InputAction.scrollDown:
        return '向下滚动';
      case InputAction.scrollUp:
        return '向上滚动';
      case InputAction.nextChapter:
        return '下一话';
      case InputAction.prevChapter:
        return '上一话';
      case InputAction.toggleToolbar:
        return '切换工具栏';
      case InputAction.toggleFullscreen:
        return '切换全屏';
      case InputAction.zoomIn:
        return '放大画面';
      case InputAction.zoomOut:
        return '缩小画面';
      case InputAction.resetZoom:
        return '重置缩放';
      case InputAction.openChapters:
        return '打开目录';
      case InputAction.exitReader:
        return '退出阅读';
      case InputAction.quickSwitcher:
        return '快速切换';
      case InputAction.refreshCurrent:
        return '刷新当前页';
      case InputAction.navigateBack:
        return '返回上一页';
      case InputAction.nextTab:
        return '下一个标签页';
      case InputAction.prevTab:
        return '上一个标签页';
    }
  }

  bool get isReaderAction {
    switch (this) {
      case InputAction.nextPage:
      case InputAction.prevPage:
      case InputAction.scrollDown:
      case InputAction.scrollUp:
      case InputAction.nextChapter:
      case InputAction.prevChapter:
      case InputAction.toggleToolbar:
      case InputAction.toggleFullscreen:
      case InputAction.zoomIn:
      case InputAction.zoomOut:
      case InputAction.resetZoom:
      case InputAction.openChapters:
      case InputAction.exitReader:
        return true;
      case InputAction.quickSwitcher:
      case InputAction.refreshCurrent:
      case InputAction.navigateBack:
      case InputAction.nextTab:
      case InputAction.prevTab:
        return false;
    }
  }

  String get category => isReaderAction ? '阅读器' : '全局导航';

  bool get supportsRepeat {
    switch (this) {
      case InputAction.nextPage:
      case InputAction.prevPage:
      case InputAction.scrollDown:
      case InputAction.scrollUp:
      case InputAction.zoomIn:
      case InputAction.zoomOut:
        return true;
      case InputAction.nextChapter:
      case InputAction.prevChapter:
      case InputAction.toggleToolbar:
      case InputAction.toggleFullscreen:
      case InputAction.resetZoom:
      case InputAction.openChapters:
      case InputAction.exitReader:
      case InputAction.quickSwitcher:
      case InputAction.refreshCurrent:
      case InputAction.navigateBack:
      case InputAction.nextTab:
      case InputAction.prevTab:
        return false;
    }
  }
}

class KeyBinding {
  const KeyBinding({
    required this.keyId,
    this.ctrl = false,
    this.alt = false,
    this.shift = false,
  });

  factory KeyBinding.fromLogicalKey(
    LogicalKeyboardKey key, {
    bool ctrl = false,
    bool alt = false,
    bool shift = false,
  }) {
    return KeyBinding(
      keyId: key.keyId,
      ctrl: ctrl,
      alt: alt,
      shift: shift,
    );
  }

  factory KeyBinding.fromJson(Map<String, dynamic> json) {
    return KeyBinding(
      keyId: (json['keyId'] as num?)?.toInt() ?? 0,
      ctrl: json['ctrl'] == true,
      alt: json['alt'] == true,
      shift: json['shift'] == true,
    );
  }

  final int keyId;
  final bool ctrl;
  final bool alt;
  final bool shift;

  static bool isModifierKey(LogicalKeyboardKey key) {
    return key == LogicalKeyboardKey.control ||
        key == LogicalKeyboardKey.controlLeft ||
        key == LogicalKeyboardKey.controlRight ||
        key == LogicalKeyboardKey.alt ||
        key == LogicalKeyboardKey.altLeft ||
        key == LogicalKeyboardKey.altRight ||
        key == LogicalKeyboardKey.shift ||
        key == LogicalKeyboardKey.shiftLeft ||
        key == LogicalKeyboardKey.shiftRight ||
        key == LogicalKeyboardKey.meta ||
        key == LogicalKeyboardKey.metaLeft ||
        key == LogicalKeyboardKey.metaRight;
  }

  bool matches(KeyEvent event) {
    if (event.logicalKey.keyId != keyId) return false;
    final hw = HardwareKeyboard.instance;
    if (hw.isControlPressed != ctrl) return false;
    if (hw.isAltPressed != alt) return false;
    if (hw.isShiftPressed != shift) return false;
    if (hw.isMetaPressed) return false;
    return true;
  }

  String get displayLabel {
    final parts = <String>[];
    if (ctrl) parts.add('Ctrl');
    if (alt) parts.add('Alt');
    if (shift) parts.add('Shift');
    parts.add(_keyName(keyId));
    return parts.join('+');
  }

  static String _keyName(int keyId) {
    if (keyId == LogicalKeyboardKey.arrowRight.keyId) return '→';
    if (keyId == LogicalKeyboardKey.arrowLeft.keyId) return '←';
    if (keyId == LogicalKeyboardKey.arrowUp.keyId) return '↑';
    if (keyId == LogicalKeyboardKey.arrowDown.keyId) return '↓';
    if (keyId == LogicalKeyboardKey.space.keyId) return 'Space';
    if (keyId == LogicalKeyboardKey.escape.keyId) return 'Esc';
    if (keyId == LogicalKeyboardKey.enter.keyId ||
        keyId == LogicalKeyboardKey.numpadEnter.keyId) {
      return 'Enter';
    }
    if (keyId == LogicalKeyboardKey.tab.keyId) return 'Tab';
    if (keyId == LogicalKeyboardKey.backspace.keyId) return 'Backspace';
    if (keyId == LogicalKeyboardKey.delete.keyId) return 'Del';
    if (keyId == LogicalKeyboardKey.pageUp.keyId) return 'PgUp';
    if (keyId == LogicalKeyboardKey.pageDown.keyId) return 'PgDn';
    if (keyId == LogicalKeyboardKey.home.keyId) return 'Home';
    if (keyId == LogicalKeyboardKey.end.keyId) return 'End';
    if (keyId == LogicalKeyboardKey.equal.keyId) return '=';
    if (keyId == LogicalKeyboardKey.minus.keyId) return '-';
    if (keyId == LogicalKeyboardKey.numpadAdd.keyId) return 'Num +';
    if (keyId == LogicalKeyboardKey.numpadSubtract.keyId) return 'Num -';
    if (keyId == LogicalKeyboardKey.numpadMultiply.keyId) return 'Num *';
    if (keyId == LogicalKeyboardKey.numpadDivide.keyId) return 'Num /';
    if (keyId == LogicalKeyboardKey.numpad0.keyId) return 'Num 0';
    if (keyId == LogicalKeyboardKey.numpad1.keyId) return 'Num 1';
    if (keyId == LogicalKeyboardKey.numpad2.keyId) return 'Num 2';
    if (keyId == LogicalKeyboardKey.numpad3.keyId) return 'Num 3';
    if (keyId == LogicalKeyboardKey.numpad4.keyId) return 'Num 4';
    if (keyId == LogicalKeyboardKey.numpad5.keyId) return 'Num 5';
    if (keyId == LogicalKeyboardKey.numpad6.keyId) return 'Num 6';
    if (keyId == LogicalKeyboardKey.numpad7.keyId) return 'Num 7';
    if (keyId == LogicalKeyboardKey.numpad8.keyId) return 'Num 8';
    if (keyId == LogicalKeyboardKey.numpad9.keyId) return 'Num 9';
    if (keyId == LogicalKeyboardKey.bracketLeft.keyId) return '[';
    if (keyId == LogicalKeyboardKey.bracketRight.keyId) return ']';
    if (keyId == LogicalKeyboardKey.comma.keyId) return ',';
    if (keyId == LogicalKeyboardKey.period.keyId) return '.';
    if (keyId == LogicalKeyboardKey.slash.keyId) return '/';
    if (keyId == LogicalKeyboardKey.backslash.keyId) return r'\';
    if (keyId == LogicalKeyboardKey.semicolon.keyId) return ';';
    if (keyId == LogicalKeyboardKey.quote.keyId) return "'";
    if (keyId == LogicalKeyboardKey.backquote.keyId) return '`';

    final key = LogicalKeyboardKey.findKeyByKeyId(keyId);
    if (key != null) {
      final label = key.keyLabel.trim();
      if (label.isNotEmpty) {
        return label.length == 1 ? label.toUpperCase() : label;
      }
      final debugName = key.debugName;
      if (debugName != null && debugName.isNotEmpty) {
        return debugName;
      }
    }
    return '0x${keyId.toRadixString(16).toUpperCase()}';
  }

  Map<String, dynamic> toJson() => {
        'keyId': keyId,
        'ctrl': ctrl,
        'alt': alt,
        'shift': shift,
      };

  @override
  bool operator ==(Object other) {
    return other is KeyBinding &&
        other.keyId == keyId &&
        other.ctrl == ctrl &&
        other.alt == alt &&
        other.shift == shift;
  }

  @override
  int get hashCode => Object.hash(keyId, ctrl, alt, shift);
}

enum GamepadButton {
  dpadUp('十字键 ↑'),
  dpadDown('十字键 ↓'),
  dpadLeft('十字键 ←'),
  dpadRight('十字键 →'),
  a('A 键'),
  b('B 键'),
  x('X 键'),
  y('Y 键'),
  lb('LB'),
  rb('RB'),
  lt('LT'),
  rt('RT'),
  start('Menu 键'),
  back('View 键'),
  lStickClick('左摇杆按下'),
  rStickClick('右摇杆按下'),
  lStickUp('左摇杆 ↑'),
  lStickDown('左摇杆 ↓'),
  lStickLeft('左摇杆 ←'),
  lStickRight('左摇杆 →'),
  rStickUp('右摇杆 ↑'),
  rStickDown('右摇杆 ↓');

  const GamepadButton(this.displayLabel);

  final String displayLabel;
}

class InputControlConfig extends ChangeNotifier {
  InputControlConfig._() {
    _applyDefaults();
  }

  static final InputControlConfig instance = InputControlConfig._();

  static const double minDeadzone = 0.10;
  static const double maxDeadzone = 0.60;
  static const double minScrollSpeed = 0.4;
  static const double maxScrollSpeed = 2.5;

  bool _keyboardEnabled = true;
  bool _gamepadEnabled = true;
  double _stickDeadzone = 0.28;
  double _stickScrollSpeed = 1.0;
  int _repeatDelayMs = 320;
  int _repeatIntervalMs = 110;
  Map<InputAction, List<KeyBinding>> _keyBindings = {};
  Map<InputAction, GamepadButton?> _gamepadBindings = {};

  bool get keyboardEnabled => _keyboardEnabled;
  bool get gamepadEnabled => _gamepadEnabled;
  double get stickDeadzone => _stickDeadzone;
  double get stickScrollSpeed => _stickScrollSpeed;
  int get repeatDelayMs => _repeatDelayMs;
  int get repeatIntervalMs => _repeatIntervalMs;
  Map<InputAction, List<KeyBinding>> get keyBindings => _keyBindings;
  Map<InputAction, GamepadButton?> get gamepadBindings => _gamepadBindings;

  set keyboardEnabled(bool value) {
    if (_keyboardEnabled == value) return;
    _keyboardEnabled = value;
    notifyListeners();
    save();
  }

  set gamepadEnabled(bool value) {
    if (_gamepadEnabled == value) return;
    _gamepadEnabled = value;
    notifyListeners();
    save();
  }

  set stickDeadzone(double value) {
    final clamped = value.clamp(minDeadzone, maxDeadzone).toDouble();
    if (_stickDeadzone == clamped) return;
    _stickDeadzone = clamped;
    notifyListeners();
    save();
  }

  set stickScrollSpeed(double value) {
    final clamped = value.clamp(minScrollSpeed, maxScrollSpeed).toDouble();
    if (_stickScrollSpeed == clamped) return;
    _stickScrollSpeed = clamped;
    notifyListeners();
    save();
  }

  set repeatDelayMs(int value) {
    final clamped = value.clamp(100, 1000);
    if (_repeatDelayMs == clamped) return;
    _repeatDelayMs = clamped;
    notifyListeners();
    save();
  }

  set repeatIntervalMs(int value) {
    final clamped = value.clamp(30, 500);
    if (_repeatIntervalMs == clamped) return;
    _repeatIntervalMs = clamped;
    notifyListeners();
    save();
  }

  File? get _configFile {
    if (App.dataPath.isEmpty) return null;
    return File('${App.dataPath}/input_controls.json');
  }

  void _applyDefaults() {
    _keyboardEnabled = true;
    _gamepadEnabled = true;
    _stickDeadzone = 0.28;
    _stickScrollSpeed = 1.0;
    _repeatDelayMs = 320;
    _repeatIntervalMs = 110;
    _keyBindings = _defaultKeyBindings();
    _gamepadBindings = _defaultGamepadBindings();
  }

  static Map<InputAction, List<KeyBinding>> _defaultKeyBindings() => {
        InputAction.nextPage: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.arrowRight),
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.keyD),
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.space),
        ],
        InputAction.prevPage: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.arrowLeft),
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.keyA),
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.space, shift: true),
        ],
        InputAction.scrollDown: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.arrowDown),
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.keyS),
        ],
        InputAction.scrollUp: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.arrowUp),
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.keyW),
        ],
        InputAction.nextChapter: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.keyN),
        ],
        InputAction.prevChapter: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.keyP),
        ],
        InputAction.toggleToolbar: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.tab),
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.enter),
        ],
        InputAction.toggleFullscreen: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.f11),
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.f12),
        ],
        InputAction.zoomIn: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.equal),
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.numpadAdd),
        ],
        InputAction.zoomOut: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.minus),
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.numpadSubtract),
        ],
        InputAction.resetZoom: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.digit0),
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.numpad0),
        ],
        InputAction.openChapters: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.keyC),
        ],
        InputAction.exitReader: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.escape),
        ],
        InputAction.quickSwitcher: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.keyK, ctrl: true),
        ],
        InputAction.refreshCurrent: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.f5),
        ],
        InputAction.navigateBack: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.arrowLeft, alt: true),
        ],
        InputAction.nextTab: [
          KeyBinding.fromLogicalKey(LogicalKeyboardKey.tab, ctrl: true),
        ],
        InputAction.prevTab: [
          KeyBinding.fromLogicalKey(
            LogicalKeyboardKey.tab,
            ctrl: true,
            shift: true,
          ),
        ],
      };

  static Map<InputAction, GamepadButton?> _defaultGamepadBindings() => {
        InputAction.nextPage: GamepadButton.dpadRight,
        InputAction.prevPage: GamepadButton.dpadLeft,
        InputAction.scrollDown: GamepadButton.lStickDown,
        InputAction.scrollUp: GamepadButton.lStickUp,
        InputAction.nextChapter: GamepadButton.rt,
        InputAction.prevChapter: GamepadButton.lt,
        InputAction.toggleToolbar: GamepadButton.y,
        InputAction.toggleFullscreen: GamepadButton.back,
        InputAction.zoomIn: GamepadButton.rStickUp,
        InputAction.zoomOut: GamepadButton.rStickDown,
        InputAction.resetZoom: GamepadButton.rStickClick,
        InputAction.openChapters: GamepadButton.start,
        InputAction.exitReader: GamepadButton.b,
        InputAction.quickSwitcher: GamepadButton.y,
        InputAction.refreshCurrent: GamepadButton.x,
        InputAction.navigateBack: GamepadButton.b,
        InputAction.nextTab: GamepadButton.rb,
        InputAction.prevTab: GamepadButton.lb,
      };

  Future<void> load() async {
    final file = _configFile;
    if (file == null) return;
    try {
      if (!await file.exists()) return;
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;

      _keyboardEnabled = decoded['keyboardEnabled'] is bool
          ? decoded['keyboardEnabled'] as bool
          : true;
      _gamepadEnabled = decoded['gamepadEnabled'] is bool
          ? decoded['gamepadEnabled'] as bool
          : true;
      if (decoded['stickDeadzone'] is num) {
        _stickDeadzone = (decoded['stickDeadzone'] as num)
            .toDouble()
            .clamp(minDeadzone, maxDeadzone);
      }
      if (decoded['stickScrollSpeed'] is num) {
        _stickScrollSpeed = (decoded['stickScrollSpeed'] as num)
            .toDouble()
            .clamp(minScrollSpeed, maxScrollSpeed);
      }
      if (decoded['repeatDelayMs'] is num) {
        _repeatDelayMs =
            (decoded['repeatDelayMs'] as num).toInt().clamp(100, 1000);
      }
      if (decoded['repeatIntervalMs'] is num) {
        _repeatIntervalMs =
            (decoded['repeatIntervalMs'] as num).toInt().clamp(30, 500);
      }

      final defaultsKeys = _defaultKeyBindings();
      final rawKeys = decoded['keyBindings'];
      if (rawKeys is Map<String, dynamic>) {
        final nextKeys = <InputAction, List<KeyBinding>>{};
        for (final action in InputAction.values) {
          if (rawKeys.containsKey(action.name)) {
            final list = rawKeys[action.name];
            if (list is List) {
              nextKeys[action] = list
                  .whereType<Map>()
                  .map(
                    (item) => KeyBinding.fromJson(
                      Map<String, dynamic>.from(item),
                    ),
                  )
                  .where((b) => b.keyId != 0)
                  .toList();
            } else {
              nextKeys[action] = defaultsKeys[action] ?? <KeyBinding>[];
            }
          } else {
            nextKeys[action] = defaultsKeys[action] ?? <KeyBinding>[];
          }
        }
        _keyBindings = nextKeys;
      }

      final defaultsPad = _defaultGamepadBindings();
      final rawPad = decoded['gamepadBindings'];
      if (rawPad is Map<String, dynamic>) {
        final nextPad = <InputAction, GamepadButton?>{};
        for (final action in InputAction.values) {
          if (rawPad.containsKey(action.name)) {
            final name = rawPad[action.name];
            if (name == null) {
              nextPad[action] = null;
            } else if (name is String) {
              nextPad[action] = _parseGamepadButton(name);
            } else {
              nextPad[action] = defaultsPad[action];
            }
          } else {
            nextPad[action] = defaultsPad[action];
          }
        }
        _gamepadBindings = nextPad;
      }

      notifyListeners();
    } catch (_) {
      // Keep current/default values if config file is corrupted or unreadable.
    }
  }

  static GamepadButton? _parseGamepadButton(String name) {
    for (final b in GamepadButton.values) {
      if (b.name == name) return b;
    }
    return null;
  }

  Future<void> save() async {
    final file = _configFile;
    if (file == null) return;
    try {
      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      final payload = <String, dynamic>{
        'keyboardEnabled': _keyboardEnabled,
        'gamepadEnabled': _gamepadEnabled,
        'stickDeadzone': _stickDeadzone,
        'stickScrollSpeed': _stickScrollSpeed,
        'repeatDelayMs': _repeatDelayMs,
        'repeatIntervalMs': _repeatIntervalMs,
        'keyBindings': {
          for (final entry in _keyBindings.entries)
            entry.key.name: entry.value.map((b) => b.toJson()).toList(),
        },
        'gamepadBindings': {
          for (final entry in _gamepadBindings.entries)
            entry.key.name: entry.value?.name,
        },
      };
      await file.writeAsString(jsonEncode(payload));
    } catch (_) {
      // Persistence failures should not crash the app.
    }
  }

  InputAction? matchKeyEvent(KeyEvent event, {required bool inReader}) {
    if (!_keyboardEnabled) return null;
    for (final action in InputAction.values) {
      if (action.isReaderAction != inReader) continue;
      final bindings = _keyBindings[action];
      if (bindings == null || bindings.isEmpty) continue;
      for (final binding in bindings) {
        if (binding.matches(event)) {
          return action;
        }
      }
    }
    return null;
  }

  InputAction? matchGamepadButton(
    GamepadButton button, {
    required bool inReader,
  }) {
    if (!_gamepadEnabled) return null;
    for (final action in InputAction.values) {
      if (action.isReaderAction != inReader) continue;
      if (_gamepadBindings[action] == button) {
        return action;
      }
    }
    return null;
  }

  InputAction? findKeyConflict(InputAction targetAction, KeyBinding binding) {
    for (final action in InputAction.values) {
      if (action == targetAction) continue;
      if (action.isReaderAction != targetAction.isReaderAction) continue;
      final list = _keyBindings[action];
      if (list != null && list.contains(binding)) {
        return action;
      }
    }
    return null;
  }

  InputAction? findGamepadConflict(
    InputAction targetAction,
    GamepadButton button,
  ) {
    for (final action in InputAction.values) {
      if (action == targetAction) continue;
      if (action.isReaderAction != targetAction.isReaderAction) continue;
      if (_gamepadBindings[action] == button) {
        return action;
      }
    }
    return null;
  }

  void setPrimaryKey(InputAction action, KeyBinding? binding) {
    if (binding == null) {
      _keyBindings[action] = <KeyBinding>[];
    } else {
      final existing = _keyBindings[action] ?? const <KeyBinding>[];
      final rest = existing.length > 1
          ? existing.sublist(1).where((b) => b != binding).toList()
          : <KeyBinding>[];
      _keyBindings[action] = <KeyBinding>[binding, ...rest];
    }
    notifyListeners();
    save();
  }

  void setKeyBindings(InputAction action, List<KeyBinding> bindings) {
    final deduped = <KeyBinding>[];
    for (final b in bindings) {
      if (!deduped.contains(b)) {
        deduped.add(b);
      }
    }
    _keyBindings[action] = deduped;
    notifyListeners();
    save();
  }

  void setGamepadButton(InputAction action, GamepadButton? button) {
    _gamepadBindings[action] = button;
    notifyListeners();
    save();
  }

  void resetDefaults() {
    _applyDefaults();
    notifyListeners();
    save();
  }
}
