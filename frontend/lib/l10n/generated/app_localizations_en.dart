// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'Communication Platform';

  @override
  String get developmentAppTitle => 'Communication Platform (Development)';

  @override
  String get developmentConfiguration => 'Development configuration';

  @override
  String get foundationReady => 'Flutter foundation is ready';

  @override
  String get bootstrapLoadingConfiguration => 'Loading secure configuration…';

  @override
  String get bootstrapCheckingStorage => 'Checking protected storage…';

  @override
  String get bootstrapDiscoveringIdentity => 'Checking this device…';

  @override
  String get bootstrapValidatingTrust => 'Verifying server trust…';

  @override
  String get bootstrapCheckingServer => 'Connecting to the server…';

  @override
  String get bootstrapReady => 'Ready';

  @override
  String get notProvisionedTitle => 'App not provisioned';

  @override
  String get notProvisionedMessage =>
      'Install a provisioned copy of this app from a trusted source. There is no connection bypass.';

  @override
  String get protectedStorageUnavailableTitle =>
      'Protected storage unavailable';

  @override
  String get protectedStorageUnavailableMessage =>
      'This device cannot safely open local identity or session data. Fix protected storage, then retry.';

  @override
  String get trustFailureTitle => 'Server trust could not be verified';

  @override
  String get androidTrustFailureMessage =>
      'The private certificate authority or server certificate pins do not match this provisioned app. Reinstall a trusted provisioned copy or contact the operator. You cannot continue past this check.';

  @override
  String get webTrustFailureMessage =>
      'Install the operator-provided private certificate authority in this operating system or browser, verify its fingerprint through the independent provisioning channel, then retry. The web app cannot install or bypass certificate trust.';

  @override
  String get serverUnreachableTitle => 'Can\'t reach the server';

  @override
  String get serverUnreachableMessage =>
      'Check access to the provisioned server and try again.';

  @override
  String get retryAction => 'Retry';

  @override
  String get loginDestination => 'Login';

  @override
  String get chatsDestination => 'Chats';

  @override
  String get voiceRoomsDestination => 'Voice Rooms';

  @override
  String get settingsDestination => 'Settings';

  @override
  String get maturityExperimentalLabel => 'Experimental';

  @override
  String get maturityNotBuiltLabel => 'Not built yet';

  @override
  String get settingsLinkedDevicesTitle => 'Linked Devices';

  @override
  String get settingsLinkedDevicesSummary =>
      'Review, rename, or revoke devices on this account';

  @override
  String get settingsAppearanceTitle => 'Appearance';

  @override
  String get settingsNotificationsTitle => 'Notifications';

  @override
  String get settingsNotificationsOn =>
      'On. An alert says only that something arrived, never who sent it or what it says. It can reach you while the app is closed, but only when your phone next lets the app look for messages.';

  @override
  String get settingsNotificationsOff =>
      'Off. Nothing will tell you a message arrived unless you are looking at the app.';

  @override
  String get settingsNotificationsUnavailable => 'Not available in this build.';

  @override
  String get settingsNotificationsTurnOn => 'Turn on';

  @override
  String get notificationsChannelName => 'Messages';

  @override
  String get notificationsChannelDescription =>
      'Tells you that something arrived. It never shows who sent it or what it says.';

  @override
  String get notificationsNewMessage => 'New message';

  @override
  String get notificationsNewMessages => 'New messages';

  @override
  String get chatsPlaceholderTitle => 'Chats structure';

  @override
  String get chatsPlaceholderBody =>
      'The routed conversation list and detail regions are ready for later feature pieces.';

  @override
  String get settingsPlaceholderTitle => 'Settings structure';

  @override
  String get settingsPlaceholderBody =>
      'The routed settings list and detail regions are ready for later feature pieces.';

  @override
  String get threadPlaceholderTitle => 'Conversation detail';

  @override
  String get newChatPlaceholderTitle => 'New conversation';

  @override
  String get placeholderBody => 'This part of the app is not built yet.';

  @override
  String get composeChat => 'Start a conversation';

  @override
  String get composeVoiceRoom => 'Create a voice room';

  @override
  String returnToVoiceRoom(String roomName) {
    return 'Return to voice room: $roomName';
  }

  @override
  String get keyboardNavigationHint =>
      'Keyboard: Alt+1 Chats, Alt+2 Voice Rooms, Alt+3 Settings';

  @override
  String routeLabel(String route) {
    return 'Route: $route';
  }

  @override
  String get authLoginTitle => 'Log in';

  @override
  String get authLoginSubtitle =>
      'Sign in to your account on the provisioned server.';

  @override
  String get authRegisterTitle => 'Create account';

  @override
  String get authRegisterSubtitle =>
      'Choose a username and password. The owner must activate the account before you can use it.';

  @override
  String get authUsernameLabel => 'Username';

  @override
  String get authPasswordLabel => 'Password';

  @override
  String get authConfirmPasswordLabel => 'Confirm password';

  @override
  String get authUsernameHint =>
      '3–32 lowercase letters, numbers, or underscores';

  @override
  String get authPasswordHint => '10–256 characters';

  @override
  String get authPasswordPurpose =>
      'Your password signs you in. It cannot recover your cryptographic identity or message history.';

  @override
  String get authLoginAction => 'Log in';

  @override
  String get authLoggingInAction => 'Logging in…';

  @override
  String get authCreateAccountAction => 'Create account';

  @override
  String get authCreatingAccountAction => 'Creating account…';

  @override
  String get authSecurityNoticeAction => 'Security & how this app protects you';

  @override
  String get securityNoticeTitle =>
      'What this app protects — and what it doesn\'t';

  @override
  String get authBackToLoginAction => 'Back to login';

  @override
  String get authBackAction => 'Back';

  @override
  String get authUsernameFormatError =>
      'Use 3–32 letters, numbers, or underscores.';

  @override
  String get authPasswordLengthError =>
      'Password must be between 10 and 256 characters.';

  @override
  String get authPasswordsMismatchError => 'Passwords do not match.';

  @override
  String get authInvalidCredentialsMessage =>
      'Username or password is incorrect.';

  @override
  String get authInactiveAccountMessage =>
      'This account is waiting for the owner to activate it.';

  @override
  String get authUsernameTakenMessage => 'That username is already taken.';

  @override
  String get authRateLimitedMessage =>
      'Too many attempts. Please wait and try again.';

  @override
  String get authOfflineMessage =>
      'The provisioned server cannot be reached. Check your connection and try again.';

  @override
  String get authMalformedResponseMessage =>
      'The server returned an invalid response. Try again or contact the operator.';

  @override
  String get authInvalidInputMessage =>
      'Check the highlighted information and try again.';

  @override
  String get authSessionExpiredMessage =>
      'Your session has expired. Log in again.';

  @override
  String get authRevokedMessage =>
      'This session is no longer valid. Local data from this installation was removed.';

  @override
  String get authStorageUnavailableMessage =>
      'Protected storage is unavailable. Fix device storage and try again.';

  @override
  String get authErasureConfirmedMessage => 'The server erased your account.';

  @override
  String get authErasureInferredMessage =>
      'Your account appears to have been erased after the previous request.';

  @override
  String get authErasureUnknownMessage =>
      'Your session was revoked. We could not determine whether your account was erased.';

  @override
  String get authErasureConfirmedCleanupFailedMessage =>
      'The server erased your account. Retry cleanup on this device before signing in again.';

  @override
  String get authErasureInferredCleanupFailedMessage =>
      'Your account appears to have been erased. Retry cleanup on this device before signing in again.';

  @override
  String get authErasureUnknownCleanupFailedMessage =>
      'Your session was revoked and account erasure is unconfirmed. Retry cleanup on this device before signing in again.';

  @override
  String get authLocalCleanupFailedMessage =>
      'Signed out, but local data on this device could not be completely removed. Retry cleanup before signing in again.';

  @override
  String get authRetryCleanupAction => 'Retry cleanup';

  @override
  String get authRetryingCleanupAction => 'Retrying cleanup…';

  @override
  String get authGenericErrorMessage =>
      'Something went wrong. Please try again.';

  @override
  String get authPendingTitle => 'Waiting for activation';

  @override
  String get authPendingMessage =>
      'Your account is waiting for the owner to activate it.';

  @override
  String get authPendingNoPollingMessage =>
      'There is no automatic activation check. When the owner has activated your account, return to login and enter your password again.';

  @override
  String get authCheckAgainAction => 'Check again';

  @override
  String get authRestoringSession => 'Restoring your secure session…';

  @override
  String get authSecurityNoticeMessage =>
      'Your login password authenticates your account. A separate recovery secret protects cryptographic identity material. Neither secret restores message history from the server.';

  @override
  String get enrollmentSetupTitle => 'Setting up encryption on this device';

  @override
  String get enrollmentWithheldMessage =>
      'Finishing secure device setup. Messaging stays unavailable until every security step completes.';

  @override
  String get enrollmentRecoveryTitle => 'Your recovery secret';

  @override
  String get enrollmentRecoveryExplanation =>
      'Save this secret somewhere safe. It restores your account\'s cryptographic identity if your devices are lost. It does not restore messages; the server has no message-history copy.';

  @override
  String get enrollmentRecoverySeparate =>
      'This recovery secret is separate from your login password. The server never sees it.';

  @override
  String get enrollmentCopyAction => 'Copy';

  @override
  String get enrollmentCopiedMessage =>
      'Recovery secret copied. The clipboard will be cleared shortly.';

  @override
  String get enrollmentSavedCheck =>
      'I\'ve saved the recovery secret somewhere safe.';

  @override
  String get enrollmentContinueAction => 'Continue';

  @override
  String get enrollmentConfirmTitle => 'Confirm your recovery secret is safe';

  @override
  String get enrollmentConfirmCheck =>
      'Yes, I\'ve stored my recovery secret somewhere safe.';

  @override
  String get enrollmentConfirmAction => 'Confirm and finish setup';

  @override
  String get enrollmentBackToSecretAction => 'Back to recovery secret';

  @override
  String get enrollmentRestoreTitle => 'Restore cryptographic identity';

  @override
  String get enrollmentRestoreExplanation =>
      'Enter your recovery secret to unlock the encrypted identity backup on this device. Message history is not in this backup.';

  @override
  String get enrollmentRecoverySecretLabel => 'Recovery secret';

  @override
  String get enrollmentRestoreAction => 'Restore identity';

  @override
  String get enrollmentRestoringAction => 'Restoring identity…';

  @override
  String get enrollmentWrongSecretMessage =>
      'The recovery secret could not unlock this identity backup. Check it and try again.';

  @override
  String get enrollmentAmbiguousTitle => 'Registration needs reconciliation';

  @override
  String get enrollmentAmbiguousMessage =>
      'The server may have registered this device before the response was lost. The app will not register another device until it can safely reconcile the unsigned device.';

  @override
  String get enrollmentReconcileAction => 'Reconcile registration';

  @override
  String get enrollmentDeviceLimitMessage =>
      'This account has reached its device limit. Remove an old device from an existing installation, then retry.';

  @override
  String get enrollmentIdentityRequiredMessage =>
      'The account identity must be repaired from an existing device before another device can be added.';

  @override
  String get enrollmentBackupMissingMessage =>
      'No identity backup is available. This device cannot be cross-signed with a recovery secret.';

  @override
  String get enrollmentStaleVersionMessage =>
      'A newer identity or backup version exists. Secure setup is blocked to avoid overwriting it.';

  @override
  String get enrollmentInvalidVectorMessage =>
      'Security verification failed. This device remains unverified and messaging is unavailable.';

  @override
  String get enrollmentLogConflictMessage =>
      'The signed device log changed concurrently or did not match. Secure setup is blocked.';

  @override
  String get enrollmentUnsupportedMessage =>
      'This installation does not support the required secure enrollment protocol.';

  @override
  String get enrollmentGenericMessage =>
      'Secure setup could not continue. Try again.';

  @override
  String get enrollmentIdentityRecoveredTitle => 'Identity recovered';

  @override
  String get enrollmentNoHistoryMessage =>
      'Your cryptographic identity is ready. No message history was restored: history can only come later from an existing online device, and history transfer is not part of this setup.';

  @override
  String get enrollmentProtectsHeading => 'What it DOES protect';

  @override
  String get enrollmentProtectsBody =>
      'Everything you write is encrypted on this phone before it leaves it. The server, anyone watching the network, and anyone who takes the server can see that you are using this app, but not what you wrote.';

  @override
  String get enrollmentDoesNotProtectHeading => 'What it does NOT protect';

  @override
  String get enrollmentDoesNotProtectBody =>
      'It does not hide when you connect, from where, how much you send, or who you talk to. Whoever runs the server can see all of that. It cannot tell you that a new contact is really who they say they are until you and they compare the safety number this app shows, in person or over another channel you trust. And it cannot protect messages already open on a phone somebody else has taken or broken into.';

  @override
  String get enrollmentUnderstandAction => 'I understand';

  @override
  String get disclosureBuildTitle => 'What this build is';

  @override
  String get disclosureNoIndependentReview =>
      'Nobody outside the project has reviewed this app\'s encryption. It is written and tested by one person, and a mistake in it would not have been caught.';

  @override
  String get disclosureBestEffortDelivery =>
      'While this app is open, messages arrive as they are sent. While it is closed, your phone looks for new ones on its own schedule — fifteen minutes apart at best, usually far less often, and not at all while it is saving battery, while Data Saver is on and you are using mobile data, if you have not opened the app for several days, or if you have force-stopped it. In Settings you can turn on receiving while closed, which keeps the app running in the background so a message does not have to wait for that schedule. It uses more battery and puts a permanent notice on your phone while it is on. It has not been tested on phones like yours, and some phones stop it without telling you. Nothing about any of this is guaranteed, so do not rely on it for anything urgent.';

  @override
  String get disclosureMessagesExpireUnread =>
      'A message waits on the server only until your phone collects it. After a time set by whoever runs the server, whatever is still waiting is deleted and never arrives, and you will not be told which messages those were. If you go a long time without opening the app, assume you have missed some.';

  @override
  String disclosureMessagesExpireUnreadDays(int days) {
    return 'A message waits on the server only until your phone collects it. Anything still waiting after $days days is deleted and never arrives, and you will not be told which messages those were. If you go a long time without opening the app, assume you have missed some.';
  }

  @override
  String get disclosureDeviceOnlyHistory =>
      'Your messages are stored only on this phone. The server keeps no copy of your history and no backup exists, so uninstalling the app destroys it permanently.';

  @override
  String get disclosureRecoveryExcludesHistory =>
      'Your recovery secret restores your account identity on a new device. It never restores messages; those can only come from another device of yours that still works.';

  @override
  String get disclosurePairwiseGroups =>
      'Group messages use the same encryption as direct messages. The signed changes that add and remove members are built on top of it, and nobody outside the project has reviewed them. Each group message is sent as one encrypted copy for each device of each member. If this phone loses a group\'s current state, only another member\'s app can send it again, and until then you cannot send messages in that group.';

  @override
  String get disclosureOnlineStatus =>
      'While this app is open on your screen, verified contacts you share a chat with can see that you are online and when you are typing, and they learn when you open your chat with them or a group you share. After you leave the app, they see when they last saw you online. The server cannot read any of this, but it can see that your phone sends short signals to theirs while a chat is open. You can turn this off for this phone in Settings, under Show my online status. While it is off, you do not see anyone else\'s either.';

  @override
  String get disclosureUnbuiltSurfaces =>
      'You can share a display name and choose an avatar style. Profile photos and file sharing in group chats are unavailable.';

  @override
  String get disclosureIntendedUse =>
      'This build is for trying out among people who already trust each other. It is not suitable if your safety depends on your messages staying private.';

  @override
  String get disclosureChangedTitle => 'What this app tells you has changed';

  @override
  String get disclosureChangedLead =>
      'You accepted an earlier version of the statement below. Some of it was wrong or has changed, so it is being shown again. The parts that are new or different are marked.';

  @override
  String get disclosureChangedLabel => 'New or changed';

  @override
  String get contactsNewTitle => 'New';

  @override
  String get contactsNewGroup => 'New Group';

  @override
  String get contactsNewVoiceRoom => 'New Voice Room';

  @override
  String get contactsSearchLabel => 'Search contacts';

  @override
  String get contactsLoadingTitle => 'Loading contacts';

  @override
  String get contactsEmptyTitle => 'No contacts yet';

  @override
  String get contactsEmptyMessage =>
      'Look up a person by their exact username to add them to your contacts.';

  @override
  String get contactsLookupLabel => 'Find by exact username';

  @override
  String get contactsLookupHint => 'Exact username (3–32 characters)';

  @override
  String get contactsLookupAction => 'Look up';

  @override
  String get contactsLookupLoadingAction => 'Looking up…';

  @override
  String get contactsLookupInvalidUsername =>
      'Enter 3 to 32 letters, digits, or underscores.';

  @override
  String get contactsLookupNotFound => 'No account can be found by that name.';

  @override
  String contactsLookupThrottled(String wait) {
    return 'Daily lookup limit reached. Try again in $wait.';
  }

  @override
  String get contactsLookupThrottledUnknownWait =>
      'Daily lookup limit reached. Try again later.';

  @override
  String contactsLookupWaitHours(int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: '$hours hours',
      one: '1 hour',
    );
    return '$_temp0';
  }

  @override
  String contactsLookupWaitMinutes(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes minutes',
      one: '1 minute',
    );
    return '$_temp0';
  }

  @override
  String contactsLookupWaitSeconds(int seconds) {
    String _temp0 = intl.Intl.pluralLogic(
      seconds,
      locale: localeName,
      other: '$seconds seconds',
      one: '1 second',
    );
    return '$_temp0';
  }

  @override
  String get contactsLookupUnavailable =>
      'Lookup is temporarily unavailable. Please try again.';

  @override
  String get contactsLookupOffline => 'Offline — could not reach the server.';

  @override
  String get contactsLookupError =>
      'Could not look up that username. Please try again.';

  @override
  String get contactsLookupUnverifiedNote =>
      'Found by server lookup — verify safety number before trusting.';

  @override
  String get contactsLookupOpenChat => 'Open chat';

  @override
  String get contactsLookupViewProfile => 'View profile';

  @override
  String get contactsLoadMore => 'Load more contacts';

  @override
  String get contactsVerified => 'Identity verified';

  @override
  String get contactsUnverified => 'Identity not verified';

  @override
  String get contactStatusMutual => 'Verified each other';

  @override
  String get contactStatusAwaitingPeer => 'You verified';

  @override
  String get contactStatusPeerSaysVerified => 'Says they verified you';

  @override
  String get contactStatusUnverified => 'Not verified';

  @override
  String get contactStatusKeyChanged => 'Safety number changed';

  @override
  String get contactsUsernameFallback =>
      'Backend username shown until the encrypted profile and identity are authenticated.';

  @override
  String get contactProfileTitle => 'Contact profile';

  @override
  String get contactFindByUsername => 'Find by username';

  @override
  String get contactFindByUsernameHint =>
      'Enter their exact username to find them.';

  @override
  String get contactAddConfirmAction => 'Save';

  @override
  String contactAddMutualConfirmation(String name) {
    return 'Save $name to your contacts?\n\nThey can receive your current published profile and future updates while you stay mutually verified and they remain saved and unblocked, even after a shared group or voice room ends.\n\nOnce the My contacts setting is available, saving makes them eligible to see your online status under that setting if you are also in their audience. For now, both phones must allow online status.';
  }

  @override
  String get contactMessageAction => 'Message';

  @override
  String get contactMuteAction => 'Mute';

  @override
  String get contactVerifyAction => 'Verify safety number';

  @override
  String get contactSharedMediaAction => 'Shared media and files';

  @override
  String get contactClearHistoryAction => 'Clear history';

  @override
  String get contactBlockAction => 'Block';

  @override
  String get contactUnblockAction => 'Unblock';

  @override
  String get contactActionFailed => 'Could not update this contact. Try again.';

  @override
  String get chatBlockedBanner =>
      'You blocked this person. Unblock them to send messages.';

  @override
  String get contactBlocked => 'Blocked';

  @override
  String get contactAddAction => 'Add to contacts';

  @override
  String get contactAlreadySaved => 'In contacts';

  @override
  String get contactRemoveAction => 'Remove from contacts';

  @override
  String contactRemoveConfirmation(String name) {
    return 'Remove $name from contacts? Your chat history and verification stay on this phone, and $name leaves your contact list.';
  }

  @override
  String get contactBlockConfirmation =>
      'Blocking hides their direct messages, receipts, alerts, and online status on all your devices. They are not told and can still send encrypted messages to the server. Shared groups remain unaffected.';

  @override
  String get contactSensitiveBlocked =>
      'Messaging is withheld until this identity and every device pass verification.';

  @override
  String get profileEditTitle => 'Edit profile';

  @override
  String get profileDisplayNameLabel => 'Display name';

  @override
  String get profileVisibilityNote =>
      'Your display name and avatar style are end-to-end encrypted and shared only with people you share mutual verification with, and active members of shared groups or voice rooms. Blocking or removing someone stops future updates from reaching them, though unblocked members of a shared group or voice room keep access until the group or room ends. Keep personal information minimal.';

  @override
  String get profileAvatarStyleLabel => 'Avatar style';

  @override
  String get profileSaveAction => 'Save encrypted profile';

  @override
  String get profileSavingAction => 'Saving…';

  @override
  String get profileTemporaryTransport =>
      'Development build only: profile encryption and key delivery here are a stand-in, not real cryptography.';

  @override
  String get profileNotBuiltNotice =>
      'This build cannot publish a profile yet. The name and photo you choose here are not sent anywhere, and your contacts see the username you registered with.';

  @override
  String get profileSavedMessage => 'Encrypted profile published.';

  @override
  String get profileInvalidName =>
      'Enter a display name of 1 to 64 characters.';

  @override
  String get safetyTitle => 'Safety number';

  @override
  String get safetyInstructions =>
      'Compare these values in person or over another trusted channel. The server cannot confirm them for you.';

  @override
  String get safetyEmojiLabel => 'Emoji comparison';

  @override
  String get safetyNumberLabel => 'Number comparison';

  @override
  String get safetyQrLabel => 'QR safety value';

  @override
  String get safetyOutOfBandCheck =>
      'I compared the values out of band with this contact.';

  @override
  String get safetyConfirmAction => 'Confirm verified';

  @override
  String get safetyVerifiedState =>
      'Verified — the exact master key is attested by your user-signing key.';

  @override
  String get safetyUnverifiedState => 'Unverified — messaging withheld';

  @override
  String get safetyMasterChangedState =>
      'Master key changed — sensitive actions are blocked until you verify the new values out of band.';

  @override
  String get safetyInvalidDeviceState =>
      'Unsigned or invalid device — messages are withheld.';

  @override
  String get safetyForkState =>
      'Device-log fork detected — all sensitive actions are blocked.';

  @override
  String get safetyIdentityUnavailableState =>
      'A valid signed identity is unavailable.';

  @override
  String get safetyRefreshing =>
      'Verifying identity, devices, prekeys, and device log…';

  @override
  String get safetyRetryAction => 'Retry verification';

  @override
  String get safetyConfirmationRequired =>
      'Out-of-band comparison is required before confirmation.';

  @override
  String safetyVerifiedYouVerified(String peer) {
    return 'You verified $peer.';
  }

  @override
  String safetyVerifiedAwaitingPeer(String peer) {
    return 'You verified $peer. Messages start once $peer verifies you too.';
  }

  @override
  String get chatsTitle => 'Chats';

  @override
  String get chatsSearchAction => 'Search chats';

  @override
  String get chatsClearSearchAction => 'Clear search';

  @override
  String get chatsLoadingTitle => 'Loading chats';

  @override
  String get chatsErrorTitle => 'Chats are unavailable';

  @override
  String get chatsErrorMessage =>
      'The encrypted local conversation list could not be opened.';

  @override
  String get chatsEmptyTitle => 'No chats yet';

  @override
  String get chatsEmptyMessage =>
      'Start a verified direct message. Conversations will remain readable offline on this device.';

  @override
  String get chatsStartAction => 'Start a chat';

  @override
  String get chatsNoSearchResultsTitle => 'Nothing found on this phone';

  @override
  String get chatsDeviceSearchScopeNotice =>
      'This searches only the messages stored on this phone. The server never sees them, or what you search for.';

  @override
  String get chatsSearchFieldLabel => 'Search chats and contacts';

  @override
  String get chatsSearchFieldHint =>
      'Search names, usernames and latest messages';

  @override
  String get chatsSearchScopeNotice =>
      'This searches chat names, the latest message of each chat, and your contacts\' names and usernames. To search older messages, open a conversation and search inside it. Your search stays on this phone.';

  @override
  String get chatsSearchChatsHeader => 'Chats';

  @override
  String get chatsSearchContactsHeader => 'Contacts';

  @override
  String get chatsDeliveryConnectingNotice => 'Connecting…';

  @override
  String get chatsDeliverySyncingNotice => 'Syncing…';

  @override
  String get chatsDeliveryWaitingNotice => 'Waiting to reconnect…';

  @override
  String get chatsNoMessagesPreview => 'No messages yet';

  @override
  String get chatsConversationActionsLabel => 'Conversation actions';

  @override
  String get chatsMuteAction => 'Mute for 8 hours';

  @override
  String get chatsUnmuteAction => 'Unmute';

  @override
  String get chatsMarkReadAction => 'Mark as read';

  @override
  String get chatsMarkUnreadAction => 'Mark as unread';

  @override
  String get chatsDeleteAction => 'Delete chat';

  @override
  String get chatsDeleteDirectBody =>
      'This removes the chat and its history from this phone. Unsent messages and uploads will be cancelled. Messages already submitted may still arrive. Other devices keep their copies.';

  @override
  String get chatsDeleteTitle => 'Delete this chat?';

  @override
  String get chatsDeleteLocalOnlyMessage =>
      'Clearing a chat removes this device\'s local view only. It does not delete content already received by other devices.';

  @override
  String chatsItemSemantics(String title, String preview, int unreadCount) {
    return '$title. $preview. $unreadCount unread messages.';
  }

  @override
  String chatsHeldSenderLine(int count, String sender) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$sender sent you $count messages. Verify to read them.',
      one: '$sender sent you 1 message. Verify to read it.',
    );
    return '$_temp0';
  }

  @override
  String get chatsHeldSenderHint => 'Open the safety number';

  @override
  String chatsClaimSenderLine(String peer) {
    return '$peer says they verified you. Verify them to start messaging.';
  }

  @override
  String chatsClaimKeyChangedLine(String peer) {
    return '$peer\'s safety number changed. $peer says they verified you again.';
  }

  @override
  String get chatsPreviewNotVerified => 'Not verified yet';

  @override
  String chatsPreviewWaitingForPeer(String peer) {
    return 'Waiting for $peer to verify you';
  }

  @override
  String get chatsPreviewSafetyNumberChanged => 'Safety number changed';

  @override
  String chatMutualUnverifiedPanel(String peer) {
    return 'Messages start once you and $peer have verified each other. Compare safety numbers in person or on another trusted channel.';
  }

  @override
  String chatMutualPeerSaysVerifiedPanel(String peer) {
    return '$peer says they verified you. Messages start once you verify $peer too.';
  }

  @override
  String chatMutualAwaitingPeerPanel(String peer) {
    return 'You verified $peer. Messages start once $peer verifies you too. If $peer already has, their app needs the update that sends that confirmation.';
  }

  @override
  String chatMutualKeyChangedPanel(String peer) {
    return '$peer\'s safety number changed. Messages stop until you verify $peer again.';
  }

  @override
  String chatMutualKeyChangedWithClaimPanel(String peer) {
    return '$peer\'s safety number changed. Messages stop until you verify $peer again. $peer says they verified you again.';
  }

  @override
  String get chatMutualCompareSafetyNumbers => 'Compare safety numbers';

  @override
  String get chatMutualNotifyAgain => 'Notify again';

  @override
  String get chatMutualSentToday => 'Sent today';

  @override
  String chatProtocolNoticeNewer(String peer) {
    return '$peer\'s app uses a newer protocol version. Update this app to match.';
  }

  @override
  String chatProtocolNoticeOlder(String peer) {
    return '$peer\'s app uses an older protocol version and may need an update.';
  }

  @override
  String get userUnknown => 'Unknown user';

  @override
  String get chatTitle => 'Conversation';

  @override
  String get savedMessagesTitle => 'Saved Messages';

  @override
  String get savedMessagesEmptyTitle => 'Nothing saved yet';

  @override
  String get savedMessagesEmptyMessage =>
      'Messages here are local to your encrypted self-conversation and never show peer presence or receipts.';

  @override
  String get savedMessagesComposerHint => 'Write a note to yourself';

  @override
  String get chatHistoryLoading => 'Loading encrypted history';

  @override
  String get chatHistoryErrorTitle => 'History is unavailable';

  @override
  String get chatHistoryErrorMessage =>
      'The encrypted local history could not be read. No server copy exists.';

  @override
  String get chatEmptyTitle => 'Start the conversation';

  @override
  String get chatEmptyMessage =>
      'Messages are encrypted on this device before they enter the delivery queue.';

  @override
  String chatTimelineSemantics(String title) {
    return 'Message timeline for $title';
  }

  @override
  String chatMessageSemantics(String author, String message, String state) {
    return '$author: $message. State: $state.';
  }

  @override
  String get chatMessageActionsLabel => 'Message actions';

  @override
  String chatSeenByCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Seen by $count',
    );
    return '$_temp0';
  }

  @override
  String get chatNotSeenYet => 'Not seen yet';

  @override
  String get chatReadersOpenHint => 'Shows who read this message and when';

  @override
  String get chatReadersTitle => 'Seen by';

  @override
  String get chatReadTimeUnknown => 'Time unknown';

  @override
  String chatReadDateAndTime(String date, String time) {
    return '$date, $time';
  }

  @override
  String chatReaderSemantics(String name, String time) {
    return '$name: $time';
  }

  @override
  String get chatReplyAction => 'Reply';

  @override
  String get chatEditAction => 'Edit';

  @override
  String get chatForwardAction => 'Forward';

  @override
  String get chatCopyAction => 'Copy';

  @override
  String get chatStarAction => 'Star on this device';

  @override
  String get chatUnstarAction => 'Remove star';

  @override
  String get chatPinAction => 'Pin';

  @override
  String get chatUnpinAction => 'Unpin';

  @override
  String get chatDeleteAction => 'Delete';

  @override
  String get chatDeleteTitle => 'Delete message?';

  @override
  String get chatDeleteHonestMessage =>
      'Delete for me removes this device\'s local copy. Delete for everyone is best-effort and cannot force another device to forget content it already received and decrypted.';

  @override
  String get chatDeleteForMeAction => 'Delete for me';

  @override
  String get chatDeleteForEveryoneAction => 'Delete for everyone';

  @override
  String get chatCancelAction => 'Cancel';

  @override
  String get chatDeletedMessage => 'Message deleted';

  @override
  String get chatUnsupportedMessage =>
      'This message needs a newer supported protocol. Its encrypted record was retained.';

  @override
  String get chatSystemMessage => 'Conversation update';

  @override
  String get chatEditedLabel => 'edited';

  @override
  String get chatTimestampSkewed =>
      'The sender\'s clock appears inaccurate; this time is display-only.';

  @override
  String get chatReplyQuote => 'Replied message';

  @override
  String chatReactionSemantics(String emoji, int count) {
    return '$emoji reaction, $count people';
  }

  @override
  String get chatReactionSelectorLabel => 'Choose a reaction';

  @override
  String chatReactionAddAction(String emoji) {
    return 'React with $emoji';
  }

  @override
  String chatReactionRemoveAction(String emoji) {
    return 'Remove your $emoji reaction';
  }

  @override
  String get chatMoreReactionsAction => 'More emoji';

  @override
  String get chatRetrySendAction => 'Retry as a new encrypted send';

  @override
  String get chatUnreadDivider => 'Unread messages';

  @override
  String get chatLoadingOlder => 'Loading older messages';

  @override
  String get chatLoadOlderAction => 'Load older messages';

  @override
  String get chatOlderErrorAction => 'Older messages could not load — retry';

  @override
  String get chatBeginningOfHistory => 'Beginning of local history';

  @override
  String get chatJumpToLatestAction => 'Jump to latest message';

  @override
  String get chatComposerHint => 'Message';

  @override
  String get chatAttachAction => 'Attach';

  @override
  String get chatEmojiAction => 'Insert emoji';

  @override
  String get chatEmojiPanelCloseAction => 'Close emoji panel';

  @override
  String get emojiPickerLabel => 'Emoji picker';

  @override
  String get emojiPickerSearchHint => 'Search emoji';

  @override
  String get chatSendAction => 'Send encrypted message';

  @override
  String get chatSaveEditAction => 'Save encrypted edit';

  @override
  String get chatCancelContextAction => 'Cancel reply or edit';

  @override
  String get chatEditingMessage => 'Editing message';

  @override
  String chatReplyingTo(String author) {
    return 'Replying to $author';
  }

  @override
  String get chatOfflineQueueNotice =>
      'Offline — sending stores encrypted queue work locally until this server is reachable.';

  @override
  String get chatWithheldUnverifiedIdentity =>
      'Messaging withheld: verify this identity out of band before sending.';

  @override
  String get chatWithheldUnverifiedDevice =>
      'Messaging withheld: an unsigned or invalid device cannot receive messages.';

  @override
  String get chatWithheldMasterChanged =>
      'Messaging withheld: the contact\'s master key changed and must be verified again.';

  @override
  String get chatWithheldLogFork =>
      'Messaging withheld: a device-log fork indicates possible server equivocation.';

  @override
  String get chatWithheldPq =>
      'Messaging withheld: required ML-KEM post-quantum key material is unavailable. The app will not downgrade.';

  @override
  String chatPinnedBanner(int count) {
    return '$count pinned messages';
  }

  @override
  String get chatPinnedExpandAction => 'View all';

  @override
  String get chatPinnedMessagesTitle => 'Pinned messages';

  @override
  String get chatTypingStatus => 'typing…';

  @override
  String get chatPeerOnline => 'online';

  @override
  String chatPeerLastSeenToday(String time) {
    return 'last seen today at $time';
  }

  @override
  String chatPeerLastSeenYesterday(String time) {
    return 'last seen yesterday at $time';
  }

  @override
  String chatPeerLastSeenOn(String date) {
    return 'last seen $date';
  }

  @override
  String get chatSearchAction => 'Search in chat';

  @override
  String get chatSearchInputLabel => 'Search local messages';

  @override
  String get chatSearchEmptyQueryTitle => 'Search this device\'s history';

  @override
  String get chatMoreAction => 'More conversation actions';

  @override
  String get chatYouAuthor => 'You';

  @override
  String get attachmentChoosePrompt => 'Choose encrypted media or a file.';

  @override
  String get attachmentsNotBuiltNotice =>
      'Group chats cannot send files yet. Files can be sent in direct chats and in Saved Messages.';

  @override
  String get attachmentPhotoOption => 'Photo or video';

  @override
  String get attachmentFileOption => 'File';

  @override
  String get attachmentCameraOption => 'Camera';

  @override
  String get attachmentImageLabel => 'Encrypted image';

  @override
  String get attachmentFileLabel => 'Encrypted attachment';

  @override
  String get attachmentVideoLabel => 'Encrypted video';

  @override
  String get attachmentPickBusy =>
      'A picker is already open. Finish with it first.';

  @override
  String attachmentPickTooLarge(String size) {
    return 'This file is too large to send. The largest file is $size.';
  }

  @override
  String get attachmentPickUnsupportedImage =>
      'This picture cannot be read on this phone. Send it as a file instead.';

  @override
  String get attachmentPickUnreadable =>
      'The file could not be read. Nothing was attached.';

  @override
  String get attachmentPickNoCamera =>
      'No camera app is available on this phone.';

  @override
  String get attachmentPickRefused =>
      'The phone refused the file. Nothing was attached.';

  @override
  String get attachmentPickMalformed =>
      'The picker gave an answer this app does not accept. Nothing was attached.';

  @override
  String get attachmentEnqueueFailed =>
      'The attachment could not be added. Nothing was sent.';

  @override
  String get attachmentPreviewTitle => 'Send an attachment';

  @override
  String get attachmentPreviewImageLabel => 'The picture to send';

  @override
  String attachmentPreviewFileSize(String size) {
    return 'Size: $size';
  }

  @override
  String attachmentPreviewUploadSize(String size) {
    return 'Upload size: $size';
  }

  @override
  String attachmentPreviewRemaining(String size) {
    return 'Left today: $size';
  }

  @override
  String attachmentPreviewOverRemainder(
    String upload,
    String remaining,
    String time,
  ) {
    return 'This upload needs $upload, and today has $remaining left. The allowance resets at $time.';
  }

  @override
  String get attachmentPreviewNotTaken =>
      'This server takes no upload of this size.';

  @override
  String get attachmentCaptionLabel => 'Caption';

  @override
  String get attachmentCaptionHint => 'Add a caption (optional)';

  @override
  String attachmentCaptionCharacters(int count, int limit) {
    return '$count/$limit characters';
  }

  @override
  String attachmentCaptionBytes(int count, int limit) {
    return '$count/$limit bytes of details';
  }

  @override
  String attachmentCaptionTooLong(int limit) {
    return 'With this caption the file\'s details pass $limit bytes, the most an attachment carries. Shorten the caption.';
  }

  @override
  String get attachmentSendAction => 'Send';

  @override
  String attachmentSizeBytes(String value) {
    return '$value B';
  }

  @override
  String attachmentSizeKilobytes(String value) {
    return '$value KB';
  }

  @override
  String attachmentSizeMegabytes(String value) {
    return '$value MB';
  }

  @override
  String get attachmentUploadsLabel => 'Uploads';

  @override
  String get attachmentUploadWaiting => 'Waiting';

  @override
  String get attachmentUploadEncrypting => 'Encrypting';

  @override
  String get attachmentUploadUploading => 'Uploading';

  @override
  String get attachmentUploadSending => 'Sending';

  @override
  String attachmentUploadProgress(String state, int percent) {
    return '$state, $percent%';
  }

  @override
  String attachmentUploadAllowanceSpent(String time) {
    return 'Today\'s upload allowance is spent. It resets at $time.';
  }

  @override
  String get attachmentUploadTooLarge =>
      'The file is too large for the server.';

  @override
  String get attachmentUploadStorageFull =>
      'The server\'s storage is full. Try again later.';

  @override
  String get attachmentUploadThrottled =>
      'Too many transfers. Try again in a minute.';

  @override
  String get attachmentUploadOffline =>
      'No connection. Try again when you are online.';

  @override
  String get attachmentUploadFailed => 'The upload failed.';

  @override
  String get attachmentUploadCancelAction => 'Cancel upload';

  @override
  String get attachmentUploadRetryAction => 'Retry upload';

  @override
  String get attachmentUploadDiscardAction => 'Discard upload';

  @override
  String attachmentUploadAnnouncement(String name, String state) {
    return '$name: $state';
  }

  @override
  String attachmentTileSemantics(
    String kind,
    String name,
    String size,
    String state,
  ) {
    return '$kind: $name, $size, $state';
  }

  @override
  String get attachmentNotDownloaded => 'Not downloaded';

  @override
  String get attachmentDownloadWaiting => 'Waiting to download';

  @override
  String attachmentDownloading(int percent) {
    return 'Downloading, $percent%';
  }

  @override
  String attachmentVerifying(int percent) {
    return 'Verifying, $percent%';
  }

  @override
  String get attachmentReady => 'Downloaded and verified';

  @override
  String get attachmentExpired =>
      'Expired: the server no longer keeps this file';

  @override
  String get attachmentDamaged =>
      'Damaged: this file did not pass the check, and nothing was kept';

  @override
  String get attachmentDownloadFailed => 'The download failed';

  @override
  String get attachmentDownloadHint => 'Download';

  @override
  String get attachmentCancelDownloadHint => 'Cancel the download';

  @override
  String get attachmentRetryDownloadHint => 'Try the download again';

  @override
  String get attachmentDetailsHint => 'Show Open, Save and Share';

  @override
  String get attachmentPictureUnavailable => 'This picture cannot be shown';

  @override
  String attachmentDetailsLine(String type, String size) {
    return '$type · $size';
  }

  @override
  String attachmentServerRetention(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other:
          'The server keeps the encrypted copy for up to $days days after it was sent.',
      one:
          'The server keeps the encrypted copy for up to 1 day after it was sent.',
    );
    return '$_temp0';
  }

  @override
  String get attachmentOpenAction => 'Open';

  @override
  String get attachmentSaveAction => 'Save';

  @override
  String get attachmentShareAction => 'Share';

  @override
  String get attachmentOpenNoApp =>
      'No app on this phone can open this file. Save it instead.';

  @override
  String get attachmentSaveFailed => 'The file could not be saved.';

  @override
  String get attachmentFileMissing =>
      'The file is no longer on this phone. Download it again from its message.';

  @override
  String get attachmentActionFailed => 'The phone did not take the file.';

  @override
  String chatDeleteAttachmentNote(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other:
          'The encrypted copy on the server stays until it expires, up to $days days, and nobody can read it without the key in the message.',
      one:
          'The encrypted copy on the server stays until it expires, up to 1 day, and nobody can read it without the key in the message.',
    );
    return '$_temp0';
  }

  @override
  String get chatActionFailedMessage =>
      'That action could not be completed. No security guarantee was weakened.';

  @override
  String get chatStateLocalOnly => 'saved locally only';

  @override
  String get chatStateQueued => 'queued offline';

  @override
  String get chatStateEncrypting => 'encrypting';

  @override
  String get chatStateSending => 'sending to server';

  @override
  String get chatStateAccepted => 'accepted by server relay';

  @override
  String get chatStateDelivered => 'durably delivered to a recipient device';

  @override
  String get chatStateRead => 'read receipt received';

  @override
  String get chatStateFailed => 'send failed';

  @override
  String get chatStateReceived => 'received';

  @override
  String get groupCreateTitle => 'Create Group';

  @override
  String get groupPickMembersTitle => 'Pick members';

  @override
  String get groupDetailsTitle => 'Group details';

  @override
  String get groupNextAction => 'Next';

  @override
  String get groupBackAction => 'Back';

  @override
  String get groupCreateAction => 'Create';

  @override
  String get groupCreatingState => 'Creating local group preview…';

  @override
  String get groupCreateFailed =>
      'The group could not be created. Nothing was sent.';

  @override
  String get groupSelectMemberMessage => 'Select at least one member.';

  @override
  String get groupMemberLimitMessage =>
      'A group can have at most 50 members, including you.';

  @override
  String get groupFanoutCostNote =>
      'Every group message is encrypted separately for each device of each member. A group of 50 people with three devices each makes about 150 copies of one message, so a message in a large group takes longer to send and shows how many copies have gone out.';

  @override
  String get groupNameLabel => 'Group name';

  @override
  String get groupDescriptionLabel => 'Description (optional)';

  @override
  String get groupPhotoAction => 'Choose encrypted photo';

  @override
  String get groupPhotoSelected => 'A local preview photo is selected';

  @override
  String get groupSearchMembersLabel => 'Search members';

  @override
  String groupSelectedCount(int count) {
    return '$count selected';
  }

  @override
  String groupMemberCount(int count) {
    return '$count members';
  }

  @override
  String groupOnlineCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count online',
    );
    return '$_temp0';
  }

  @override
  String groupMemberCountOnline(String members, String online) {
    return '$members · $online';
  }

  @override
  String groupTypingOne(String name) {
    return '$name is typing…';
  }

  @override
  String groupTypingTwo(String first, String second) {
    return '$first and $second are typing…';
  }

  @override
  String groupTypingMany(String name, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$name and $count others are typing…',
      one: '$name and 1 other are typing…',
    );
    return '$_temp0';
  }

  @override
  String get groupInfoTitle => 'Group Info';

  @override
  String get groupEditTitle => 'Edit Group';

  @override
  String get groupEditAction => 'Edit';

  @override
  String get groupAddMembersAction => 'Add members';

  @override
  String get groupLeaveAction => 'Leave group';

  @override
  String get groupRemoveAction => 'Remove from group';

  @override
  String get groupPromoteAction => 'Make admin';

  @override
  String get groupDemoteAction => 'Make member';

  @override
  String get groupTransferOwnerAction => 'Transfer ownership';

  @override
  String get groupRoleOwner => 'Owner';

  @override
  String get groupRoleAdmin => 'Admin';

  @override
  String get groupRoleMember => 'Member';

  @override
  String get groupInvitePolicyLabel => 'Who can add members';

  @override
  String get groupInviteOwnerOnly => 'Owner only';

  @override
  String get groupInviteAdmins => 'Owner and admins';

  @override
  String get groupInviteEveryone => 'All members';

  @override
  String get groupHistorySharingLabel =>
      'Show available past history to new members';

  @override
  String get groupHistorySharingNote =>
      'When this is on, an existing member’s device intentionally re-shares the backlog to the newcomer. The server cannot reconstruct or send that history, and the source device may have only partial history.';

  @override
  String get groupSaveAction => 'Save';

  @override
  String get groupCancelAction => 'Cancel';

  @override
  String get groupPermissionChanged =>
      'Your role changed. These settings can no longer be saved.';

  @override
  String get groupMembershipUpdatingState =>
      'Membership is updating. Sending and member changes are paused.';

  @override
  String get groupRemovedState =>
      'You were removed. Past content on this device stays readable, but new messages in this group no longer reach you.';

  @override
  String get groupLeftState => 'You left this group. This copy is read-only.';

  @override
  String get groupQueueGapState =>
      'Messages may have been lost while this device was away. A member has been asked for the group\'s current state, and sending resumes when it arrives.';

  @override
  String get groupForkState =>
      'Two conflicting group changes arrived. The group is paused, and the app will not choose between them.';

  @override
  String get groupControlQuarantineState =>
      'An invalid or unauthorized group control was quarantined.';

  @override
  String get groupReadOnlyLabel => 'Read-only group';

  @override
  String get groupMessageHint => 'Message group';

  @override
  String get groupSendFailed => 'The message was not saved. Nothing was sent.';

  @override
  String get groupNoDescription => 'No description';

  @override
  String get groupMembersSection => 'Members';

  @override
  String get groupVerifiedMember => 'Verified identity';

  @override
  String get groupUnknownMember => 'Unknown member';

  @override
  String get groupConfirmRemoveTitle => 'Remove member?';

  @override
  String get groupConfirmRemoveBody =>
      'This member stops receiving new messages from the group. Content they already received cannot be erased.';

  @override
  String get groupConfirmLeaveTitle => 'Leave group?';

  @override
  String get groupConfirmLeaveBody =>
      'The group and its history will be deleted from this phone, and you will stop receiving its messages. The other members keep their copies.';

  @override
  String get groupOwnerMustTransfer =>
      'Transfer ownership before leaving this group.';

  @override
  String get groupActionFailed =>
      'That group change could not be committed. The previous group state is unchanged.';

  @override
  String get groupMemberPickerEmpty => 'No eligible contacts found';

  @override
  String get groupWithheldUpdating =>
      'Messaging withheld: membership is updating.';

  @override
  String get groupWithheldRemoved =>
      'Messaging withheld: this group is read-only on this device.';

  @override
  String get groupWithheldQueueGap =>
      'Messaging withheld until a member confirms this group\'s current state.';

  @override
  String get groupWithheldConflict =>
      'Messaging withheld: a group control conflict is quarantined.';

  @override
  String get sustainedNotificationTitle => 'Kept open in the background';

  @override
  String get sustainedChannelName => 'Running in the background';

  @override
  String get sustainedChannelDescription =>
      'Shown while the app is kept open so that messages can arrive.';

  @override
  String get voiceCallNotificationTitle => 'Call in progress';

  @override
  String get voiceCallChannelName => 'Voice calls';

  @override
  String get voiceCallChannelDescription =>
      'Shown while you are in a call, so that the call keeps your microphone when you open another app. It never names anyone in the call.';

  @override
  String get settingsSustainedTitle => 'Receiving while closed';

  @override
  String get settingsSustainedOff =>
      'Off. Your phone looks for messages on its own schedule, which is slow and often not at all.';

  @override
  String get settingsSustainedHolding =>
      'On. The app is kept open in the background, and there is a permanent notice on your phone while it is.';

  @override
  String get settingsSustainedAlertsWithheld =>
      'On, but notifications are switched off, so nothing would tell you a message arrived.';

  @override
  String get settingsSustainedExemptionWithdrawn =>
      'On, but your phone has taken back permission to run while it saves battery.';

  @override
  String get settingsSustainedStopped => 'On, but it is not running right now.';

  @override
  String get settingsSustainedUnavailable => 'Not available in this build.';

  @override
  String get settingsOnlineStatusTitle => 'Show my online status';

  @override
  String get settingsOnlineStatusSummary =>
      'Off on this phone: nobody sees when you are online or typing, and you do not see anyone\'s.';

  @override
  String get settingsOnlineStatusSaveFailed =>
      'This choice could not be saved on this phone.';

  @override
  String get settingsDiscoverabilityTitle =>
      'Let people find me by my username';

  @override
  String get settingsDiscoverabilitySummary =>
      'On by default. When off, searching your exact username finds no account. Contacts and shared groups or voice rooms who already have your account ID can still reach you, and your username stays taken on registration. Once contact codes are available, anyone you show your code to can still add you.';

  @override
  String get settingsDiscoverabilityLoading => 'Checking account setting…';

  @override
  String get settingsDiscoverabilityLoadFailed =>
      'Could not load this setting from the server.';

  @override
  String get settingsDiscoverabilitySaveFailed =>
      'Could not update this setting on the server.';

  @override
  String get sustainedTitle => 'Receiving while closed';

  @override
  String get sustainedWhatItDoes =>
      'Normally your phone stops this app when you leave it, and only lets it look for new messages every fifteen minutes at best. Turned on, the app is kept open in the background instead, so a message can reach you without waiting for that. How quickly it does on your phone has not been measured.';

  @override
  String get sustainedWhatItCosts =>
      'It uses more battery, because the app stays connected. It puts a permanent notice on your phone saying the app is running: anyone who unlocks your phone and looks can see it, and it stays there until you turn this off. It is hidden on the lock screen.';

  @override
  String get sustainedWhatItCannotPromise =>
      'Your phone is allowed to stop it at any time and will not say so. It stops completely if you force-stop the app, or set its battery use to restricted. This app cannot promise it will keep working, only that it will tell you here when it can see that it is not.';

  @override
  String get sustainedNeedsTitle => 'What your phone needs from you';

  @override
  String get sustainedNeedsAlerts =>
      'Permission to show notifications. Without it a message could arrive and nothing would tell you.';

  @override
  String get sustainedNeedsExemption =>
      'Permission to keep working while your phone saves battery. Your phone will ask you directly.';

  @override
  String get sustainedNeedsVendor =>
      'On Samsung and Xiaomi phones, one more thing: the phone puts unused apps to sleep on its own, and this app must be excluded. Only you can do this, and this app cannot check whether you have.';

  @override
  String get sustainedVendorAction => 'Open my phone\'s settings';

  @override
  String get sustainedTurnOn => 'Turn on';

  @override
  String get sustainedTurnOff => 'Turn off';

  @override
  String get sustainedStatusOff =>
      'Off. Nothing is running and nothing is shown on your phone.';

  @override
  String get sustainedStatusHolding => 'On. The app is being kept open.';

  @override
  String get sustainedStatusAlertsWithheld =>
      'Notifications are switched off for this app, so this has been stopped. Turn notifications on and it will start again.';

  @override
  String get sustainedStatusExemptionWithdrawn =>
      'Your phone has taken back permission to work while it saves battery, so this has been stopped. This can happen on its own after a phone update. Turn it on again to ask for the permission once more.';

  @override
  String get sustainedStatusStopped =>
      'Not running at the moment. Your phone may have stopped it.';

  @override
  String get sustainedStatusUnavailable => 'Not available in this build.';

  @override
  String get sustainedRefusedAlerts =>
      'Not turned on: notifications are still switched off for this app.';

  @override
  String get sustainedRefusedExemption =>
      'Not turned on: your phone did not give permission to work while it saves battery.';

  @override
  String get sustainedRefusedPlatform =>
      'Not turned on: your phone refused to let the app keep running. Some phones do this until the app is excluded from putting apps to sleep.';

  @override
  String get sustainedRefusedNotRecorded =>
      'Not turned on: the choice could not be saved on this phone, and it would not survive a restart.';

  @override
  String get sustainedRefusedUnavailable => 'Not available in this build.';

  @override
  String settingsSignedInAs(String username) {
    return 'Signed in as $username';
  }

  @override
  String get settingsProfileSummary =>
      'Your display name and photo, and what other people can see';

  @override
  String get settingsSavedMessagesSummary =>
      'Notes to yourself, kept on this phone';

  @override
  String get settingsSecurityTitle => 'Security & recovery';

  @override
  String get settingsSecuritySummary =>
      'Replace your recovery secret and review verified contacts';

  @override
  String get settingsAppearanceSummary =>
      'Theme and language on this phone only';

  @override
  String get settingsAboutTitle => 'About';

  @override
  String get settingsAboutSummary =>
      'Version, what this build is, and a report you can copy';

  @override
  String get settingsLogOutTitle => 'Log out';

  @override
  String get settingsLogOutConfirmTitle => 'Log out of this device?';

  @override
  String get settingsLogOutConfirmBody =>
      'Everything this phone holds is erased: your messages, your contacts and the keys that decrypt them. The server keeps no copy of your history, so nothing comes back when you sign in again — only another device that still has your history can send it to you. Your recovery secret restores your identity, never your messages.';

  @override
  String get settingsLogOutConfirmAction => 'Log out and erase';

  @override
  String get settingsCancelAction => 'Cancel';

  @override
  String get settingsEraseAccountTitle => 'Erase this account';

  @override
  String get settingsEraseAccountSummary =>
      'Delete everything the server holds for this account. This cannot be undone.';

  @override
  String get eraseAccountConfirmTitle => 'Erase this account?';

  @override
  String get eraseAccountServerScope =>
      'Everything the server holds for this account is deleted: your devices, your keys, your published identity, your profile, and every message still waiting to be delivered to you.';

  @override
  String get eraseAccountPeerCopies =>
      'The copies other people hold are not erased. Every message you sent was decrypted on the phone of the person you sent it to and is stored there. Nothing in this reaches another device.';

  @override
  String eraseAccountAttachments(int days) {
    return 'Files you uploaded stay on the server for up to $days days, until the retention window ends. Nothing stored with a file names your account, so there is no set of them this can delete.';
  }

  @override
  String get eraseAccountUsernameFreed =>
      'Your username becomes free again at once. Someone else may register it.';

  @override
  String get eraseAccountPasswordLabel => 'Your password';

  @override
  String get eraseAccountPasswordPurpose =>
      'The password is sent with this one request and is stored nowhere.';

  @override
  String get eraseAccountAction => 'Erase account';

  @override
  String get eraseAccountWorkingAction => 'Erasing…';

  @override
  String get eraseAccountResponseLostMessage =>
      'We did not receive an answer. To retry erasing your account, enter your password and submit again.';

  @override
  String eraseAccountWrongPassword(int used, int allowed) {
    return 'That password is wrong. $used of $allowed tries used. After $allowed wrong tries this username is locked for fifteen minutes — here and on the sign-in screen, on every device.';
  }

  @override
  String eraseAccountThrottled(String wait) {
    return 'Too many attempts. Try again in $wait.';
  }

  @override
  String get eraseAccountThrottledUnknownWait =>
      'Too many attempts. Try again later.';

  @override
  String eraseAccountWaitMinutes(int minutes) {
    return '$minutes minutes';
  }

  @override
  String eraseAccountWaitSeconds(int seconds) {
    return '$seconds seconds';
  }

  @override
  String get appearanceTitle => 'Appearance';

  @override
  String get appearanceLocalOnlyNotice =>
      'These two settings stay on this phone. They are not sent anywhere and nobody else can see them.';

  @override
  String get appearanceThemeSection => 'Theme';

  @override
  String get appearanceThemeSystem => 'Follow my phone';

  @override
  String get appearanceThemeLight => 'Light';

  @override
  String get appearanceThemeDark => 'Dark';

  @override
  String get appearanceContrastNotice =>
      'High contrast follows your phone’s accessibility settings and has no switch here.';

  @override
  String get appearanceLanguageSection => 'Language';

  @override
  String get appearanceLanguageSystem => 'Follow my phone';

  @override
  String get appearanceLanguageEnglish => 'English';

  @override
  String get appearanceLanguagePersian => 'فارسی';

  @override
  String get appearanceNotStoredNotice =>
      'This phone could not save the choice. It applies now and goes back to following your phone when the app restarts.';

  @override
  String get securitySettingsTitle => 'Security & recovery';

  @override
  String get securityRecoveryTitle => 'Recovery secret';

  @override
  String get securityRecoveryBody =>
      'A recovery secret is shown once, when it is made, and this app never keeps a copy — so it cannot be shown again. If you have lost yours, or somebody else may have seen it, make a new one here. The server holds only an unreadable backup of your identity, never your messages.';

  @override
  String get securityRecoveryAction => 'Make a new recovery secret';

  @override
  String get securitySafetyNumbersTitle => 'Safety numbers';

  @override
  String get securitySafetyNumbersSummary =>
      'Which contacts you have checked in person, and which you have not';

  @override
  String get safetyNumbersReviewBody =>
      'Open a contact to compare their safety number in person or over another channel you trust. Until you do, messaging with them is withheld.';

  @override
  String get recoveryRotationTitle => 'New recovery secret';

  @override
  String get recoveryRotationExplain =>
      'This makes a new secret for the identity you already have. Your contacts stay verified and your other devices stay linked — only the secret that unlocks your identity backup changes.';

  @override
  String get recoveryRotationCost =>
      'The secret you have now stops working as soon as the new one is made. Write the new one down before you leave this screen: it is shown once and this app keeps no copy.';

  @override
  String get recoveryRotationNoHistoryNotice =>
      'A recovery secret brings back who you are, never what was said. Message history lives on your devices and nowhere else.';

  @override
  String get recoveryRotationStartAction => 'Make the new secret';

  @override
  String get recoveryRotationWorking => 'Making a new secret…';

  @override
  String get recoveryRotationDoneTitle => 'Write this down now';

  @override
  String get recoveryRotationShownOnce =>
      'This is the only time this secret is shown. The old one no longer works.';

  @override
  String get recoveryRotationScreenshotNotice =>
      'Screenshots are blocked on this screen, and a copy is cleared from the clipboard after a minute.';

  @override
  String get recoveryRotationCopyAction => 'Copy the secret';

  @override
  String get recoveryRotationCopiedMessage =>
      'Copied. It will be cleared in a minute.';

  @override
  String get recoveryRotationCopyUnavailable =>
      'This build cannot use the clipboard safely, so copying is switched off. Write the secret down instead.';

  @override
  String get recoveryRotationFinishAction => 'I have written it down';

  @override
  String get recoveryRotationFailedTitle => 'Nothing changed';

  @override
  String get recoveryRotationFailedBody =>
      'The new secret was not saved on the server, so your current recovery secret still works. Try again when you have a connection.';

  @override
  String get recoveryRotationUnavailableBody =>
      'This device has no completed identity to protect, so there is nothing to replace. Finish setting up encryption first.';

  @override
  String get aboutVersionLabel => 'Version';

  @override
  String get aboutDisclosureLabel => 'Statement revision';

  @override
  String get aboutLocalOnlyNotice =>
      'Everything on this screen was read from this phone. Nothing was fetched and nothing was sent.';

  @override
  String get diagnosticsTitle => 'Diagnostics report';

  @override
  String get diagnosticsSummary =>
      'A short technical report you can copy and send to whoever runs your server';

  @override
  String get diagnosticsExplain =>
      'This is everything the report contains, exactly as it will be copied. It carries no message, no name, no address, no key and no identifier — only settings, states and rough counts.';

  @override
  String get diagnosticsNothingSentNotice =>
      'Copying puts it on this phone’s clipboard. The app sends it nowhere; where it goes next is your choice.';

  @override
  String get diagnosticsLoadingTitle => 'Reading this device…';

  @override
  String get diagnosticsCopyAction => 'Copy the report';

  @override
  String get diagnosticsCopiedMessage => 'Report copied.';

  @override
  String get diagnosticsCopyFailed =>
      'This phone did not let the app use the clipboard.';

  @override
  String get diagnosticsRefreshAction => 'Read again';

  @override
  String chatSearchTruncatedNotice(int shown) {
    return 'Showing the first $shown matches. Type more of the message to narrow it down.';
  }

  @override
  String chatSearchResultCount(int count) {
    return '$count matches on this phone';
  }

  @override
  String get chatClearHistoryTitle => 'Clear this conversation?';

  @override
  String get chatClearHistoryBody =>
      'Every message in this conversation is removed from this phone and cannot be brought back here. The other person keeps their copy, and your other devices keep theirs.';

  @override
  String get chatClearHistoryAction => 'Clear on this phone';

  @override
  String get linkedDevicesRefreshAction => 'Refresh';

  @override
  String get linkedDevicesLabelsEncrypted =>
      'Device names are encrypted on this phone';

  @override
  String get linkedDevicesLoadingTitle => 'Loading your devices';

  @override
  String get linkedDevicesUnavailableTitle => 'Device list unavailable';

  @override
  String get linkedDevicesUnavailableMessage =>
      'This device could not read the list. Check your connection and try again.';

  @override
  String get linkedDevicesEmptyTitle => 'No other devices';

  @override
  String get linkedDevicesThisDevice => 'This device';

  @override
  String get linkedDevicesUnnamed => 'Unnamed device';

  @override
  String get linkedDevicesCurrentSubtitle => 'The device you are using now';

  @override
  String linkedDevicesAdded(String date) {
    return 'Added: $date';
  }

  @override
  String get linkedDevicesRenameAction => 'Rename';

  @override
  String get linkedDevicesRemoveAction => 'Remove';

  @override
  String get linkedDevicesRenameTitle => 'Rename device';

  @override
  String get linkedDevicesRenameLabel => 'Device name';

  @override
  String get linkedDevicesSaveAction => 'Save';

  @override
  String get linkedDevicesRemoveTitle => 'Remove this device?';

  @override
  String get linkedDevicesRemoveSelfTitle => 'Remove the device you are using?';

  @override
  String get linkedDevicesRemoveBody =>
      'The device stops being able to read new messages, and this cannot be undone. Everything it holds stays on it until it is signed out or erased.';

  @override
  String get linkedDevicesRemoveSelfBody =>
      'This phone is signed out and everything on it is erased, including your messages and the keys that decrypt them. This cannot be undone.';

  @override
  String get linkedDevicesAddTitle => 'Add another device';

  @override
  String get linkedDevicesAddBody =>
      'Install the app on the other device, sign in there, and enter your recovery secret when it asks. It appears in this list once it is signed. Keep this phone online afterwards so it can send your history across; the server has no copy to send.';

  @override
  String get voiceRoomsLoadingTitle => 'Loading your rooms';

  @override
  String get voiceRoomsLoadingBody =>
      'Reading the rooms stored on this device.';

  @override
  String get voiceRoomsEmptyTitle => 'No voice rooms yet';

  @override
  String get voiceRoomsEmptyBody =>
      'A voice room is a standalone room for calls. It lives on its members\' devices, and the server never holds it.';

  @override
  String get voiceRoomsCreateAction => 'Create a room';

  @override
  String get voiceRoomsOfflineNotice =>
      'Offline — showing the rooms saved on this device. A call cannot start until the server is reachable.';

  @override
  String get voiceRoomsNoVoiceTitle => 'This server does not offer voice';

  @override
  String get voiceRoomsNoVoiceBody =>
      'It has no relay to carry a call, so rooms cannot be created or joined here. No other service is used in its place.';

  @override
  String get voiceRoomsErrorBody =>
      'The rooms on this device could not be read.';

  @override
  String voiceRoomStateLive(int count) {
    return 'Live now · $count';
  }

  @override
  String get voiceRoomStateEmpty => 'Empty';

  @override
  String get voiceRoomStateWaiting => 'Asking a member for its state';

  @override
  String get voiceRoomStateConflict => 'Paused by conflicting changes';

  @override
  String get voiceRoomStateLeft => 'You left this room';

  @override
  String get voiceRoomStateRemoved => 'You were removed from this room';

  @override
  String get voiceRoomCreateTitle => 'New voice room';

  @override
  String voiceRoomCreateStep(int step) {
    return 'Step $step of 3';
  }

  @override
  String get voiceRoomNameLabel => 'Room name';

  @override
  String get voiceRoomNamePrivacyNote =>
      'Encrypted on this device. The server never sees it.';

  @override
  String get voiceRoomStandaloneNote =>
      'A voice room stands on its own. It is not attached to a chat or a group, and everyone you invite joins as an equal: any member can invite, remove or rename.';

  @override
  String get voiceRoomNameEmpty => 'Give the room a name.';

  @override
  String get voiceRoomNameTooLong =>
      'This name is too long. Shorten it to 100 characters or fewer.';

  @override
  String get voiceRoomContinueAction => 'Continue';

  @override
  String get voiceRoomInviteStepTitle => 'Who to invite';

  @override
  String voiceRoomSelectedCount(int count) {
    return '$count selected';
  }

  @override
  String get voiceRoomNoVerifiedTitle => 'Nobody to invite yet';

  @override
  String get voiceRoomNoVerifiedBody =>
      'You can invite only contacts whose safety number you have checked, and none are verified yet.';

  @override
  String get voiceRoomVerifyContactAction => 'Verify a contact';

  @override
  String get voiceRoomSelectAtLeastOne =>
      'Choose at least one person to invite.';

  @override
  String get voiceRoomMemberLimit =>
      'A room holds at most 50 members, you included.';

  @override
  String get voiceRoomReviewTitle => 'Ready to create';

  @override
  String get voiceRoomReviewBody =>
      'Creating signs the room on this device and sends it, encrypted, to everyone you chose. Each of them has the room once their device receives it, and the server never holds it.';

  @override
  String voiceRoomReviewMembers(int count) {
    return 'People invited: $count';
  }

  @override
  String get voiceRoomCreateAction => 'Create room';

  @override
  String get voiceRoomCreatingState =>
      'Signing the room and queueing it for the people you chose…';

  @override
  String get voiceRoomCreateFailed =>
      'The room could not be created. Nothing was sent.';

  @override
  String get voiceRoomInfoTitle => 'Room info';

  @override
  String get voiceRoomRenameAction => 'Rename';

  @override
  String get voiceRoomRenameTitle => 'Rename this room';

  @override
  String get voiceRoomRenameBody =>
      'The new name is signed on this device and sent to every member, who see it when their device next receives messages.';

  @override
  String get voiceRoomSaveAction => 'Save';

  @override
  String get voiceRoomCancelAction => 'Cancel';

  @override
  String get voiceRoomRenameFailed =>
      'The room was not renamed. Nothing was sent.';

  @override
  String get voiceRoomStartCallAction => 'Start a call';

  @override
  String get voiceRoomReturnToCallAction => 'Return to the call';

  @override
  String get voiceRoomJoinOffline =>
      'A call cannot start while the server is unreachable.';

  @override
  String get voiceRoomJoinWaits => 'Joining waits for the room\'s state.';

  @override
  String get voiceRoomJoinPaused =>
      'Joining is paused until the room is settled.';

  @override
  String get voiceRoomJoinOtherCall =>
      'You are in a call in another room. Leave it before you start one here.';

  @override
  String voiceRoomMembersCount(int count) {
    return '$count members';
  }

  @override
  String get voiceRoomYou => 'You';

  @override
  String get voiceRoomInviteAction => 'Invite people';

  @override
  String get voiceRoomLeaveAction => 'Leave room';

  @override
  String get voiceRoomLeaveTitle => 'Leave this room?';

  @override
  String get voiceRoomLeaveBody =>
      'Leaving is a signed change that the other members apply. It ends your membership and your access to this room\'s calls. It does not delete the room: the others keep it, and the server holds nothing to delete. Coming back needs a fresh invitation from one of them.';

  @override
  String get voiceRoomChangeFailed =>
      'The change could not be committed. The room is unchanged.';

  @override
  String get voiceRoomWaitingNotice =>
      'Changes to this room may have been lost while this device was away. A member has been asked for its current state, and joining, inviting, renaming and leaving resume when it arrives.';

  @override
  String get voiceRoomConflictNotice =>
      'Two members changed this room at the same moment. The room is paused and the app will not choose between them: joining, inviting, renaming and leaving wait until it is settled outside the app, if need be with a new room.';

  @override
  String get voiceRoomControlQuarantineNotice =>
      'A change to this room could not be accepted, so the room is paused. Joining, inviting, renaming and leaving wait until it is settled outside the app.';

  @override
  String voiceRoomRemovedByNotice(String name) {
    return '$name removed you from this room. What you saw stays on this device, but you have no access to its calls. Coming back needs a fresh invitation.';
  }

  @override
  String get voiceRoomRemovedNotice =>
      'A member removed you from this room. What you saw stays on this device, but you have no access to its calls. Coming back needs a fresh invitation.';

  @override
  String get voiceRoomLeftNotice =>
      'You left this room. Coming back needs a fresh invitation from a member.';

  @override
  String get voiceRoomNoVoiceNotice =>
      'This server does not offer voice, so no call can start in this room.';

  @override
  String get voiceRoomPrivacyNote =>
      'The room\'s name and members exist only on its members\' devices. The server stores neither and could not read either.';

  @override
  String get voiceRoomNotFoundTitle => 'This room is not on this device';

  @override
  String get voiceRoomNotFoundBody =>
      'This device holds no room with this link.';

  @override
  String get voiceRoomVerified => 'Verified';

  @override
  String get voiceRoomNotVerified => 'Not verified';

  @override
  String get voiceRoomVerifyAction => 'Verify safety number';

  @override
  String get voiceRoomNotVerifiedNote =>
      'You have not checked this person\'s safety number, so nothing proves the key belongs to them.';

  @override
  String get voiceRoomRemoveMemberAction => 'Remove from room';

  @override
  String voiceRoomRemoveMemberTitle(String name) {
    return 'Remove $name?';
  }

  @override
  String voiceRoomRemoveMemberBody(String name) {
    return 'Removing is a signed change every member applies. $name\'s connections to this room\'s calls close, and coming back needs a fresh invitation. Any member can remove any other, and the only remedy for a removal is a new room.';
  }

  @override
  String voiceRoomInviteTitle(String roomName) {
    return 'Invite to $roomName';
  }

  @override
  String get voiceRoomInviteNoneLeftTitle => 'No one left to invite';

  @override
  String get voiceRoomInviteNoneLeftBody =>
      'Everyone whose safety number you have checked is already in this room.';

  @override
  String voiceRoomInviteSubmit(int count) {
    return 'Invite the people chosen ($count)';
  }

  @override
  String get voiceRoomInvitingState =>
      'Signing the invitation and queueing it…';

  @override
  String get voiceRoomInviteFailed =>
      'Nobody was added. The room is unchanged.';

  @override
  String get voiceRoomInviteTooLong =>
      'This room\'s signed history is too long to hand to a new member in one message, so nobody was added.';

  @override
  String get voiceRoomInviteNote =>
      'Each person you invite is sent the room\'s whole signed history, so their device can check it for itself.';

  @override
  String get voiceRoomInviteRoomFull =>
      'This room has 50 members, the most it can hold.';

  @override
  String voiceCallCount(int count) {
    return '$count in the call';
  }

  @override
  String voiceCallCountStale(int count) {
    return '$count in the call · last known';
  }

  @override
  String get voiceCallMinimizeAction => 'Keep the call and go back';

  @override
  String get voiceCallPreJoinTitle => 'Join the call?';

  @override
  String get voiceCallPreJoinBody =>
      'Joining sends your microphone to each person in this call. Your phone asks for the microphone next, if it has not already.';

  @override
  String get voiceCallJoinAction => 'Join';

  @override
  String get voiceCallNotNowAction => 'Not now';

  @override
  String get voiceCallAskingMicrophone =>
      'Waiting for your answer about the microphone…';

  @override
  String get voiceCallStartingService => 'Getting the call ready…';

  @override
  String get voiceCallConnectingTitle => 'Connecting to the call';

  @override
  String get voiceCallConnectingBody =>
      'Nothing from your microphone is sent until a connection is up.';

  @override
  String get voiceCallMicDeniedTitle => 'Microphone access is off';

  @override
  String get voiceCallMicDeniedBody =>
      'This room is audio only, so there is nothing to join without a microphone. Nothing was sent.';

  @override
  String get voiceCallMicDeniedPermanentlyBody =>
      'This room is audio only, so there is nothing to join without a microphone. Android will not ask again here: you can allow the microphone for this app in the system settings.';

  @override
  String get voiceCallOpenSettingsAction => 'Open settings';

  @override
  String get voiceCallTryAgainAction => 'Try again';

  @override
  String get voiceCallBackToRoomsAction => 'Back to rooms';

  @override
  String get voiceCallServiceRefusedTitle => 'The call could not start';

  @override
  String get voiceCallServiceNotInForegroundBody =>
      'A call can start only while this app is on screen. Nothing was sent.';

  @override
  String get voiceCallServiceRefusedBody =>
      'Your phone did not let the call keep the microphone while you use other apps, so the call was not started and nothing was sent.';

  @override
  String get voiceCallFullTitle => 'This call is full';

  @override
  String get voiceCallFullBody =>
      'Ten people are already in it, and a call holds ten at most, because every phone sends its audio to every other phone. You can try again when someone leaves.';

  @override
  String get voiceCallNoVoiceTitle => 'Voice is not set up on this server';

  @override
  String get voiceCallNoVoiceBody =>
      'Your server has no voice relay configured. Nothing else can carry the call, and nothing will be substituted.';

  @override
  String get voiceCallThrottledTitle => 'Too many attempts';

  @override
  String get voiceCallThrottledBody =>
      'The server asked this device to wait before joining again.';

  @override
  String voiceCallTryAgainIn(int seconds) {
    return 'Try again in ${seconds}s';
  }

  @override
  String get voiceCallOfflineTitle => 'No connection to the server';

  @override
  String get voiceCallOfflineBody =>
      'A call cannot start while the server is unreachable. Nothing else will be tried in its place.';

  @override
  String get voiceCallWaitingTitle => 'Waiting for this room\'s state';

  @override
  String get voiceCallWaitingBody =>
      'This device may be missing a change to the room, so a call waits until a member answers.';

  @override
  String get voiceCallConflictTitle => 'Joining is paused';

  @override
  String get voiceCallConflictBody =>
      'This room is paused until its members settle a change to it outside the app.';

  @override
  String get voiceCallRemovedTitle => 'You were removed from this room';

  @override
  String get voiceCallLeftRoomTitle => 'You left this room';

  @override
  String get voiceCallEndedChatDropped =>
      'The call ended, and its chat was dropped.';

  @override
  String get voiceCallLocalFailureTitle =>
      'This phone could not open its microphone or a connection';

  @override
  String get voiceCallLocalFailureBody =>
      'The call ended. Nothing more was sent.';

  @override
  String get voiceCallAlreadyInCallTitle => 'You are already in a call';

  @override
  String get voiceCallAlreadyInCallBody => 'Leave it before you join another.';

  @override
  String get voiceCallRelayNote =>
      'Your audio crosses this server\'s relay rather than going straight between phones, so its path is longer than a direct one. The relay passes it on and cannot hear it.';

  @override
  String get voiceCallSocketDegraded =>
      'Audio is fine. Room chat, joins and leaves are not updating until the connection to the server returns.';

  @override
  String get voiceCallNotificationHidden =>
      'Notifications are off for this app, so the call\'s notice is not in your notifications. Android still lists the call among the active apps in quick settings.';

  @override
  String get voiceCallAloneTitle => 'You are the only one here';

  @override
  String get voiceCallAloneBody =>
      'The call stays open. Invite someone, or wait for a member to join.';

  @override
  String get voiceCallWaitingForOthers => 'Waiting for the others to answer…';

  @override
  String get voiceCallMuteAction => 'Mute';

  @override
  String get voiceCallUnmuteAction => 'Unmute';

  @override
  String get voiceCallInviteAction => 'Invite';

  @override
  String get voiceCallLeaveAction => 'Leave';

  @override
  String get voiceCallMicOn => 'Your microphone is on';

  @override
  String get voiceCallMicMuted => 'You are muted';

  @override
  String get voiceCallPeopleTab => 'People';

  @override
  String get voiceCallChatTab => 'Room chat';

  @override
  String get voiceCallReturnBanner => 'Return to the call';

  @override
  String voiceTileAnotherDevice(String name) {
    return '$name (another device)';
  }

  @override
  String get voiceTileMuted => 'Muted';

  @override
  String get voiceTileMicOn => 'Microphone on';

  @override
  String get voiceTileConnecting => 'Connecting';

  @override
  String get voiceTileConnected => 'Connected';

  @override
  String get voiceTileReconnecting => 'Reconnecting';

  @override
  String get voiceTileNotReachable => 'Not reachable';

  @override
  String get voiceTileIdentityBlocked => 'Safety number changed';

  @override
  String get voiceTileIncompatible => 'Needs a newer app';

  @override
  String get voiceTileRestartingIce => 'Renewing its connection';

  @override
  String voiceTileConnectingBody(String name) {
    return 'An encrypted connection with $name is being set up.';
  }

  @override
  String voiceTileConnectedBody(String name) {
    return 'Audio between you and $name is encrypted end to end by your two phones.';
  }

  @override
  String voiceTileReconnectingBody(String name) {
    return 'The path to $name dropped. Audio with them stops until it comes back.';
  }

  @override
  String voiceTileNotReachableBody(String name) {
    return '$name\'s device did not answer after several tries, so there is no audio between you. Your audio with the others carries on.';
  }

  @override
  String voiceTileIdentityBlockedBody(String name) {
    return '$name\'s safety number changed. Audio between you has stopped until you check the new number. Your audio with the others carries on.';
  }

  @override
  String voiceTileIncompatibleBody(String name) {
    return '$name\'s app speaks a version of calls this one does not, so there is no audio between you. One of you needs to update.';
  }

  @override
  String voiceTileRestartingIceBody(String name) {
    return 'The relay connection to $name is being renewed. The audio keeps its old path meanwhile.';
  }

  @override
  String get voiceChatNote =>
      'Temporary and best-effort. Cleared when the call ends; others may keep what they read.';

  @override
  String get voiceChatEmpty =>
      'Nothing said yet. Messages here are gone when the call ends.';

  @override
  String get voiceChatStale =>
      'This chat is not updating. Your messages are not being delivered, and new ones will not appear.';

  @override
  String get voiceChatHint => 'Message the call';

  @override
  String get voiceChatSendAction => 'Send';

  @override
  String voiceChatTooLong(int count) {
    return 'That message is too long to send. Shorten it by $count characters.';
  }

  @override
  String get voiceChatUnsendable =>
      'That message holds characters that cannot be sent.';

  @override
  String get voiceChatNotSent => 'That message was not sent.';

  @override
  String get voiceChatUnavailable => 'Chat unavailable';

  @override
  String get contactsNewVoiceRoomUnavailable =>
      'This server does not offer voice.';

  @override
  String get voiceRoomsErrorTitle => 'Rooms are unavailable';
}
