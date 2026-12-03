import 'dart:typed_data';

import 'package:communication_platform/core/protocol/enrollment_crypto_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';

enum ContactTrustState {
  unverified,
  verified,
  masterKeyChanged,
  invalidDevice,
  deviceLogFork,
  identityUnavailable,
}

final class DirectoryUser {
  const DirectoryUser({required this.userId, required this.username});

  final String userId;
  final String username;
}

/// Client-side normalization and validation matching the server's username rule.
abstract final class ContactUsernamePolicy {
  static final RegExp _pattern = RegExp(r'^[a-z0-9_]{3,32}$');

  static String normalize(String value) => value.trim().toLowerCase();

  static bool isValid(String value) => _pattern.hasMatch(normalize(value));
}

final class ProfileDraft {
  const ProfileDraft({required this.displayName, required this.avatarSeed});

  final String displayName;
  final int avatarSeed;

  bool get isValid =>
      displayName.trim().isNotEmpty && displayName.trim().length <= 64;
}

final class AuthenticatedProfile {
  const AuthenticatedProfile({
    required this.displayName,
    required this.avatarSeed,
    required this.version,
    required this.authorDeviceId,
  });

  final String displayName;
  final int avatarSeed;
  final int version;
  final String authorDeviceId;
}

final class ContactProjection {
  const ContactProjection({
    required this.userId,
    required this.username,
    required this.trustState,
    this.authenticatedProfile,
    this.isSavedContact = true,
    this.isBlocked = false,
  });

  final String userId;
  final String username;
  final bool isSavedContact;
  final bool isBlocked;
  final ContactTrustState trustState;
  final AuthenticatedProfile? authenticatedProfile;

  bool get isVerified => trustState == ContactTrustState.verified;

  bool get canInvite => isSavedContact && isVerified && !isBlocked;

  bool get canUseAuthenticatedProfile =>
      isVerified && authenticatedProfile != null;

  String get presentationName =>
      canUseAuthenticatedProfile ? authenticatedProfile!.displayName : username;

  String presentationNameOr(String unknownName) {
    final name = presentationName;
    return name.isEmpty ? unknownName : name;
  }

  int? get authenticatedAvatarSeed =>
      canUseAuthenticatedProfile ? authenticatedProfile!.avatarSeed : null;

  bool get sensitiveActionsBlocked => !isVerified;
}

final class DirectoryPage {
  const DirectoryPage({
    required this.contacts,
    required this.offset,
    required this.hasMore,
    required this.offline,
  });

  final List<ContactProjection> contacts;
  final int offset;
  final bool hasMore;
  final bool offline;
}

final class ContactTrustRecord {
  ContactTrustRecord({
    required this.userId,
    required this.state,
    this.identity,
    Uint8List? confirmedMasterPublic,
    this.attestation,
    this.etag,
    this.peerStateEtag,
    this.identityEtag,
    this.logHeadSequence,
    Uint8List? logHeadHash,
  }) : confirmedMasterPublic = confirmedMasterPublic == null
           ? null
           : Uint8List.fromList(confirmedMasterPublic),
       logHeadHash = logHeadHash == null
           ? null
           : Uint8List.fromList(logHeadHash);

  final String userId;
  final ContactTrustState state;
  final PeerIdentityPublic? identity;
  final Uint8List? confirmedMasterPublic;
  final UserSigningAttestation? attestation;

  /// The device-list route's `ETag` for the stored devices and log head.
  final String? etag;

  /// `POST /api/v1/peers`'s tag for the stored identity, devices and log head.
  ///
  /// Not the device list's [etag] and not the identity read's [identityEtag]:
  /// each route derives its own tag from its own inputs, so each tag goes back
  /// only to the route that issued it.
  final String? peerStateEtag;

  /// The identity read's `ETag` for the stored [identity].
  ///
  /// It covers the four public byte fields and the version and nothing else,
  /// so it is the same value whichever route delivered those bytes: the
  /// batched answer carries it inside its identity, beside its own tag.
  final String? identityEtag;
  final int? logHeadSequence;
  final Uint8List? logHeadHash;

  bool get isSensitiveActionAllowed => state == ContactTrustState.verified;

  ContactTrustRecord copyWith({
    ContactTrustState? state,
    PeerIdentityPublic? identity,
    Uint8List? confirmedMasterPublic,
    UserSigningAttestation? attestation,
    String? etag,
    String? peerStateEtag,
    String? identityEtag,
    int? logHeadSequence,
    Uint8List? logHeadHash,
  }) => ContactTrustRecord(
    userId: userId,
    state: state ?? this.state,
    identity: identity ?? this.identity,
    confirmedMasterPublic: confirmedMasterPublic ?? this.confirmedMasterPublic,
    attestation: attestation ?? this.attestation,
    etag: etag ?? this.etag,
    peerStateEtag: peerStateEtag ?? this.peerStateEtag,
    identityEtag: identityEtag ?? this.identityEtag,
    logHeadSequence: logHeadSequence ?? this.logHeadSequence,
    logHeadHash: logHeadHash ?? this.logHeadHash,
  );
}

final class LocalAccountIdentity {
  const LocalAccountIdentity({
    required this.userId,
    required this.deviceId,
    required this.username,
    required this.identityPackage,
  });

  final String userId;
  final String deviceId;
  final String username;
  final IdentityKeyPackage identityPackage;
}

