part of 'components.dart';

class PaneItemEntry {
  String label;

  IconData icon;

  IconData activeIcon;

  PaneItemEntry({
    required this.label,
    required this.icon,
    required this.activeIcon,
  });
}

class PaneActionEntry {
  String label;

  IconData icon;

  VoidCallback onTap;

  PaneActionEntry({
    required this.label,
    required this.icon,
    required this.onTap,
  });
}

class NaviPane extends StatefulWidget {
  const NaviPane({
    required this.paneItems,
    required this.paneActions,
    required this.pageBuilder,
    this.locked = false,
    this.initialPage = 0,
    this.initialRouteBuilder,
    this.initialRouteName,
    this.onPageChanged,
    required this.observer,
    required this.navigatorKey,
    super.key,
  });

  final List<PaneItemEntry> paneItems;

  final bool locked;
  final List<PaneActionEntry> paneActions;

  final Widget Function(int page) pageBuilder;

  final void Function(int index)? onPageChanged;

  final int initialPage;

  final Widget Function()? initialRouteBuilder;

  final String? initialRouteName;

  final NaviObserver observer;

  final GlobalKey<NavigatorState> navigatorKey;

  @override
  State<NaviPane> createState() => NaviPaneState();

  static NaviPaneState of(BuildContext context) {
    return context.findAncestorStateOfType<NaviPaneState>()!;
  }
}

typedef NaviItemTapListener = void Function(int);

double bottomOverlayInsetOf(BuildContext context) {
  final state = context.findAncestorStateOfType<NaviPaneState>();
  if (state == null || !state.shouldUseLiquidGlassBottomNavigation) {
    return 0;
  }
  return state.liquidGlassBottomBarHeight;
}

