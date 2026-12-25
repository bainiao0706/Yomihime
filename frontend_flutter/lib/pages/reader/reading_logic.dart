part of 'comic_reading_page.dart';

extension PageControllerExtension on PageController {
  void animatedJumpToPage(int page) {
    final current = this.page?.round() ?? 0;
    if ((current - page).abs() > 1) {
      jumpToPage(page > current ? page - 1 : page + 1);
    }
    animateToPage(page,
        duration: const Duration(milliseconds: 300), curve: Curves.ease);
  }

  void jumpByDeviceType(int page) {
    if (StateController.find<ComicReadingPageLogic>().mouseScroll ||
        !appdata.appSettings.readerPageTurnAnimation) {
      jumpToPage(page);
    } else {
      animatedJumpToPage(page);
    }
  }
}

class ComicReadingPageLogic extends StateController {
  ///控制页面, 用于非从上至下(连续)阅读方式
  late PageController pageController;

  ///用于从上至下(连续)阅读方式, 跳转至指定项目
  var itemScrollController = ItemScrollController();

  ///用于从上至下(连续)阅读方式, 获取当前滚动到的元素的序号
  var itemScrollListener = ItemPositionsListener.create();

  ///用于从上至下(连续)阅读方式, 控制滚动
  var scrollController = ScrollController(keepScrollOffset: true);

  int get _activePhotoViewKey {
    if (readingMethod == ReadingMethod.topToBottomContinuously) return 0;
    if (effectiveIsTwoPage) {
      if (pageController.hasClients && pageController.page != null) {
        return pageController.page!.round();
      }
      return twoPageIndexFor(index);
    }
    return index;
  }

  /// 双页模式下因竖屏视口自动临时切换为单页（不修改用户保存的设置）。
  bool autoSinglePageInPortrait = false;

  /// 当前实际是否以双页跨页方式渲染。
  bool get effectiveIsTwoPage =>
      readingMethod.isTwoPage && !autoSinglePageInPortrait;

  /// 当前实际生效的渲染阅读模式（竖屏双页自动降级为同方向单页）。
  ReadingMethod get effectiveReadingMethod {
    final method = readingMethod;
    if (method.isTwoPage && autoSinglePageInPortrait) {
      return method == ReadingMethod.twoPageReversed
          ? ReadingMethod.rightToLeft
          : ReadingMethod.leftToRight;
    }
    return method;
  }

  int _loadRequestSeq = 0;
  int? _activeLoadRequestId;
  int? _loadingEpisode;
  int? _resumeAnchor;

  void _invalidatePendingLoad() {
    data.invalidateEpisodeLoad();
    _loadRequestSeq++;
    _activeLoadRequestId = null;
    _loadingEpisode = null;
    errorMessage = null;
  }

  /// 开始一个章节加载请求；若同一章节已有进行中的请求则返回 null（去重）。
  int? beginEpisodeLoad(int ep) {
    if (_disposed) return null;
    if (_activeLoadRequestId != null && _loadingEpisode == ep) {
      return null;
    }
    final requestId = ++_loadRequestSeq;
    _activeLoadRequestId = requestId;
    _loadingEpisode = ep;
    _resumeAnchor = null;
    urls = [];
    errorMessage = null;
    return requestId;
  }

  bool isCurrentEpisodeLoad(int requestId, int ep) {
    return !_disposed &&
        _activeLoadRequestId == requestId &&
        _loadingEpisode == ep &&
        order == ep;
  }

  bool isCurrentEpisodeFrame(int requestId, int ep) {
    return !_disposed && _loadRequestSeq == requestId && order == ep;
  }

  /// 提交当前加载请求的结果；若请求已过期或已销毁则返回 false。
  bool finishEpisodeLoad(
    int requestId,
    int ep,
    Res<List<String>> res, {
    int? resumePage,
    void Function(void Function())? schedulePostFrame,
  }) {
    if (!isCurrentEpisodeLoad(requestId, ep)) {
      return false;
    }
    _activeLoadRequestId = null;
    _loadingEpisode = null;
    final shouldJumpToLast = jumpToLastPageOnChapterLoad;
    jumpToLastPageOnChapterLoad = false;
    if (res.error) {
      errorMessage = res.errorMessage;
    } else {
      errorMessage = null;
      urls = res.data;
      if (resumePage != null && !shouldJumpToLast) {
        applyResumePage(resumePage);
      }
    }
    isLoading = false;
    update();
    if (shouldJumpToLast && !res.error && urls.isNotEmpty) {
      final schedule = schedulePostFrame ??
          (cb) => WidgetsBinding.instance.addPostFrameCallback((_) => cb());
      schedule(() {
        if (!isCurrentEpisodeFrame(requestId, ep) || urls.isEmpty) {
          return;
        }
        jumpToPage(urls.length);
      });
    }
    return true;
  }