final class ProfileCiphertext {
  ProfileCiphertext({required Uint8List blob, required this.version})
    : blob = Uint8List.fromList(blob);

  final Uint8List blob;
  final int version;
}

final class ProfileKeyMaterial {
  ProfileKeyMaterial(Uint8List bytes) : bytes = Uint8List.fromList(bytes);

  final Uint8List bytes;
}

final class OpenedProfile {
  const OpenedProfile({
    required this.draft,
    required this.authorUserId,
    required this.authorDeviceId,
    required this.revision,
  });

  final ProfileDraft draft;
  final String authorUserId;
  final String authorDeviceId;
  final int revision;
}

/// What `GET /api/v1/users/{user_id}/identity` answered.
sealed class PeerIdentityRefresh {
  const PeerIdentityRefresh();
}

/// `304`: the tag the request carried still holds, so the identity is the one
/// stored beside that tag.
final class PeerIdentityNotModified extends PeerIdentityRefresh {
  const PeerIdentityNotModified();
}

/// `200`: the published identity, and the route's tag for it.
final class PeerIdentityUpdated extends PeerIdentityRefresh {
  const PeerIdentityUpdated({required this.identity, required this.etag});

  final PeerIdentityPublic identity;
  final String etag;
}

sealed class PeerDeviceRefresh {
  const PeerDeviceRefresh();
}

final class PeerDevicesNotModified extends PeerDeviceRefresh {
  const PeerDevicesNotModified();
}

final class PeerDevicesUpdated extends PeerDeviceRefresh {
  const PeerDevicesUpdated({
    required this.devices,
    required this.etag,
    required this.logHeadSequence,
  });

  final List<PeerPublicDevice> devices;
  final String etag;
  final int? logHeadSequence;
}

/// One peer named in a `POST /api/v1/peers` request.
final class PeerStateQuery {
  const PeerStateQuery({required this.userId, this.etag});

  final String userId;

  /// The tag this route gave for [userId] before, which is what lets it answer
  /// [PeerStateUnchanged].
  final String? etag;
}

/// What `POST /api/v1/peers` said about one peer.
sealed class PeerStateRead {
  const PeerStateRead();
}

/// The tag the request carried still holds: the identity, the live devices,
/// their bundle versions and the log head are as this client last read them
/// with it.
final class PeerStateUnchanged extends PeerStateRead {
  const PeerStateUnchanged({required this.etag});

  final String etag;
}

/// A peer's whole state: the bytes the per-user identity read and device-list
/// read serve, under this route's own tag.
final class PeerStateUpdated extends PeerStateRead {
  const PeerStateUpdated({
    required this.identity,
    required this.identityEtag,
    required this.devices,
    required this.logHeadSequence,
    required this.etag,
  });

  /// Null when the peer has published none.
  final PeerIdentityPublic? identity;

  /// The identity read's own tag for [identity], served inside it, and null
  /// exactly when [identity] is. It is not [etag].
  final String? identityEtag;
  final List<PeerPublicDevice> devices;
  final int? logHeadSequence;

  /// This route's tag for the whole answer.
  final String etag;
}

/// Left out of the answer: the user does not exist, is not activated or was
/// deactivated, and the route does not say which.
final class PeerStateAbsent extends PeerStateRead {
  const PeerStateAbsent();
}

final class PeerDeviceLogPage {
  const PeerDeviceLogPage({
    required this.records,
    required this.hasMore,
    required this.headSequence,
  });

  final List<PeerDeviceLogRecord> records;
  final bool hasMore;
  final int? headSequence;
}

final class PeerDeviceLogRecord {
  PeerDeviceLogRecord({required this.sequence, required Uint8List blob})
    : blob = Uint8List.fromList(blob);

  final int sequence;
  final Uint8List blob;
}

final class AuthenticatedPeer {
  const AuthenticatedPeer({
    required this.trust,
    required this.devices,
    required this.claimedBundles,
  });

  final ContactTrustRecord trust;
  final List<PeerPublicDevice> devices;
  final List<ClaimedPrekeyBundle> claimedBundles;

  bool get canPerformSensitiveActions =>
      trust.isSensitiveActionAllowed && claimedBundles.length == devices.length;
}

final class PlaceholderAvatarStyle {
  const PlaceholderAvatarStyle({
    required this.initials,
    required this.paletteIndex,
  });

  factory PlaceholderAvatarStyle.fromUsername(
    String username, {
    String? placeholderUserId,
  }) {
    final normalized = username.trim().toLowerCase();
    final seed = normalized.isEmpty ? placeholderUserId ?? '' : normalized;
    var hash = 0x811c9dc5;
    for (final byte in 'chat:v1:placeholder-avatar:$seed'.codeUnits) {
      hash ^= byte;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    final parts = normalized
        .split(RegExp(r'[_\s]+'))
        .where((part) => part.isNotEmpty)
        .toList(growable: false);
    final initials = parts.isEmpty
        ? '?'
        : parts.length == 1
        ? parts.first.characters.take(2).join().toUpperCase()
        : '${parts.first.characters.first}${parts.last.characters.first}'
              .toUpperCase();
    return PlaceholderAvatarStyle(initials: initials, paletteIndex: hash % 8);
  }

  final String initials;
  final int paletteIndex;
}

extension _CodePointCharacters on String {
  Iterable<String> get characters sync* {
    for (final rune in runes) {
      yield String.fromCharCode(rune);
    }
  }
}