class NaviPaneState extends State<NaviPane>
    with SingleTickerProviderStateMixin {
  late int _currentPage = widget.initialPage;

  int get currentPage => _currentPage;

  set currentPage(int value) {
    if (value == _currentPage) return;
    _currentPage = value;
    widget.onPageChanged?.call(value);
  }

  void Function()? mainViewUpdateHandler;

  late AnimationController controller;

  final _naviItemTapListeners = <NaviItemTapListener>[];

  // The main navigator contains the home pages and every pushed page such as
  // search, downloads, and history. Keep positions by route so a status-bar
  // tap targets the route that is actually visible.
  final _routeScrollPositions = <Route<dynamic>, ScrollPosition>{};
  ScrollPosition? _lastScrollPosition;

  late final StatusBarTapObserver _statusBarTapObserver;

  void addNaviItemTapListener(NaviItemTapListener listener) {
    _naviItemTapListeners.add(listener);
  }

  void removeNaviItemTapListener(NaviItemTapListener listener) {
    _naviItemTapListeners.remove(listener);
  }

  bool _recordScrollPosition(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) {
      return false;
    }
    final context = notification.context;
    if (context != null) {
      final position = Scrollable.of(context).position;
      _lastScrollPosition = position;
      final route = ModalRoute.of(context);
      if (route != null) {
        _routeScrollPositions[route] = position;
      }
    }
    return false;
  }

  void _scrollCurrentPageToTop() {
    final route =
        widget.observer.routes.isEmpty ? null : widget.observer.routes.last;
    final position = (route == null ? null : _routeScrollPositions[route]) ??
        _lastScrollPosition;
    if (position == null || !position.hasPixels) {
      return;
    }
    position.animateTo(
      position.minScrollExtent,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  static const _kBottomBarHeight = 58.0;

  static const _kFoldedSideBarWidth = 72.0;

  static const _kSideBarWidth = 224.0;

  static const _kTopBarHeight = 48.0;

  static const _kDesktopSidebarHysteresis = 48.0;

  bool get enableLiquidGlassBottomBar =>
      appdata.settings.length > 103 && appdata.settings[103] == "1";

  bool get shouldUseBottomNavigationLayout =>
      MediaQuery.of(context).size.width <= changePoint;

  bool get shouldUseLiquidGlassBottomNavigation =>
      enableLiquidGlassBottomBar && shouldUseBottomNavigationLayout;

  double get bottomBarHeight =>
      _kBottomBarHeight + MediaQuery.of(context).padding.bottom;

  double get liquidGlassBottomBarHeight {
    final bottomPadding =
        math.max(MediaQuery.of(context).viewPadding.bottom, 10.0);
    return 56 + 14 * 2 + bottomPadding;
  }

  double get visibleSideBarWidth =>
      widget.observer.inSettingsShell || App.isFluent
          ? 0
          : _kFoldedSideBarWidth * ((controller.value - 1.0).clamp(0.0, 1.0)) +
              (_kSideBarWidth - _kFoldedSideBarWidth) *
                  ((controller.value - 2.0).clamp(0.0, 1.0));

  void onNavigatorStateChange() {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      if (mounted) setState(() {});
    }
    onRebuild(context);
  }

  void updatePage(int index) {
    for (var listener in _naviItemTapListeners) {
      listener(index);
    }
    if (widget.observer.routes.length > 1) {
      widget.navigatorKey.currentState!.popUntil((route) => route.isFirst);
    }
    setState(() {
      currentPage = index;
    });
    mainViewUpdateHandler?.call();
  }

  @override
  void initState() {
    controller = AnimationController(
      duration: const Duration(milliseconds: 250),
      lowerBound: 0,
      upperBound: 3,
      vsync: this,
    );
    widget.observer.addListener(onNavigatorStateChange);
    _statusBarTapObserver =
        StatusBarTapObserver(onTap: _scrollCurrentPageToTop).register();
    super.initState();
  }

  @override
  void dispose() {
    _statusBarTapObserver.dispose();
    controller.dispose();
    widget.observer.removeListener(onNavigatorStateChange);
    super.dispose();
  }

  bool _hasResolvedLayoutTarget = false;

  double targetFormContext(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    if (width <= changePoint) {
      return 0;
    }

    if (!_hasResolvedLayoutTarget) {
      return width > changePoint2 ? 3 : 2;
    }

    final currentTarget = animationTarget ?? controller.value;
    final prefersExpandedSidebar = currentTarget >= 2.5;
    if (prefersExpandedSidebar) {
      return width < changePoint2 - _kDesktopSidebarHysteresis ? 2 : 3;
    }
    return width > changePoint2 + _kDesktopSidebarHysteresis ? 3 : 2;
  }

  double? animationTarget;

  bool _isCompactLayoutTarget(double target) => target < 2;

  void onRebuild(BuildContext context) {
    if (!mounted) return;
    final target = targetFormContext(context)
        .clamp(controller.lowerBound, controller.upperBound);
    final previousTarget = animationTarget ?? controller.value;
    final targetChanged = animationTarget != target;
    if (!targetChanged &&
        (controller.isAnimating || controller.value == target)) {
      return;
    }
    final crossesLayoutMode =
        _isCompactLayoutTarget(previousTarget) != _isCompactLayoutTarget(target);
    final shouldSnap = !_hasResolvedLayoutTarget ||
        crossesLayoutMode ||
        (controller.value - target).abs() < 0.001;
    animationTarget = target;
    _hasResolvedLayoutTarget = true;
    if (shouldSnap) {
      if (controller.isAnimating) {
        controller.stop();
      }
      if (controller.value != target) {
        controller.value = target;
      }
    } else {
      if (controller.isAnimating) {
        controller.stop();
      }
      controller.animateTo(target, curve: Curves.easeOutCubic);
    }
  }

  String _getTitle() {
    if (widget.observer.routes.length > 1) {
      var route = widget.observer.routes.last;
      if (route is AppPageRoute) {
        if (route.label == 'DownloadPage') return '已下载'.tl;
        if (route.label == 'ImageFavoritesPage') return '图片收藏'.tl;
        if (route.label == 'HistoryPage') return '历史记录'.tl;
        if (route.label == 'ComicSourceSettings') return '漫画源'.tl;
      }
      if (widget.observer.isSettingsRoute(route)) return '设置'.tl;
    }
    return widget.paneItems[currentPage].label;
  }

  @override
  Widget build(BuildContext context) {
    final inSettings = widget.observer.inSettingsShell;
    if (App.isFluent) {
      if (inSettings) return buildMainView();
      final colorScheme = Theme.of(context).colorScheme;
      final isDark = Theme.of(context).brightness == Brightness.dark;
      final navBg = colorScheme.surfaceContainerLow;
      final borderColor =
          colorScheme.outlineVariant.withValues(alpha: isDark ? 0.32 : 0.55);
      final activeTileColor =
          colorScheme.primary.withValues(alpha: isDark ? 0.16 : 0.11);
      final hoverTileColor =
          colorScheme.onSurface.withValues(alpha: isDark ? 0.06 : 0.05);
      final paneThemeData = fluent.NavigationPaneThemeData(
        backgroundColor: navBg,
        overlayBackgroundColor: colorScheme.surfaceContainer,
        highlightColor: colorScheme.primary,
        animationDuration: const Duration(milliseconds: 120),
        animationCurve: Curves.easeOutCubic,
        tileColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            if (states.contains(WidgetState.hovered)) {
              return colorScheme.primary.withValues(alpha: isDark ? 0.22 : 0.15);
            }
            return activeTileColor;
          }
          if (states.contains(WidgetState.pressed)) {
            return colorScheme.onSurface.withValues(alpha: isDark ? 0.10 : 0.08);
          }
          if (states.contains(WidgetState.hovered)) {
            return hoverTileColor;
          }
          return Colors.transparent;
        }),
        selectedIconColor: WidgetStatePropertyAll(colorScheme.primary),
        unselectedIconColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered)) {
            return colorScheme.onSurface;
          }
          return colorScheme.onSurfaceVariant;
        }),
        selectedTextStyle: WidgetStatePropertyAll(
          TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            color: colorScheme.onSurface,
          ),
        ),
        unselectedTextStyle: WidgetStateProperty.resolveWith((states) {
          return TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w400,
            color: states.contains(WidgetState.hovered)
                ? colorScheme.onSurface
                : colorScheme.onSurfaceVariant,
          );
        }),
      );
      return fluent.NavigationPaneTheme(
        data: paneThemeData,
        child: fluent.NavigationView(
          appBar: fluent.NavigationAppBar(
            backgroundColor: colorScheme.surface,
            title: Text(
              _getTitle(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: colorScheme.onSurface,
              ),
            ),
            automaticallyImplyLeading: false,
            leading: widget.observer.routes.length > 1
                ? Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: fluent.IconButton(
                      icon: const Icon(fluent.FluentIcons.back, size: 16),
                      onPressed: () {
                        widget.navigatorKey.currentState!.pop();
                      },
                    ),
                  )
                : null,
            actions: ValueListenableBuilder(
              valueListenable: App.mainAppbarActions,
              builder: (context, value, child) {
                return Padding(
                  padding: const EdgeInsets.only(right: 12.0),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: (MediaQuery.sizeOf(context).width * 0.58)
                          .clamp(160.0, 420.0),
                    ),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: value ?? const SizedBox(),
                    ),
                  ),
                );
              },
            ),
          ),
          pane: fluent.NavigationPane(
            selected: currentPage,
            size: const fluent.NavigationPaneSize(openWidth: 224),
            onChanged: (index) {
              updatePage(index);
            },
            displayMode: fluent.PaneDisplayMode.auto,
            items: List<fluent.NavigationPaneItem>.generate(
              widget.paneItems.length,
              (index) {
                var entry = widget.paneItems[index];
                return fluent.PaneItem(
                  key: ValueKey(entry.label),
                  icon: Icon(
                    currentPage == index ? entry.activeIcon : entry.icon,
                    size: 20,
                  ),
                  title: Text(entry.label),
                  body: const SizedBox.shrink(),
                );
              },
            ),
            footerItems: [
              if (widget.paneActions.isNotEmpty)
                fluent.PaneItemSeparator(color: borderColor),
              ...widget.paneActions.map<fluent.NavigationPaneItem>((e) {
                return fluent.PaneItemAction(
                  key: ValueKey(e.label),
                  icon: Icon(e.icon, size: 20),
                  title: Text(e.label),
                  onTap: e.onTap,
                );
              }),
            ],
          ),
          transitionBuilder: (child, animation) {
            return buildMainView();
          },
        ),
      );
    }
    final mq = MediaQuery.of(context);
    final sideInsets = (App.isMobile && mq.orientation == Orientation.landscape)
        ? EdgeInsets.only(
            left: math.max(mq.viewPadding.left, mq.systemGestureInsets.left),
            right: math.max(mq.viewPadding.right, mq.systemGestureInsets.right),
          )
        : EdgeInsets.zero;
    onRebuild(context);
    bool internalCanPop = widget.observer.routes.length > 1;
    bool rootCanPop = Navigator.of(context).canPop();
    return PopScope(
      canPop: !internalCanPop && !rootCanPop,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop || widget.locked) {
          return;
        }
        // NavigatorPopHandler owns back dispatch to the inner stack.
        if (!internalCanPop && rootCanPop) {
          SystemNavigator.pop();
        }
      },
      child: _NaviPopScope(
        action: () {
          if (App.mainNavigatorKey!.currentState!.canPop()) {
            App.mainNavigatorKey!.currentState!.maybePop();
          } else {
            SystemNavigator.pop();
          }
        },
        popGesture: App.isIOS && context.width >= changePoint,
        child: AnimatedBuilder(
          animation: controller,
          builder: (context, _) {
            final value = controller.value;
            Widget content = Stack(
              children: [
                Positioned.fill(
                  child: buildMainView(),
                ),
                if (!inSettings)
                  Positioned(
                    left:
                        _kFoldedSideBarWidth * ((value - 2.0).clamp(-1.0, 0.0)),
                    top: 0,
                    bottom: 0,
                    child: RepaintBoundary(
                      child: buildLeft(
                        useLiquidSelection: enableLiquidGlassBottomBar,
                      ),
                    ),
                  ),
              ],
            );
            if (sideInsets != EdgeInsets.zero) {
              content = Padding(
                padding: sideInsets,
                child: content,
              );
            }
            return content;
          },
        ),
      ),
    );
  }

  Widget buildMainView() {
    final theme = Theme.of(context);
    return HeroControllerScope(
      controller: MaterialApp.createMaterialHeroController(),
      child: NavigatorPopHandler(
        onPopWithResult: (result) {
          if (!widget.locked) {
            widget.navigatorKey.currentState?.maybePop(result);
          }
        },
        child: RouteDisplayInsets(
          padding: EdgeInsets.only(left: visibleSideBarWidth),
          child: Theme(
            data: theme.copyWith(
              pageTransitionsTheme: _buildInsetPageTransitionsTheme(theme),
            ),
            child: NotificationListener<ScrollNotification>(
              onNotification: _recordScrollPosition,
              child: Navigator(
                observers: [widget.observer],
                key: widget.navigatorKey,
                onGenerateInitialRoutes: (navigator, initialRoute) {
                  final routes = <Route<dynamic>>[
                    AppPageRoute(
                      preventRebuild: false,
                      builder: (context) {
                        return _NaviMainView(state: this);
                      },
                    ),
                  ];
                  final initialRouteBuilder = widget.initialRouteBuilder;
                  if (initialRouteBuilder != null) {
                    routes.add(
                      AppPageRoute(
                        builder: (_) => initialRouteBuilder(),
                        settings: RouteSettings(
                          name: widget.initialRouteName,
                        ),
                      ),
                    );
                  }
                  return routes;
                },
                onGenerateRoute: (settings) => AppPageRoute(
                  preventRebuild: false,
                  builder: (context) {
                    return _NaviMainView(state: this);
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  PageTransitionsTheme _buildInsetPageTransitionsTheme(ThemeData baseTheme) {
    final builders = <TargetPlatform, PageTransitionsBuilder>{};
    for (final platform in TargetPlatform.values) {
      builders[platform] = _InsetPageTransitionsBuilder(
        isSettingsRoute: widget.observer.isSettingsRoute,
        baseBuilder: baseTheme.pageTransitionsTheme.builders[platform] ??
            const ZoomPageTransitionsBuilder(),
        insetBuilder: () =>
            shouldUseBottomNavigationLayout ? 0 : visibleSideBarWidth,
      );
    }
    return PageTransitionsTheme(builders: builders);
  }

  Widget buildMainViewContent() {
    return widget.pageBuilder(currentPage);
  }

  Widget buildTop() {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final content = SizedBox(
      height: _kTopBarHeight,
      width: double.infinity,
      child: Row(
        children: [
          Text(
            widget.paneItems[currentPage].label,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const Spacer(),
          for (var action in widget.paneActions)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: _GlassPaneActionButton(entry: action),
            ),
        ],
      ),
    );

    if (enableLiquidGlassBottomBar) {
      return GlassContainer(
        height: _kTopBarHeight,
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        useOwnLayer: true,
        quality: GlassQuality.minimal,
        shape: const LiquidRoundedSuperellipse(borderRadius: 24),
        settings: LiquidGlassSettings(
          blur: 18,
          glassColor: isDark
              ? scheme.surfaceContainerHighest.withValues(alpha: 0.28)
              : Colors.white.withValues(alpha: 0.18),
          ambientStrength: isDark ? 0.34 : 0.46,
          saturation: 1.14,
          thickness: 18,
        ),
        child: content,
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.86),
      ),
      height: _kTopBarHeight,
      width: double.infinity,
      padding: const EdgeInsets.only(left: 16, right: 16),
      child: content,
    );
  }

  Widget buildBottom() {
    if (enableLiquidGlassBottomBar) {
      final theme = Theme.of(context);
      final primary = theme.colorScheme.primary;
      final isDark = theme.brightness == Brightness.dark;
      final tabs = [
        ...widget.paneItems.map(
          (e) => GlassBottomBarTab(
            label: e.label,
            icon: Icon(e.icon),
            activeIcon: Icon(e.activeIcon),
          ),
        ),
      ];
      final bottomPadding =
          math.max(MediaQuery.of(context).viewPadding.bottom, 10.0);
      final baseGlassColor = isDark
          ? const Color.fromRGBO(255, 255, 255, 0.10)
          : const Color.fromRGBO(255, 255, 255, 0.08);
      return Padding(
        padding: EdgeInsets.fromLTRB(12, 0, 12, bottomPadding),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 488),
            child: GlassBottomBar(
              quality: GlassQuality.minimal,
              interactionBehavior: GlassInteractionBehavior.full,
              selectedIconColor: primary,
              unselectedIconColor:
                  theme.colorScheme.onSurface.withValues(alpha: 0.76),
              iconSize: 28,
              labelFontSize: 10,
              iconLabelSpacing: 0,
              settings: LiquidGlassSettings(
                blur: 3,
                glassColor: baseGlassColor,
                ambientStrength: 0,
                saturation: 1.2,
                thickness: 30,
                chromaticAberration: .01,
                lightAngle: GlassDefaults.lightAngle,
                lightIntensity: .5,
                refractiveIndex: 1.2,
                specularSharpness: GlassSpecularSharpness.medium,
              ),
              verticalPadding: 12,
              barHeight: 60,
              selectedIndex: currentPage,
              onTabSelected: (index) {
                updatePage(index);
              },
              tabs: tabs,
            ),
          ),
        ),
      );
    }
    return Material(
      textStyle: Theme.of(context).textTheme.labelSmall,
      elevation: 0,
      child: Container(
        height: _kBottomBarHeight,
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              color: Theme.of(context).colorScheme.outlineVariant,
              width: 1,
            ),
          ),
        ),
        child: Row(
          children: List<Widget>.generate(widget.paneItems.length, (index) {
            return Expanded(
              key: ValueKey(widget.paneItems[index].label),
              child: _SingleBottomNaviWidget(
                enabled: currentPage == index,
                entry: widget.paneItems[index],
                onTap: () {
                  updatePage(index);
                },
              ),
            );
          }),
        ),
      ),
    );
  }

  Widget buildLeft({required bool useLiquidSelection}) {
    final value = controller.value;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    const paddingHorizontal = 10.0;
    final borderColor =
        colorScheme.outlineVariant.withValues(alpha: isDark ? 0.32 : 0.55);
    return Material(
      color: colorScheme.surfaceContainerLow,
      child: Container(
        width: _kFoldedSideBarWidth +
            (_kSideBarWidth - _kFoldedSideBarWidth) * ((value - 2).clamp(0, 1)),
        height: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: paddingHorizontal),
        decoration: BoxDecoration(
          border: Border(
            right: BorderSide(
              color: borderColor,
              width: 0.8,
            ),
          ),
        ),
        child: Column(
          children: [
            const SizedBox(height: 14),
            SizedBox(height: MediaQuery.of(context).padding.top),
            ...List<Widget>.generate(
              widget.paneItems.length,
              (index) => _SideNaviWidget(
                enabled: currentPage == index,
                entry: widget.paneItems[index],
                showTitle: value == 3,
                useLiquidSelection: useLiquidSelection,
                onTap: () {
                  updatePage(index);
                },
                key: ValueKey(widget.paneItems[index].label),
              ),
            ),
            const Spacer(),
            if (widget.paneActions.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                child: Divider(
                  height: 1,
                  thickness: 0.8,
                  color: colorScheme.outlineVariant
                      .withValues(alpha: isDark ? 0.28 : 0.5),
                ),
              ),
              ...List<Widget>.generate(
                widget.paneActions.length,
                (index) => _PaneActionWidget(
                  entry: widget.paneActions[index],
                  showTitle: value == 3,
                  key: ValueKey(widget.paneActions[index].label),
                ),
              ),
            ],
            const SizedBox(height: 14),
          ],
        ),
      ),
    );
  }
}

