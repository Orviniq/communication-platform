import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/groups/domain/group_member_names.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The names this phone shows for the members of a group.
///
/// One source for every group screen: Group Info, the member sheet, the author
/// labels, the reply quotes and the reader list. A name is never read from the
/// group, which carries user ids and roles only. It comes from the local
/// contact and profile stores:
///
/// - this account is named by the username its session holds;
/// - a verified peer by its authenticated display name when available;
/// - other named members by a saved contact label or a kept co-member name;
/// - a member without a local name stays unnamed.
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
      final peers = request.userIds.where((id) => id != ownUserId).toSet();
      await for (final contacts in local.watchMemberContacts(peers)) {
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
            verified: contact.isVerified,
          );
        }
        yield GroupMemberNames(entries);
      }
    });
