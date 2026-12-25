part of 'comic_reading_page.dart';

extension ScrollExtension on ScrollController {
  static final _targets = Expando<_ScrollTarget>();
  static int lastWheelFlipMs = 0;

  bool get scrollReady => hasClients && positions.length == 1 &&
      position.hasPixels && position.hasContentDimensions;

  void resetSmoothScroll() => _targets[this] = null;

  void smoothTo(double value) {
    if (!scrollReady) {
      resetSmoothScroll();
      return;
    }
    final delta = value * 1.2 * appdata.appSettings.readerWheelSpeed;
    if (!delta.isFinite || delta == 0) return;
    final p = position;
    final pending = _targets[this];
    // Keep unconsumed motion only while scrolling in the same direction.
    final remaining = pending != null && pending.position == p
        ? pending.offset - p.pixels
        : 0.0;
    final next = (p.pixels + delta + (remaining * delta > 0 ? remaining : 0.0))
        .clamp(p.minScrollExtent, p.maxScrollExtent);
    if (next == p.pixels) {
      resetSmoothScroll();
      return;
    }
    if (pending?.position == p && pending?.offset == next) return;
    final target = _ScrollTarget(p, next);
    _targets[this] = target;
    p.animateTo(
      next,
      duration: const Duration(milliseconds: 155),
      curve: Curves.easeOutCubic,
    ).whenComplete(() {
      // A superseded animation can complete after its replacement starts.
      if (identical(_targets[this], target)) resetSmoothScroll();
    });
  }
}

class _ScrollTarget {
  const _ScrollTarget(this.position, this.offset);

  final ScrollPosition position;
  final double offset;
}

const Set<PointerDeviceKind> _kTouchLikeDeviceTypes = <PointerDeviceKind>{
  PointerDeviceKind.touch,
  PointerDeviceKind.mouse,
  PointerDeviceKind.stylus,
  PointerDeviceKind.invertedStylus,
  PointerDeviceKind.unknown
};

extension ImageExt on ComicReadingPage {
  /// build comic image
  Widget buildComicView(
      ComicReadingPageLogic logic, BuildContext context, String target) {
    final readerContext = context;

    void handleWheel(PointerSignalEvent event) {
      if (event is! PointerScrollEvent || logic.isCtrlPressed ||
          !logic.scrollController.scrollReady) {
        return;
      }
      final dy = event.scrollDelta.dy;
      if (dy > 0 && logic.isAtChapterEnd) {
        logic.jumpToNextChapter();
      } else if (dy < 0 && logic.isAtChapterStart) {
        logic.jumpToLastChapter(jumpToLast: true);
      } else if ((dy < 0 && logic.isAtScrollStart) ||
          (dy > 0 && logic.isAtScrollEnd)) {
        logic.scrollController.resetSmoothScroll();
        logic.photoViewController.updateMultiple(
            position: logic.photoViewController.position - Offset(0, dy));
      } else if (!App.isMacOS) {
        logic.scrollController.smoothTo(dy);
      }
    }

    // Register inside the list before Scrollable can apply a second, instant
    // wheel delta. The outer listener also covers empty viewport space.
    void registerWheel(PointerSignalEvent event) {
      if (event is PointerScrollEvent && event.scrollDelta.dy != 0 &&
          !logic.isCtrlPressed) {
        GestureBinding.instance.pointerSignalResolver.register(event, handleWheel);
      }
    }

    Widget wheelRegion(Widget child) {
      if (!App.isDesktop || App.isMacOS) return child;
      return Listener(
        behavior: HitTestBehavior.translucent,
        onPointerSignal: registerWheel,
        child: child,
      );
    }

    Widget buildType4(double viewportWidth, double viewportHeight) {
      final showChapterTransitionPage = _shouldShowChapterTransitionPage(logic);
      return ScrollablePositionedList.builder(
        initialScrollIndex: logic._resumeAnchor == null ? 0 : logic.index - 1,
        itemScrollController: logic.itemScrollController,
        itemPositionsListener: logic.itemScrollListener,
        itemCount: logic.urls.length + (showChapterTransitionPage ? 1 : 0),
        addSemanticIndexes: false,
        scrollController: logic.scrollController,
        scrollBehavior: const MaterialScrollBehavior()
            .copyWith(scrollbars: false, dragDevices: _kTouchLikeDeviceTypes),
        physics: (logic.noScroll || logic.isCtrlPressed)
            ? const NeverScrollableScrollPhysics()
            : const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics()),
        itemBuilder: (context, index) {
          if (showChapterTransitionPage && index == logic.urls.length) {
            final nextOrder =
                logic.findNextEligibleChapter(logic.order, forward: true);
            final nextTitle = nextOrder != null
                ? readingData.eps?.values.elementAtOrNull(nextOrder - 1) ?? ""
                : "";
            return wheelRegion(_ChapterTransitionPage(
              comicTitle: readingData.title,
              currentChapterTitle:
                  readingData.eps?.values.elementAtOrNull(logic.order - 1) ??
                      "",
              nextChapterTitle: nextTitle,
              useDarkBackground: _isBackgroundDark(context),
              backgroundColor: _resolveBackgroundColor(context),
              onTapNext: nextOrder != null ? logic.jumpToNextChapter : null,
            ));
          }

          double width = viewportWidth;
          double height = viewportHeight;

          final padPct = appdata.appSettings.readerWebtoonSidePadding.clamp(0, 75);
          final sidePad = width * (padPct / 200.0);
          double imageWidth = width > 100.0
              ? (width - sidePad * 2).clamp(100.0, width)
              : width;

          if (height / imageWidth < 1.2 && appdata.settings[43] == "1") {
            imageWidth = (height / 1.2)
                .clamp(imageWidth < 100.0 ? 0.0 : 100.0, imageWidth);
          }

          precacheComicImage(logic, readerContext, index + 1, target);

          ImageProvider image = createImageProvider(type, logic, index, target);
          final gap = appdata.appSettings.readerContinuousPageGap;
          Widget pageImage = ComicImage(
            filterQuality: FilterQuality.medium,
            image: image,
            width: imageWidth,
            height: imageWidth * 1.2,
            fit: BoxFit.cover,
            onInit: (state) => logic.imageStates.add(state),
            onDispose: (state) => logic.imageStates.remove(state),
          );
          pageImage = _wrapComicImage(
            logic: logic,
            imageProvider: image,
            child: pageImage,
            isContinuous: true,
          );
          final bottomGap =
              (gap > 0 && index < logic.urls.length - 1) ? gap : 0.0;
          if (padPct > 0 || bottomGap > 0) {
            pageImage = Padding(
              padding: EdgeInsets.only(
                left: sidePad,
                right: sidePad,
                bottom: bottomGap,
              ),
              child: pageImage,
            );
          }
          return wheelRegion(pageImage);
        },
      );
    }