class _SideNaviWidget extends StatefulWidget {
  const _SideNaviWidget({
    required this.enabled,
    required this.entry,
    required this.onTap,
    required this.showTitle,
    required this.useLiquidSelection,
    super.key,
  });

  final bool enabled;

  final PaneItemEntry entry;

  final VoidCallback onTap;

  final bool showTitle;

  final bool useLiquidSelection;

  @override
  State<_SideNaviWidget> createState() => _SideNaviWidgetState();
}

class _SideNaviWidgetState extends State<_SideNaviWidget> {
  bool _pressed = false;
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    const itemHeight = 42.0;
    final active = widget.enabled || (widget.useLiquidSelection && _pressed);
    final restingIndicatorColor = colorScheme.primary.withValues(alpha: 0.05);
    final pressedGlassColor = isDark
        ? colorScheme.primary.withValues(alpha: 0.28)
        : colorScheme.primary.withValues(alpha: 0.20);
    final iconColor = widget.useLiquidSelection && active
        ? colorScheme.primary
        : (active
            ? colorScheme.primary
            : (_hovering
                ? colorScheme.onSurface
                : colorScheme.onSurfaceVariant));
    final textColor = widget.useLiquidSelection && active
        ? colorScheme.primary
        : (active || _hovering
            ? colorScheme.onSurface
            : colorScheme.onSurfaceVariant);
    final icon = Icon(
      active ? widget.entry.activeIcon : widget.entry.icon,
      size: 20,
      color: iconColor,
    );
    final label = Text(
      widget.entry.label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 13.5,
        fontWeight: active ? FontWeight.w600 : FontWeight.w400,
        color: textColor,
      ),
    );

    Widget child = widget.showTitle
        ? Row(
            children: [
              const SizedBox(width: 2),
              icon,
              const SizedBox(width: 12),
              Expanded(child: label),
            ],
          )
        : Center(child: icon);

    if (widget.useLiquidSelection) {
      final scaledChild = AnimatedScale(
        duration: _fastAnimationDuration,
        curve: Curves.easeOutCubic,
        scale: _pressed ? 1.06 : 1.0,
        child: child,
      );

      return GlassIconActionButton(
        onTap: widget.onTap,
        width: double.infinity,
        height: itemHeight,
        borderRadius: 10,
        blur: 0,
        backgroundColor: _pressed
            ? pressedGlassColor
            : (widget.enabled
                ? colorScheme.primary.withValues(alpha: isDark ? 0.18 : 0.12)
                : (isDark
                    ? colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.18)
                    : Colors.white.withValues(alpha: 0.12))),
        content: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) => setState(() => _pressed = true),
          onPointerUp: (_) => setState(() => _pressed = false),
          onPointerCancel: (_) => setState(() => _pressed = false),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOutCubic,
            width: double.infinity,
            height: itemHeight,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color:
                  widget.enabled ? restingIndicatorColor : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: scaledChild,
          ),
        ),
      ).paddingVertical(2);
    }

    final bgColor = widget.enabled
        ? colorScheme.primary.withValues(alpha: isDark ? 0.16 : 0.11)
        : (_hovering
            ? colorScheme.onSurface.withValues(alpha: isDark ? 0.06 : 0.05)
            : Colors.transparent);

    final surface = AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOutCubic,
      height: itemHeight,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOutCubic,
            width: 3,
            height: widget.enabled ? 18 : 0,
            decoration: BoxDecoration(
              color: colorScheme.primary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: widget.showTitle ? 12 : 0),
            child: child,
          ),
        ],
      ),
    );

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          hoverColor: Colors.transparent,
          splashColor: colorScheme.primary.withValues(alpha: 0.08),
          highlightColor: colorScheme.primary.withValues(alpha: 0.06),
          onTap: widget.onTap,
          child: surface,
        ),
      ),
    ).paddingVertical(2);
  }
}

