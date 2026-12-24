import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';
import 'package:pica_comic/suwayomi/suwayomi_nav_order_dialog.dart';
import 'package:pica_comic/suwayomi/suwayomi_page.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:pica_comic/utils/translations.dart';

/// Clean Yomihime shell reusing PicaComic's Flutter NaviPane, theme, settings,
/// and native ComicReadingPage reader — all PicaComic built-in sources, logins,
/// check-ins, and legacy tabs have been stripped out.
class MainPage extends StatefulWidget {
  const MainPage({Key? key, this.initialWidgetAction}) : super(key: key);

  final String? initialWidgetAction;

  static MainPageState of(BuildContext context) {
    return context.findAncestorStateOfType<MainPageState>()!;
  }

  @override
  State<MainPage> createState() => MainPageState();
}

class MainPageState extends State<MainPage> {
  final GlobalKey<NaviPaneState> _naviPaneKey = GlobalKey<NaviPaneState>();
  GlobalKey<NavigatorState>? _navigatorKey;
  late final NaviObserver _observer;
  late List<int> _navOrder;
  late bool _isLocked;
  int _currentIndex = 0;

  bool _computeLocked() =>
      SuwayomiService.instance.appLockEnabled &&
      !SuwayomiService.instance.appUnlocked;

  List<int> _normalizedOrder(List<int> raw) {
    if (raw.length == 5 && raw.toSet().containsAll(kDefaultNavTabOrder)) {
      return List<int>.from(raw);
    }
    return List<int>.from(kDefaultNavTabOrder);
  }

  void _onServiceChanged() {
    if (!mounted) return;
    final nextLocked = _computeLocked();
    final lockChanged = nextLocked != _isLocked;
    final nextOrder = _normalizedOrder(SuwayomiService.instance.navTabOrder);
    final orderChanged = !listEquals(_navOrder, nextOrder);
    if (!lockChanged && !orderChanged) return;
    if (orderChanged) {
      final activeTabId =
          _navOrder[_currentIndex.clamp(0, _navOrder.length - 1)];
      final foundIndex = nextOrder.indexOf(activeTabId);
      final nextIndex =
          foundIndex >= 0 ? foundIndex.clamp(0, nextOrder.length - 1) : 0;
      setState(() {
        _isLocked = nextLocked;
        _navOrder = nextOrder;
        _currentIndex = nextIndex;
      });
      final paneState = _naviPaneKey.currentState;
      if (paneState != null) {
        paneState.currentPage = nextIndex;
        paneState.mainViewUpdateHandler?.call();
      }
    } else {
      setState(() {
        _isLocked = nextLocked;
      });
    }
  }

  void updateCurrentIndex(int index) {
    if (_currentIndex != index && mounted) {
      setState(() => _currentIndex = index);
    }
  }

  void to(Widget Function() widget, {bool preventDuplicate = false}) async {
    if (_isLocked) return;
    if (preventDuplicate && _observer.routes.isNotEmpty) {
      final page = widget();
      if ("/${page.runtimeType}" == _observer.routes.last.toString()) return;
    }
    await App.to(_navigatorKey!.currentContext!, widget);
    if (mounted) setState(() {});
  }

  void back() {
    if (_isLocked) return;
    _navigatorKey!.currentContext!.pop();
  }

  @override
  void initState() {
    _navigatorKey = GlobalKey();
    App.mainNavigatorKey = _navigatorKey;
    _observer = NaviObserver();
    _navOrder = _normalizedOrder(SuwayomiService.instance.navTabOrder);
    _isLocked = _computeLocked();
    SuwayomiService.instance.addListener(_onServiceChanged);
    SuwayomiService.instance.init();
    super.initState();
  }

  @override
  void dispose() {
    SuwayomiService.instance.removeListener(_onServiceChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_isLocked,
      child: NaviPane(
        locked: _isLocked,
        key: _naviPaneKey,
        initialPage: _currentIndex,
        observer: _observer,
        navigatorKey: _navigatorKey!,
        paneItems: _navOrder.map((tabId) {
          final entry = kNavTabEntries[tabId];
          return PaneItemEntry(
            label: entry.label,
            icon: entry.icon,
            activeIcon: entry.activeIcon,
          );
        }).toList(),
        paneActions: [
          PaneActionEntry(
            icon: Icons.settings_outlined,
            label: '设置'.tl,
            onTap: () {
              if (_isLocked || _observer.inSettingsShell) return;
              _navigatorKey!.currentState!.push(SettingsPage.route());
            },
          ),
        ],
        pageBuilder: (index) {
          final safeIndex = index.clamp(0, _navOrder.length - 1);
          return SuwayomiPage(initialTabIndex: _navOrder[safeIndex]);
        },
        onPageChanged: (index) {
          if (!mounted || _currentIndex == index) return;
          setState(() {
            _currentIndex = index;
            if (App.isFluent) {
              App.mainAppbarActions.value = null;
            }
          });
        },
      ),
    );
  }
}