    final decoration = BoxDecoration(
      color: _resolveBackgroundColor(context),
    );

    Widget buildType123() {
      final showCommentsAtEnd = _shouldShowChapterCommentsAtEnd(logic);
      final extraPage = showCommentsAtEnd ? 1 : 0;
      final effectiveMethod = logic.effectiveReadingMethod;
      return PhotoViewGallery.builder(
        backgroundDecoration: decoration,
        key: Key('${effectiveMethod.index}_$showCommentsAtEnd'),
        reverse: effectiveMethod == ReadingMethod.rightToLeft,
        scrollDirection: effectiveMethod != ReadingMethod.topToBottom
            ? Axis.horizontal
            : Axis.vertical,
        itemCount: logic.urls.length + 2 + extraPage,
        builder: (BuildContext context, int index) {
          ImageProvider? imageProvider;
          if (index != 0 && index != logic.urls.length + 1 + extraPage) {
            if (showCommentsAtEnd && index == logic.urls.length + 1) {
              var source = ComicSource.find(readingData.sourceKey);
              var epId = readingData.eps!.keys.elementAt(logic.order - 1);
              var chapterTitle =
                  readingData.eps!.values.elementAt(logic.order - 1);
              return PhotoViewGalleryPageOptions.customChild(
                scaleStateController: PhotoViewScaleStateController(),
                child: _EmbeddedChapterCommentsPage(
                  comicId: readingData.id,
                  epId: epId,
                  source: source!,
                  comicTitle: readingData.title,
                  chapterTitle: chapterTitle,
                ),
              );
            }
            imageProvider = createImageProvider(type, logic, index - 1, target);
          } else {
            return PhotoViewGalleryPageOptions.customChild(
              scaleStateController: PhotoViewScaleStateController(),
              child: const SizedBox(),
            );
          }

          precacheComicImage(logic, readerContext, index, target);

          BoxFit getFit() {
            switch (appdata.settings[41]) {
              case "1":
                return BoxFit.fitWidth;
              case "2":
                return BoxFit.fitHeight;
              default:
                return BoxFit.contain;
            }
          }

          logic.photoViewControllers[index] ??= PhotoViewController();

          return PhotoViewGalleryPageOptions.customChild(
            controller: logic.photoViewControllers[index],
            minScale: appdata.appSettings.readerDisableZoomOut
                ? PhotoViewComputedScale.contained
                : null,
            maxScale: appdata.appSettings.readerPinchZoom
                ? null
                : PhotoViewComputedScale.contained,
            heroAttributes:
                PhotoViewHeroAttributes(tag: "$index/${logic.urls.length}"),
            child: _wrapComicImage(
              logic: logic,
              imageProvider: imageProvider,
              isContinuous: false,
              child: ComicImage(
                filterQuality: FilterQuality.medium,
                image: imageProvider,
                fit: getFit(),
                errorBuilder: (_, error, s, retry) {
                  return Center(
                    child: SizedBox(
                      height: 300,
                      width: 400,
                      child: Column(
                        children: [
                          Expanded(
                            child: Center(
                              child: Text(
                                error.toString(),
                                style: TextStyle(
                                    color: _isBackgroundDark(context)
                                        ? Colors.white
                                        : Colors.black87),
                                maxLines: 3,
                              ),
                            ),
                          ),
                          const SizedBox(
                            height: 4,
                          ),
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: Listener(
                              onPointerDown: (details) {
                                TapController.ignoreNextTap = true;
                                retry();
                              },
                              child: const SizedBox(
                                width: 84,
                                height: 36,
                                child: Center(
                                  child: Text(
                                    "Retry",
                                    style: TextStyle(color: Colors.blue),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(
                            height: 16,
                          ),
                        ],
                      ),
                    ),
                  );
                },
                onInit: (state) => logic.imageStates.add(state),
                onDispose: (state) => logic.imageStates.remove(state),
              ),
            ),
          );
        },
        pageController: logic.pageController,
        loadingBuilder: (context, event) => Center(
          child: SizedBox(
            width: 20.0,
            height: 20.0,
            child: CircularProgressIndicator(
              backgroundColor: context.colorScheme.surfaceContainerHigh,
              value: event == null || event.expectedTotalBytes == null
                  ? null
                  : event.cumulativeBytesLoaded / event.expectedTotalBytes!,
            ),
          ),
        ),
        onPageChanged: (i) {
          if (i == 0) {
            if (!logic.data.hasEp) {
              logic.jumpByDeviceType(1);
              return;
            }
            logic.jumpToLastChapter(jumpToLast: true);
          } else if (i == logic.urls.length + 1 + extraPage) {
            if (!logic.data.hasEp) {
              logic.jumpByDeviceType(i - 1);
              return;
            }
            logic.jumpToNextChapter();
          } else {
            logic.index = i;
            final comments = showCommentsAtEnd && i == logic.urls.length + 1;
            if (logic.isOnChapterCommentsPage != comments) {
              logic.isOnChapterCommentsPage = comments;
              logic.update();
            }
          }
        },
      );
    }

    Widget buildComicImageOrEmpty(
        {required int imageIndex,
        required BoxFit fit,
        required Alignment alignment}) {
      if (imageIndex < 0 || imageIndex >= logic.urls.length) {
        return const SizedBox();
      }

      final provider = createImageProvider(type, logic, imageIndex, target);
      return _wrapComicImage(
        logic: logic,
        imageProvider: provider,
        isContinuous: false,
        child: ComicImage(
          key: ValueKey(imageIndex),
          image: provider,
          fit: fit,
          alignment: alignment,
          onInit: (state) => logic.imageStates.add(state),
          onDispose: (state) => logic.imageStates.remove(state),
        ),
      );
    }

    Widget buildType56() {
      int calcItemCount() {
        int count = logic.urls.length ~/ 2;
        if (logic.urls.length % 2 != 0) {
          count++;
        } else if (logic.singlePageForFirstScreen) {
          count++;
        }
        return count + 2;
      }

      return PhotoViewGallery.builder(
        key: Key(logic.readingMethod.index.toString()),
        backgroundDecoration: decoration,
        itemCount: calcItemCount(),
        reverse: logic.readingMethod == ReadingMethod.twoPageReversed,
        builder: (BuildContext context, int index) {
          if (index == 0 || index == calcItemCount() - 1) {
            return PhotoViewGalleryPageOptions.customChild(
                child: const SizedBox());
          }
          logic.photoViewControllers[index] ??= PhotoViewController();

          int firstImage = index * 2 - 2;
          if (firstImage % 2 != 0) {
            firstImage++;
          }
          if (logic.singlePageForFirstScreen) {
            firstImage--;
          }
          precacheComicImage(logic, readerContext, firstImage + 2, target,
              visibleCount: 2);
          var images = <int>[firstImage, firstImage + 1];
          if (logic.readingMethod == ReadingMethod.twoPageReversed) {
            images = images.reversed.toList();
          }

          return PhotoViewGalleryPageOptions.customChild(
              controller: logic.photoViewControllers[index],
              minScale: appdata.appSettings.readerDisableZoomOut
                  ? PhotoViewComputedScale.contained
                  : null,
              maxScale: appdata.appSettings.readerPinchZoom
                  ? null
                  : PhotoViewComputedScale.contained,
              child: Row(
                children: [
                  Expanded(
                    child: buildComicImageOrEmpty(
                      imageIndex: images[0],
                      fit: BoxFit.contain,
                      alignment: Alignment.centerRight,
                    ),
                  ),
                  if (appdata.appSettings.readerDualPageGap > 0)
                    SizedBox(
                        width: appdata.appSettings.readerDualPageGap.toDouble()),
                  Expanded(
                    child: buildComicImageOrEmpty(
                      imageIndex: images[1],
                      fit: BoxFit.contain,
                      alignment: Alignment.centerLeft,
                    ),
                  ),
                ],
              ));
        },
        pageController: logic.pageController,
        onPageChanged: (i) {
          if (i == 0) {
            if (!logic.data.hasEp || logic.order == 1) {
              logic.pageController.jumpByDeviceType(1);
              return;
            }
            logic.jumpToLastChapter(jumpToLast: true);
          } else if (i == calcItemCount() - 1) {
            if (!logic.data.hasEp || logic.order == logic.data.eps?.length) {
              logic.pageController
                  .jumpByDeviceType(logic.pageController.page!.round() - 1);
              return;
            }
            logic.jumpToNextChapter();
          } else {
            logic.index = logic.singlePageForFirstScreen
                ? (i * 2 - 2).clamp(1, logic.urls.length)
                : i * 2 - 1;
          }
        },
      );
    }

    Widget body = _ReaderViewportAdapter(
      logic: logic,
      updateLocation: updateLocation,
      builder: (context, viewportSize) {
        final method = logic.readingMethod;

        if (method == ReadingMethod.leftToRight ||
            method == ReadingMethod.rightToLeft ||
            method == ReadingMethod.topToBottom ||
            (method.isTwoPage && logic.autoSinglePageInPortrait)) {
          return buildType123();
        } else if (method == ReadingMethod.topToBottomContinuously) {
          logic.photoViewControllers[0] ??= PhotoViewController();
          return PhotoView.customChild(
              backgroundDecoration: decoration,
              key: Key(logic.order.toString()),
              minScale: appdata.appSettings.readerDisableZoomOut
                  ? PhotoViewComputedScale.contained
                  : 1.0,
              maxScale: appdata.appSettings.readerPinchZoom
                  ? 2.5
                  : PhotoViewComputedScale.contained,
              strictScale: true,
              controller: logic.photoViewControllers[0],
              onScaleEnd: (context, detail, value) {
                var prev = logic.currentScale;
                logic.currentScale = value.scale ?? 1.0;
                if ((prev <= 1.05 && logic.currentScale > 1.05) ||
                    (prev > 1.05 && logic.currentScale <= 1.05)) {
                  logic.update();
                }
                if (appdata.settings[43] != "1") {
                  return false;
                }
                return updateLocation(context, logic.photoViewController,
                    viewportSize: viewportSize);
              },
              child: SizedBox(
                  width: viewportSize.width,
                  height: viewportSize.height,
                  child: buildType4(viewportSize.width, viewportSize.height)));
        } else {
          return buildType56();
        }
      },
    );

    void onPointerSignal(PointerSignalEvent pointerSignal) {
      logic.mouseScroll = pointerSignal.kind == PointerDeviceKind.mouse;
      if (pointerSignal is PointerScrollEvent && !logic.isCtrlPressed) {
        if (logic.readingMethod != ReadingMethod.topToBottomContinuously) {
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          if (nowMs - ScrollExtension.lastWheelFlipMs < 110 ||
              pointerSignal.scrollDelta.dy.abs() < 4) {
            return;
          }
          ScrollExtension.lastWheelFlipMs = nowMs;
          final forward = appdata.appSettings.readerInvertWheel
              ? pointerSignal.scrollDelta.dy < 0
              : pointerSignal.scrollDelta.dy > 0;
          forward ? logic.jumpToNextPage() : logic.jumpToLastPage();
        } else if (App.isMacOS) {
          handleWheel(pointerSignal);
        } else {
          registerWheel(pointerSignal);
        }
      }
    }

    return Positioned.fill(
      top: App.isDesktop ? MediaQuery.of(context).padding.top : 0,
      child: Listener(
        onPointerSignal: onPointerSignal,
        onPointerPanZoomUpdate: (event) {
          if (event.kind == PointerDeviceKind.trackpad &&
              logic.readingMethod == ReadingMethod.topToBottomContinuously) {
            if (event.scale == 1.0 && logic.scrollController.scrollReady) {
              if (event.panDelta.dy < 0 && logic.isAtChapterEnd) {
                logic.jumpToNextChapter();
                return;
              }
              if (event.panDelta.dy > 0 && logic.isAtChapterStart) {
                logic.jumpToLastChapter(jumpToLast: true);
                return;
              }
              logic.scrollController.smoothTo(0 - event.panDelta.dy * 1.2);
            }
          }
        },
        onPointerDown: (_) {
          logic.mouseScroll = false;
          logic.scrollController.resetSmoothScroll();
        },
        child: NotificationListener<ScrollUpdateNotification>(
          child: body,
          onNotification: (notification) {
            TapController.lastScrollTime = DateTime.now();
            if (notification.dragDetails != null) {
              logic.scrollController.resetSmoothScroll();
            }
            if (!logic.scrollController.hasClients) return false;
            return true;
          },
        ),
      ),
    );
  }

  /// create a image provider
  ImageProvider createImageProvider(
      ReadingType type, ComicReadingPageLogic logic, int index, String target) {
    return logic.data
        .createImageProvider(logic.order, index, logic.urls[index]);
  }

  /// check current location of [PageView], update location when it is out of range.
  bool updateLocation(BuildContext context, PhotoViewController controller,
      {Size? viewportSize}) {
    final size = viewportSize ?? MediaQuery.sizeOf(context);
    final width = size.width;
    final height = size.height;
    if (height <= 0 || width / height < 1.2) {
      return false;
    }
    final currentLocation = controller.position;
    final scale = controller.scale ?? 1;
    final imageWidth = height / 1.2;
    final showWidth = width / scale;
    if (showWidth >= imageWidth && currentLocation.dx != 0) {
      controller.updateMultiple(
          position: Offset(controller.initial.position.dx, currentLocation.dy));
      return true;
    }
    if (showWidth < imageWidth) {
      final lEdge = (width - imageWidth) / 2;
      final rEdge = width - lEdge;
      final showLEdge =
          (0 - currentLocation.dx) / scale - showWidth / 2 + width / 2;
      final showREdge =
          (0 - currentLocation.dx) / scale + showWidth / 2 + width / 2;
      final updateValue = (width / 2 - (rEdge - showWidth / 2)) * scale;
      if (lEdge > showLEdge) {
        controller.updateMultiple(
            position: Offset(0 - updateValue, currentLocation.dy));
        return true;
      } else if (rEdge < showREdge) {
        controller.updateMultiple(
            position: Offset(updateValue, currentLocation.dy));
        return true;
      }
    }
    return false;
  }

  /// preload image
  void precacheComicImage(ComicReadingPageLogic logic, BuildContext context,
      int index, String target, {int visibleCount = 1}) {
    final count = logic.urls.length;
    final requested = logic._requestedPages;
    for (var i = index - visibleCount; i < index; i++) {
      if (i >= 0 && i < count) requested.add(i);
    }
    ImageProvider provider(int i) => createImageProvider(type, logic, i, target);
    if (appdata.appSettings.readerAggressivePageLoading) {
      logic.startAggressivePreload(context, provider);
    }
    var ahead = int.parse(appdata.settings[28]);
    if (App.isIOS) ahead = ahead.clamp(0, 2);
    void preloadUntil(int end) {
      for (; index < end && index < count; index++) {
        if (!requested.add(index)) continue;
        precacheImage(provider(index), context);
      }
    }

    preloadUntil(index + ahead);
    if (!App.isIOS && !ImageManager.haveTask) preloadUntil(index + 3);
  }

  bool _shouldShowChapterCommentsAtEnd(ComicReadingPageLogic logic) {
    if (!readingData.hasEp ||
        readingData.eps == null ||
        readingData.eps!.isEmpty) {
      return false;
    }
    var showChapterComments =
        appdata.settings.length > 92 && appdata.settings[92] == "1";
    if (!showChapterComments) return false;
    var showAtEnd = appdata.settings.length > 99 && appdata.settings[99] == "1";
    if (!showAtEnd) return false;
    var source = ComicSource.find(readingData.sourceKey);
    if (source == null || source.chapterCommentsLoader == null) return false;
    var readingMethod = logic.readingMethod;
    if (readingMethod != ReadingMethod.leftToRight &&
        readingMethod != ReadingMethod.rightToLeft &&
        readingMethod != ReadingMethod.topToBottom) {
      return false;
    }
    return true;
  }

  bool _shouldShowChapterTransitionPage(ComicReadingPageLogic logic) {
    if (!appdata.appSettings.readerShowChapterTransition) {
      return false;
    }
    return logic.readingMethod == ReadingMethod.topToBottomContinuously &&
        readingData.hasEp &&
        readingData.eps != null &&
        logic.findNextEligibleChapter(logic.order, forward: true) != null;
  }

  Widget _wrapComicImage({
    required ComicReadingPageLogic logic,
    required ImageProvider imageProvider,
    required Widget child,
    required bool isContinuous,
  }) {
    final cropBorders = appdata.appSettings.readerCropBorders;
    final cropped = cropBorders
        ? ClipRect(child: Transform.scale(scale: 1.07, child: child))
        : child;
    final needSmartWrap = appdata.appSettings.readerRotateWidePages ||
        (appdata.appSettings.readerSplitWidePages && isContinuous) ||
        appdata.appSettings.readerAutoWebtoonMode;
    if (!needSmartWrap) {
      return cropped;
    }
    return _SmartImageWrapper(
      logic: logic,
      imageProvider: imageProvider,
      isContinuous: isContinuous,
      cropBorders: cropBorders,
      child: cropped,
    );
  }
}

class _SmartImageWrapper extends StatefulWidget {
  const _SmartImageWrapper({
    required this.logic,
    required this.imageProvider,
    required this.isContinuous,
    required this.cropBorders,
    required this.child,
  });

  final ComicReadingPageLogic logic;
  final ImageProvider imageProvider;
  final bool isContinuous;
  final bool cropBorders;
  final Widget child;

  @override
  State<_SmartImageWrapper> createState() => _SmartImageWrapperState();
}

class _SmartImageWrapperState extends State<_SmartImageWrapper> {
  ImageStream? _imageStream;
  ImageStreamListener? _listener;
  ImageInfo? _imageInfo;
  bool _isLandscape = false;

  @override
  void initState() {
    super.initState();
    _resolveImage();
  }

  @override
  void didUpdateWidget(covariant _SmartImageWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageProvider != widget.imageProvider) {
      _detachStream();
      _replaceImageInfo(null);
      _isLandscape = false;
      _resolveImage();
    }
  }

  void _replaceImageInfo(ImageInfo? next) {
    final old = _imageInfo;
    _imageInfo = next;
    if (old != null) {
      SchedulerBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  void _resolveImage() {
    final stream = widget.imageProvider.resolve(ImageConfiguration.empty);
    _imageStream = stream;
    _listener = ImageStreamListener(
      (ImageInfo info, bool synchronousCall) {
        final imgW = info.image.width.toDouble();
        final imgH = info.image.height.toDouble();
        if (imgW <= 0 || imgH <= 0) {
          info.dispose();
          return;
        }

        if (appdata.appSettings.readerAutoWebtoonMode &&
            widget.logic.readingMethod !=
                ReadingMethod.topToBottomContinuously &&
            !widget.logic.autoWebtoonNotifiedForChapter &&
            (imgH / imgW > 2.2)) {
          widget.logic.autoWebtoonNotifiedForChapter = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (StateController.findOrNull<ComicReadingPageLogic>() != null) {
              widget.logic.activateSessionWebtoonMode();
              showToast(message: '已检测到长条漫，已仅在当前会话切换为条漫模式'.tl);
            }
          });
        }

        if (!mounted) {
          info.dispose();
          return;
        }

        final isLandscape = imgW > imgH * 1.15;
        final shouldKeepInfo = isLandscape &&
            appdata.appSettings.readerSplitWidePages &&
            widget.isContinuous;
        final needsRebuild = isLandscape != _isLandscape ||
            (shouldKeepInfo && _imageInfo?.image != info.image);

        void applyState() {
          if (shouldKeepInfo) {
            _replaceImageInfo(info);
          } else {
            _replaceImageInfo(null);
            info.dispose();
          }
          _isLandscape = isLandscape;
        }

        if (synchronousCall) {
          applyState();
          if (needsRebuild) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(() {});
            });
          }
        } else if (needsRebuild) {
          setState(applyState);
        } else {
          applyState();
        }
      },
      onError: (Object error, StackTrace? stackTrace) {},
    );
    stream.addListener(_listener!);
  }

  void _detachStream() {
    if (_imageStream != null && _listener != null) {
      _imageStream!.removeListener(_listener!);
    }
    _imageStream = null;
    _listener = null;
  }

  @override
  void dispose() {
    _detachStream();
    _replaceImageInfo(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isLandscape) {
      if (appdata.appSettings.readerRotateWidePages) {
        return RotatedBox(quarterTurns: 1, child: widget.child);
      }
      if (appdata.appSettings.readerSplitWidePages &&
          widget.isContinuous &&
          _imageInfo != null) {
        final rtl = widget.logic.readingMethod == ReadingMethod.rightToLeft ||
            widget.logic.readingMethod == ReadingMethod.twoPageReversed;
        final firstAlign = rtl ? Alignment.centerRight : Alignment.centerLeft;
        final secondAlign = rtl ? Alignment.centerLeft : Alignment.centerRight;
        final info = _imageInfo!;
        Widget baseImage = RawImage(
          image: info.image,
          scale: info.scale,
          filterQuality: FilterQuality.medium,
        );
        if (widget.cropBorders) {
          baseImage = ClipRect(
            child: Transform.scale(scale: 1.07, child: baseImage),
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FittedBox(
              fit: BoxFit.fitWidth,
              child: ClipRect(
                child: Align(
                  alignment: firstAlign,
                  widthFactor: 0.5,
                  child: baseImage,
                ),
              ),
            ),
            FittedBox(
              fit: BoxFit.fitWidth,
              child: ClipRect(
                child: Align(
                  alignment: secondAlign,
                  widthFactor: 0.5,
                  child: baseImage,
                ),
              ),
            ),
          ],
        );
      }
    }
    return widget.child;
  }
}