  void applyResumePage(int page) {
    if (urls.isEmpty) return;
    _index = page.clamp(1, urls.length);
    _resumeAnchor = _index;
    haveUsedInitialPage = true;
    if (readingMethod != ReadingMethod.topToBottomContinuously) {
      replacePageController(effectiveIsTwoPage ? twoPageIndexFor(index) : index);
    }
  }

  void reportReadingProgress({required bool immediate}) {
    if (index < 1 || index > urls.length) return;
    // A cover or the second image of a spread has no following page on screen.
    final nextPageVisible = effectiveIsTwoPage &&
        index < urls.length &&
        twoPageIndexFor(index) == twoPageIndexFor(index + 1);
    final anchor = _resumeAnchor;
    final progressPage = anchor != null && nextPageVisible && index + 1 == anchor
        ? anchor : index;
    if (progressPage != anchor) _resumeAnchor = null;
    data.onReadingProgress(order, progressPage, urls.length,
        immediate: immediate, isTwoPage: nextPageVisible);
  }

  int twoPageIndexFor(int imageIndex) {
    return singlePageForFirstScreen
        ? imageIndex ~/ 2 + 1
        : (imageIndex + 1) ~/ 2;
  }

  /// 根据当前视口宽高比（带滞后区间）自动切换双页/竖屏单页。
  bool updatePortraitAdaptation(double width, double height) {
    if (_disposed || width <= 0 || height <= 0) {
      return false;
    }
    if (!readingMethod.isTwoPage) {
      if (autoSinglePageInPortrait) {
        autoSinglePageInPortrait = false;
      }
      return false;
    }
    final aspect = width / height;
    final bool next;
    if (!autoSinglePageInPortrait && aspect < 0.85) {
      next = true;
    } else if (autoSinglePageInPortrait && aspect > 0.92) {
      next = false;
    } else {
      return false;
    }
    autoSinglePageInPortrait = next;
    final maxIdx = urls.isEmpty ? 1 : urls.length;
    final preservedIndex = index.clamp(1, maxIdx);
    clearPhotoViewControllers();
    final targetPage =
        effectiveIsTwoPage ? twoPageIndexFor(preservedIndex) : preservedIndex;
    replacePageController(targetPage);
    update(["ToolBar"]);
    update();
    return true;
  }

  bool _disposed = false;

  /// 当前会话临时覆盖的阅读模式（如自动检测到长条漫时仅本会话生效，不修改全局 settings[9]）
  ReadingMethod? sessionReadingMethod;

