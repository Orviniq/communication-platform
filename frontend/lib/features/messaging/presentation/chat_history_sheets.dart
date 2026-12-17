import 'dart:async';

import 'package:flutter/widgets.dart';

/// Sheets are routes on the root navigator and keep the snapshot they opened
/// with. Remove just those routes when the owning timeline loses content.
final class ChatHistorySheets {
  final _routes = <ModalRoute<dynamic>>{};
  int _version = 0;

  Widget track(Widget child) {
    final opened = _version;
    return Builder(
      builder: (context) {
        final route = ModalRoute.of(context)!;
        if (opened != _version) {
          _dismiss(route);
          return const SizedBox.shrink();
        }
        if (_routes.add(route)) {
          unawaited(
            route.popped.then((_) {
              _routes.remove(route);
            }),
          );
        }
        return child;
      },
    );
  }

  void invalidate() {
    _version++;
    for (final route in _routes) {
      _dismiss(route);
    }
    _routes.clear();
  }

  void _dismiss(ModalRoute<dynamic> route) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }
}

class ChatHistoryScope extends InheritedWidget {
  const ChatHistoryScope({
    required this.sheets,
    required super.child,
    super.key,
  });
  final ChatHistorySheets sheets;

  static Widget track(BuildContext context, Widget child) =>
      context.getInheritedWidgetOfExactType<ChatHistoryScope>()?.sheets.track(
        child,
      ) ??
      child;

  @override
  bool updateShouldNotify(ChatHistoryScope oldWidget) =>
      oldWidget.sheets != sheets;
}
