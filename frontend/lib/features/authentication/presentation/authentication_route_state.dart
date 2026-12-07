import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:flutter/foundation.dart';

final class AuthenticationRouteState extends ChangeNotifier {
  AuthenticationRouteAccess _access = AuthenticationRouteAccess.dormant;
  String? _intendedLocation;
  bool _suppressNextSignedOutCapture = false;
  bool _endedByErasure = false;

  AuthenticationRouteAccess get access => _access;

  void update(AuthenticationViewState state) {
    _endedByErasure = state.erasureStatus != null;
    if (_endedByErasure) {
      _intendedLocation = null;
    }
    if (_access == state.access) {
      return;
    }
    final leavingSession =
        _access != AuthenticationRouteAccess.dormant &&
        _access != AuthenticationRouteAccess.signedOut;
    if (state.access == AuthenticationRouteAccess.signedOut && leavingSession) {
      _intendedLocation = null;
      _suppressNextSignedOutCapture = true;
    } else if (state.access != AuthenticationRouteAccess.signedOut) {
      _suppressNextSignedOutCapture = false;
    }
    _access = state.access;
    notifyListeners();
  }

  String? redirect(String path, String location) {
    final isConnection = path == '/connection';
    final isSecurity = path == '/security-notice';
    final isLogin = path == '/login';
    final isRegister = path == '/register';
    final isPending = path == '/pending-activation';
    final isRestoring = path == '/session-restoring';
    final isEnrollment = path == '/encryption-setup';
    final isPublic =
        isConnection ||
        isSecurity ||
        isLogin ||
        isRegister ||
        isPending ||
        isRestoring;

    switch (_access) {
      case AuthenticationRouteAccess.dormant:
        if (!isPublic) {
          _intendedLocation = location;
          return '/session-restoring';
        }
      case AuthenticationRouteAccess.signedOut:
        if (!isPublic || isRestoring || isPending || isEnrollment) {
          if (_suppressNextSignedOutCapture) {
            _suppressNextSignedOutCapture = false;
          } else if (!isPublic && !_endedByErasure) {
            _intendedLocation ??= location;
          }
          return '/login';
        }
        if (isLogin) {
          _suppressNextSignedOutCapture = false;
        }
      case AuthenticationRouteAccess.pendingActivation:
        if (!isConnection && !isSecurity && !isPending) {
          return '/pending-activation';
        }
      case AuthenticationRouteAccess.registerScope:
      case AuthenticationRouteAccess.secureSetup:
        if (!isConnection && !isSecurity && !isEnrollment) {
          return '/encryption-setup';
        }
      case AuthenticationRouteAccess.fullScope ||
          AuthenticationRouteAccess.offlineFullScope:
        if (isLogin || isRegister || isPending || isRestoring) {
          final target = _intendedLocation ?? '/chats';
          _intendedLocation = null;
          return target;
        }
    }
    return null;
  }
}