class _PaneActionWidget extends StatefulWidget {
  const _PaneActionWidget({
    required this.entry,
    required this.showTitle,
    super.key,
  });

  final PaneActionEntry entry;

  final bool showTitle;

  @override
  State<_PaneActionWidget> createState() => _PaneActionWidgetState();
}

class _PaneActionWidgetState extends State<_PaneActionWidget> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    const itemHeight = 42.0;
    final enableLiquidGlassUi =
        appdata.settings.length > 103 && appdata.settings[103] == "1";
    final fgColor = _hovering ? scheme.onSurface : scheme.onSurfaceVariant;
    final icon = Icon(widget.entry.icon, size: 20, color: fgColor);
    final child = widget.showTitle
        ? Row(
            children: [
              const SizedBox(width: 2),
              icon,
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  widget.entry.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w400,
                    color: fgColor,
                  ),
                ),
              ),
            ],
          )
        : Center(child: icon);

    if (enableLiquidGlassUi) {
      return GlassIconActionButton(
        onTap: widget.entry.onTap,
        width: double.infinity,
        height: itemHeight,
        borderRadius: 10,
        blur: 0,
        backgroundColor: isDark
            ? scheme.surfaceContainerHighest.withValues(alpha: 0.20)
            : Colors.white.withValues(alpha: 0.14),
        content: SizedBox(
          height: itemHeight,
          width: double.infinity,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: widget.showTitle ? 12 : 0,
            ),
            child: child,
          ),
        ),
      ).paddingVertical(2);
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: widget.entry.onTap,
          borderRadius: BorderRadius.circular(10),
          hoverColor: Colors.transparent,
          splashColor: scheme.primary.withValues(alpha: 0.08),
          highlightColor: scheme.primary.withValues(alpha: 0.06),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOutCubic,
            padding: EdgeInsets.symmetric(
              horizontal: widget.showTitle ? 12 : 0,
            ),
            height: itemHeight,
            decoration: BoxDecoration(
              color: _hovering
                  ? scheme.onSurface.withValues(alpha: isDark ? 0.06 : 0.05)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: child,
          ),
        ),
      ),
    ).paddingVertical(2);
  }
}

