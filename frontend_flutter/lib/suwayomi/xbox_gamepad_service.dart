import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import 'suwayomi_input_config.dart';

final class _XInputGamepad extends Struct {
  @Uint16()
  external int wButtons;

  @Uint8()
  external int bLeftTrigger;

  @Uint8()
  external int bRightTrigger;

  @Int16()
  external int sThumbLX;

  @Int16()
  external int sThumbLY;

  @Int16()
  external int sThumbRX;

  @Int16()
  external int sThumbRY;
}

final class _XInputState extends Struct {
  @Uint32()
  external int dwPacketNumber;

  external _XInputGamepad gamepad;
}

typedef _XInputGetStateNative = Uint32 Function(
  Uint32 dwUserIndex,
  Pointer<_XInputState> pState,
);
typedef _XInputGetStateDart = int Function(
  int dwUserIndex,
  Pointer<_XInputState> pState,
);

class GamepadAnalogEvent {
  const GamepadAnalogEvent({
    required this.leftX,
    required this.leftY,
    required this.rightX,
    required this.rightY,
  });

  final double leftX;
  final double leftY;
  final double rightX;
  final double rightY;

  bool get isZero => leftX == 0 && leftY == 0 && rightX == 0 && rightY == 0;
}

class XboxGamepadService {
  XboxGamepadService._();

  static final XboxGamepadService instance = XboxGamepadService._();

  static const int _kErrorSuccess = 0;
  static const int _kTriggerThreshold = 110;
  static const int _kPollIntervalMs = 16;

  static const int _kBtnDpadUp = 0x0001;
  static const int _kBtnDpadDown = 0x0002;
  static const int _kBtnDpadLeft = 0x0004;
  static const int _kBtnDpadRight = 0x0008;
  static const int _kBtnStart = 0x0010;
  static const int _kBtnBack = 0x0020;
  static const int _kBtnLeftThumb = 0x0040;
  static const int _kBtnRightThumb = 0x0080;
  static const int _kBtnLeftShoulder = 0x0100;
  static const int _kBtnRightShoulder = 0x0200;
  static const int _kBtnA = 0x1000;
  static const int _kBtnB = 0x2000;
  static const int _kBtnX = 0x4000;
  static const int _kBtnY = 0x8000;

  final ValueNotifier<bool> connected = ValueNotifier<bool>(false);
  final ValueNotifier<int> connectedCount = ValueNotifier<int>(0);

  final StreamController<GamepadButton> _buttonController =
      StreamController<GamepadButton>.broadcast();
  final StreamController<GamepadAnalogEvent> _analogController =
      StreamController<GamepadAnalogEvent>.broadcast();

  Stream<GamepadButton> get onButton => _buttonController.stream;
  Stream<GamepadAnalogEvent> get onAnalog => _analogController.stream;

  void Function(GamepadButton button)? captureCallback;
  bool get isCapturing => captureCallback != null;

  bool _loadAttempted = false;
  _XInputGetStateDart? _xinputGetState;
  Pointer<_XInputState>? _statePtr;

  bool _started = false;
  bool _disposed = false;
  Timer? _pollTimer;
  final Stopwatch _clock = Stopwatch();
  Set<GamepadButton> _previousPressed = <GamepadButton>{};
  final Map<GamepadButton, int> _nextRepeatAtMs = <GamepadButton, int>{};
  bool _lastAnalogWasNonZero = false;

  bool get isSupported => Platform.isWindows && _ensureLoaded();

  bool _ensureLoaded() {
    if (!Platform.isWindows) return false;
    if (_xinputGetState != null) return true;
    if (_loadAttempted) return false;
    _loadAttempted = true;

    const candidates = <String>[
      'xinput1_4.dll',
      'xinput9_1_0.dll',
      'xinput1_3.dll',
    ];
    for (final dll in candidates) {
      try {
        final lib = DynamicLibrary.open(dll);
        _xinputGetState = lib.lookupFunction<_XInputGetStateNative,
            _XInputGetStateDart>('XInputGetState');
        return true;
      } catch (_) {
        // Try next XInput DLL version.
      }
    }
    return false;
  }