class _ChapterTransitionPage extends StatelessWidget {
  const _ChapterTransitionPage({
    required this.comicTitle,
    required this.currentChapterTitle,
    required this.nextChapterTitle,
    required this.useDarkBackground,
    this.backgroundColor,
    this.onTapNext,
  });

  final String comicTitle;
  final String currentChapterTitle;
  final String nextChapterTitle;
  final bool useDarkBackground;
  final Color? backgroundColor;
  final VoidCallback? onTapNext;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final textColor = useDarkBackground ? Colors.white : Colors.black87;
    final mutedColor =
        useDarkBackground ? Colors.white70 : Colors.black54;
    final dividerColor =
        useDarkBackground ? Colors.white24 : Colors.black12;

    Widget content = Container(
      width: size.width,
      constraints: BoxConstraints(minHeight: size.height),
      color: backgroundColor ??
          (useDarkBackground
              ? Colors.black
              : Theme.of(context).colorScheme.surface),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 40),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.check_circle_outline_rounded,
                      size: 22,
                      color: mutedColor,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      "已读完:".tl,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: mutedColor,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  currentChapterTitle.isNotEmpty
                      ? "$currentChapterTitle · $comicTitle"
                      : comicTitle,
                  style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                    color: textColor,
                    height: 1.35,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Divider(color: dividerColor, height: 1),
                ),
                Row(
                  children: [
                    Icon(
                      Icons.auto_stories_outlined,
                      size: 22,
                      color: mutedColor,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      "下一章:".tl,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: mutedColor,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  nextChapterTitle,
                  style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                    color: textColor,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 36),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.arrow_downward_rounded,
                      size: 18,
                      color: mutedColor,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      "继续滚动 / 点击切换".tl,
                      style: TextStyle(
                        fontSize: 14,
                        color: mutedColor,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (onTapNext != null) {
      content = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTapNext,
        child: content,
      );
    }

    return content;
  }
}