class _GlassPaneActionButton extends StatelessWidget {
  const _GlassPaneActionButton({
    required this.entry,
  });

  final PaneActionEntry entry;

  @override
  Widget build(BuildContext context) {
    final enableLiquidGlassUi =
        appdata.settings.length > 103 && appdata.settings[103] == "1";
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    if (!enableLiquidGlassUi) {
      return Tooltip(
        message: entry.label,
        child: IconButton(
          icon: Icon(entry.icon),
          onPressed: entry.onTap,
        ),
      );
    }

    return Tooltip(
      message: entry.label,
      child: GlassIconActionButton(
        icon: entry.icon,
        onTap: entry.onTap,
        size: 40,
        borderRadius: 18,
        blur: 0,
        backgroundColor: isDark
            ? scheme.surfaceContainerHighest.withValues(alpha: 0.24)
            : Colors.white.withValues(alpha: 0.16),
      ),
    );
  }
}

class _SingleBottomNaviWidget extends StatefulWidget {
  const _SingleBottomNaviWidget({
    required this.enabled,
    required this.entry,
    required this.onTap,
  });

  final bool enabled;

  final PaneItemEntry entry;

  final VoidCallback onTap;

  @override
  State<_SingleBottomNaviWidget> createState() =>
      _SingleBottomNaviWidgetState();
}

