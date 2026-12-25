part of 'comic_reading_page.dart';

const _kMaxTapOffset = 4.0;

/// Control scroll when readingMethod is [ReadingMethod.topToBottomContinuously]
/// and the image has been enlarge
class ScrollManager {
  ComicReadingPageLogic logic;

  ScrollManager(this.logic);

  Offset? tapLocation;

  int? startTime;

  Offset? moveOffset;

  int get fingers => TapController.fingers;

  void tapDown(PointerDownEvent details) {
    moveOffset = Offset.zero;
    startTime = DateTime.now().millisecondsSinceEpoch;
    var logic = StateController.find<ComicReadingPageLogic>();
    var temp = logic.noScroll;
    logic.noScroll = fingers >= 2;
    if (temp != logic.noScroll) {
      logic.update();
    }
  }

  void tapUp(PointerUpEvent details) {
    var logic = StateController.find<ComicReadingPageLogic>();
    var temp = logic.noScroll;
    logic.noScroll = fingers >= 2;
    if (temp != logic.noScroll) {
      logic.update();
    }
    tapLocation = null;

    if (moveOffset != null && moveOffset != Offset.zero && startTime != null) {
      if (moveOffset!.dx * moveOffset!.dx + moveOffset!.dy * moveOffset!.dy >
          400) {
        final dt = (DateTime.now().millisecondsSinceEpoch - startTime!)
            .clamp(1, 1000000)
            .toDouble();
        final offset = moveOffset! / dt * 100;
        logic.photoViewController.animatePosition?.call(
            logic.photoViewController.position,
            logic.photoViewController.position + offset);
      }
    }
    moveOffset = null;
    startTime = null;
  }

  /// handle pointer move event
  void addOffset(Offset value) {
    if (((logic.photoViewController.scale ?? 1.0) - 1.0).abs() <= 0.02) {
      // 未放大时列表自身负责滚动, 到达章节边界后继续拖动则直接切章。
      if (value.dy < 0 && logic.isAtChapterEnd) {
        logic.jumpToNextChapter();
      } else if (value.dy > 0 && logic.isAtChapterStart) {
        logic.jumpToLastChapter(jumpToLast: true);
      }
      return;
    }
    if (moveOffset != null) {
      moveOffset = moveOffset! + value;
    }
    if (logic.scrollController.offset !=
            logic.scrollController.position.maxScrollExtent &&
        logic.scrollController.offset !=
            logic.scrollController.position.minScrollExtent) {
      value = Offset(value.dx, 0);
    }
    logic.photoViewController
        .updateMultiple(position: logic.photoViewController.position + value);
    return;
  }
}

class _TapDownPointer {
  int id;
  Offset offset;

  double getDistance() {
    return offset.dx * offset.dx + offset.dy * offset.dy;
  }

  _TapDownPointer(this.id) : offset = const Offset(0, 0);
}

class TapController {
  static Offset? _tapOffset;

  static DateTime lastScrollTime = DateTime(2023);

  static bool ignoreNextTap = false;

  static bool longTimePressScale = false;

  static _TapDownPointer? _tapDownPointer;

  static void Function(PointerUpEvent event)? onTapUpReplacement;

  static final Set<int> _activePointers = <int>{};

  static int get fingers => _activePointers.length;

  static void onTapCancel(PointerCancelEvent event) {
    _activePointers.remove(event.pointer);
  }

  static void onTapDown(PointerDownEvent event) {
    if (event.buttons == kSecondaryMouseButton) {
      handleSecondaryTapUp(event);
      return;
    }
    _activePointers.add(event.pointer);
    if (ignoreNextTap) {
      ignoreNextTap = false;
      return;
    }
    var logic = StateController.findOrNull<ComicReadingPageLogic>();
    if (logic == null) return;

    if (appdata.settings[55] == "1") {
      _tapDownPointer = _TapDownPointer(event.pointer);
      Future.delayed(const Duration(milliseconds: 300), () {
        if (event.pointer == _tapDownPointer?.id &&
            StateController.findOrNull<ComicReadingPageLogic>() != null) {
          onTapUpReplacement = _handleLongPressEnd;
          _handleLongPressStart(event.position);
        }
      });
    } else if (appdata.appSettings.readerLongTapMenu) {
      _tapDownPointer = _TapDownPointer(event.pointer);
      Future.delayed(const Duration(milliseconds: 500), () {
        if (event.pointer == _tapDownPointer?.id &&
            StateController.findOrNull<ComicReadingPageLogic>() != null) {
          _tapDownPointer = null;
          _tapOffset = null;
          handleSecondaryTapUp(event);
        }
      });
    }

    if (logic.readingMethod == ReadingMethod.topToBottomContinuously) {
      logic.scrollManager?.tapDown(event);
    }

    final globalCtx = App.globalContext;
    if (logic.tools &&
        globalCtx != null &&
        (event.position.dy < MediaQuery.paddingOf(globalCtx).top + 50 ||
            MediaQuery.sizeOf(globalCtx).height - event.position.dy <
                105 + MediaQuery.paddingOf(globalCtx).bottom)) {
      return;
    }

    if (!logic.scrollController.hasClients) {
      _tapOffset = event.position;
    } else if (logic.scrollController.hasClients &&
        (DateTime.now() - lastScrollTime).inMilliseconds > 50) {
      _tapOffset = event.position;
    }
  }