  void start() {
    if (_disposed || _started) return;
    _started = true;
    InputControlConfig.instance.addListener(_onConfigChanged);
    _syncPollingState();
  }

  void stop() {
    if (!_started) return;
    _started = false;
    InputControlConfig.instance.removeListener(_onConfigChanged);
    _stopTimer();
    _resetTransientState();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    stop();
    captureCallback = null;
    if (_statePtr != null) {
      calloc.free(_statePtr!);
      _statePtr = null;
    }
    _buttonController.close();
    _analogController.close();
    connected.dispose();
    connectedCount.dispose();
  }

  void _onConfigChanged() {
    if (!_started || _disposed) return;
    _syncPollingState();
  }

  void _syncPollingState() {
    if (!InputControlConfig.instance.gamepadEnabled) {
      _stopTimer();
      _resetTransientState();
      return;
    }
    if (!_ensureLoaded()) return;
    _statePtr ??= calloc<_XInputState>();
    if (!_clock.isRunning) {
      _clock.start();
    }
    _pollTimer ??= Timer.periodic(
      const Duration(milliseconds: _kPollIntervalMs),
      (_) => _poll(),
    );
  }

  void _stopTimer() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void _resetTransientState() {
    _previousPressed = <GamepadButton>{};
    _nextRepeatAtMs.clear();
    if (_lastAnalogWasNonZero) {
      _lastAnalogWasNonZero = false;
      if (!_analogController.isClosed) {
        _analogController.add(
          const GamepadAnalogEvent(leftX: 0, leftY: 0, rightX: 0, rightY: 0),
        );
      }
    }
    if (connectedCount.value != 0) connectedCount.value = 0;
    if (connected.value) connected.value = false;
  }