class _SingleBottomNaviWidgetState extends State<_SingleBottomNaviWidget>
    with SingleTickerProviderStateMixin {
  late AnimationController controller;

  bool isHovering = false;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _SingleBottomNaviWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled) {
      if (widget.enabled) {
        controller.forward(from: 0);
      } else {
        controller.reverse(from: 1);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    controller = AnimationController(
      value: widget.enabled ? 1 : 0,
      vsync: this,
      duration: _fastAnimationDuration,
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: CurvedAnimation(parent: controller, curve: Curves.ease),
      builder: (context, child) {
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (details) => setState(() => isHovering = true),
          onExit: (details) => setState(() => isHovering = false),
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: widget.onTap,
            child: buildContent(),
          ),
        );
      },
    );
  }

  Widget buildContent() {
    final value = controller.value;
    final colorScheme = Theme.of(context).colorScheme;
    final icon = Icon(
      widget.enabled ? widget.entry.activeIcon : widget.entry.icon,
    );
    return Center(
      child: Container(
        width: 64,
        height: 28,
        decoration: BoxDecoration(
          borderRadius: const BorderRadius.all(Radius.circular(32)),
          color: isHovering ? colorScheme.surfaceContainer : Colors.transparent,
        ),
        child: Center(
          child: Container(
            width: 32 + value * 32,
            height: 28,
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.all(Radius.circular(32)),
              color: value != 0
                  ? colorScheme.secondaryContainer
                  : Colors.transparent,
            ),
            child: Center(child: icon),
          ),
        ),
      ),
    );
  }
}