  static void Function(PointerUpEvent detail)? _doubleClickRecognizer;

  static void handleSecondaryTapUp(PointerDownEvent detail) {
    if (!appdata.appSettings.readerLongTapMenu) return;
    final ctx = App.globalContext;
    final logic = StateController.findOrNull<ComicReadingPageLogic>();
    if (ctx == null || logic == null) return;
    PopupMenuItem<void> menuItem({
      required IconData icon,
      required String label,
      required VoidCallback onTap,
    }) {
      return PopupMenuItem<void>(
        onTap: onTap,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18),
            const SizedBox(width: 10),
            Text(label),
          ],
        ),
      );
    }

    final overlay =
        Overlay.maybeOf(ctx)?.context.findRenderObject() as RenderBox?;
    final overlaySize = overlay?.size ?? MediaQuery.sizeOf(ctx);
    showMenu<void>(
      context: ctx,
      position: RelativeRect.fromLTRB(
        detail.position.dx,
        detail.position.dy,
        (overlaySize.width - detail.position.dx).clamp(0.0, overlaySize.width),
        (overlaySize.height - detail.position.dy)
            .clamp(0.0, overlaySize.height),
      ),
      items: [
        if (logic.data.hasEp)
          menuItem(
            icon: Icons.library_books_outlined,
            label: "章节".tl,
            onTap: logic.openEpsView,
          ),
        menuItem(
          icon: appdata.appSettings.readerCropBorders
              ? Icons.crop
              : Icons.crop_free,
          label: appdata.appSettings.readerCropBorders
              ? "关闭裁剪边缘".tl
              : "裁剪边缘".tl,
          onTap: () {
            appdata.appSettings.readerCropBorders =
                !appdata.appSettings.readerCropBorders;
            appdata.updateSettings();
            logic.update();
          },
        ),
        if (logic.saveCurrentImageCallback != null)
          menuItem(
            icon: Icons.download_outlined,
            label: "保存图片".tl,
            onTap: logic.saveCurrentImageCallback!,
          ),
        if (logic.saveTranslatedCallback != null)
          menuItem(
            icon: Icons.translate,
            label: '保存译图',
            onTap: logic.saveTranslatedCallback!,
          ),
        if (logic.exportTranslatedCallback != null)
          menuItem(
            icon: Icons.collections_outlined,
            label: '保存当前章节已翻译图片',
            onTap: logic.exportTranslatedCallback!,
          ),
        if (logic.shareCurrentImageCallback != null)
          menuItem(
            icon: Icons.share_outlined,
            label: "分享".tl,
            onTap: logic.shareCurrentImageCallback!,
          ),
        menuItem(
          icon: Icons.settings_outlined,
          label: "设置".tl,
          onTap: () => showSettings(ctx),
        ),
        if (App.isDesktop)
          menuItem(
            icon: logic.isFullScreen
                ? Icons.fullscreen_exit
                : Icons.fullscreen,
            label: logic.isFullScreen ? "退出全屏".tl : "全屏".tl,
            onTap: logic.fullscreen,
          ),
        menuItem(
          icon: Icons.exit_to_app,
          label: "退出".tl,
          onTap: () => App.globalBack(),
        ),
      ],
    );
  }

  static void onTapUp(PointerUpEvent detail) async {
    _activePointers.remove(detail.pointer);
    if (onTapUpReplacement != null) {
      onTapUpReplacement!(detail);
      onTapUpReplacement = null;
      return;
    }

    var logic = StateController.findOrNull<ComicReadingPageLogic>();
    if (logic == null) return;

    _tapDownPointer = null;

    if (logic.readingMethod == ReadingMethod.topToBottomContinuously) {
      logic.scrollManager?.tapUp(detail);
    }

    if (_tapOffset != null) {
      var distance = (detail.position - _tapOffset!).distanceSquared;
      if (distance > _kMaxTapOffset || distance < -_kMaxTapOffset) {
        return;
      }
      _tapOffset = null;
    } else {
      return;
    }

    if (appdata.settings[49] == "1") {
      if (_doubleClickRecognizer == null) {
        bool flag = false;
        _doubleClickRecognizer = (another) {
          var d = detail.delta - another.delta;
          if (d.dx.abs() < 30 && d.dy.abs() < 30) {
            flag = true;
          }
        };
        await Future.delayed(const Duration(milliseconds: 200));
        _doubleClickRecognizer = null;
        if (flag &&
            StateController.findOrNull<ComicReadingPageLogic>() != null) {
          _handleDoubleClick(detail.position);
          return;
        }
      } else {
        _doubleClickRecognizer!.call(detail);
        return;
      }
    }

    final globalCtx = App.globalContext;
    if (globalCtx != null &&
        StateController.findOrNull<ComicReadingPageLogic>() != null) {
      _handleClick(detail, logic, globalCtx);
    }
  }

  static void onPointerMove(PointerMoveEvent event) {
    final logic = StateController.findOrNull<ComicReadingPageLogic>();
    if (logic == null) return;
    if (event.pointer == _tapDownPointer?.id) {
      _tapDownPointer!.offset += event.delta;
      if (_tapDownPointer!.getDistance() > 1) {
        _tapDownPointer = null;
      }
    }
    if (logic.readingMethod == ReadingMethod.topToBottomContinuously &&
        logic.scrollManager != null &&
        logic.scrollManager!.fingers != 2) {
      logic.scrollManager!.addOffset(event.delta);
    }
  }

  static void _handleClick(PointerUpEvent detail, ComicReadingPageLogic logic,
      BuildContext context) {
    if (logic.isOnChapterCommentsPage) {
      logic.tools = !logic.tools;
      logic.update(["ToolBar", "Cursor"]);
      _setReaderSystemUi(showBars: logic.tools);
      return;
    }
    bool flag = false;
    bool flag2 = false;
    final range = int.parse(appdata.settings[40]) / 100;
    final viewportSize = MediaQuery.sizeOf(context);
    if (appdata.settings[0] == "1" && !logic.tools) {
      void updatePageWithSetting(bool next) {
        if (appdata.settings[70] == "1") {
          next = !next;
        }
        next ? logic.jumpToNextPage() : logic.jumpToLastPage();
      }

      switch (logic.readingMethod) {
        case ReadingMethod.leftToRight:
        case ReadingMethod.twoPage:
          detail.position.dx > viewportSize.width * (1 - range)
              ? updatePageWithSetting(true)
              : flag = true;
          detail.position.dx < viewportSize.width * range
              ? updatePageWithSetting(false)
              : flag2 = true;
          break;
        case ReadingMethod.rightToLeft:
        case ReadingMethod.twoPageReversed:
          detail.position.dx > viewportSize.width * (1 - range)
              ? updatePageWithSetting(false)
              : flag = true;
          detail.position.dx < viewportSize.width * range
              ? updatePageWithSetting(true)
              : flag2 = true;
          break;
        case ReadingMethod.topToBottom:
          detail.position.dy > viewportSize.height * (1 - range)
              ? updatePageWithSetting(true)
              : flag = true;
          detail.position.dy < viewportSize.height * range
              ? updatePageWithSetting(false)
              : flag2 = true;
          break;
        case ReadingMethod.topToBottomContinuously:
          detail.position.dy > viewportSize.height * (1 - range)
              ? logic.jumpToNextPage()
              : flag = true;
          detail.position.dy < viewportSize.height * range
              ? logic.jumpToLastPage()
              : flag2 = true;
          break;
      }
    } else {
      flag = flag2 = true;
    }
    if (flag && flag2) {
      logic.tools = !logic.tools;
      logic.update(["ToolBar", "Cursor"]);
      _setReaderSystemUi(showBars: logic.tools);
    }
  }

  static void _handleDoubleClick(Offset position) async {
    if (!appdata.appSettings.readerPinchZoom) return;
    var logic = StateController.find<ComicReadingPageLogic>();
    if (logic.photoViewControllers.isEmpty) return;
    var controller = logic.photoViewController;
    final initial = controller.getInitialScale?.call();
    if (controller.scale == null || initial == null) {
      return;
    }
    if (!logic.readingMethod.useComicImage) {
      controller.onDoubleClick?.call();
      return;
    }
    double target;
    if ((controller.scale! - initial).abs() > 0.02) {
      target = initial;
    } else {
      target = initial * 1.75;
    }
    var size = MediaQuery.sizeOf(App.globalContext!);
    controller.animateScale?.call(target,
        Offset(size.width / 2 - position.dx, size.height / 2 - position.dy));
  }

  static void _handleLongPressStart(Offset position) {
    if (!appdata.appSettings.readerPinchZoom) return;
    var logic = StateController.find<ComicReadingPageLogic>();
    if (logic.photoViewControllers.isEmpty) return;
    var controller = logic.photoViewController;
    final initial = controller.getInitialScale?.call();
    if (controller.scale == null || initial == null) {
      return;
    }
    if ((controller.scale! - initial).abs() > 0.02) {
      return;
    }
    final target = initial * (logic.effectiveIsTwoPage ? 2.0 : 1.75);
    var size = MediaQuery.sizeOf(App.globalContext!);
    controller.animateScale?.call(target,
        Offset(size.width / 2 - position.dx, size.height / 2 - position.dy));
    controller.updateState?.call(null);
  }

  static void _handleLongPressEnd(PointerUpEvent event) {
    var logic = StateController.find<ComicReadingPageLogic>();
    if (logic.photoViewControllers.isEmpty) return;
    var controller = logic.photoViewController;
    final initial = controller.getInitialScale?.call();
    if (controller.scale == null || initial == null) {
      return;
    }
    if ((controller.scale! - initial).abs() <= 0.02) {
      return;
    }
    controller.animateScale?.call(initial);
    controller.updateState?.call(null);
  }
}