class _ReaderViewportAdapter extends StatefulWidget {
  const _ReaderViewportAdapter({
    required this.logic,
    required this.updateLocation,
    required this.builder,
  });

  final ComicReadingPageLogic logic;
  final bool Function(BuildContext context, PhotoViewController controller,
      {Size? viewportSize}) updateLocation;
  final Widget Function(BuildContext context, Size viewportSize) builder;

  @override
  State<_ReaderViewportAdapter> createState() => _ReaderViewportAdapterState();
}

class _ReaderViewportAdapterState extends State<_ReaderViewportAdapter> {
  Size? _lastSize;
  ReadingMethod? _lastReadingMethod;
  int _resizeToken = 0;

  void _resetOrClampController(
    PhotoViewController controller,
    Size viewportSize, {
    required bool isContinuous,
  }) {
    final initialScale = controller.getInitialScale?.call();
    final currentScale = controller.scale;
    final baseScale = initialScale ?? 1.0;
    final nearBase = currentScale == null ||
        (baseScale > 0 && currentScale <= baseScale * 1.05);

    if (nearBase) {
      if (isContinuous) {
        if (controller.position != Offset.zero ||
            (currentScale != null && (currentScale - baseScale).abs() > 0.01)) {
          controller.reset();
        }
        widget.logic.currentScale = 1.0;
      } else {
        controller.reset();
      }
      return;
    }

    if (isContinuous) {
      if (appdata.settings[43] == "1") {
        widget.updateLocation(context, controller, viewportSize: viewportSize);
      }
      return;
    }

    final scaleRatio = baseScale > 0 ? currentScale / baseScale : currentScale;
    final maxDx = ((viewportSize.width * (scaleRatio - 1.0)) / 2)
        .clamp(0.0, double.infinity);
    final maxDy = ((viewportSize.height * (scaleRatio - 1.0)) / 2)
        .clamp(0.0, double.infinity);
    final pos = controller.position;
    final clampedPos = Offset(
      pos.dx.clamp(-maxDx, maxDx),
      pos.dy.clamp(-maxDy, maxDy),
    );
    if (clampedPos != pos) {
      controller.updateMultiple(position: clampedPos);
    }
  }