class _InsetPageTransitionsBuilder extends PageTransitionsBuilder {
  const _InsetPageTransitionsBuilder({
    required this.baseBuilder,
    required this.insetBuilder,
    required this.isSettingsRoute,
  });

  final PageTransitionsBuilder baseBuilder;
  final double Function() insetBuilder;
  final bool Function(Route<dynamic>) isSettingsRoute;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (App.isDesktop && isSettingsRoute(route)) {
      // Unnamed MaterialPageRoutes keep their platform duration.
      final duration = route.transitionDuration.inMilliseconds;
      final opacity = duration > 180
          ? animation.drive(CurveTween(curve: Interval(0, 180 / duration)))
          : animation;
      return FadeTransition(opacity: opacity, child: child);
    }
    final inset = route.isFirst ? 0.0 : insetBuilder();
    final insetChild = inset <= 0
        ? child
        : Padding(
            padding: EdgeInsets.only(left: inset),
            child: child,
          );
    return baseBuilder.buildTransitions(
      route,
      context,
      animation,
      secondaryAnimation,
      insetChild,
    );
  }
}

class NaviObserver extends NavigatorObserver implements Listenable {
  static const settingsRouteName = '/SettingsPage';
  final _settingsRoutes = <Route<dynamic>>{};
  bool get inSettingsShell => routes.any(isSettingsRoute);
  bool isSettingsRoute(Route<dynamic> route) =>
      route.settings.name == settingsRouteName ||
      _settingsRoutes.contains(route);