  void _poll() {
    if (_disposed) return;
    final config = InputControlConfig.instance;
    if (!config.gamepadEnabled) return;
    final getState = _xinputGetState;
    final statePtr = _statePtr;
    if (getState == null || statePtr == null) return;

    final deadzone = config.stickDeadzone;
    int activeCount = 0;
    final currentPressed = <GamepadButton>{};

    double analogLeftX = 0;
    double analogLeftY = 0;
    double analogRightX = 0;
    double analogRightY = 0;
    bool analogPicked = false;

    for (int slot = 0; slot < 4; slot++) {
      final result = getState(slot, statePtr);
      if (result != _kErrorSuccess) continue;
      activeCount++;

      final pad = statePtr.ref.gamepad;
      final buttons = pad.wButtons;

      if ((buttons & _kBtnDpadUp) != 0) {
        currentPressed.add(GamepadButton.dpadUp);
      }
      if ((buttons & _kBtnDpadDown) != 0) {
        currentPressed.add(GamepadButton.dpadDown);
      }
      if ((buttons & _kBtnDpadLeft) != 0) {
        currentPressed.add(GamepadButton.dpadLeft);
      }
      if ((buttons & _kBtnDpadRight) != 0) {
        currentPressed.add(GamepadButton.dpadRight);
      }
      if ((buttons & _kBtnStart) != 0) {
        currentPressed.add(GamepadButton.start);
      }
      if ((buttons & _kBtnBack) != 0) {
        currentPressed.add(GamepadButton.back);
      }
      if ((buttons & _kBtnLeftThumb) != 0) {
        currentPressed.add(GamepadButton.lStickClick);
      }
      if ((buttons & _kBtnRightThumb) != 0) {
        currentPressed.add(GamepadButton.rStickClick);
      }
      if ((buttons & _kBtnLeftShoulder) != 0) {
        currentPressed.add(GamepadButton.lb);
      }
      if ((buttons & _kBtnRightShoulder) != 0) {
        currentPressed.add(GamepadButton.rb);
      }
      if ((buttons & _kBtnA) != 0) {
        currentPressed.add(GamepadButton.a);
      }
      if ((buttons & _kBtnB) != 0) {
        currentPressed.add(GamepadButton.b);
      }
      if ((buttons & _kBtnX) != 0) {
        currentPressed.add(GamepadButton.x);
      }
      if ((buttons & _kBtnY) != 0) {
        currentPressed.add(GamepadButton.y);
      }

      if (pad.bLeftTrigger > _kTriggerThreshold) {
        currentPressed.add(GamepadButton.lt);
      }
      if (pad.bRightTrigger > _kTriggerThreshold) {
        currentPressed.add(GamepadButton.rt);
      }

      final lx = _normalizeAxis(pad.sThumbLX, deadzone);
      final ly = _normalizeAxis(pad.sThumbLY, deadzone);
      final rx = _normalizeAxis(pad.sThumbRX, deadzone);
      final ry = _normalizeAxis(pad.sThumbRY, deadzone);

      if (ly > 0) currentPressed.add(GamepadButton.lStickUp);
      if (ly < 0) currentPressed.add(GamepadButton.lStickDown);
      if (lx < 0) currentPressed.add(GamepadButton.lStickLeft);
      if (lx > 0) currentPressed.add(GamepadButton.lStickRight);
      if (ry > 0) currentPressed.add(GamepadButton.rStickUp);
      if (ry < 0) currentPressed.add(GamepadButton.rStickDown);

      if (!analogPicked && (lx != 0 || ly != 0 || rx != 0 || ry != 0)) {
        analogLeftX = lx;
        analogLeftY = ly;
        analogRightX = rx;
        analogRightY = ry;
        analogPicked = true;
      }
    }

    if (connectedCount.value != activeCount) {
      connectedCount.value = activeCount;
    }
    final isConnected = activeCount > 0;
    if (connected.value != isConnected) {
      connected.value = isConnected;
    }

    final nowMs = _clock.elapsedMilliseconds;
    final delayMs = config.repeatDelayMs;
    final intervalMs = config.repeatIntervalMs;

    for (final button in currentPressed) {
      if (!_previousPressed.contains(button)) {
        _nextRepeatAtMs[button] = nowMs + delayMs;
        final capture = captureCallback;
        if (capture != null) {
          capture(button);
        } else if (!_buttonController.isClosed) {
          _buttonController.add(button);
        }
      } else if (captureCallback == null) {
        final nextAt = _nextRepeatAtMs[button];
        if (nextAt != null && nowMs >= nextAt) {
          _nextRepeatAtMs[button] = nowMs + intervalMs;
          if (!_buttonController.isClosed) {
            _buttonController.add(button);
          }
        }
      }
    }

    _nextRepeatAtMs.removeWhere((button, _) => !currentPressed.contains(button));
    _previousPressed = currentPressed;

    if (captureCallback == null && !_analogController.isClosed) {
      if (analogPicked) {
        _lastAnalogWasNonZero = true;
        _analogController.add(
          GamepadAnalogEvent(
            leftX: analogLeftX,
            leftY: analogLeftY,
            rightX: analogRightX,
            rightY: analogRightY,
          ),
        );
      } else if (_lastAnalogWasNonZero) {
        _lastAnalogWasNonZero = false;
        _analogController.add(
          const GamepadAnalogEvent(leftX: 0, leftY: 0, rightX: 0, rightY: 0),
        );
      }
    }
  }

  static double _normalizeAxis(int raw, double deadzone) {
    final normalized = (raw < 0 ? raw / 32768.0 : raw / 32767.0).clamp(-1.0, 1.0);
    final absVal = normalized.abs();
    if (absVal <= deadzone) return 0.0;
    final rescaled = ((absVal - deadzone) / (1.0 - deadzone)).clamp(0.0, 1.0);
    return normalized < 0 ? -rescaled : rescaled;
  }
}