  void _handleViewportChange(Size size) {
    final logic = widget.logic;
    final isContinuous =
        logic.readingMethod == ReadingMethod.topToBottomContinuously;

    int? anchorIndex;
    double? anchorLeadingEdge;
    if (isContinuous) {
      final positions = logic.itemScrollListener.itemPositions.value;
      if (positions.isNotEmpty) {
        var firstVisible = positions.first;
        for (final pos in positions) {
          if (pos.index < firstVisible.index) {
            firstVisible = pos;
          }
        }
        anchorIndex = firstVisible.index;
        anchorLeadingEdge = firstVisible.itemLeadingEdge;
      }
    }

    logic.scrollController.resetSmoothScroll();

    final token = ++_resizeToken;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || token != _resizeToken) {
        return;
      }

      if (logic.updatePortraitAdaptation(size.width, size.height)) {
        return;
      }

      if (logic.readingMethod == ReadingMethod.topToBottomContinuously) {
        final ctrl = logic.photoViewControllers[0];
        if (ctrl != null) {
          _resetOrClampController(ctrl, size, isContinuous: true);
        }
        if (anchorIndex != null &&
            logic.urls.isNotEmpty &&
            logic.itemScrollController.isAttached) {
          final safeIndex = anchorIndex.clamp(0, logic.urls.length - 1);
          final safeAlignment = (anchorLeadingEdge ?? 0.0).clamp(-0.9, 0.5);
          logic.itemScrollController.jumpTo(
            index: safeIndex,
            alignment: safeAlignment,
          );
        }
      } else {
        for (final ctrl in logic.photoViewControllers.values) {
          _resetOrClampController(ctrl, size, isContinuous: false);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final fallbackSize = MediaQuery.sizeOf(context);
        final width =
            constraints.hasBoundedWidth && constraints.maxWidth > 0
                ? constraints.maxWidth
                : fallbackSize.width;
        final height =
            constraints.hasBoundedHeight && constraints.maxHeight > 0
                ? constraints.maxHeight
                : fallbackSize.height;
        final size = Size(width, height);
        final prevSize = _lastSize;
        final methodChanged = _lastReadingMethod != widget.logic.readingMethod;

        final sizeChanged = prevSize != null &&
            ((size.width - prevSize.width).abs() > 2.0 ||
                (size.height - prevSize.height).abs() > 2.0);

        if (prevSize == null || methodChanged) {
          _lastSize = size;
          _lastReadingMethod = widget.logic.readingMethod;
          if (widget.logic.readingMethod.isTwoPage) {
            final token = ++_resizeToken;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || token != _resizeToken) {
                return;
              }
              widget.logic.updatePortraitAdaptation(size.width, size.height);
            });
          }
        } else if (sizeChanged) {
          _lastSize = size;
          _handleViewportChange(size);
        }

        return widget.builder(context, size);
      },
    );
  }
}