  // Some shortcuts push an unnamed MaterialPageRoute.
  void registerSettingsRoute(Route<dynamic> route) {
    if (!routes.contains(route) || isSettingsRoute(route)) return;
    _settingsRoutes.add(route);
    notifyListeners();
  }

  var routes = Queue<Route>();

  int get pageCount {
    int count = 0;
    for (var route in routes) {
      if (route is AppPageRoute) {
        count++;
      }
    }
    return count;
  }

  @override
  void didPop(Route route, Route? previousRoute) {
    _settingsRoutes.remove(route);
    routes.removeLast();
    notifyListeners();
  }

  @override
  void didPush(Route route, Route? previousRoute) {
    routes.addLast(route);
    notifyListeners();
  }

  @override
  void didRemove(Route route, Route? previousRoute) {
    _settingsRoutes.remove(route);
    routes.remove(route);
    notifyListeners();
  }

  @override
  void didReplace({Route? newRoute, Route? oldRoute}) {
    _settingsRoutes.remove(oldRoute);
    routes.remove(oldRoute);
    if (newRoute != null) {
      routes.add(newRoute);
    }
    notifyListeners();
  }

  List<VoidCallback> listeners = [];

  @override
  void addListener(VoidCallback listener) {
    listeners.add(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    listeners.remove(listener);
  }

  void notifyListeners() {
    for (var listener in listeners) {
      listener();
    }
  }
}

class _NaviPopScope extends StatelessWidget {
  const _NaviPopScope({
    required this.child,
    this.popGesture = false,
    required this.action,
  });

  final Widget child;
  final bool popGesture;
  final VoidCallback action;

  static bool panStartAtEdge = false;

  @override
  Widget build(BuildContext context) {
    Widget res = child;
    if (popGesture) {
      res = GestureDetector(
        onPanStart: (details) {
          if (details.globalPosition.dx < 64) {
            panStartAtEdge = true;
          }
        },
        onPanEnd: (details) {
          if (details.velocity.pixelsPerSecond.dx < 0 ||
              details.velocity.pixelsPerSecond.dx > 0) {
            if (panStartAtEdge) {
              action();
            }
          }
          panStartAtEdge = false;
        },
        child: res,
      );
    }
    return res;
  }
}

class _NaviMainView extends StatefulWidget {
  const _NaviMainView({required this.state});

  final NaviPaneState state;

  @override
  State<_NaviMainView> createState() => _NaviMainViewState();
}

class _NaviMainViewState extends State<_NaviMainView> {
  NaviPaneState get state => widget.state;

  @override
  void initState() {
    state.mainViewUpdateHandler = () {
      setState(() {});
    };
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    if (App.isFluent) {
      return state.buildMainViewContent();
    }
    return AnimatedBuilder(
      animation: state.controller,
      builder: (context, _) {
        var shouldShowAppBar = state.controller.value < 2;
        var useLiquidGlassBottomBar =
            state.shouldUseLiquidGlassBottomNavigation;
        final mainContent = AnimatedSwitcher(
          duration: _fastAnimationDuration,
          child: state.buildMainViewContent(),
        );
        // Calculate left padding to account for the sidebar.
        // The Navigator now covers the full screen so that its Overlay
        // (used by GlassMenu) also covers the full screen. The content
        // must be padded to avoid overlapping with the sidebar.
        final leftPadding = state.visibleSideBarWidth;
        return Padding(
          padding: EdgeInsets.only(left: leftPadding),
          child: Scaffold(
            backgroundColor:
                useLiquidGlassBottomBar ? Colors.transparent : null,
            extendBody: useLiquidGlassBottomBar,
            appBar: shouldShowAppBar
                ? AppBar(
                    elevation: 0,
                    scrolledUnderElevation: 0,
                    toolbarHeight: NaviPaneState._kTopBarHeight,
                    titleSpacing: 16,
                    backgroundColor:
                        Theme.of(context).colorScheme.surface.withValues(
                              alpha: useLiquidGlassBottomBar ? 0.96 : 0.86,
                            ),
                    title: Text(
                      state.widget.paneItems[state.currentPage].label,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    actions: [
                      for (var action in state.widget.paneActions)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: _GlassPaneActionButton(
                            entry: action,
                          ),
                        ),
                      const SizedBox(width: 8),
                    ],
                  )
                : null,
            body: Stack(
              children: [
                Positioned.fill(child: mainContent),
                if (useLiquidGlassBottomBar && shouldShowAppBar)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: state.buildBottom(),
                  ),
              ],
            ),
            bottomNavigationBar: shouldShowAppBar && !useLiquidGlassBottomBar
                ? SafeArea(top: false, bottom: true, child: state.buildBottom())
                : null,
          ),
        );
      },
    );
  }
}
