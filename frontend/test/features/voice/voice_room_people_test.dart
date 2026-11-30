import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/voice/presentation/voice_room_view_models.dart';
import 'package:flutter_test/flutter_test.dart';

const _self = '0000000a-0000-4000-8000-00000000000a';
const _sara = '0000000a-0000-4000-8000-00000000000b';
const _mehdi = '0000000a-0000-4000-8000-00000000000c';
const _stranger = '9f8e7d6c-5b4a-4321-8765-abcdef012345';

void main() {
  group('VoiceRoomPeople', () {
    test('names contacts by presentationName and unknown users by unknownName, '
        'never by user id', () {
      final people = VoiceRoomPeople.fromContacts(_self, const [
        ContactProjection(
          userId: _sara,
          username: 'sara_u',
          trustState: ContactTrustState.verified,
          authenticatedProfile: AuthenticatedProfile(
            displayName: 'Sara Ahmadi',
            avatarSeed: 1,
            version: 1,
            authorDeviceId: 'd1',
          ),
        ),
        ContactProjection(
          userId: _mehdi,
          username: 'mehdi_u',
          trustState: ContactTrustState.unverified,
          authenticatedProfile: AuthenticatedProfile(
            displayName: 'Unverified Name',
            avatarSeed: 2,
            version: 1,
            authorDeviceId: 'd2',
          ),
        ),
      ], unknownName: 'Unknown user');

      expect(people.nameOf(_sara), 'Sara Ahmadi');
      expect(people.nameOf(_sara.toUpperCase()), 'Sara Ahmadi');
      expect(people.nameOf(_mehdi), 'mehdi_u');

      final strangerName = people.nameOf(_stranger);
      expect(strangerName, 'Unknown user');
      expect(strangerName, isNot(_stranger));
      expect(strangerName.contains(_stranger.substring(0, 8)), isFalse);
      expect(people.nameOf(_stranger.toUpperCase()), 'Unknown user');
    });

    test('verifiedContacts keeps only verified contacts other than self and '
        'excluded ids', () {
      final people = VoiceRoomPeople.fromContacts(_self, const [
        ContactProjection(
          userId: _self,
          username: 'self_u',
          trustState: ContactTrustState.verified,
        ),
        ContactProjection(
          userId: _sara,
          username: 'sara_u',
          trustState: ContactTrustState.verified,
        ),
        ContactProjection(
          userId: _mehdi,
          username: 'mehdi_u',
          trustState: ContactTrustState.unverified,
        ),
      ], unknownName: 'Unknown user');

      final candidates = people.verifiedContacts();
      expect([for (final c in candidates) c.userId], [_sara]);
      expect(people.verifiedContacts(excluding: [_sara]), isEmpty);
    });
  });
}