  void activateSessionWebtoonMode() {
    if (_disposed || readingMethod == ReadingMethod.topToBottomContinuously) {
      return;
    }
    final target = index;
    sessionReadingMethod = ReadingMethod.topToBottomContinuously;
    scrollManager ??= ScrollManager(this);
    update(["ToolBar"]);
    update();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_disposed && urls.isNotEmpty && itemScrollController.isAttached) {
        itemScrollController.jumpTo(
          index: (target - 1).clamp(0, urls.length - 1),
        );
      }
    });
  }

  /// 获取当前展示页对应的 PhotoViewController（兼容双页模式下跨页索引与单页图片索引分离）。
  PhotoViewController get photoViewController {
    final key = _activePhotoViewKey;
    return photoViewControllers[key] ??
        photoViewControllers[index] ??
        photoViewControllers[0] ??
        photoViewControllers.values.first;
  }

  var photoViewControllers = <int, PhotoViewController>{};

  final imageStates = <State<ComicImage>>{};

  ListenVolumeController? listenVolume;

  ScrollManager? scrollManager;

  String? errorMessage;

  void clearPhotoViewControllers() {
    photoViewControllers.forEach((key, value) => value.dispose());
    photoViewControllers.clear();
  }

  bool noScroll = false;

  bool mouseScroll = false;

  bool cursorHidden = false;

  Timer? _cursorTimer;

  void onMouseHover() {
    cancelCursorTimer();
    if (_disposed || !App.isDesktop || !appdata.appSettings.readerHideCursor) {
      return;
    }
    _cursorTimer = Timer(const Duration(seconds: 2), () {
      if (!_disposed && !tools && appdata.appSettings.readerHideCursor) {
        cursorHidden = true;
        update(["Cursor"]);
      }
    });
  }

  void cancelCursorTimer() {
    _cursorTimer?.cancel();
    _cursorTimer = null;
    if (cursorHidden) {
      cursorHidden = false;
      if (!_disposed) update(["Cursor"]);
    }
  }

  double currentScale = 1.0;

  bool get isCtrlPressed => HardwareKeyboard.instance.isControlPressed;

  // Visible, queued and decoded pages share one chapter-local reservation.
  final _requestedPages = <int>{};

  Timer? _aggressiveLoadTimer;

  int _aggressiveCursor = 0;

  bool autoWebtoonNotifiedForChapter = false;

  void startAggressivePreload(
    BuildContext context,
    ImageProvider Function(int index) providerBuilder,
  ) {
    if (!appdata.appSettings.readerAggressivePageLoading || urls.isEmpty) {
      stopAggressivePreload();
      return;
    }
    if (_aggressiveLoadTimer != null || _requestedPages.length >= urls.length) {
      return;
    }
    var busy = false;
    _aggressiveLoadTimer =
        Timer.periodic(const Duration(milliseconds: 500), (timer) async {
      if (_disposed ||
          !context.mounted ||
          !appdata.appSettings.readerAggressivePageLoading ||
          urls.isEmpty) {
        stopAggressivePreload();
        return;
      }
      if (busy ||
          ImageManager.haveTask ||
          scrollController.positions.any((p) => p.isScrollingNotifier.value) ||
          pageController.positions.any((p) => p.isScrollingNotifier.value)) {
        return;
      }
      while (_aggressiveCursor < urls.length &&
          _requestedPages.contains(_aggressiveCursor)) {
        _aggressiveCursor++;
      }
      if (_aggressiveCursor >= urls.length) {
        stopAggressivePreload();
        return;
      }
      final targetIndex = _aggressiveCursor++;
      _requestedPages.add(targetIndex);
      busy = true;
      try {
        await precacheImage(providerBuilder(targetIndex), context);
      } finally {
        busy = false;
      }
    });
  }

  void stopAggressivePreload() {
    _aggressiveLoadTimer?.cancel();
    _aggressiveLoadTimer = null;
    _aggressiveCursor = 0;
  }

  bool _shouldSkipChapter(int ep) {
    return (appdata.appSettings.readerSkipReadChapters && data.isEpRead(ep)) ||
        (appdata.appSettings.readerSkipFilteredChapters &&
            data.isEpFiltered(ep)) ||
        (appdata.appSettings.readerSkipDuplicateChapters &&
            data.isEpDuplicate(ep));
  }

  /// 查找从 [fromOrder] 出发的下一个未被跳过的有效章节序号（1-based）。
  int? findNextEligibleChapter(int fromOrder, {required bool forward}) {
    if (!data.hasEp || data.eps == null) return null;
    final total = data.eps!.length;
    if (forward) {
      for (int candidate = fromOrder + 1; candidate <= total; candidate++) {
        if (!_shouldSkipChapter(candidate)) {
          return candidate;
        }
      }
    } else {
      for (int candidate = fromOrder - 1; candidate >= 1; candidate--) {
        if (!_shouldSkipChapter(candidate)) {
          return candidate;
        }
      }
    }
    return null;
  }

  bool haveUsedInitialPage = false;

  /// 切换到上一章后, 章节加载完成时跳转到该章末尾
  bool jumpToLastPageOnChapterLoad = false;

  bool isOnChapterCommentsPage = false;

  /// 当前是否为连续滚动阅读模式
  bool get isContinuousMode =>
      readingMethod == ReadingMethod.topToBottomContinuously;

  /// 是否已滚动到本章开头(带 2px 容差, 避免浮点严格相等判断失效)
  bool get isAtScrollStart =>
      scrollController.hasClients &&
      scrollController.position.pixels <=
          scrollController.position.minScrollExtent + 2;

  /// 是否已滚动到本章末尾(带 2px 容差)
  bool get isAtScrollEnd =>
      scrollController.hasClients &&
      scrollController.position.pixels >=
          scrollController.position.maxScrollExtent - 2;

  /// 已滚动到章末且存在下一章
  bool get isAtChapterEnd =>
      isContinuousMode &&
      data.hasEp &&
      order < (data.eps?.length ?? 1) &&
      isAtScrollEnd;

  /// 已滚动到章首且存在上一章
  bool get isAtChapterStart =>
      isContinuousMode && data.hasEp && order > 1 && isAtScrollStart;

  /// 双页模式下是否在第一页时显示单页
  bool get singlePageForFirstScreen => appdata.implicitData[1] == '1';

  var focusNode = FocusNode();

  static int _getIndex(int initPage, [String? mode]) {
    final m = mode ?? appdata.settings[9];
    if (m == "5" || m == "6") {
      return initPage % 2 == 1 ? initPage : initPage - 1;
    } else {
      return initPage;
    }
  }

  static int _getPage(int initPage, [String? mode]) {
    final m = mode ?? appdata.settings[9];
    if (m == "5" || m == "6") {
      return (initPage + 1) ~/ 2;
    } else {
      return initPage;
    }
  }

  void _attachItemScrollListener() {
    itemScrollListener.itemPositions.addListener(() {
      if (_disposed) return;
      final positions = itemScrollListener.itemPositions.value;
      if (positions.isEmpty) {
        return;
      }
      int minIndex = positions.first.index;
      for (final pos in positions) {
        if (pos.index < minIndex) {
          minIndex = pos.index;
        }
      }
      final newIndex =
          (minIndex + 1).clamp(1, urls.isEmpty ? 1 : urls.length);
      if (newIndex != index) {
        index = newIndex;
      }
    });
  }

  ComicReadingPageLogic(
      this.order, this.data, int initialPage, this.updateHistory) {
    if (initialPage <= 0) {
      initialPage = 1;
    }
    final mode = appdata.getReaderSetting(data.id, data.sourceKey, 9);
    pageController = _createPageController(_getPage(initialPage, mode));
    _index = _getIndex(initialPage, mode);
    order <= 0 ? order = 1 : order;
    _attachItemScrollListener();
  }

  PageController _createPageController(int initialPage) {
    final controller = PageController(initialPage: initialPage);
    controller.addListener(() {
      if (controller == pageController) {
        _syncIndexFromPageController();
      }
    });
    return controller;
  }

  /// 安全替换 [pageController]：在当前帧结束后释放旧控制器，避免泄漏或提前 dispose 报错。
  void replacePageController(int initialPage) {
    final oldController = pageController;
    pageController = _createPageController(initialPage);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      oldController.dispose();
    });
  }

  void _syncIndexFromPageController() {
    if (_disposed ||
        urls.isEmpty ||
        readingMethod == ReadingMethod.topToBottomContinuously ||
        !pageController.hasClients) {
      return;
    }
    final page = pageController.page?.round();
    if (page == null) {
      return;
    }
    int? newIndex;
    if (effectiveIsTwoPage) {
      if (page <= 0) {
        return;
      }
      newIndex = singlePageForFirstScreen
          ? (page * 2 - 2).clamp(1, urls.length)
          : page * 2 - 1;
    } else {
      if (page <= 0 || page > urls.length) {
        return;
      }
      newIndex = page;
    }
    if (newIndex >= 1 && newIndex <= urls.length && newIndex != index) {
      index = newIndex;
    }
  }

  final void Function() updateHistory;

  ReadingData data;

  bool isLoading = true;

  ///旋转方向: null-跟随系统, false-竖向, true-横向
  bool? rotation;

  ///当前的页面, 0和最后一个为空白页, 用于进行章节跳转
  late int _index;

  ///当前的页面, 0和最后一个为空白页, 用于进行章节跳转
  int get index => _index;

  ///当前的页面, 0和最后一个为空白页, 用于进行章节跳转
  set index(int value) {
    if (_index == value) {
      return;
    }
    _index = value;
    for (var element in _indexChangeCallbacks) {
      element(value);
    }
    updateHistory();
    update(["ToolBar", "PageInfo"]);
  }

  final _indexChangeCallbacks = <void Function(int)>[];

  void Function(int)? continuationIndexCallback;

  void addIndexChangeCallback(void Function(int) callback) {
    _indexChangeCallbacks.add(callback);
  }

  void removeIndexChangeCallback(void Function(int) callback) {
    _indexChangeCallbacks.remove(callback);
  }

  ///当前的章节位置, 从1开始
  int order;

  ///工具栏是否打开
  bool tools = false;

  ///是否显示设置窗口
  bool showSettings = false;

  ///所有的图片链接
  var urls = <String>[];

  /// 仅在当前阅读会话中切换原图，便于与译文对照。
  bool get showOriginalPages => data.showOriginalPages;

  void toggleShowOriginalPages() {
    data.showOriginalPages = !data.showOriginalPages;
    stopAggressivePreload();
    _requestedPages.clear();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    refreshTranslatedImages();
    update(["ToolBar"]);
  }

  void refreshTranslatedImages() {
    if (_disposed || isLoading) return;
    // Preserve the preload cursor as individual page notifications arrive.
    update();
  }

  void reload() {
    _invalidatePendingLoad();
    jumpToLastPageOnChapterLoad = false;
    stopAggressivePreload();
    scrollController.resetSmoothScroll();
    autoWebtoonNotifiedForChapter = false;
    index = 1;
    isOnChapterCommentsPage = false;
    replacePageController(1);
    isLoading = true;
    _requestedPages.clear();
    update();
  }

  void change() {
    _invalidatePendingLoad();
    jumpToLastPageOnChapterLoad = false;
    isLoading = !isLoading;
    update();
  }

  ReadingMethod get readingMethod {
    if (sessionReadingMethod != null) {
      return sessionReadingMethod!;
    }
    final raw =
        int.tryParse(appdata.getReaderSetting(data.id, data.sourceKey, 9)) ?? 1;
    return ReadingMethod.values[
        (raw - 1).clamp(0, ReadingMethod.values.length - 1)];
  }

  void jumpToNextPage() {
    scrollController.resetSmoothScroll();
    if (isAtChapterEnd) {
      jumpToNextChapter();
      return;
    }
    if (effectiveReadingMethod.index < 3) {
      if (pageController.hasClients) pageController.jumpToPage(index + 1);
    } else if (readingMethod == ReadingMethod.topToBottomContinuously) {
      if (appdata.appSettings.readerWebtoonTapScrollByPage) {
        if (urls.isEmpty) return;
        final target = (index + 1).clamp(1, urls.length);
        if (!appdata.appSettings.readerPageTurnAnimation) {
          jumpToPage(target);
        } else if (itemScrollController.isAttached) {
          itemScrollController.scrollTo(
            index: target - 1,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
          );
          if (index != target) {
            index = target;
          }
        }
      } else if (scrollController.hasClients) {
        scrollController.jumpTo(scrollController.position.pixels + 600);
      }
    } else {
      final p = pageController.hasClients ? pageController.page?.round() : null;
      if (p != null) pageController.jumpToPage(p + 1);
    }
  }

  void jumpToLastPage() {
    scrollController.resetSmoothScroll();
    if (isAtChapterStart) {
      jumpToLastChapter(jumpToLast: true);
      return;
    }
    if (effectiveReadingMethod.index < 3) {
      if (pageController.hasClients) pageController.jumpToPage(index - 1);
    } else if (readingMethod == ReadingMethod.topToBottomContinuously) {
      if (appdata.appSettings.readerWebtoonTapScrollByPage) {
        if (urls.isEmpty) return;
        final target = (index - 1).clamp(1, urls.length);
        if (!appdata.appSettings.readerPageTurnAnimation) {
          jumpToPage(target);
        } else if (itemScrollController.isAttached) {
          itemScrollController.scrollTo(
            index: target - 1,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
          );
          if (index != target) {
            index = target;
          }
        }
      } else if (scrollController.hasClients) {
        scrollController.jumpTo(scrollController.position.pixels - 600);
      }
    } else {
      final p = pageController.hasClients ? pageController.page?.round() : null;
      if (p != null) pageController.jumpToPage(p - 1);
    }
  }

  void jumpToPage(int i, [bool updateWidget = false]) {
    scrollController.resetSmoothScroll();
    if (length <= 0) return;
    i = i.clamp(1, length);
    if (readingMethod == ReadingMethod.topToBottomContinuously) {
      itemScrollController.jumpTo(index: i - 1);
    } else if (!effectiveIsTwoPage) {
      pageController.jumpToPage(i);
    } else {
      var page = twoPageIndexFor(i);
      pageController.jumpToPage(page);
    }
    if (index != i) {
      index = i;
    }
    if (updateWidget) {
      update(["ToolBar"]);
    }
  }

  void jumpByDeviceType(int page) {
    Future.microtask(() {
      if (_disposed || !pageController.hasClients || urls.isEmpty) {
        return;
      }
      if (mouseScroll || !appdata.appSettings.readerPageTurnAnimation) {
        pageController.jumpToPage(page);
      } else {
        pageController.animatedJumpToPage(page);
      }
    });
  }

  void jumpToNextChapter() {
    scrollController.resetSmoothScroll();
    final eps = data.eps;
    final nextOrder = findNextEligibleChapter(order, forward: true);
    if (!data.hasEp || nextOrder == null) {
      if (urls.isNotEmpty) {
        if (readingMethod != ReadingMethod.topToBottomContinuously) {
          if (effectiveReadingMethod.index < 3) {
            jumpByDeviceType(urls.length);
          } else if (effectiveIsTwoPage) {
            jumpByDeviceType(twoPageIndexFor(urls.length));
          }
        } else {
          jumpToPage(urls.length);
          index = urls.length;
          update(["ToolBar"]);
        }
      }
      if (data.hasEp && eps != null && order < eps.length) {
        showToast(message: "已跳过剩余章节".tl);
      }
      return;
    }
    _invalidatePendingLoad();
    jumpToLastPageOnChapterLoad = false;
    stopAggressivePreload();
    autoWebtoonNotifiedForChapter = false;
    order = nextOrder;
    urls = [];
    isLoading = true;
    tools = false;
    index = 1;
    isOnChapterCommentsPage = false;
    replacePageController(1);
    _requestedPages.clear();
    clearPhotoViewControllers();
    update();
  }

  void jumpToChapter(int index) {
    _invalidatePendingLoad();
    jumpToLastPageOnChapterLoad = false;
    scrollController.resetSmoothScroll();
    stopAggressivePreload();
    autoWebtoonNotifiedForChapter = false;
    order = index;
    urls = [];
    isLoading = true;
    tools = false;
    this.index = 1;
    isOnChapterCommentsPage = false;
    replacePageController(1);
    _requestedPages.clear();
    clearPhotoViewControllers();
    update();
  }

  void jumpToLastChapter({bool jumpToLast = false}) {
    scrollController.resetSmoothScroll();
    final prevOrder = findNextEligibleChapter(order, forward: false);
    if (order == 1 || !data.hasEp || prevOrder == null) {
      if (urls.isNotEmpty) {
        if (readingMethod != ReadingMethod.topToBottomContinuously) {
          jumpByDeviceType(1);
        } else {
          jumpToPage(1);
          index = 1;
          update(["ToolBar"]);
        }
      }
      if (data.hasEp && order > 1) {
        showToast(message: "没有更早的可读章节".tl);
      }
      return;
    }

    _invalidatePendingLoad();
    stopAggressivePreload();
    autoWebtoonNotifiedForChapter = false;
    order = prevOrder;
    urls = [];
    isLoading = true;
    tools = false;
    isOnChapterCommentsPage = false;
    replacePageController(1);
    index = 1;
    _requestedPages.clear();
    clearPhotoViewControllers();
    jumpToLastPageOnChapterLoad = jumpToLast;
    update();
  }

  ///当前章节的长度
  int get length => urls.length;

  /// 是否处于自动翻页状态
  bool runningAutoPageTurning = false;
  int _autoTurnToken = 0;

  /// 自动翻页
  void autoPageTurning() async {
    final token = ++_autoTurnToken;
    if (_disposed || urls.isEmpty || index >= urls.length) {
      runningAutoPageTurning = false;
      if (!_disposed) update();
      return;
    }
    final sec = (int.tryParse(appdata.settings[33]) ?? 3).clamp(1, 60);
    for (int i = 0; i < sec * 10; i++) {
      await Future.delayed(const Duration(milliseconds: 100));
      if (_disposed || !runningAutoPageTurning || token != _autoTurnToken) {
        return;
      }
    }
    if (_disposed || !runningAutoPageTurning || token != _autoTurnToken) {
      return;
    }
    jumpToNextPage();
    autoPageTurning();
  }

  static bool isReaderActive = false;

  StreamSubscription<GamepadButton>? _gamepadBtnSub;
  StreamSubscription<GamepadAnalogEvent>? _gamepadAnalogSub;
  int _lastZoomAnalogMs = 0;

  void attachInputServices() {
    isReaderActive = true;
    _gamepadBtnSub ??= XboxGamepadService.instance.onButton.listen((button) {
      if (_disposed || !isReaderActive || !InputControlConfig.instance.gamepadEnabled) {
        return;
      }
      final action = InputControlConfig.instance.matchGamepadButton(
        button,
        inReader: true,
      );
      if (action != null) {
        _executeInputAction(action, isShift: false);
      }
    });
    _gamepadAnalogSub ??= XboxGamepadService.instance.onAnalog.listen((event) {
      if (_disposed || !isReaderActive || !InputControlConfig.instance.gamepadEnabled) {
        return;
      }
      if (event.leftY.abs() > 0.01 &&
          readingMethod == ReadingMethod.topToBottomContinuously &&
          scrollController.hasClients) {
        final speed = InputControlConfig.instance.stickScrollSpeed;
        scrollController.smoothTo(-event.leftY * 26.0 * speed);
      }
      if (event.rightY.abs() > 0.25 && appdata.appSettings.readerPinchZoom) {
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - _lastZoomAnalogMs >= 70) {
          _lastZoomAnalogMs = now;
          _zoomReaderBy(event.rightY > 0 ? 1.08 : 0.925);
        }
      }
    });
  }

  void _zoomReaderBy(double factor) {
    if (photoViewControllers.isEmpty || !appdata.appSettings.readerPinchZoom) {
      return;
    }
    final controller = photoViewController;
    final initial = controller.getInitialScale?.call() ?? 1.0;
    final current = controller.scale ?? initial;
    final minScale = appdata.appSettings.readerDisableZoomOut
        ? initial
        : initial * 0.5;
    final maxScale = initial * 4.0;
    final next = (current * factor).clamp(minScale, maxScale);
    controller.updateMultiple(scale: next);
    currentScale = next;
  }

  void _resetReaderZoom() {
    if (photoViewControllers.isEmpty) return;
    final controller = photoViewController;
    controller.reset();
    currentScale = controller.getInitialScale?.call() ?? 1.0;
  }

  bool _executeInputAction(InputAction action, {required bool isShift}) {
    final reverse = readingMethod == ReadingMethod.rightToLeft ||
        readingMethod == ReadingMethod.twoPageReversed;
    switch (action) {
      case InputAction.nextPage:
        if (isShift) {
          jumpToLastPage();
        } else {
          reverse ? jumpToLastPage() : jumpToNextPage();
        }
        return true;
      case InputAction.prevPage:
        if (isShift) {
          jumpToNextPage();
        } else {
          reverse ? jumpToNextPage() : jumpToLastPage();
        }
        return true;
      case InputAction.scrollDown:
        if (readingMethod == ReadingMethod.topToBottomContinuously) {
          if (scrollController.hasClients) {
            scrollController.smoothTo(180);
          }
        } else {
          reverse ? jumpToLastPage() : jumpToNextPage();
        }
        return true;
      case InputAction.scrollUp:
        if (readingMethod == ReadingMethod.topToBottomContinuously) {
          if (scrollController.hasClients) {
            scrollController.smoothTo(-180);
          }
        } else {
          reverse ? jumpToNextPage() : jumpToLastPage();
        }
        return true;
      case InputAction.nextChapter:
        jumpToNextChapter();
        return true;
      case InputAction.prevChapter:
        jumpToLastChapter();
        return true;
      case InputAction.toggleToolbar:
        tools = !tools;
        update(["ToolBar", "Cursor"]);
        return true;
      case InputAction.toggleFullscreen:
        fullscreen();
        return true;
      case InputAction.zoomIn:
        _zoomReaderBy(1.2);
        return true;
      case InputAction.zoomOut:
        _zoomReaderBy(1 / 1.2);
        return true;
      case InputAction.resetZoom:
        _resetReaderZoom();
        return true;
      case InputAction.openChapters:
        if (data.hasEp) {
          openEpsView();
        }
        return true;
      case InputAction.exitReader:
        if (showSettings) {
          showSettings = false;
          update();
        } else if (App.isDesktop && isFullScreen) {
          fullscreen();
        } else {
          App.globalBack();
        }
        return true;
      case InputAction.quickSwitcher:
      case InputAction.refreshCurrent:
      case InputAction.navigateBack:
      case InputAction.nextTab:
      case InputAction.prevTab:
        return false;
    }
  }

  void disposeResources() {
    if (_disposed) return;
    _disposed = true;
    _invalidatePendingLoad();
    jumpToLastPageOnChapterLoad = false;
    isReaderActive = false;
    _gamepadBtnSub?.cancel();
    _gamepadBtnSub = null;
    _gamepadAnalogSub?.cancel();
    _gamepadAnalogSub = null;
    runningAutoPageTurning = false;
    _autoTurnToken++;
    cancelCursorTimer();
    stopAggressivePreload();
    clearPhotoViewControllers();
    pageController.dispose();
    scrollController.dispose();
    focusNode.dispose();
  }

  void refresh_() {
    _invalidatePendingLoad();
    jumpToLastPageOnChapterLoad = false;
    stopAggressivePreload();
    autoWebtoonNotifiedForChapter = false;
    pageController.dispose();
    scrollController.dispose();
    pageController = _createPageController(1);
    itemScrollController = ItemScrollController();
    itemScrollListener = ItemPositionsListener.create();
    _attachItemScrollListener();
    scrollController = ScrollController(keepScrollOffset: true);
    clearPhotoViewControllers();
    noScroll = false;
    currentScale = 1.0;
    index = 1;
    urls.clear();
    isLoading = true;
    tools = false;
    showSettings = false;
    _requestedPages.clear();
    update();
  }

  bool isFullScreen = false;
  Rect? _preFullscreenRect;
  bool _wasMaximized = false;

  void fullscreen() async {
    if (App.isDesktop) {
      if (isFullScreen) {
        isFullScreen = false;
        await windowManager.setFullScreen(false);
        if (_wasMaximized) {
          await windowManager.maximize();
        } else if (_preFullscreenRect != null) {
          await windowManager.setBounds(_preFullscreenRect!);
        }
      } else {
        isFullScreen = true;
        _wasMaximized = await windowManager.isMaximized();
        if (!_wasMaximized) {
          _preFullscreenRect = await windowManager.getBounds();
        }
        await windowManager.setFullScreen(true);
      }
    } else {
      const channel = MethodChannel("pica_comic/full_screen");
      channel.invokeMethod("set", !isFullScreen);
      isFullScreen = !isFullScreen;
    }
    try {
      final ctx = App.globalContext;
      if (ctx != null) {
        WindowFrame.of(ctx).setWindowFrame(!isFullScreen);
      }
    } catch (_) {}
    if (!_disposed) {
      focusNode.requestFocus();
    }
  }

  void handleKeyboard(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return;
    final config = InputControlConfig.instance;
    if (!config.keyboardEnabled) return;
    final isShift = HardwareKeyboard.instance.isShiftPressed;

    if (event.logicalKey == LogicalKeyboardKey.home) {
      jumpToPage(1);
      return;
    }
    if (event.logicalKey == LogicalKeyboardKey.end) {
      if (urls.isNotEmpty) jumpToPage(urls.length);
      return;
    }
    if (event.logicalKey == LogicalKeyboardKey.space &&
        readingMethod == ReadingMethod.topToBottomContinuously) {
      if (scrollController.hasClients) {
        scrollController.smoothTo(isShift ? -420 : 420);
      }
      return;
    }
    final action = config.matchKeyEvent(event, inReader: true);
    if (action != null) {
      _executeInputAction(action, isShift: isShift);
    }
  }

  late final void Function() openEpsView;

  void Function()? saveCurrentImageCallback;
  void Function()? saveTranslatedCallback;
  void Function()? exportTranslatedCallback;
  bool exportingTranslations = false;

  void Function()? shareCurrentImageCallback;
}
