import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_route_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('protected deep link restores deterministically after full session', () {
    final route = AuthenticationRouteState();

    expect(
      route.redirect('/settings', '/settings?section=security'),
      '/session-restoring',
    );
    route.update(
      const AuthenticationViewState(
        access: AuthenticationRouteAccess.fullScope,
        operation: AuthenticationOperation.idle,
      ),
    );
    expect(
      route.redirect('/session-restoring', '/session-restoring'),
      '/settings?section=security',
    );
    route.dispose();
  });

  test(
    'signed-out, register-scope, and offline-full boundaries are explicit',
    () {
      final route = AuthenticationRouteState();
      route.update(
        const AuthenticationViewState(
          access: AuthenticationRouteAccess.signedOut,
          operation: AuthenticationOperation.idle,
        ),
      );
      expect(route.redirect('/chats', '/chats'), '/login');

      route.update(
        const AuthenticationViewState(
          access: AuthenticationRouteAccess.registerScope,
          operation: AuthenticationOperation.idle,
        ),
      );
      expect(route.redirect('/chats', '/chats'), '/encryption-setup');
      expect(route.redirect('/encryption-setup', '/encryption-setup'), isNull);

      route.update(
        const AuthenticationViewState(
          access: AuthenticationRouteAccess.secureSetup,
          operation: AuthenticationOperation.idle,
        ),
      );
      expect(route.redirect('/chats', '/chats'), '/encryption-setup');
      expect(route.redirect('/encryption-setup', '/encryption-setup'), isNull);

      route.update(
        const AuthenticationViewState(
          access: AuthenticationRouteAccess.offlineFullScope,
          operation: AuthenticationOperation.idle,
        ),
      );
      expect(route.redirect('/chats', '/chats'), isNull);
      route.dispose();
    },
  );

  test('pending activation cannot escape into authenticated routes', () {
    final route = AuthenticationRouteState();
    route.update(
      const AuthenticationViewState(
        access: AuthenticationRouteAccess.pendingActivation,
        operation: AuthenticationOperation.idle,
        username: 'alice',
      ),
    );

    expect(route.redirect('/settings', '/settings'), '/pending-activation');
    expect(
      route.redirect('/pending-activation', '/pending-activation'),
      isNull,
    );
    route.dispose();
  });

  test(
    'explicit termination clears old intended location and does not capture outgoing URL',
    () {
      final route = AuthenticationRouteState();
      route.update(
        const AuthenticationViewState(
          access: AuthenticationRouteAccess.fullScope,
          operation: AuthenticationOperation.idle,
        ),
      );

      // Outgoing screen during logout/revocation transition.
      route.update(
        const AuthenticationViewState(
          access: AuthenticationRouteAccess.signedOut,
          operation: AuthenticationOperation.idle,
        ),
      );
      expect(
        route.redirect(
          '/chats/conversation/conv-a',
          '/chats/conversation/conv-a?peer=alice',
        ),
        '/login',
      );
      expect(route.redirect('/login', '/login'), isNull);

      // Signing in as account B must land on /chats, never account A's URL.
      route.update(
        const AuthenticationViewState(
          access: AuthenticationRouteAccess.fullScope,
          operation: AuthenticationOperation.idle,
        ),
      );
      expect(route.redirect('/login', '/login'), '/chats');
      route.dispose();
    },
  );

  test(
    'newly requested signed-out deep link after termination is preserved',
    () {
      final route = AuthenticationRouteState();
      route.update(
        const AuthenticationViewState(
          access: AuthenticationRouteAccess.fullScope,
          operation: AuthenticationOperation.idle,
        ),
      );
      route.update(
        const AuthenticationViewState(
          access: AuthenticationRouteAccess.signedOut,
          operation: AuthenticationOperation.idle,
        ),
      );
      // Outgoing screen is redirected without capturing.
      expect(route.redirect('/settings', '/settings'), '/login');
      expect(route.redirect('/login', '/login'), isNull);

      // A new deep link arrives while already signed out.
      expect(route.redirect('/groups/group-b', '/groups/group-b'), '/login');

      route.update(
        const AuthenticationViewState(
          access: AuthenticationRouteAccess.fullScope,
          operation: AuthenticationOperation.idle,
        ),
      );
      expect(route.redirect('/login', '/login'), '/groups/group-b');
      route.dispose();
    },
  );

  test(
    'cold-start deep link survives failed restoration into signed-out state',
    () {
      final route = AuthenticationRouteState();
      expect(
        route.redirect('/settings/security', '/settings/security'),
        '/session-restoring',
      );
      route.update(
        const AuthenticationViewState(
          access: AuthenticationRouteAccess.signedOut,
          operation: AuthenticationOperation.idle,
        ),
      );
      expect(
        route.redirect('/session-restoring', '/session-restoring'),
        '/login',
      );
      route.update(
        const AuthenticationViewState(
          access: AuthenticationRouteAccess.fullScope,
          operation: AuthenticationOperation.idle,
        ),
      );
      expect(route.redirect('/login', '/login'), '/settings/security');
      route.dispose();
    },
  );
}
