import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/groups/domain/group_member_names.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The names this phone shows for the members of a group.
///
/// One source for every group screen: Group Info, the member sheet, the author
/// labels, the reply quotes and the reader list. A name is never read from the
/// group, which carries user ids and roles only. It comes from the local
/// contacts store and nothing else:
///
/// - this account is named by the username its session holds;
/// - a verified contact by the display name it authenticated, else by its
///   username;
/// - a member the store lacks stays unnamed (U3).
///
/// A member that stays unnamed is worded "Unknown member" by the screen.
final groupMemberNamesProvider = StreamProvider.autoDispose
    .family<GroupMemberNames, GroupMemberNamesRequest>((ref, request) async* {
      final own = ref.watch(
        authenticationControllerProvider.select(
          (state) => (userId: state.userId, username: state.username),
        ),
      );
      final ownUserId = own.userId?.toLowerCase();
      final ownUsername = own.username?.trim();
      final local = await ref.watch(contactLocalProvider.future);
      await for (final contacts in local.watchContacts(
        ownUserId: ownUserId ?? '',
      )) {
        final byId = {
          for (final contact in contacts) contact.userId.toLowerCase(): contact,
        };
        final entries = <String, GroupMemberName>{};
        for (final userId in request.userIds) {
          if (userId == ownUserId) {
            if (ownUsername != null && ownUsername.isNotEmpty) {
              entries[userId] = GroupMemberName(
                name: ownUsername,
                verified: false,
              );
            }
            continue;
          }
          final contact = byId[userId];
          if (contact == null) continue;
          final name = contact.presentationName.trim();
          if (name.isEmpty) continue;
          entries[userId] = GroupMemberName(
            name: name,
            verified: contact.trustState == ContactTrustState.verified,
          );
        }
        yield GroupMemberNames(entries);
      }
    });
