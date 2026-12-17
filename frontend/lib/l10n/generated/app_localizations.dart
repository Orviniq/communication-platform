import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_fa.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'generated/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('fa'),
  ];

  /// The provisional product name used until final branding is approved.
  ///
  /// In en, this message translates to:
  /// **'Communication Platform'**
  String get appTitle;

  /// The application title for visibly non-production builds.
  ///
  /// In en, this message translates to:
  /// **'Communication Platform (Development)'**
  String get developmentAppTitle;

  /// A persistent warning that the running app is not production.
  ///
  /// In en, this message translates to:
  /// **'Development configuration'**
  String get developmentConfiguration;

  /// Bootstrap text shown before product screens are implemented.
  ///
  /// In en, this message translates to:
  /// **'Flutter foundation is ready'**
  String get foundationReady;

  /// No description provided for @bootstrapLoadingConfiguration.
  ///
  /// In en, this message translates to:
  /// **'Loading secure configuration…'**
  String get bootstrapLoadingConfiguration;

  /// No description provided for @bootstrapCheckingStorage.
  ///
  /// In en, this message translates to:
  /// **'Checking protected storage…'**
  String get bootstrapCheckingStorage;

  /// No description provided for @bootstrapDiscoveringIdentity.
  ///
  /// In en, this message translates to:
  /// **'Checking this device…'**
  String get bootstrapDiscoveringIdentity;

  /// No description provided for @bootstrapValidatingTrust.
  ///
  /// In en, this message translates to:
  /// **'Verifying server trust…'**
  String get bootstrapValidatingTrust;

  /// No description provided for @bootstrapCheckingServer.
  ///
  /// In en, this message translates to:
  /// **'Connecting to the server…'**
  String get bootstrapCheckingServer;

  /// No description provided for @bootstrapReady.
  ///
  /// In en, this message translates to:
  /// **'Ready'**
  String get bootstrapReady;

  /// No description provided for @notProvisionedTitle.
  ///
  /// In en, this message translates to:
  /// **'App not provisioned'**
  String get notProvisionedTitle;

  /// No description provided for @notProvisionedMessage.
  ///
  /// In en, this message translates to:
  /// **'Install a provisioned copy of this app from a trusted source. There is no connection bypass.'**
  String get notProvisionedMessage;

  /// No description provided for @protectedStorageUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'Protected storage unavailable'**
  String get protectedStorageUnavailableTitle;

  /// No description provided for @protectedStorageUnavailableMessage.
  ///
  /// In en, this message translates to:
  /// **'This device cannot safely open local identity or session data. Fix protected storage, then retry.'**
  String get protectedStorageUnavailableMessage;

  /// No description provided for @trustFailureTitle.
  ///
  /// In en, this message translates to:
  /// **'Server trust could not be verified'**
  String get trustFailureTitle;

  /// No description provided for @androidTrustFailureMessage.
  ///
  /// In en, this message translates to:
  /// **'The private certificate authority or server certificate pins do not match this provisioned app. Reinstall a trusted provisioned copy or contact the operator. You cannot continue past this check.'**
  String get androidTrustFailureMessage;

  /// No description provided for @webTrustFailureMessage.
  ///
  /// In en, this message translates to:
  /// **'Install the operator-provided private certificate authority in this operating system or browser, verify its fingerprint through the independent provisioning channel, then retry. The web app cannot install or bypass certificate trust.'**
  String get webTrustFailureMessage;

  /// No description provided for @serverUnreachableTitle.
  ///
  /// In en, this message translates to:
  /// **'Can\'t reach the server'**
  String get serverUnreachableTitle;

  /// No description provided for @serverUnreachableMessage.
  ///
  /// In en, this message translates to:
  /// **'Check access to the provisioned server and try again.'**
  String get serverUnreachableMessage;

  /// No description provided for @retryAction.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get retryAction;

  /// No description provided for @loginDestination.
  ///
  /// In en, this message translates to:
  /// **'Login'**
  String get loginDestination;

  /// No description provided for @chatsDestination.
  ///
  /// In en, this message translates to:
  /// **'Chats'**
  String get chatsDestination;

  /// No description provided for @voiceRoomsDestination.
  ///
  /// In en, this message translates to:
  /// **'Voice Rooms'**
  String get voiceRoomsDestination;

  /// No description provided for @settingsDestination.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settingsDestination;

  /// Badge for a surface that really transmits and encrypts but is neither reviewed nor standardised and whose state is disposable (ADR-045, SurfaceMaturity.experimental).
  ///
  /// In en, this message translates to:
  /// **'Experimental'**
  String get maturityExperimentalLabel;

  /// Badge for a surface that is routed and visible but has no implementation behind it (ADR-045, SurfaceMaturity.notBuilt). It replaces "Structural placeholder - not for shipping", which was developer wording and which contradicted itself in a build that does ship.
  ///
  /// In en, this message translates to:
  /// **'Not built yet'**
  String get maturityNotBuiltLabel;

  /// No description provided for @settingsLinkedDevicesTitle.
  ///
  /// In en, this message translates to:
  /// **'Linked Devices'**
  String get settingsLinkedDevicesTitle;

  /// No description provided for @settingsLinkedDevicesSummary.
  ///
  /// In en, this message translates to:
  /// **'Review, rename, or revoke devices on this account'**
  String get settingsLinkedDevicesSummary;

  /// No description provided for @settingsAppearanceTitle.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get settingsAppearanceTitle;

  /// No description provided for @settingsNotificationsTitle.
  ///
  /// In en, this message translates to:
  /// **'Notifications'**
  String get settingsNotificationsTitle;

  /// Revision 5 (ADR-052) corrected the second half. Until then this said an alert 'can only reach you while this app is running', which stopped being true when the deferred catch-up (ADR-049) and the sustained delivery run (ADR-051) began reconciling alerts from isolates with no activity at all.
  ///
  /// In en, this message translates to:
  /// **'On. An alert says only that something arrived, never who sent it or what it says. It can reach you while the app is closed, but only when your phone next lets the app look for messages.'**
  String get settingsNotificationsOn;

  /// No description provided for @settingsNotificationsOff.
  ///
  /// In en, this message translates to:
  /// **'Off. Nothing will tell you a message arrived unless you are looking at the app.'**
  String get settingsNotificationsOff;

  /// No description provided for @settingsNotificationsUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Not available in this build.'**
  String get settingsNotificationsUnavailable;

  /// One action for every off state. Android shows its permission prompt when it still will, and this opens the system notification settings for this app when it will not, because a second refusal is permanent and the app can no longer prompt.
  ///
  /// In en, this message translates to:
  /// **'Turn on'**
  String get settingsNotificationsTurnOn;

  /// Names the notification category in Android system settings for this app. Users adjust sound and importance there, so the name has to be recognisable out of context.
  ///
  /// In en, this message translates to:
  /// **'Messages'**
  String get notificationsChannelName;

  /// No description provided for @notificationsChannelDescription.
  ///
  /// In en, this message translates to:
  /// **'Tells you that something arrived. It never shows who sent it or what it says.'**
  String get notificationsChannelDescription;

  /// No description provided for @notificationsNewMessage.
  ///
  /// In en, this message translates to:
  /// **'New message'**
  String get notificationsNewMessage;

  /// The entire content of the alert. It names nobody and quotes nothing, so a lock screen, a heads-up over another app, and a notification-listener app all learn only that the app has something waiting.
  ///
  /// In en, this message translates to:
  /// **'New messages'**
  String get notificationsNewMessages;

  /// No description provided for @chatsPlaceholderTitle.
  ///
  /// In en, this message translates to:
  /// **'Chats structure'**
  String get chatsPlaceholderTitle;

  /// No description provided for @chatsPlaceholderBody.
  ///
  /// In en, this message translates to:
  /// **'The routed conversation list and detail regions are ready for later feature pieces.'**
  String get chatsPlaceholderBody;

  /// No description provided for @settingsPlaceholderTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings structure'**
  String get settingsPlaceholderTitle;

  /// No description provided for @settingsPlaceholderBody.
  ///
  /// In en, this message translates to:
  /// **'The routed settings list and detail regions are ready for later feature pieces.'**
  String get settingsPlaceholderBody;

  /// No description provided for @threadPlaceholderTitle.
  ///
  /// In en, this message translates to:
  /// **'Conversation detail'**
  String get threadPlaceholderTitle;

  /// No description provided for @newChatPlaceholderTitle.
  ///
  /// In en, this message translates to:
  /// **'New conversation'**
  String get newChatPlaceholderTitle;

  /// No description provided for @placeholderBody.
  ///
  /// In en, this message translates to:
  /// **'This part of the app is not built yet.'**
  String get placeholderBody;

  /// No description provided for @composeChat.
  ///
  /// In en, this message translates to:
  /// **'Start a conversation'**
  String get composeChat;

  /// No description provided for @composeVoiceRoom.
  ///
  /// In en, this message translates to:
  /// **'Create a voice room'**
  String get composeVoiceRoom;

  /// No description provided for @returnToVoiceRoom.
  ///
  /// In en, this message translates to:
  /// **'Return to voice room: {roomName}'**
  String returnToVoiceRoom(String roomName);

  /// No description provided for @keyboardNavigationHint.
  ///
  /// In en, this message translates to:
  /// **'Keyboard: Alt+1 Chats, Alt+2 Voice Rooms, Alt+3 Settings'**
  String get keyboardNavigationHint;

  /// No description provided for @routeLabel.
  ///
  /// In en, this message translates to:
  /// **'Route: {route}'**
  String routeLabel(String route);

  /// No description provided for @authLoginTitle.
  ///
  /// In en, this message translates to:
  /// **'Log in'**
  String get authLoginTitle;

  /// No description provided for @authLoginSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Sign in to your account on the provisioned server.'**
  String get authLoginSubtitle;

  /// No description provided for @authRegisterTitle.
  ///
  /// In en, this message translates to:
  /// **'Create account'**
  String get authRegisterTitle;

  /// No description provided for @authRegisterSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Choose a username and password. The owner must activate the account before you can use it.'**
  String get authRegisterSubtitle;

  /// No description provided for @authUsernameLabel.
  ///
  /// In en, this message translates to:
  /// **'Username'**
  String get authUsernameLabel;

  /// No description provided for @authPasswordLabel.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get authPasswordLabel;

  /// No description provided for @authConfirmPasswordLabel.
  ///
  /// In en, this message translates to:
  /// **'Confirm password'**
  String get authConfirmPasswordLabel;

  /// No description provided for @authUsernameHint.
  ///
  /// In en, this message translates to:
  /// **'3–32 lowercase letters, numbers, or underscores'**
  String get authUsernameHint;

  /// No description provided for @authPasswordHint.
  ///
  /// In en, this message translates to:
  /// **'10–256 characters'**
  String get authPasswordHint;

  /// No description provided for @authPasswordPurpose.
  ///
  /// In en, this message translates to:
  /// **'Your password signs you in. It cannot recover your cryptographic identity or message history.'**
  String get authPasswordPurpose;

  /// No description provided for @authLoginAction.
  ///
  /// In en, this message translates to:
  /// **'Log in'**
  String get authLoginAction;

  /// No description provided for @authLoggingInAction.
  ///
  /// In en, this message translates to:
  /// **'Logging in…'**
  String get authLoggingInAction;

  /// No description provided for @authCreateAccountAction.
  ///
  /// In en, this message translates to:
  /// **'Create account'**
  String get authCreateAccountAction;

  /// No description provided for @authCreatingAccountAction.
  ///
  /// In en, this message translates to:
  /// **'Creating account…'**
  String get authCreatingAccountAction;

  /// No description provided for @authSecurityNoticeAction.
  ///
  /// In en, this message translates to:
  /// **'Security & how this app protects you'**
  String get authSecurityNoticeAction;

  /// Title of the single security notice. It is shown as the mandatory last step of device enrollment and again whenever the notice is re-opened from Settings or from the pre-login link.
  ///
  /// In en, this message translates to:
  /// **'What this app protects — and what it doesn\'t'**
  String get securityNoticeTitle;

  /// No description provided for @authBackToLoginAction.
  ///
  /// In en, this message translates to:
  /// **'Back to login'**
  String get authBackToLoginAction;

  /// No description provided for @authBackAction.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get authBackAction;

  /// No description provided for @authUsernameFormatError.
  ///
  /// In en, this message translates to:
  /// **'Use 3–32 letters, numbers, or underscores.'**
  String get authUsernameFormatError;

  /// No description provided for @authPasswordLengthError.
  ///
  /// In en, this message translates to:
  /// **'Password must be between 10 and 256 characters.'**
  String get authPasswordLengthError;

  /// No description provided for @authPasswordsMismatchError.
  ///
  /// In en, this message translates to:
  /// **'Passwords do not match.'**
  String get authPasswordsMismatchError;

  /// No description provided for @authInvalidCredentialsMessage.
  ///
  /// In en, this message translates to:
  /// **'Username or password is incorrect.'**
  String get authInvalidCredentialsMessage;

  /// No description provided for @authInactiveAccountMessage.
  ///
  /// In en, this message translates to:
  /// **'This account is waiting for the owner to activate it.'**
  String get authInactiveAccountMessage;

  /// No description provided for @authUsernameTakenMessage.
  ///
  /// In en, this message translates to:
  /// **'That username is already taken.'**
  String get authUsernameTakenMessage;

  /// No description provided for @authRateLimitedMessage.
  ///
  /// In en, this message translates to:
  /// **'Too many attempts. Please wait and try again.'**
  String get authRateLimitedMessage;

  /// No description provided for @authOfflineMessage.
  ///
  /// In en, this message translates to:
  /// **'The provisioned server cannot be reached. Check your connection and try again.'**
  String get authOfflineMessage;

  /// No description provided for @authMalformedResponseMessage.
  ///
  /// In en, this message translates to:
  /// **'The server returned an invalid response. Try again or contact the operator.'**
  String get authMalformedResponseMessage;

  /// No description provided for @authInvalidInputMessage.
  ///
  /// In en, this message translates to:
  /// **'Check the highlighted information and try again.'**
  String get authInvalidInputMessage;

  /// No description provided for @authSessionExpiredMessage.
  ///
  /// In en, this message translates to:
  /// **'Your session has expired. Log in again.'**
  String get authSessionExpiredMessage;

  /// No description provided for @authRevokedMessage.
  ///
  /// In en, this message translates to:
  /// **'This session is no longer valid. Local data from this installation was removed.'**
  String get authRevokedMessage;

  /// No description provided for @authStorageUnavailableMessage.
  ///
  /// In en, this message translates to:
  /// **'Protected storage is unavailable. Fix device storage and try again.'**
  String get authStorageUnavailableMessage;

  /// No description provided for @authErasureConfirmedMessage.
  ///
  /// In en, this message translates to:
  /// **'The server erased your account.'**
  String get authErasureConfirmedMessage;

  /// No description provided for @authErasureInferredMessage.
  ///
  /// In en, this message translates to:
  /// **'Your account appears to have been erased after the previous request.'**
  String get authErasureInferredMessage;

  /// No description provided for @authErasureUnknownMessage.
  ///
  /// In en, this message translates to:
  /// **'Your session was revoked. We could not determine whether your account was erased.'**
  String get authErasureUnknownMessage;

  /// No description provided for @authErasureConfirmedCleanupFailedMessage.
  ///
  /// In en, this message translates to:
  /// **'The server erased your account. Retry cleanup on this device before signing in again.'**
  String get authErasureConfirmedCleanupFailedMessage;

  /// No description provided for @authErasureInferredCleanupFailedMessage.
  ///
  /// In en, this message translates to:
  /// **'Your account appears to have been erased. Retry cleanup on this device before signing in again.'**
  String get authErasureInferredCleanupFailedMessage;

  /// No description provided for @authErasureUnknownCleanupFailedMessage.
  ///
  /// In en, this message translates to:
  /// **'Your session was revoked and account erasure is unconfirmed. Retry cleanup on this device before signing in again.'**
  String get authErasureUnknownCleanupFailedMessage;

  /// No description provided for @authLocalCleanupFailedMessage.
  ///
  /// In en, this message translates to:
  /// **'Signed out, but local data on this device could not be completely removed. Retry cleanup before signing in again.'**
  String get authLocalCleanupFailedMessage;

  /// No description provided for @authRetryCleanupAction.
  ///
  /// In en, this message translates to:
  /// **'Retry cleanup'**
  String get authRetryCleanupAction;

  /// No description provided for @authRetryingCleanupAction.
  ///
  /// In en, this message translates to:
  /// **'Retrying cleanup…'**
  String get authRetryingCleanupAction;

  /// No description provided for @authGenericErrorMessage.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong. Please try again.'**
  String get authGenericErrorMessage;

  /// No description provided for @authPendingTitle.
  ///
  /// In en, this message translates to:
  /// **'Waiting for activation'**
  String get authPendingTitle;

  /// No description provided for @authPendingMessage.
  ///
  /// In en, this message translates to:
  /// **'Your account is waiting for the owner to activate it.'**
  String get authPendingMessage;

  /// No description provided for @authPendingNoPollingMessage.
  ///
  /// In en, this message translates to:
  /// **'There is no automatic activation check. When the owner has activated your account, return to login and enter your password again.'**
  String get authPendingNoPollingMessage;

  /// No description provided for @authCheckAgainAction.
  ///
  /// In en, this message translates to:
  /// **'Check again'**
  String get authCheckAgainAction;

  /// No description provided for @authRestoringSession.
  ///
  /// In en, this message translates to:
  /// **'Restoring your secure session…'**
  String get authRestoringSession;

  /// No description provided for @authSecurityNoticeMessage.
  ///
  /// In en, this message translates to:
  /// **'Your login password authenticates your account. A separate recovery secret protects cryptographic identity material. Neither secret restores message history from the server.'**
  String get authSecurityNoticeMessage;

  /// No description provided for @enrollmentSetupTitle.
  ///
  /// In en, this message translates to:
  /// **'Setting up encryption on this device'**
  String get enrollmentSetupTitle;

  /// No description provided for @enrollmentWithheldMessage.
  ///
  /// In en, this message translates to:
  /// **'Finishing secure device setup. Messaging stays unavailable until every security step completes.'**
  String get enrollmentWithheldMessage;

  /// No description provided for @enrollmentRecoveryTitle.
  ///
  /// In en, this message translates to:
  /// **'Your recovery secret'**
  String get enrollmentRecoveryTitle;

  /// No description provided for @enrollmentRecoveryExplanation.
  ///
  /// In en, this message translates to:
  /// **'Save this secret somewhere safe. It restores your account\'s cryptographic identity if your devices are lost. It does not restore messages; the server has no message-history copy.'**
  String get enrollmentRecoveryExplanation;

  /// No description provided for @enrollmentRecoverySeparate.
  ///
  /// In en, this message translates to:
  /// **'This recovery secret is separate from your login password. The server never sees it.'**
  String get enrollmentRecoverySeparate;

  /// No description provided for @enrollmentCopyAction.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get enrollmentCopyAction;

  /// No description provided for @enrollmentCopiedMessage.
  ///
  /// In en, this message translates to:
  /// **'Recovery secret copied. The clipboard will be cleared shortly.'**
  String get enrollmentCopiedMessage;

  /// No description provided for @enrollmentSavedCheck.
  ///
  /// In en, this message translates to:
  /// **'I\'ve saved the recovery secret somewhere safe.'**
  String get enrollmentSavedCheck;

  /// No description provided for @enrollmentContinueAction.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get enrollmentContinueAction;

  /// No description provided for @enrollmentConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Confirm your recovery secret is safe'**
  String get enrollmentConfirmTitle;

  /// No description provided for @enrollmentConfirmCheck.
  ///
  /// In en, this message translates to:
  /// **'Yes, I\'ve stored my recovery secret somewhere safe.'**
  String get enrollmentConfirmCheck;

  /// No description provided for @enrollmentConfirmAction.
  ///
  /// In en, this message translates to:
  /// **'Confirm and finish setup'**
  String get enrollmentConfirmAction;

  /// No description provided for @enrollmentBackToSecretAction.
  ///
  /// In en, this message translates to:
  /// **'Back to recovery secret'**
  String get enrollmentBackToSecretAction;

  /// No description provided for @enrollmentRestoreTitle.
  ///
  /// In en, this message translates to:
  /// **'Restore cryptographic identity'**
  String get enrollmentRestoreTitle;

  /// No description provided for @enrollmentRestoreExplanation.
  ///
  /// In en, this message translates to:
  /// **'Enter your recovery secret to unlock the encrypted identity backup on this device. Message history is not in this backup.'**
  String get enrollmentRestoreExplanation;

  /// No description provided for @enrollmentRecoverySecretLabel.
  ///
  /// In en, this message translates to:
  /// **'Recovery secret'**
  String get enrollmentRecoverySecretLabel;

  /// No description provided for @enrollmentRestoreAction.
  ///
  /// In en, this message translates to:
  /// **'Restore identity'**
  String get enrollmentRestoreAction;

  /// No description provided for @enrollmentRestoringAction.
  ///
  /// In en, this message translates to:
  /// **'Restoring identity…'**
  String get enrollmentRestoringAction;

  /// No description provided for @enrollmentWrongSecretMessage.
  ///
  /// In en, this message translates to:
  /// **'The recovery secret could not unlock this identity backup. Check it and try again.'**
  String get enrollmentWrongSecretMessage;

  /// No description provided for @enrollmentAmbiguousTitle.
  ///
  /// In en, this message translates to:
  /// **'Registration needs reconciliation'**
  String get enrollmentAmbiguousTitle;

  /// No description provided for @enrollmentAmbiguousMessage.
  ///
  /// In en, this message translates to:
  /// **'The server may have registered this device before the response was lost. The app will not register another device until it can safely reconcile the unsigned device.'**
  String get enrollmentAmbiguousMessage;

  /// No description provided for @enrollmentReconcileAction.
  ///
  /// In en, this message translates to:
  /// **'Reconcile registration'**
  String get enrollmentReconcileAction;

  /// No description provided for @enrollmentDeviceLimitMessage.
  ///
  /// In en, this message translates to:
  /// **'This account has reached its device limit. Remove an old device from an existing installation, then retry.'**
  String get enrollmentDeviceLimitMessage;

  /// No description provided for @enrollmentIdentityRequiredMessage.
  ///
  /// In en, this message translates to:
  /// **'The account identity must be repaired from an existing device before another device can be added.'**
  String get enrollmentIdentityRequiredMessage;

  /// No description provided for @enrollmentBackupMissingMessage.
  ///
  /// In en, this message translates to:
  /// **'No identity backup is available. This device cannot be cross-signed with a recovery secret.'**
  String get enrollmentBackupMissingMessage;

  /// No description provided for @enrollmentStaleVersionMessage.
  ///
  /// In en, this message translates to:
  /// **'A newer identity or backup version exists. Secure setup is blocked to avoid overwriting it.'**
  String get enrollmentStaleVersionMessage;

  /// No description provided for @enrollmentInvalidVectorMessage.
  ///
  /// In en, this message translates to:
  /// **'Security verification failed. This device remains unverified and messaging is unavailable.'**
  String get enrollmentInvalidVectorMessage;

  /// No description provided for @enrollmentLogConflictMessage.
  ///
  /// In en, this message translates to:
  /// **'The signed device log changed concurrently or did not match. Secure setup is blocked.'**
  String get enrollmentLogConflictMessage;

  /// No description provided for @enrollmentUnsupportedMessage.
  ///
  /// In en, this message translates to:
  /// **'This installation does not support the required secure enrollment protocol.'**
  String get enrollmentUnsupportedMessage;

  /// No description provided for @enrollmentGenericMessage.
  ///
  /// In en, this message translates to:
  /// **'Secure setup could not continue. Try again.'**
  String get enrollmentGenericMessage;

  /// No description provided for @enrollmentIdentityRecoveredTitle.
  ///
  /// In en, this message translates to:
  /// **'Identity recovered'**
  String get enrollmentIdentityRecoveredTitle;

  /// No description provided for @enrollmentNoHistoryMessage.
  ///
  /// In en, this message translates to:
  /// **'Your cryptographic identity is ready. No message history was restored: history can only come later from an existing online device, and history transfer is not part of this setup.'**
  String get enrollmentNoHistoryMessage;

  /// No description provided for @enrollmentProtectsHeading.
  ///
  /// In en, this message translates to:
  /// **'What it DOES protect'**
  String get enrollmentProtectsHeading;

  /// The permanent half of the security notice, so it must stay true of every build. It deliberately names no feature: until ADR-052 it read 'messages, files, and voice audio', and the artifact that carried it could not send a file or carry a second of audio (ADR-052).
  ///
  /// In en, this message translates to:
  /// **'Everything you write is encrypted on this phone before it leaves it. The server, anyone watching the network, and anyone who takes the server can see that you are using this app, but not what you wrote.'**
  String get enrollmentProtectsBody;

  /// No description provided for @enrollmentDoesNotProtectHeading.
  ///
  /// In en, this message translates to:
  /// **'What it does NOT protect'**
  String get enrollmentDoesNotProtectHeading;

  /// Rewritten at ADR-052 out of the project's own vocabulary and into the reader's. It previously said 'social graph', 'out of band' and 'compare fingerprints'; the screen it points at is titled Safety number, so a reader could not follow the instruction they were given.
  ///
  /// In en, this message translates to:
  /// **'It does not hide when you connect, from where, how much you send, or who you talk to. Whoever runs the server can see all of that. It cannot tell you that a new contact is really who they say they are until you and they compare the safety number this app shows, in person or over another channel you trust. And it cannot protect messages already open on a phone somebody else has taken or broken into.'**
  String get enrollmentDoesNotProtectBody;

  /// No description provided for @enrollmentUnderstandAction.
  ///
  /// In en, this message translates to:
  /// **'I understand'**
  String get enrollmentUnderstandAction;

  /// Heading of the deployment disclosure section, rendered only by a build that is handed to someone else (ADR-045).
  ///
  /// In en, this message translates to:
  /// **'What this build is'**
  String get disclosureBuildTitle;

  /// No description provided for @disclosureNoIndependentReview.
  ///
  /// In en, this message translates to:
  /// **'Nobody outside the project has reviewed this app\'s encryption. It is written and tested by one person, and a mistake in it would not have been caught.'**
  String get disclosureNoIndependentReview;

  /// Revision 10 (ADR-094). It offers receiving while closed again, with its battery cost, its permanent notice and the statement that it is untested and unguaranteed. Revision 9 had removed the offer while ADR-053 withheld the capability from every build that reaches a user. No sentence here may give a delivery time: nobody has measured one.
  ///
  /// In en, this message translates to:
  /// **'While this app is open, messages arrive as they are sent. While it is closed, your phone looks for new ones on its own schedule — fifteen minutes apart at best, usually far less often, and not at all while it is saving battery, while Data Saver is on and you are using mobile data, if you have not opened the app for several days, or if you have force-stopped it. In Settings you can turn on receiving while closed, which keeps the app running in the background so a message does not have to wait for that schedule. It uses more battery and puts a permanent notice on your phone while it is on. It has not been tested on phones like yours, and some phones stop it without telling you. Nothing about any of this is guaranteed, so do not rely on it for anything urgent.'**
  String get disclosureBestEffortDelivery;

  /// Added at revision 5 (ADR-052). Every earlier revision described delivery only as slow, which an ordinary reader takes to mean eventual. The server prunes undelivered envelopes on a retention timer it does not publish to clients, so late and never are different outcomes and only one of them was disclosed.
  ///
  /// In en, this message translates to:
  /// **'A message waits on the server only until your phone collects it. After a time set by whoever runs the server, whatever is still waiting is deleted and never arrives, and you will not be told which messages those were. If you go a long time without opening the app, assume you have missed some.'**
  String get disclosureMessagesExpireUnread;

  /// No description provided for @disclosureMessagesExpireUnreadDays.
  ///
  /// In en, this message translates to:
  /// **'A message waits on the server only until your phone collects it. Anything still waiting after {days} days is deleted and never arrives, and you will not be told which messages those were. If you go a long time without opening the app, assume you have missed some.'**
  String disclosureMessagesExpireUnreadDays(int days);

  /// No description provided for @disclosureDeviceOnlyHistory.
  ///
  /// In en, this message translates to:
  /// **'Your messages are stored only on this phone. The server keeps no copy of your history and no backup exists, so uninstalling the app destroys it permanently.'**
  String get disclosureDeviceOnlyHistory;

  /// No description provided for @disclosureRecoveryExcludesHistory.
  ///
  /// In en, this message translates to:
  /// **'Your recovery secret restores your account identity on a new device. It never restores messages; those can only come from another device of yours that still works.'**
  String get disclosureRecoveryExcludesHistory;

  /// Revision 9 (ADR-076). It replaces disclosureExperimentalGroups, which still described the deleted closed-beta MLS track: unfinished experimental encryption, a group an update could reset, and groups switched off on an untested processor. A group is now a set of the pairwise sessions direct messages use (ADR-075), so the point states what that design costs the reader instead.
  ///
  /// In en, this message translates to:
  /// **'Group messages use the same encryption as direct messages. The signed changes that add and remove members are built on top of it, and nobody outside the project has reviewed them. Each group message is sent as one encrypted copy for each device of each member. If this phone loses a group\'s current state, only another member\'s app can send it again, and until then you cannot send messages in that group.'**
  String get disclosurePairwiseGroups;

  /// Revision 11 (ADR-098 D10). Typing and the online status are visible to verified peers while the app is on screen.
  ///
  /// In en, this message translates to:
  /// **'While this app is open on your screen, verified contacts you share a chat with can see that you are online and when you are typing, and they learn when you open your chat with them or a group you share. After you leave the app, they see when they last saw you online. The server cannot read any of this, but it can see that your phone sends short signals to theirs while a chat is open. You can turn this off for this phone in Settings, under Show my online status. While it is off, you do not see anyone else\'s either.'**
  String get disclosureOnlineStatus;

  /// Revision 5 (ADR-052) removed 'search' from this list. Search is built: the chat list filters by name and latest message, and a conversation's own search reads that conversation's whole local history. What was wrong was the claim, not the feature. Revision 10 (ADR-094) removed voice rooms (built since phase 6) and narrowed file attachments to groups, the only chats that still cannot send them (ADR-089). Revision 12 (ADR-107) removes unpublished profiles now that encrypted display name and avatar style publishing are live, while profile photos and group file sharing remain unavailable.
  ///
  /// In en, this message translates to:
  /// **'You can share a display name and choose an avatar style. Profile photos and file sharing in group chats are unavailable.'**
  String get disclosureUnbuiltSurfaces;

  /// No description provided for @disclosureIntendedUse.
  ///
  /// In en, this message translates to:
  /// **'This build is for trying out among people who already trust each other. It is not suitable if your safety depends on your messages staying private.'**
  String get disclosureIntendedUse;

  /// Heading of the one-time re-presentation shown to somebody who accepted an earlier revision of the disclosure (ADR-052). It is a full screen rather than a banner or a notification: the application posts ordinary notifications and a permanent service notice, and habituation to those generalises to warnings that resemble them.
  ///
  /// In en, this message translates to:
  /// **'What this app tells you has changed'**
  String get disclosureChangedTitle;

  /// No description provided for @disclosureChangedLead.
  ///
  /// In en, this message translates to:
  /// **'You accepted an earlier version of the statement below. Some of it was wrong or has changed, so it is being shown again. The parts that are new or different are marked.'**
  String get disclosureChangedLead;

  /// No description provided for @disclosureChangedLabel.
  ///
  /// In en, this message translates to:
  /// **'New or changed'**
  String get disclosureChangedLabel;

  /// No description provided for @contactsNewTitle.
  ///
  /// In en, this message translates to:
  /// **'New'**
  String get contactsNewTitle;

  /// No description provided for @contactsNewGroup.
  ///
  /// In en, this message translates to:
  /// **'New Group'**
  String get contactsNewGroup;

  /// No description provided for @contactsNewVoiceRoom.
  ///
  /// In en, this message translates to:
  /// **'New Voice Room'**
  String get contactsNewVoiceRoom;

  /// No description provided for @contactsSearchLabel.
  ///
  /// In en, this message translates to:
  /// **'Search contacts'**
  String get contactsSearchLabel;

  /// No description provided for @contactsLoadingTitle.
  ///
  /// In en, this message translates to:
  /// **'Loading contacts'**
  String get contactsLoadingTitle;

  /// No description provided for @contactsEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No contacts yet'**
  String get contactsEmptyTitle;

  /// No description provided for @contactsEmptyMessage.
  ///
  /// In en, this message translates to:
  /// **'Look up a person by their exact username to add them to your contacts.'**
  String get contactsEmptyMessage;

  /// No description provided for @contactsLookupLabel.
  ///
  /// In en, this message translates to:
  /// **'Find by exact username'**
  String get contactsLookupLabel;

  /// No description provided for @contactsLookupHint.
  ///
  /// In en, this message translates to:
  /// **'Exact username (3–32 characters)'**
  String get contactsLookupHint;

  /// No description provided for @contactsLookupAction.
  ///
  /// In en, this message translates to:
  /// **'Look up'**
  String get contactsLookupAction;

  /// No description provided for @contactsLookupLoadingAction.
  ///
  /// In en, this message translates to:
  /// **'Looking up…'**
  String get contactsLookupLoadingAction;

  /// No description provided for @contactsLookupInvalidUsername.
  ///
  /// In en, this message translates to:
  /// **'Enter 3 to 32 letters, digits, or underscores.'**
  String get contactsLookupInvalidUsername;

  /// No description provided for @contactsLookupNotFound.
  ///
  /// In en, this message translates to:
  /// **'No account can be found by that name.'**
  String get contactsLookupNotFound;

  /// No description provided for @contactsLookupThrottled.
  ///
  /// In en, this message translates to:
  /// **'Daily lookup limit reached. Try again in {wait}.'**
  String contactsLookupThrottled(String wait);

  /// No description provided for @contactsLookupThrottledUnknownWait.
  ///
  /// In en, this message translates to:
  /// **'Daily lookup limit reached. Try again later.'**
  String get contactsLookupThrottledUnknownWait;

  /// No description provided for @contactsLookupWaitHours.
  ///
  /// In en, this message translates to:
  /// **'{hours, plural, =1{1 hour} other{{hours} hours}}'**
  String contactsLookupWaitHours(int hours);

  /// No description provided for @contactsLookupWaitMinutes.
  ///
  /// In en, this message translates to:
  /// **'{minutes, plural, =1{1 minute} other{{minutes} minutes}}'**
  String contactsLookupWaitMinutes(int minutes);

  /// No description provided for @contactsLookupWaitSeconds.
  ///
  /// In en, this message translates to:
  /// **'{seconds, plural, =1{1 second} other{{seconds} seconds}}'**
  String contactsLookupWaitSeconds(int seconds);

  /// No description provided for @contactsLookupUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Lookup is temporarily unavailable. Please try again.'**
  String get contactsLookupUnavailable;

  /// No description provided for @contactsLookupOffline.
  ///
  /// In en, this message translates to:
  /// **'Offline — could not reach the server.'**
  String get contactsLookupOffline;

  /// No description provided for @contactsLookupError.
  ///
  /// In en, this message translates to:
  /// **'Could not look up that username. Please try again.'**
  String get contactsLookupError;

  /// No description provided for @contactsLookupUnverifiedNote.
  ///
  /// In en, this message translates to:
  /// **'Found by server lookup — verify safety number before trusting.'**
  String get contactsLookupUnverifiedNote;

  /// No description provided for @contactsLookupOpenChat.
  ///
  /// In en, this message translates to:
  /// **'Open chat'**
  String get contactsLookupOpenChat;

  /// No description provided for @contactsLookupViewProfile.
  ///
  /// In en, this message translates to:
  /// **'View profile'**
  String get contactsLookupViewProfile;

  /// No description provided for @contactsLoadMore.
  ///
  /// In en, this message translates to:
  /// **'Load more contacts'**
  String get contactsLoadMore;

  /// No description provided for @contactsVerified.
  ///
  /// In en, this message translates to:
  /// **'Identity verified'**
  String get contactsVerified;

  /// No description provided for @contactsUnverified.
  ///
  /// In en, this message translates to:
  /// **'Identity not verified'**
  String get contactsUnverified;

  /// No description provided for @contactStatusMutual.
  ///
  /// In en, this message translates to:
  /// **'Verified each other'**
  String get contactStatusMutual;

  /// No description provided for @contactStatusAwaitingPeer.
  ///
  /// In en, this message translates to:
  /// **'You verified'**
  String get contactStatusAwaitingPeer;

  /// No description provided for @contactStatusPeerSaysVerified.
  ///
  /// In en, this message translates to:
  /// **'Says they verified you'**
  String get contactStatusPeerSaysVerified;

  /// No description provided for @contactStatusUnverified.
  ///
  /// In en, this message translates to:
  /// **'Not verified'**
  String get contactStatusUnverified;

  /// No description provided for @contactStatusKeyChanged.
  ///
  /// In en, this message translates to:
  /// **'Safety number changed'**
  String get contactStatusKeyChanged;

  /// No description provided for @contactsUsernameFallback.
  ///
  /// In en, this message translates to:
  /// **'Backend username shown until the encrypted profile and identity are authenticated.'**
  String get contactsUsernameFallback;

  /// No description provided for @contactProfileTitle.
  ///
  /// In en, this message translates to:
  /// **'Contact profile'**
  String get contactProfileTitle;

  /// No description provided for @contactFindByUsername.
  ///
  /// In en, this message translates to:
  /// **'Find by username'**
  String get contactFindByUsername;

  /// No description provided for @contactFindByUsernameHint.
  ///
  /// In en, this message translates to:
  /// **'Enter their exact username to find them.'**
  String get contactFindByUsernameHint;

  /// No description provided for @contactAddConfirmAction.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get contactAddConfirmAction;

  /// No description provided for @contactAddMutualConfirmation.
  ///
  /// In en, this message translates to:
  /// **'Save {name} to your contacts?\n\nThey can receive your current published profile and future updates while you stay mutually verified and they remain saved and unblocked, even after a shared group or voice room ends.\n\nOnce the My contacts setting is available, saving makes them eligible to see your online status under that setting if you are also in their audience. For now, both phones must allow online status.'**
  String contactAddMutualConfirmation(String name);

  /// No description provided for @contactMessageAction.
  ///
  /// In en, this message translates to:
  /// **'Message'**
  String get contactMessageAction;

  /// No description provided for @contactMuteAction.
  ///
  /// In en, this message translates to:
  /// **'Mute'**
  String get contactMuteAction;

  /// No description provided for @contactVerifyAction.
  ///
  /// In en, this message translates to:
  /// **'Verify safety number'**
  String get contactVerifyAction;

  /// No description provided for @contactSharedMediaAction.
  ///
  /// In en, this message translates to:
  /// **'Shared media and files'**
  String get contactSharedMediaAction;

  /// No description provided for @contactClearHistoryAction.
  ///
  /// In en, this message translates to:
  /// **'Clear history'**
  String get contactClearHistoryAction;

  /// No description provided for @contactBlockAction.
  ///
  /// In en, this message translates to:
  /// **'Block'**
  String get contactBlockAction;

  /// No description provided for @contactUnblockAction.
  ///
  /// In en, this message translates to:
  /// **'Unblock'**
  String get contactUnblockAction;

  /// No description provided for @contactActionFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not update this contact. Try again.'**
  String get contactActionFailed;

  /// No description provided for @chatBlockedBanner.
  ///
  /// In en, this message translates to:
  /// **'You blocked this person. Unblock them to send messages.'**
  String get chatBlockedBanner;

  /// No description provided for @contactBlocked.
  ///
  /// In en, this message translates to:
  /// **'Blocked'**
  String get contactBlocked;

  /// No description provided for @contactAddAction.
  ///
  /// In en, this message translates to:
  /// **'Add to contacts'**
  String get contactAddAction;

  /// No description provided for @contactAlreadySaved.
  ///
  /// In en, this message translates to:
  /// **'In contacts'**
  String get contactAlreadySaved;

  /// No description provided for @contactRemoveAction.
  ///
  /// In en, this message translates to:
  /// **'Remove from contacts'**
  String get contactRemoveAction;

  /// No description provided for @contactRemoveConfirmation.
  ///
  /// In en, this message translates to:
  /// **'Remove {name} from contacts? Your chat history and verification stay on this phone, and {name} leaves your contact list.'**
  String contactRemoveConfirmation(String name);

  /// No description provided for @contactBlockConfirmation.
  ///
  /// In en, this message translates to:
  /// **'Blocking hides their direct messages, receipts, alerts, and online status on all your devices. They are not told and can still send encrypted messages to the server. Shared groups remain unaffected.'**
  String get contactBlockConfirmation;

  /// No description provided for @contactSensitiveBlocked.
  ///
  /// In en, this message translates to:
  /// **'Messaging is withheld until this identity and every device pass verification.'**
  String get contactSensitiveBlocked;

  /// No description provided for @profileEditTitle.
  ///
  /// In en, this message translates to:
  /// **'Edit profile'**
  String get profileEditTitle;

  /// No description provided for @profileDisplayNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Display name'**
  String get profileDisplayNameLabel;

  /// No description provided for @profileVisibilityNote.
  ///
  /// In en, this message translates to:
  /// **'Your display name and avatar style are end-to-end encrypted and shared only with people you share mutual verification with, and active members of shared groups or voice rooms. Blocking or removing someone stops future updates from reaching them, though unblocked members of a shared group or voice room keep access until the group or room ends. Keep personal information minimal.'**
  String get profileVisibilityNote;

  /// No description provided for @profileAvatarStyleLabel.
  ///
  /// In en, this message translates to:
  /// **'Avatar style'**
  String get profileAvatarStyleLabel;

  /// No description provided for @profileSaveAction.
  ///
  /// In en, this message translates to:
  /// **'Save encrypted profile'**
  String get profileSaveAction;

  /// No description provided for @profileSavingAction.
  ///
  /// In en, this message translates to:
  /// **'Saving…'**
  String get profileSavingAction;

  /// No description provided for @profileTemporaryTransport.
  ///
  /// In en, this message translates to:
  /// **'Development build only: profile encryption and key delivery here are a stand-in, not real cryptography.'**
  String get profileTemporaryTransport;

  /// No description provided for @profileNotBuiltNotice.
  ///
  /// In en, this message translates to:
  /// **'This build cannot publish a profile yet. The name and photo you choose here are not sent anywhere, and your contacts see the username you registered with.'**
  String get profileNotBuiltNotice;

  /// No description provided for @profileSavedMessage.
  ///
  /// In en, this message translates to:
  /// **'Encrypted profile published.'**
  String get profileSavedMessage;

  /// No description provided for @profileInvalidName.
  ///
  /// In en, this message translates to:
  /// **'Enter a display name of 1 to 64 characters.'**
  String get profileInvalidName;

  /// No description provided for @safetyTitle.
  ///
  /// In en, this message translates to:
  /// **'Safety number'**
  String get safetyTitle;

  /// No description provided for @safetyInstructions.
  ///
  /// In en, this message translates to:
  /// **'Compare these values in person or over another trusted channel. The server cannot confirm them for you.'**
  String get safetyInstructions;

  /// No description provided for @safetyEmojiLabel.
  ///
  /// In en, this message translates to:
  /// **'Emoji comparison'**
  String get safetyEmojiLabel;

  /// No description provided for @safetyNumberLabel.
  ///
  /// In en, this message translates to:
  /// **'Number comparison'**
  String get safetyNumberLabel;

  /// No description provided for @safetyQrLabel.
  ///
  /// In en, this message translates to:
  /// **'QR safety value'**
  String get safetyQrLabel;

  /// No description provided for @safetyOutOfBandCheck.
  ///
  /// In en, this message translates to:
  /// **'I compared the values out of band with this contact.'**
  String get safetyOutOfBandCheck;

  /// No description provided for @safetyConfirmAction.
  ///
  /// In en, this message translates to:
  /// **'Confirm verified'**
  String get safetyConfirmAction;

  /// No description provided for @safetyVerifiedState.
  ///
  /// In en, this message translates to:
  /// **'Verified — the exact master key is attested by your user-signing key.'**
  String get safetyVerifiedState;

  /// No description provided for @safetyUnverifiedState.
  ///
  /// In en, this message translates to:
  /// **'Unverified — messaging withheld'**
  String get safetyUnverifiedState;

  /// No description provided for @safetyMasterChangedState.
  ///
  /// In en, this message translates to:
  /// **'Master key changed — sensitive actions are blocked until you verify the new values out of band.'**
  String get safetyMasterChangedState;

  /// No description provided for @safetyInvalidDeviceState.
  ///
  /// In en, this message translates to:
  /// **'Unsigned or invalid device — messages are withheld.'**
  String get safetyInvalidDeviceState;

  /// No description provided for @safetyForkState.
  ///
  /// In en, this message translates to:
  /// **'Device-log fork detected — all sensitive actions are blocked.'**
  String get safetyForkState;

  /// No description provided for @safetyIdentityUnavailableState.
  ///
  /// In en, this message translates to:
  /// **'A valid signed identity is unavailable.'**
  String get safetyIdentityUnavailableState;

  /// No description provided for @safetyRefreshing.
  ///
  /// In en, this message translates to:
  /// **'Verifying identity, devices, prekeys, and device log…'**
  String get safetyRefreshing;

  /// No description provided for @safetyRetryAction.
  ///
  /// In en, this message translates to:
  /// **'Retry verification'**
  String get safetyRetryAction;

  /// No description provided for @safetyConfirmationRequired.
  ///
  /// In en, this message translates to:
  /// **'Out-of-band comparison is required before confirmation.'**
  String get safetyConfirmationRequired;

  /// No description provided for @safetyVerifiedYouVerified.
  ///
  /// In en, this message translates to:
  /// **'You verified {peer}.'**
  String safetyVerifiedYouVerified(String peer);

  /// No description provided for @safetyVerifiedAwaitingPeer.
  ///
  /// In en, this message translates to:
  /// **'You verified {peer}. Messages start once {peer} verifies you too.'**
  String safetyVerifiedAwaitingPeer(String peer);

  /// No description provided for @chatsTitle.
  ///
  /// In en, this message translates to:
  /// **'Chats'**
  String get chatsTitle;

  /// No description provided for @chatsSearchAction.
  ///
  /// In en, this message translates to:
  /// **'Search chats'**
  String get chatsSearchAction;

  /// No description provided for @chatsClearSearchAction.
  ///
  /// In en, this message translates to:
  /// **'Clear search'**
  String get chatsClearSearchAction;

  /// No description provided for @chatsLoadingTitle.
  ///
  /// In en, this message translates to:
  /// **'Loading chats'**
  String get chatsLoadingTitle;

  /// No description provided for @chatsErrorTitle.
  ///
  /// In en, this message translates to:
  /// **'Chats are unavailable'**
  String get chatsErrorTitle;

  /// No description provided for @chatsErrorMessage.
  ///
  /// In en, this message translates to:
  /// **'The encrypted local conversation list could not be opened.'**
  String get chatsErrorMessage;

  /// No description provided for @chatsEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No chats yet'**
  String get chatsEmptyTitle;

  /// No description provided for @chatsEmptyMessage.
  ///
  /// In en, this message translates to:
  /// **'Start a verified direct message. Conversations will remain readable offline on this device.'**
  String get chatsEmptyMessage;

  /// No description provided for @chatsStartAction.
  ///
  /// In en, this message translates to:
  /// **'Start a chat'**
  String get chatsStartAction;

  /// No description provided for @chatsNoSearchResultsTitle.
  ///
  /// In en, this message translates to:
  /// **'Nothing found on this phone'**
  String get chatsNoSearchResultsTitle;

  /// No description provided for @chatsDeviceSearchScopeNotice.
  ///
  /// In en, this message translates to:
  /// **'This searches only the messages stored on this phone. The server never sees them, or what you search for.'**
  String get chatsDeviceSearchScopeNotice;

  /// No description provided for @chatsSearchFieldLabel.
  ///
  /// In en, this message translates to:
  /// **'Search chats and contacts'**
  String get chatsSearchFieldLabel;

  /// The hint of the Chats search page's field. It names what the page matches and nothing more: 'messages' alone would promise a search of the history, which the page does not perform (ADR-052).
  ///
  /// In en, this message translates to:
  /// **'Search names, usernames and latest messages'**
  String get chatsSearchFieldHint;

  /// The Chats search page matches chat names, the latest message of each chat, and contact names and usernames, and nothing else. A chat's summary carries its latest message only; older messages are read one conversation at a time, by that conversation's own search. The page sends the query nowhere and stores none.
  ///
  /// In en, this message translates to:
  /// **'This searches chat names, the latest message of each chat, and your contacts\' names and usernames. To search older messages, open a conversation and search inside it. Your search stays on this phone.'**
  String get chatsSearchScopeNotice;

  /// No description provided for @chatsSearchChatsHeader.
  ///
  /// In en, this message translates to:
  /// **'Chats'**
  String get chatsSearchChatsHeader;

  /// No description provided for @chatsSearchContactsHeader.
  ///
  /// In en, this message translates to:
  /// **'Contacts'**
  String get chatsSearchContactsHeader;

  /// No description provided for @chatsDeliveryConnectingNotice.
  ///
  /// In en, this message translates to:
  /// **'Connecting…'**
  String get chatsDeliveryConnectingNotice;

  /// No description provided for @chatsDeliverySyncingNotice.
  ///
  /// In en, this message translates to:
  /// **'Syncing…'**
  String get chatsDeliverySyncingNotice;

  /// No description provided for @chatsDeliveryWaitingNotice.
  ///
  /// In en, this message translates to:
  /// **'Waiting to reconnect…'**
  String get chatsDeliveryWaitingNotice;

  /// No description provided for @chatsNoMessagesPreview.
  ///
  /// In en, this message translates to:
  /// **'No messages yet'**
  String get chatsNoMessagesPreview;

  /// No description provided for @chatsConversationActionsLabel.
  ///
  /// In en, this message translates to:
  /// **'Conversation actions'**
  String get chatsConversationActionsLabel;

  /// No description provided for @chatsMuteAction.
  ///
  /// In en, this message translates to:
  /// **'Mute for 8 hours'**
  String get chatsMuteAction;

  /// No description provided for @chatsUnmuteAction.
  ///
  /// In en, this message translates to:
  /// **'Unmute'**
  String get chatsUnmuteAction;

  /// No description provided for @chatsMarkReadAction.
  ///
  /// In en, this message translates to:
  /// **'Mark as read'**
  String get chatsMarkReadAction;

  /// No description provided for @chatsMarkUnreadAction.
  ///
  /// In en, this message translates to:
  /// **'Mark as unread'**
  String get chatsMarkUnreadAction;

  /// No description provided for @chatsDeleteAction.
  ///
  /// In en, this message translates to:
  /// **'Delete chat'**
  String get chatsDeleteAction;

  /// No description provided for @chatsDeleteDirectBody.
  ///
  /// In en, this message translates to:
  /// **'This removes the chat and its history from this phone. Unsent messages and uploads will be cancelled. Messages already submitted may still arrive. Other devices keep their copies.'**
  String get chatsDeleteDirectBody;

  /// No description provided for @chatsDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete this chat?'**
  String get chatsDeleteTitle;

  /// No description provided for @chatsDeleteLocalOnlyMessage.
  ///
  /// In en, this message translates to:
  /// **'Clearing a chat removes this device\'s local view only. It does not delete content already received by other devices.'**
  String get chatsDeleteLocalOnlyMessage;

  /// No description provided for @chatsItemSemantics.
  ///
  /// In en, this message translates to:
  /// **'{title}. {preview}. {unreadCount} unread messages.'**
  String chatsItemSemantics(String title, String preview, int unreadCount);

  /// The Chats row of a sender whose messages wait for a verification (ADR-093 D18). {sender} is '@username', or userUnknown when this phone has no name for the sender. It is the sender's claim until the safety number is compared, and the row shows nothing of the messages.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{sender} sent you 1 message. Verify to read it.} other{{sender} sent you {count} messages. Verify to read them.}}'**
  String chatsHeldSenderLine(int count, String sender);

  /// The screen-reader hint of the held-sender row: where a tap leads.
  ///
  /// In en, this message translates to:
  /// **'Open the safety number'**
  String get chatsHeldSenderHint;

  /// No description provided for @chatsClaimSenderLine.
  ///
  /// In en, this message translates to:
  /// **'{peer} says they verified you. Verify them to start messaging.'**
  String chatsClaimSenderLine(String peer);

  /// No description provided for @chatsClaimKeyChangedLine.
  ///
  /// In en, this message translates to:
  /// **'{peer}\'s safety number changed. {peer} says they verified you again.'**
  String chatsClaimKeyChangedLine(String peer);

  /// No description provided for @chatsPreviewNotVerified.
  ///
  /// In en, this message translates to:
  /// **'Not verified yet'**
  String get chatsPreviewNotVerified;

  /// No description provided for @chatsPreviewWaitingForPeer.
  ///
  /// In en, this message translates to:
  /// **'Waiting for {peer} to verify you'**
  String chatsPreviewWaitingForPeer(String peer);

  /// No description provided for @chatsPreviewSafetyNumberChanged.
  ///
  /// In en, this message translates to:
  /// **'Safety number changed'**
  String get chatsPreviewSafetyNumberChanged;

  /// No description provided for @chatMutualUnverifiedPanel.
  ///
  /// In en, this message translates to:
  /// **'Messages start once you and {peer} have verified each other. Compare safety numbers in person or on another trusted channel.'**
  String chatMutualUnverifiedPanel(String peer);

  /// No description provided for @chatMutualPeerSaysVerifiedPanel.
  ///
  /// In en, this message translates to:
  /// **'{peer} says they verified you. Messages start once you verify {peer} too.'**
  String chatMutualPeerSaysVerifiedPanel(String peer);

  /// No description provided for @chatMutualAwaitingPeerPanel.
  ///
  /// In en, this message translates to:
  /// **'You verified {peer}. Messages start once {peer} verifies you too. If {peer} already has, their app needs the update that sends that confirmation.'**
  String chatMutualAwaitingPeerPanel(String peer);

  /// No description provided for @chatMutualKeyChangedPanel.
  ///
  /// In en, this message translates to:
  /// **'{peer}\'s safety number changed. Messages stop until you verify {peer} again.'**
  String chatMutualKeyChangedPanel(String peer);

  /// No description provided for @chatMutualKeyChangedWithClaimPanel.
  ///
  /// In en, this message translates to:
  /// **'{peer}\'s safety number changed. Messages stop until you verify {peer} again. {peer} says they verified you again.'**
  String chatMutualKeyChangedWithClaimPanel(String peer);

  /// No description provided for @chatMutualCompareSafetyNumbers.
  ///
  /// In en, this message translates to:
  /// **'Compare safety numbers'**
  String get chatMutualCompareSafetyNumbers;

  /// No description provided for @chatMutualNotifyAgain.
  ///
  /// In en, this message translates to:
  /// **'Notify again'**
  String get chatMutualNotifyAgain;

  /// No description provided for @chatMutualSentToday.
  ///
  /// In en, this message translates to:
  /// **'Sent today'**
  String get chatMutualSentToday;

  /// No description provided for @chatProtocolNoticeNewer.
  ///
  /// In en, this message translates to:
  /// **'{peer}\'s app uses a newer protocol version. Update this app to match.'**
  String chatProtocolNoticeNewer(String peer);

  /// No description provided for @chatProtocolNoticeOlder.
  ///
  /// In en, this message translates to:
  /// **'{peer}\'s app uses an older protocol version and may need an update.'**
  String chatProtocolNoticeOlder(String peer);

  /// Display label for a user outside groups whose name is not in the local contacts store.
  ///
  /// In en, this message translates to:
  /// **'Unknown user'**
  String get userUnknown;

  /// No description provided for @chatTitle.
  ///
  /// In en, this message translates to:
  /// **'Conversation'**
  String get chatTitle;

  /// No description provided for @savedMessagesTitle.
  ///
  /// In en, this message translates to:
  /// **'Saved Messages'**
  String get savedMessagesTitle;

  /// No description provided for @savedMessagesEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'Nothing saved yet'**
  String get savedMessagesEmptyTitle;

  /// No description provided for @savedMessagesEmptyMessage.
  ///
  /// In en, this message translates to:
  /// **'Messages here are local to your encrypted self-conversation and never show peer presence or receipts.'**
  String get savedMessagesEmptyMessage;

  /// No description provided for @savedMessagesComposerHint.
  ///
  /// In en, this message translates to:
  /// **'Write a note to yourself'**
  String get savedMessagesComposerHint;

  /// No description provided for @chatHistoryLoading.
  ///
  /// In en, this message translates to:
  /// **'Loading encrypted history'**
  String get chatHistoryLoading;

  /// No description provided for @chatHistoryErrorTitle.
  ///
  /// In en, this message translates to:
  /// **'History is unavailable'**
  String get chatHistoryErrorTitle;

  /// No description provided for @chatHistoryErrorMessage.
  ///
  /// In en, this message translates to:
  /// **'The encrypted local history could not be read. No server copy exists.'**
  String get chatHistoryErrorMessage;

  /// No description provided for @chatEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'Start the conversation'**
  String get chatEmptyTitle;

  /// No description provided for @chatEmptyMessage.
  ///
  /// In en, this message translates to:
  /// **'Messages are encrypted on this device before they enter the delivery queue.'**
  String get chatEmptyMessage;

  /// No description provided for @chatTimelineSemantics.
  ///
  /// In en, this message translates to:
  /// **'Message timeline for {title}'**
  String chatTimelineSemantics(String title);

  /// No description provided for @chatMessageSemantics.
  ///
  /// In en, this message translates to:
  /// **'{author}: {message}. State: {state}.'**
  String chatMessageSemantics(String author, String message, String state);

  /// No description provided for @chatMessageActionsLabel.
  ///
  /// In en, this message translates to:
  /// **'Message actions'**
  String get chatMessageActionsLabel;

  /// No description provided for @chatSeenByCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, other{Seen by {count}}}'**
  String chatSeenByCount(int count);

  /// No description provided for @chatNotSeenYet.
  ///
  /// In en, this message translates to:
  /// **'Not seen yet'**
  String get chatNotSeenYet;

  /// No description provided for @chatReadersOpenHint.
  ///
  /// In en, this message translates to:
  /// **'Shows who read this message and when'**
  String get chatReadersOpenHint;

  /// No description provided for @chatReadersTitle.
  ///
  /// In en, this message translates to:
  /// **'Seen by'**
  String get chatReadersTitle;

  /// No description provided for @chatReadTimeUnknown.
  ///
  /// In en, this message translates to:
  /// **'Time unknown'**
  String get chatReadTimeUnknown;

  /// No description provided for @chatReadDateAndTime.
  ///
  /// In en, this message translates to:
  /// **'{date}, {time}'**
  String chatReadDateAndTime(String date, String time);

  /// No description provided for @chatReaderSemantics.
  ///
  /// In en, this message translates to:
  /// **'{name}: {time}'**
  String chatReaderSemantics(String name, String time);

  /// No description provided for @chatReplyAction.
  ///
  /// In en, this message translates to:
  /// **'Reply'**
  String get chatReplyAction;

  /// No description provided for @chatEditAction.
  ///
  /// In en, this message translates to:
  /// **'Edit'**
  String get chatEditAction;

  /// No description provided for @chatForwardAction.
  ///
  /// In en, this message translates to:
  /// **'Forward'**
  String get chatForwardAction;

  /// No description provided for @chatCopyAction.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get chatCopyAction;

  /// No description provided for @chatStarAction.
  ///
  /// In en, this message translates to:
  /// **'Star on this device'**
  String get chatStarAction;

  /// No description provided for @chatUnstarAction.
  ///
  /// In en, this message translates to:
  /// **'Remove star'**
  String get chatUnstarAction;

  /// No description provided for @chatPinAction.
  ///
  /// In en, this message translates to:
  /// **'Pin'**
  String get chatPinAction;

  /// No description provided for @chatUnpinAction.
  ///
  /// In en, this message translates to:
  /// **'Unpin'**
  String get chatUnpinAction;

  /// No description provided for @chatDeleteAction.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get chatDeleteAction;

  /// No description provided for @chatDeleteTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete message?'**
  String get chatDeleteTitle;

  /// No description provided for @chatDeleteHonestMessage.
  ///
  /// In en, this message translates to:
  /// **'Delete for me removes this device\'s local copy. Delete for everyone is best-effort and cannot force another device to forget content it already received and decrypted.'**
  String get chatDeleteHonestMessage;

  /// No description provided for @chatDeleteForMeAction.
  ///
  /// In en, this message translates to:
  /// **'Delete for me'**
  String get chatDeleteForMeAction;

  /// No description provided for @chatDeleteForEveryoneAction.
  ///
  /// In en, this message translates to:
  /// **'Delete for everyone'**
  String get chatDeleteForEveryoneAction;

  /// No description provided for @chatCancelAction.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get chatCancelAction;

  /// No description provided for @chatDeletedMessage.
  ///
  /// In en, this message translates to:
  /// **'Message deleted'**
  String get chatDeletedMessage;

  /// No description provided for @chatUnsupportedMessage.
  ///
  /// In en, this message translates to:
  /// **'This message needs a newer supported protocol. Its encrypted record was retained.'**
  String get chatUnsupportedMessage;

  /// No description provided for @chatSystemMessage.
  ///
  /// In en, this message translates to:
  /// **'Conversation update'**
  String get chatSystemMessage;

  /// No description provided for @chatEditedLabel.
  ///
  /// In en, this message translates to:
  /// **'edited'**
  String get chatEditedLabel;

  /// No description provided for @chatTimestampSkewed.
  ///
  /// In en, this message translates to:
  /// **'The sender\'s clock appears inaccurate; this time is display-only.'**
  String get chatTimestampSkewed;

  /// No description provided for @chatReplyQuote.
  ///
  /// In en, this message translates to:
  /// **'Replied message'**
  String get chatReplyQuote;

  /// No description provided for @chatReactionSemantics.
  ///
  /// In en, this message translates to:
  /// **'{emoji} reaction, {count} people'**
  String chatReactionSemantics(String emoji, int count);

  /// Accessible name of the floating reaction selector that opens with the message actions. It names the surface, not the message, because the message already has its own label.
  ///
  /// In en, this message translates to:
  /// **'Choose a reaction'**
  String get chatReactionSelectorLabel;

  /// Accessible name of one emoji in the reaction selector, when it is not the reaction this user has set.
  ///
  /// In en, this message translates to:
  /// **'React with {emoji}'**
  String chatReactionAddAction(String emoji);

  /// Accessible name of the emoji in the reaction selector that this user has already set. Choosing it removes the reaction, so the label has to say so rather than repeating the add wording.
  ///
  /// In en, this message translates to:
  /// **'Remove your {emoji} reaction'**
  String chatReactionRemoveAction(String emoji);

  /// The control at the end of the reaction selector that opens the full emoji picker.
  ///
  /// In en, this message translates to:
  /// **'More emoji'**
  String get chatMoreReactionsAction;

  /// No description provided for @chatRetrySendAction.
  ///
  /// In en, this message translates to:
  /// **'Retry as a new encrypted send'**
  String get chatRetrySendAction;

  /// No description provided for @chatUnreadDivider.
  ///
  /// In en, this message translates to:
  /// **'Unread messages'**
  String get chatUnreadDivider;

  /// No description provided for @chatLoadingOlder.
  ///
  /// In en, this message translates to:
  /// **'Loading older messages'**
  String get chatLoadingOlder;

  /// No description provided for @chatLoadOlderAction.
  ///
  /// In en, this message translates to:
  /// **'Load older messages'**
  String get chatLoadOlderAction;

  /// No description provided for @chatOlderErrorAction.
  ///
  /// In en, this message translates to:
  /// **'Older messages could not load — retry'**
  String get chatOlderErrorAction;

  /// No description provided for @chatBeginningOfHistory.
  ///
  /// In en, this message translates to:
  /// **'Beginning of local history'**
  String get chatBeginningOfHistory;

  /// No description provided for @chatJumpToLatestAction.
  ///
  /// In en, this message translates to:
  /// **'Jump to latest message'**
  String get chatJumpToLatestAction;

  /// No description provided for @chatComposerHint.
  ///
  /// In en, this message translates to:
  /// **'Message'**
  String get chatComposerHint;

  /// No description provided for @chatAttachAction.
  ///
  /// In en, this message translates to:
  /// **'Attach'**
  String get chatAttachAction;

  /// No description provided for @chatEmojiAction.
  ///
  /// In en, this message translates to:
  /// **'Insert emoji'**
  String get chatEmojiAction;

  /// Accessible name of the composer's emoji button while the inline emoji panel is open. Pressing it hides the panel and returns the soft keyboard, so the label names what the press does rather than what the panel is.
  ///
  /// In en, this message translates to:
  /// **'Close emoji panel'**
  String get chatEmojiPanelCloseAction;

  /// Accessible name of the full emoji picker surface (ADR-059). It is opened both from the composer and from the reaction selector, so the wording names the surface rather than either caller.
  ///
  /// In en, this message translates to:
  /// **'Emoji picker'**
  String get emojiPickerLabel;

  /// Placeholder in the emoji picker's search field. The search runs over the locally bundled emoji names only; nothing is sent anywhere.
  ///
  /// In en, this message translates to:
  /// **'Search emoji'**
  String get emojiPickerSearchHint;

  /// No description provided for @chatSendAction.
  ///
  /// In en, this message translates to:
  /// **'Send encrypted message'**
  String get chatSendAction;

  /// No description provided for @chatSaveEditAction.
  ///
  /// In en, this message translates to:
  /// **'Save encrypted edit'**
  String get chatSaveEditAction;

  /// No description provided for @chatCancelContextAction.
  ///
  /// In en, this message translates to:
  /// **'Cancel reply or edit'**
  String get chatCancelContextAction;

  /// No description provided for @chatEditingMessage.
  ///
  /// In en, this message translates to:
  /// **'Editing message'**
  String get chatEditingMessage;

  /// No description provided for @chatReplyingTo.
  ///
  /// In en, this message translates to:
  /// **'Replying to {author}'**
  String chatReplyingTo(String author);

  /// No description provided for @chatOfflineQueueNotice.
  ///
  /// In en, this message translates to:
  /// **'Offline — sending stores encrypted queue work locally until this server is reachable.'**
  String get chatOfflineQueueNotice;

  /// No description provided for @chatWithheldUnverifiedIdentity.
  ///
  /// In en, this message translates to:
  /// **'Messaging withheld: verify this identity out of band before sending.'**
  String get chatWithheldUnverifiedIdentity;

  /// No description provided for @chatWithheldUnverifiedDevice.
  ///
  /// In en, this message translates to:
  /// **'Messaging withheld: an unsigned or invalid device cannot receive messages.'**
  String get chatWithheldUnverifiedDevice;

  /// No description provided for @chatWithheldMasterChanged.
  ///
  /// In en, this message translates to:
  /// **'Messaging withheld: the contact\'s master key changed and must be verified again.'**
  String get chatWithheldMasterChanged;

  /// No description provided for @chatWithheldLogFork.
  ///
  /// In en, this message translates to:
  /// **'Messaging withheld: a device-log fork indicates possible server equivocation.'**
  String get chatWithheldLogFork;

  /// No description provided for @chatWithheldPq.
  ///
  /// In en, this message translates to:
  /// **'Messaging withheld: required ML-KEM post-quantum key material is unavailable. The app will not downgrade.'**
  String get chatWithheldPq;

  /// No description provided for @chatPinnedBanner.
  ///
  /// In en, this message translates to:
  /// **'{count} pinned messages'**
  String chatPinnedBanner(int count);

  /// No description provided for @chatPinnedExpandAction.
  ///
  /// In en, this message translates to:
  /// **'View all'**
  String get chatPinnedExpandAction;

  /// No description provided for @chatPinnedMessagesTitle.
  ///
  /// In en, this message translates to:
  /// **'Pinned messages'**
  String get chatPinnedMessagesTitle;

  /// No description provided for @chatTypingStatus.
  ///
  /// In en, this message translates to:
  /// **'typing…'**
  String get chatTypingStatus;

  /// No description provided for @chatPeerOnline.
  ///
  /// In en, this message translates to:
  /// **'online'**
  String get chatPeerOnline;

  /// No description provided for @chatPeerLastSeenToday.
  ///
  /// In en, this message translates to:
  /// **'last seen today at {time}'**
  String chatPeerLastSeenToday(String time);

  /// No description provided for @chatPeerLastSeenYesterday.
  ///
  /// In en, this message translates to:
  /// **'last seen yesterday at {time}'**
  String chatPeerLastSeenYesterday(String time);

  /// No description provided for @chatPeerLastSeenOn.
  ///
  /// In en, this message translates to:
  /// **'last seen {date}'**
  String chatPeerLastSeenOn(String date);

  /// No description provided for @chatSearchAction.
  ///
  /// In en, this message translates to:
  /// **'Search in chat'**
  String get chatSearchAction;

  /// No description provided for @chatSearchInputLabel.
  ///
  /// In en, this message translates to:
  /// **'Search local messages'**
  String get chatSearchInputLabel;

  /// No description provided for @chatSearchEmptyQueryTitle.
  ///
  /// In en, this message translates to:
  /// **'Search this device\'s history'**
  String get chatSearchEmptyQueryTitle;

  /// No description provided for @chatMoreAction.
  ///
  /// In en, this message translates to:
  /// **'More conversation actions'**
  String get chatMoreAction;

  /// No description provided for @chatYouAuthor.
  ///
  /// In en, this message translates to:
  /// **'You'**
  String get chatYouAuthor;

  /// No description provided for @attachmentChoosePrompt.
  ///
  /// In en, this message translates to:
  /// **'Choose encrypted media or a file.'**
  String get attachmentChoosePrompt;

  /// No description provided for @attachmentsNotBuiltNotice.
  ///
  /// In en, this message translates to:
  /// **'Group chats cannot send files yet. Files can be sent in direct chats and in Saved Messages.'**
  String get attachmentsNotBuiltNotice;

  /// No description provided for @attachmentPhotoOption.
  ///
  /// In en, this message translates to:
  /// **'Photo or video'**
  String get attachmentPhotoOption;

  /// No description provided for @attachmentFileOption.
  ///
  /// In en, this message translates to:
  /// **'File'**
  String get attachmentFileOption;

  /// No description provided for @attachmentCameraOption.
  ///
  /// In en, this message translates to:
  /// **'Camera'**
  String get attachmentCameraOption;

  /// No description provided for @attachmentImageLabel.
  ///
  /// In en, this message translates to:
  /// **'Encrypted image'**
  String get attachmentImageLabel;

  /// No description provided for @attachmentFileLabel.
  ///
  /// In en, this message translates to:
  /// **'Encrypted attachment'**
  String get attachmentFileLabel;

  /// No description provided for @attachmentVideoLabel.
  ///
  /// In en, this message translates to:
  /// **'Encrypted video'**
  String get attachmentVideoLabel;

  /// No description provided for @attachmentPickBusy.
  ///
  /// In en, this message translates to:
  /// **'A picker is already open. Finish with it first.'**
  String get attachmentPickBusy;

  /// No description provided for @attachmentPickTooLarge.
  ///
  /// In en, this message translates to:
  /// **'This file is too large to send. The largest file is {size}.'**
  String attachmentPickTooLarge(String size);

  /// No description provided for @attachmentPickUnsupportedImage.
  ///
  /// In en, this message translates to:
  /// **'This picture cannot be read on this phone. Send it as a file instead.'**
  String get attachmentPickUnsupportedImage;

  /// No description provided for @attachmentPickUnreadable.
  ///
  /// In en, this message translates to:
  /// **'The file could not be read. Nothing was attached.'**
  String get attachmentPickUnreadable;

  /// No description provided for @attachmentPickNoCamera.
  ///
  /// In en, this message translates to:
  /// **'No camera app is available on this phone.'**
  String get attachmentPickNoCamera;

  /// No description provided for @attachmentPickRefused.
  ///
  /// In en, this message translates to:
  /// **'The phone refused the file. Nothing was attached.'**
  String get attachmentPickRefused;

  /// No description provided for @attachmentPickMalformed.
  ///
  /// In en, this message translates to:
  /// **'The picker gave an answer this app does not accept. Nothing was attached.'**
  String get attachmentPickMalformed;

  /// No description provided for @attachmentEnqueueFailed.
  ///
  /// In en, this message translates to:
  /// **'The attachment could not be added. Nothing was sent.'**
  String get attachmentEnqueueFailed;

  /// No description provided for @attachmentPreviewTitle.
  ///
  /// In en, this message translates to:
  /// **'Send an attachment'**
  String get attachmentPreviewTitle;

  /// No description provided for @attachmentPreviewImageLabel.
  ///
  /// In en, this message translates to:
  /// **'The picture to send'**
  String get attachmentPreviewImageLabel;

  /// No description provided for @attachmentPreviewFileSize.
  ///
  /// In en, this message translates to:
  /// **'Size: {size}'**
  String attachmentPreviewFileSize(String size);

  /// No description provided for @attachmentPreviewUploadSize.
  ///
  /// In en, this message translates to:
  /// **'Upload size: {size}'**
  String attachmentPreviewUploadSize(String size);

  /// No description provided for @attachmentPreviewRemaining.
  ///
  /// In en, this message translates to:
  /// **'Left today: {size}'**
  String attachmentPreviewRemaining(String size);

  /// No description provided for @attachmentPreviewOverRemainder.
  ///
  /// In en, this message translates to:
  /// **'This upload needs {upload}, and today has {remaining} left. The allowance resets at {time}.'**
  String attachmentPreviewOverRemainder(
    String upload,
    String remaining,
    String time,
  );

  /// No description provided for @attachmentPreviewNotTaken.
  ///
  /// In en, this message translates to:
  /// **'This server takes no upload of this size.'**
  String get attachmentPreviewNotTaken;

  /// No description provided for @attachmentCaptionLabel.
  ///
  /// In en, this message translates to:
  /// **'Caption'**
  String get attachmentCaptionLabel;

  /// No description provided for @attachmentCaptionHint.
  ///
  /// In en, this message translates to:
  /// **'Add a caption (optional)'**
  String get attachmentCaptionHint;

  /// No description provided for @attachmentCaptionCharacters.
  ///
  /// In en, this message translates to:
  /// **'{count}/{limit} characters'**
  String attachmentCaptionCharacters(int count, int limit);

  /// No description provided for @attachmentCaptionBytes.
  ///
  /// In en, this message translates to:
  /// **'{count}/{limit} bytes of details'**
  String attachmentCaptionBytes(int count, int limit);

  /// No description provided for @attachmentCaptionTooLong.
  ///
  /// In en, this message translates to:
  /// **'With this caption the file\'s details pass {limit} bytes, the most an attachment carries. Shorten the caption.'**
  String attachmentCaptionTooLong(int limit);

  /// No description provided for @attachmentSendAction.
  ///
  /// In en, this message translates to:
  /// **'Send'**
  String get attachmentSendAction;

  /// No description provided for @attachmentSizeBytes.
  ///
  /// In en, this message translates to:
  /// **'{value} B'**
  String attachmentSizeBytes(String value);

  /// No description provided for @attachmentSizeKilobytes.
  ///
  /// In en, this message translates to:
  /// **'{value} KB'**
  String attachmentSizeKilobytes(String value);

  /// No description provided for @attachmentSizeMegabytes.
  ///
  /// In en, this message translates to:
  /// **'{value} MB'**
  String attachmentSizeMegabytes(String value);

  /// No description provided for @attachmentUploadsLabel.
  ///
  /// In en, this message translates to:
  /// **'Uploads'**
  String get attachmentUploadsLabel;

  /// No description provided for @attachmentUploadWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting'**
  String get attachmentUploadWaiting;

  /// No description provided for @attachmentUploadEncrypting.
  ///
  /// In en, this message translates to:
  /// **'Encrypting'**
  String get attachmentUploadEncrypting;

  /// No description provided for @attachmentUploadUploading.
  ///
  /// In en, this message translates to:
  /// **'Uploading'**
  String get attachmentUploadUploading;

  /// No description provided for @attachmentUploadSending.
  ///
  /// In en, this message translates to:
  /// **'Sending'**
  String get attachmentUploadSending;

  /// No description provided for @attachmentUploadProgress.
  ///
  /// In en, this message translates to:
  /// **'{state}, {percent}%'**
  String attachmentUploadProgress(String state, int percent);

  /// No description provided for @attachmentUploadAllowanceSpent.
  ///
  /// In en, this message translates to:
  /// **'Today\'s upload allowance is spent. It resets at {time}.'**
  String attachmentUploadAllowanceSpent(String time);

  /// No description provided for @attachmentUploadTooLarge.
  ///
  /// In en, this message translates to:
  /// **'The file is too large for the server.'**
  String get attachmentUploadTooLarge;

  /// No description provided for @attachmentUploadStorageFull.
  ///
  /// In en, this message translates to:
  /// **'The server\'s storage is full. Try again later.'**
  String get attachmentUploadStorageFull;

  /// No description provided for @attachmentUploadThrottled.
  ///
  /// In en, this message translates to:
  /// **'Too many transfers. Try again in a minute.'**
  String get attachmentUploadThrottled;

  /// No description provided for @attachmentUploadOffline.
  ///
  /// In en, this message translates to:
  /// **'No connection. Try again when you are online.'**
  String get attachmentUploadOffline;

  /// No description provided for @attachmentUploadFailed.
  ///
  /// In en, this message translates to:
  /// **'The upload failed.'**
  String get attachmentUploadFailed;

  /// No description provided for @attachmentUploadCancelAction.
  ///
  /// In en, this message translates to:
  /// **'Cancel upload'**
  String get attachmentUploadCancelAction;

  /// No description provided for @attachmentUploadRetryAction.
  ///
  /// In en, this message translates to:
  /// **'Retry upload'**
  String get attachmentUploadRetryAction;

  /// No description provided for @attachmentUploadDiscardAction.
  ///
  /// In en, this message translates to:
  /// **'Discard upload'**
  String get attachmentUploadDiscardAction;

  /// No description provided for @attachmentUploadAnnouncement.
  ///
  /// In en, this message translates to:
  /// **'{name}: {state}'**
  String attachmentUploadAnnouncement(String name, String state);

  /// No description provided for @attachmentTileSemantics.
  ///
  /// In en, this message translates to:
  /// **'{kind}: {name}, {size}, {state}'**
  String attachmentTileSemantics(
    String kind,
    String name,
    String size,
    String state,
  );

  /// No description provided for @attachmentNotDownloaded.
  ///
  /// In en, this message translates to:
  /// **'Not downloaded'**
  String get attachmentNotDownloaded;

  /// No description provided for @attachmentDownloadWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting to download'**
  String get attachmentDownloadWaiting;

  /// No description provided for @attachmentDownloading.
  ///
  /// In en, this message translates to:
  /// **'Downloading, {percent}%'**
  String attachmentDownloading(int percent);

  /// No description provided for @attachmentVerifying.
  ///
  /// In en, this message translates to:
  /// **'Verifying, {percent}%'**
  String attachmentVerifying(int percent);

  /// No description provided for @attachmentReady.
  ///
  /// In en, this message translates to:
  /// **'Downloaded and verified'**
  String get attachmentReady;

  /// No description provided for @attachmentExpired.
  ///
  /// In en, this message translates to:
  /// **'Expired: the server no longer keeps this file'**
  String get attachmentExpired;

  /// No description provided for @attachmentDamaged.
  ///
  /// In en, this message translates to:
  /// **'Damaged: this file did not pass the check, and nothing was kept'**
  String get attachmentDamaged;

  /// No description provided for @attachmentDownloadFailed.
  ///
  /// In en, this message translates to:
  /// **'The download failed'**
  String get attachmentDownloadFailed;

  /// No description provided for @attachmentDownloadHint.
  ///
  /// In en, this message translates to:
  /// **'Download'**
  String get attachmentDownloadHint;

  /// No description provided for @attachmentCancelDownloadHint.
  ///
  /// In en, this message translates to:
  /// **'Cancel the download'**
  String get attachmentCancelDownloadHint;

  /// No description provided for @attachmentRetryDownloadHint.
  ///
  /// In en, this message translates to:
  /// **'Try the download again'**
  String get attachmentRetryDownloadHint;

  /// No description provided for @attachmentDetailsHint.
  ///
  /// In en, this message translates to:
  /// **'Show Open, Save and Share'**
  String get attachmentDetailsHint;

  /// No description provided for @attachmentPictureUnavailable.
  ///
  /// In en, this message translates to:
  /// **'This picture cannot be shown'**
  String get attachmentPictureUnavailable;

  /// No description provided for @attachmentDetailsLine.
  ///
  /// In en, this message translates to:
  /// **'{type} · {size}'**
  String attachmentDetailsLine(String type, String size);

  /// No description provided for @attachmentServerRetention.
  ///
  /// In en, this message translates to:
  /// **'{days, plural, =1{The server keeps the encrypted copy for up to 1 day after it was sent.} other{The server keeps the encrypted copy for up to {days} days after it was sent.}}'**
  String attachmentServerRetention(int days);

  /// No description provided for @attachmentOpenAction.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get attachmentOpenAction;

  /// No description provided for @attachmentSaveAction.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get attachmentSaveAction;

  /// No description provided for @attachmentShareAction.
  ///
  /// In en, this message translates to:
  /// **'Share'**
  String get attachmentShareAction;

  /// No description provided for @attachmentOpenNoApp.
  ///
  /// In en, this message translates to:
  /// **'No app on this phone can open this file. Save it instead.'**
  String get attachmentOpenNoApp;

  /// No description provided for @attachmentSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'The file could not be saved.'**
  String get attachmentSaveFailed;

  /// No description provided for @attachmentFileMissing.
  ///
  /// In en, this message translates to:
  /// **'The file is no longer on this phone. Download it again from its message.'**
  String get attachmentFileMissing;

  /// No description provided for @attachmentActionFailed.
  ///
  /// In en, this message translates to:
  /// **'The phone did not take the file.'**
  String get attachmentActionFailed;

  /// No description provided for @chatDeleteAttachmentNote.
  ///
  /// In en, this message translates to:
  /// **'{days, plural, =1{The encrypted copy on the server stays until it expires, up to 1 day, and nobody can read it without the key in the message.} other{The encrypted copy on the server stays until it expires, up to {days} days, and nobody can read it without the key in the message.}}'**
  String chatDeleteAttachmentNote(int days);

  /// No description provided for @chatActionFailedMessage.
  ///
  /// In en, this message translates to:
  /// **'That action could not be completed. No security guarantee was weakened.'**
  String get chatActionFailedMessage;

  /// No description provided for @chatStateLocalOnly.
  ///
  /// In en, this message translates to:
  /// **'saved locally only'**
  String get chatStateLocalOnly;

  /// No description provided for @chatStateQueued.
  ///
  /// In en, this message translates to:
  /// **'queued offline'**
  String get chatStateQueued;

  /// No description provided for @chatStateEncrypting.
  ///
  /// In en, this message translates to:
  /// **'encrypting'**
  String get chatStateEncrypting;

  /// No description provided for @chatStateSending.
  ///
  /// In en, this message translates to:
  /// **'sending to server'**
  String get chatStateSending;

  /// No description provided for @chatStateAccepted.
  ///
  /// In en, this message translates to:
  /// **'accepted by server relay'**
  String get chatStateAccepted;

  /// No description provided for @chatStateDelivered.
  ///
  /// In en, this message translates to:
  /// **'durably delivered to a recipient device'**
  String get chatStateDelivered;

  /// No description provided for @chatStateRead.
  ///
  /// In en, this message translates to:
  /// **'read receipt received'**
  String get chatStateRead;

  /// No description provided for @chatStateFailed.
  ///
  /// In en, this message translates to:
  /// **'send failed'**
  String get chatStateFailed;

  /// No description provided for @chatStateReceived.
  ///
  /// In en, this message translates to:
  /// **'received'**
  String get chatStateReceived;

  /// No description provided for @groupCreateTitle.
  ///
  /// In en, this message translates to:
  /// **'Create Group'**
  String get groupCreateTitle;

  /// No description provided for @groupPickMembersTitle.
  ///
  /// In en, this message translates to:
  /// **'Pick members'**
  String get groupPickMembersTitle;

  /// No description provided for @groupDetailsTitle.
  ///
  /// In en, this message translates to:
  /// **'Group details'**
  String get groupDetailsTitle;

  /// No description provided for @groupNextAction.
  ///
  /// In en, this message translates to:
  /// **'Next'**
  String get groupNextAction;

  /// No description provided for @groupBackAction.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get groupBackAction;

  /// No description provided for @groupCreateAction.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get groupCreateAction;

  /// No description provided for @groupCreatingState.
  ///
  /// In en, this message translates to:
  /// **'Creating local group preview…'**
  String get groupCreatingState;

  /// No description provided for @groupCreateFailed.
  ///
  /// In en, this message translates to:
  /// **'The group could not be created. Nothing was sent.'**
  String get groupCreateFailed;

  /// No description provided for @groupSelectMemberMessage.
  ///
  /// In en, this message translates to:
  /// **'Select at least one member.'**
  String get groupSelectMemberMessage;

  /// No description provided for @groupMemberLimitMessage.
  ///
  /// In en, this message translates to:
  /// **'A group can have at most 50 members, including you.'**
  String get groupMemberLimitMessage;

  /// No description provided for @groupFanoutCostNote.
  ///
  /// In en, this message translates to:
  /// **'Every group message is encrypted separately for each device of each member. A group of 50 people with three devices each makes about 150 copies of one message, so a message in a large group takes longer to send and shows how many copies have gone out.'**
  String get groupFanoutCostNote;

  /// No description provided for @groupNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Group name'**
  String get groupNameLabel;

  /// No description provided for @groupDescriptionLabel.
  ///
  /// In en, this message translates to:
  /// **'Description (optional)'**
  String get groupDescriptionLabel;

  /// No description provided for @groupPhotoAction.
  ///
  /// In en, this message translates to:
  /// **'Choose encrypted photo'**
  String get groupPhotoAction;

  /// No description provided for @groupPhotoSelected.
  ///
  /// In en, this message translates to:
  /// **'A local preview photo is selected'**
  String get groupPhotoSelected;

  /// No description provided for @groupSearchMembersLabel.
  ///
  /// In en, this message translates to:
  /// **'Search members'**
  String get groupSearchMembersLabel;

  /// No description provided for @groupSelectedCount.
  ///
  /// In en, this message translates to:
  /// **'{count} selected'**
  String groupSelectedCount(int count);

  /// No description provided for @groupMemberCount.
  ///
  /// In en, this message translates to:
  /// **'{count} members'**
  String groupMemberCount(int count);

  /// A group chat's header beside the member count when at least one other member is online (ADR-098 D4).
  ///
  /// In en, this message translates to:
  /// **'{count, plural, other{{count} online}}'**
  String groupOnlineCount(int count);

  /// A group chat's header: the member count, then how many are online (ADR-098 D11).
  ///
  /// In en, this message translates to:
  /// **'{members} · {online}'**
  String groupMemberCountOnline(String members, String online);

  /// A group chat's header while one member types (ADR-098 D3). {name} is what this phone calls the member, as on their messages.
  ///
  /// In en, this message translates to:
  /// **'{name} is typing…'**
  String groupTypingOne(String name);

  /// A group chat's header while two members type (ADR-098 D3).
  ///
  /// In en, this message translates to:
  /// **'{first} and {second} are typing…'**
  String groupTypingTwo(String first, String second);

  /// A group chat's header while three or more members type (ADR-098 D3). {count} is how many besides {name}.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{name} and 1 other are typing…} other{{name} and {count} others are typing…}}'**
  String groupTypingMany(String name, int count);

  /// No description provided for @groupInfoTitle.
  ///
  /// In en, this message translates to:
  /// **'Group Info'**
  String get groupInfoTitle;

  /// No description provided for @groupEditTitle.
  ///
  /// In en, this message translates to:
  /// **'Edit Group'**
  String get groupEditTitle;

  /// No description provided for @groupEditAction.
  ///
  /// In en, this message translates to:
  /// **'Edit'**
  String get groupEditAction;

  /// No description provided for @groupAddMembersAction.
  ///
  /// In en, this message translates to:
  /// **'Add members'**
  String get groupAddMembersAction;

  /// No description provided for @groupLeaveAction.
  ///
  /// In en, this message translates to:
  /// **'Leave group'**
  String get groupLeaveAction;

  /// No description provided for @groupRemoveAction.
  ///
  /// In en, this message translates to:
  /// **'Remove from group'**
  String get groupRemoveAction;

  /// No description provided for @groupPromoteAction.
  ///
  /// In en, this message translates to:
  /// **'Make admin'**
  String get groupPromoteAction;

  /// No description provided for @groupDemoteAction.
  ///
  /// In en, this message translates to:
  /// **'Make member'**
  String get groupDemoteAction;

  /// No description provided for @groupTransferOwnerAction.
  ///
  /// In en, this message translates to:
  /// **'Transfer ownership'**
  String get groupTransferOwnerAction;

  /// No description provided for @groupRoleOwner.
  ///
  /// In en, this message translates to:
  /// **'Owner'**
  String get groupRoleOwner;

  /// No description provided for @groupRoleAdmin.
  ///
  /// In en, this message translates to:
  /// **'Admin'**
  String get groupRoleAdmin;

  /// No description provided for @groupRoleMember.
  ///
  /// In en, this message translates to:
  /// **'Member'**
  String get groupRoleMember;

  /// No description provided for @groupInvitePolicyLabel.
  ///
  /// In en, this message translates to:
  /// **'Who can add members'**
  String get groupInvitePolicyLabel;

  /// No description provided for @groupInviteOwnerOnly.
  ///
  /// In en, this message translates to:
  /// **'Owner only'**
  String get groupInviteOwnerOnly;

  /// No description provided for @groupInviteAdmins.
  ///
  /// In en, this message translates to:
  /// **'Owner and admins'**
  String get groupInviteAdmins;

  /// No description provided for @groupInviteEveryone.
  ///
  /// In en, this message translates to:
  /// **'All members'**
  String get groupInviteEveryone;

  /// No description provided for @groupHistorySharingLabel.
  ///
  /// In en, this message translates to:
  /// **'Show available past history to new members'**
  String get groupHistorySharingLabel;

  /// No description provided for @groupHistorySharingNote.
  ///
  /// In en, this message translates to:
  /// **'When this is on, an existing member’s device intentionally re-shares the backlog to the newcomer. The server cannot reconstruct or send that history, and the source device may have only partial history.'**
  String get groupHistorySharingNote;

  /// No description provided for @groupSaveAction.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get groupSaveAction;

  /// No description provided for @groupCancelAction.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get groupCancelAction;

  /// No description provided for @groupPermissionChanged.
  ///
  /// In en, this message translates to:
  /// **'Your role changed. These settings can no longer be saved.'**
  String get groupPermissionChanged;

  /// No description provided for @groupMembershipUpdatingState.
  ///
  /// In en, this message translates to:
  /// **'Membership is updating. Sending and member changes are paused.'**
  String get groupMembershipUpdatingState;

  /// No description provided for @groupRemovedState.
  ///
  /// In en, this message translates to:
  /// **'You were removed. Past content on this device stays readable, but new messages in this group no longer reach you.'**
  String get groupRemovedState;

  /// No description provided for @groupLeftState.
  ///
  /// In en, this message translates to:
  /// **'You left this group. This copy is read-only.'**
  String get groupLeftState;

  /// No description provided for @groupQueueGapState.
  ///
  /// In en, this message translates to:
  /// **'Messages may have been lost while this device was away. A member has been asked for the group\'s current state, and sending resumes when it arrives.'**
  String get groupQueueGapState;

  /// No description provided for @groupForkState.
  ///
  /// In en, this message translates to:
  /// **'Two conflicting group changes arrived. The group is paused, and the app will not choose between them.'**
  String get groupForkState;

  /// No description provided for @groupControlQuarantineState.
  ///
  /// In en, this message translates to:
  /// **'An invalid or unauthorized group control was quarantined.'**
  String get groupControlQuarantineState;

  /// No description provided for @groupReadOnlyLabel.
  ///
  /// In en, this message translates to:
  /// **'Read-only group'**
  String get groupReadOnlyLabel;

  /// No description provided for @groupMessageHint.
  ///
  /// In en, this message translates to:
  /// **'Message group'**
  String get groupMessageHint;

  /// No description provided for @groupSendFailed.
  ///
  /// In en, this message translates to:
  /// **'The message was not saved. Nothing was sent.'**
  String get groupSendFailed;

  /// No description provided for @groupNoDescription.
  ///
  /// In en, this message translates to:
  /// **'No description'**
  String get groupNoDescription;

  /// No description provided for @groupMembersSection.
  ///
  /// In en, this message translates to:
  /// **'Members'**
  String get groupMembersSection;

  /// No description provided for @groupVerifiedMember.
  ///
  /// In en, this message translates to:
  /// **'Verified identity'**
  String get groupVerifiedMember;

  /// No description provided for @groupUnknownMember.
  ///
  /// In en, this message translates to:
  /// **'Unknown member'**
  String get groupUnknownMember;

  /// No description provided for @groupConfirmRemoveTitle.
  ///
  /// In en, this message translates to:
  /// **'Remove member?'**
  String get groupConfirmRemoveTitle;

  /// No description provided for @groupConfirmRemoveBody.
  ///
  /// In en, this message translates to:
  /// **'This member stops receiving new messages from the group. Content they already received cannot be erased.'**
  String get groupConfirmRemoveBody;

  /// No description provided for @groupConfirmLeaveTitle.
  ///
  /// In en, this message translates to:
  /// **'Leave group?'**
  String get groupConfirmLeaveTitle;

  /// No description provided for @groupConfirmLeaveBody.
  ///
  /// In en, this message translates to:
  /// **'The group and its history will be deleted from this phone, and you will stop receiving its messages. The other members keep their copies.'**
  String get groupConfirmLeaveBody;

  /// No description provided for @groupOwnerMustTransfer.
  ///
  /// In en, this message translates to:
  /// **'Transfer ownership before leaving this group.'**
  String get groupOwnerMustTransfer;

  /// No description provided for @groupActionFailed.
  ///
  /// In en, this message translates to:
  /// **'That group change could not be committed. The previous group state is unchanged.'**
  String get groupActionFailed;

  /// No description provided for @groupMemberPickerEmpty.
  ///
  /// In en, this message translates to:
  /// **'No eligible contacts found'**
  String get groupMemberPickerEmpty;

  /// No description provided for @groupWithheldUpdating.
  ///
  /// In en, this message translates to:
  /// **'Messaging withheld: membership is updating.'**
  String get groupWithheldUpdating;

  /// No description provided for @groupWithheldRemoved.
  ///
  /// In en, this message translates to:
  /// **'Messaging withheld: this group is read-only on this device.'**
  String get groupWithheldRemoved;

  /// No description provided for @groupWithheldQueueGap.
  ///
  /// In en, this message translates to:
  /// **'Messaging withheld until a member confirms this group\'s current state.'**
  String get groupWithheldQueueGap;

  /// No description provided for @groupWithheldConflict.
  ///
  /// In en, this message translates to:
  /// **'Messaging withheld: a group control conflict is quarantined.'**
  String get groupWithheldConflict;

  /// The whole content of the permanent entry the foreground service displays. It names nothing, counts nothing and promises nothing; the screen that turns the capability on is where its limits are stated.
  ///
  /// In en, this message translates to:
  /// **'Kept open in the background'**
  String get sustainedNotificationTitle;

  /// Names the notification category in Android system settings for this app. The user adjusts it there, so the name has to be recognisable out of context.
  ///
  /// In en, this message translates to:
  /// **'Running in the background'**
  String get sustainedChannelName;

  /// No description provided for @sustainedChannelDescription.
  ///
  /// In en, this message translates to:
  /// **'Shown while the app is kept open so that messages can arrive.'**
  String get sustainedChannelDescription;

  /// The whole content of the entry Android shows while a call keeps the microphone. It names nobody in the call and no room, because it shows in the shade, on a locked screen and while the screen is being shared.
  ///
  /// In en, this message translates to:
  /// **'Call in progress'**
  String get voiceCallNotificationTitle;

  /// Names the notification category in Android system settings for this app. The user adjusts it there, so the name has to be recognisable out of context.
  ///
  /// In en, this message translates to:
  /// **'Voice calls'**
  String get voiceCallChannelName;

  /// No description provided for @voiceCallChannelDescription.
  ///
  /// In en, this message translates to:
  /// **'Shown while you are in a call, so that the call keeps your microphone when you open another app. It never names anyone in the call.'**
  String get voiceCallChannelDescription;

  /// No description provided for @settingsSustainedTitle.
  ///
  /// In en, this message translates to:
  /// **'Receiving while closed'**
  String get settingsSustainedTitle;

  /// No description provided for @settingsSustainedOff.
  ///
  /// In en, this message translates to:
  /// **'Off. Your phone looks for messages on its own schedule, which is slow and often not at all.'**
  String get settingsSustainedOff;

  /// No description provided for @settingsSustainedHolding.
  ///
  /// In en, this message translates to:
  /// **'On. The app is kept open in the background, and there is a permanent notice on your phone while it is.'**
  String get settingsSustainedHolding;

  /// No description provided for @settingsSustainedAlertsWithheld.
  ///
  /// In en, this message translates to:
  /// **'On, but notifications are switched off, so nothing would tell you a message arrived.'**
  String get settingsSustainedAlertsWithheld;

  /// No description provided for @settingsSustainedExemptionWithdrawn.
  ///
  /// In en, this message translates to:
  /// **'On, but your phone has taken back permission to run while it saves battery.'**
  String get settingsSustainedExemptionWithdrawn;

  /// No description provided for @settingsSustainedStopped.
  ///
  /// In en, this message translates to:
  /// **'On, but it is not running right now.'**
  String get settingsSustainedStopped;

  /// No description provided for @settingsSustainedUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Not available in this build.'**
  String get settingsSustainedUnavailable;

  /// No description provided for @settingsOnlineStatusTitle.
  ///
  /// In en, this message translates to:
  /// **'Show my online status'**
  String get settingsOnlineStatusTitle;

  /// No description provided for @settingsOnlineStatusSummary.
  ///
  /// In en, this message translates to:
  /// **'Off on this phone: nobody sees when you are online or typing, and you do not see anyone\'s.'**
  String get settingsOnlineStatusSummary;

  /// No description provided for @settingsOnlineStatusSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'This choice could not be saved on this phone.'**
  String get settingsOnlineStatusSaveFailed;

  /// No description provided for @settingsDiscoverabilityTitle.
  ///
  /// In en, this message translates to:
  /// **'Let people find me by my username'**
  String get settingsDiscoverabilityTitle;

  /// No description provided for @settingsDiscoverabilitySummary.
  ///
  /// In en, this message translates to:
  /// **'On by default. When off, searching your exact username finds no account. Contacts and shared groups or voice rooms who already have your account ID can still reach you, and your username stays taken on registration. Once contact codes are available, anyone you show your code to can still add you.'**
  String get settingsDiscoverabilitySummary;

  /// No description provided for @settingsDiscoverabilityLoading.
  ///
  /// In en, this message translates to:
  /// **'Checking account setting…'**
  String get settingsDiscoverabilityLoading;

  /// No description provided for @settingsDiscoverabilityLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not load this setting from the server.'**
  String get settingsDiscoverabilityLoadFailed;

  /// No description provided for @settingsDiscoverabilitySaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not update this setting on the server.'**
  String get settingsDiscoverabilitySaveFailed;

  /// No description provided for @sustainedTitle.
  ///
  /// In en, this message translates to:
  /// **'Receiving while closed'**
  String get sustainedTitle;

  /// No description provided for @sustainedWhatItDoes.
  ///
  /// In en, this message translates to:
  /// **'Normally your phone stops this app when you leave it, and only lets it look for new messages every fifteen minutes at best. Turned on, the app is kept open in the background instead, so a message can reach you without waiting for that. How quickly it does on your phone has not been measured.'**
  String get sustainedWhatItDoes;

  /// No description provided for @sustainedWhatItCosts.
  ///
  /// In en, this message translates to:
  /// **'It uses more battery, because the app stays connected. It puts a permanent notice on your phone saying the app is running: anyone who unlocks your phone and looks can see it, and it stays there until you turn this off. It is hidden on the lock screen.'**
  String get sustainedWhatItCosts;

  /// No description provided for @sustainedWhatItCannotPromise.
  ///
  /// In en, this message translates to:
  /// **'Your phone is allowed to stop it at any time and will not say so. It stops completely if you force-stop the app, or set its battery use to restricted. This app cannot promise it will keep working, only that it will tell you here when it can see that it is not.'**
  String get sustainedWhatItCannotPromise;

  /// No description provided for @sustainedNeedsTitle.
  ///
  /// In en, this message translates to:
  /// **'What your phone needs from you'**
  String get sustainedNeedsTitle;

  /// No description provided for @sustainedNeedsAlerts.
  ///
  /// In en, this message translates to:
  /// **'Permission to show notifications. Without it a message could arrive and nothing would tell you.'**
  String get sustainedNeedsAlerts;

  /// No description provided for @sustainedNeedsExemption.
  ///
  /// In en, this message translates to:
  /// **'Permission to keep working while your phone saves battery. Your phone will ask you directly.'**
  String get sustainedNeedsExemption;

  /// No description provided for @sustainedNeedsVendor.
  ///
  /// In en, this message translates to:
  /// **'On Samsung and Xiaomi phones, one more thing: the phone puts unused apps to sleep on its own, and this app must be excluded. Only you can do this, and this app cannot check whether you have.'**
  String get sustainedNeedsVendor;

  /// No description provided for @sustainedVendorAction.
  ///
  /// In en, this message translates to:
  /// **'Open my phone\'s settings'**
  String get sustainedVendorAction;

  /// No description provided for @sustainedTurnOn.
  ///
  /// In en, this message translates to:
  /// **'Turn on'**
  String get sustainedTurnOn;

  /// No description provided for @sustainedTurnOff.
  ///
  /// In en, this message translates to:
  /// **'Turn off'**
  String get sustainedTurnOff;

  /// No description provided for @sustainedStatusOff.
  ///
  /// In en, this message translates to:
  /// **'Off. Nothing is running and nothing is shown on your phone.'**
  String get sustainedStatusOff;

  /// No description provided for @sustainedStatusHolding.
  ///
  /// In en, this message translates to:
  /// **'On. The app is being kept open.'**
  String get sustainedStatusHolding;

  /// No description provided for @sustainedStatusAlertsWithheld.
  ///
  /// In en, this message translates to:
  /// **'Notifications are switched off for this app, so this has been stopped. Turn notifications on and it will start again.'**
  String get sustainedStatusAlertsWithheld;

  /// No description provided for @sustainedStatusExemptionWithdrawn.
  ///
  /// In en, this message translates to:
  /// **'Your phone has taken back permission to work while it saves battery, so this has been stopped. This can happen on its own after a phone update. Turn it on again to ask for the permission once more.'**
  String get sustainedStatusExemptionWithdrawn;

  /// No description provided for @sustainedStatusStopped.
  ///
  /// In en, this message translates to:
  /// **'Not running at the moment. Your phone may have stopped it.'**
  String get sustainedStatusStopped;

  /// No description provided for @sustainedStatusUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Not available in this build.'**
  String get sustainedStatusUnavailable;

  /// No description provided for @sustainedRefusedAlerts.
  ///
  /// In en, this message translates to:
  /// **'Not turned on: notifications are still switched off for this app.'**
  String get sustainedRefusedAlerts;

  /// No description provided for @sustainedRefusedExemption.
  ///
  /// In en, this message translates to:
  /// **'Not turned on: your phone did not give permission to work while it saves battery.'**
  String get sustainedRefusedExemption;

  /// No description provided for @sustainedRefusedPlatform.
  ///
  /// In en, this message translates to:
  /// **'Not turned on: your phone refused to let the app keep running. Some phones do this until the app is excluded from putting apps to sleep.'**
  String get sustainedRefusedPlatform;

  /// No description provided for @sustainedRefusedNotRecorded.
  ///
  /// In en, this message translates to:
  /// **'Not turned on: the choice could not be saved on this phone, and it would not survive a restart.'**
  String get sustainedRefusedNotRecorded;

  /// No description provided for @sustainedRefusedUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Not available in this build.'**
  String get sustainedRefusedUnavailable;

  /// No description provided for @settingsSignedInAs.
  ///
  /// In en, this message translates to:
  /// **'Signed in as {username}'**
  String settingsSignedInAs(String username);

  /// No description provided for @settingsProfileSummary.
  ///
  /// In en, this message translates to:
  /// **'Your display name and photo, and what other people can see'**
  String get settingsProfileSummary;

  /// No description provided for @settingsSavedMessagesSummary.
  ///
  /// In en, this message translates to:
  /// **'Notes to yourself, kept on this phone'**
  String get settingsSavedMessagesSummary;

  /// No description provided for @settingsSecurityTitle.
  ///
  /// In en, this message translates to:
  /// **'Security & recovery'**
  String get settingsSecurityTitle;

  /// No description provided for @settingsSecuritySummary.
  ///
  /// In en, this message translates to:
  /// **'Replace your recovery secret and review verified contacts'**
  String get settingsSecuritySummary;

  /// No description provided for @settingsAppearanceSummary.
  ///
  /// In en, this message translates to:
  /// **'Theme and language on this phone only'**
  String get settingsAppearanceSummary;

  /// No description provided for @settingsAboutTitle.
  ///
  /// In en, this message translates to:
  /// **'About'**
  String get settingsAboutTitle;

  /// No description provided for @settingsAboutSummary.
  ///
  /// In en, this message translates to:
  /// **'Version, what this build is, and a report you can copy'**
  String get settingsAboutSummary;

  /// No description provided for @settingsLogOutTitle.
  ///
  /// In en, this message translates to:
  /// **'Log out'**
  String get settingsLogOutTitle;

  /// No description provided for @settingsLogOutConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Log out of this device?'**
  String get settingsLogOutConfirmTitle;

  /// No description provided for @settingsLogOutConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'Everything this phone holds is erased: your messages, your contacts and the keys that decrypt them. The server keeps no copy of your history, so nothing comes back when you sign in again — only another device that still has your history can send it to you. Your recovery secret restores your identity, never your messages.'**
  String get settingsLogOutConfirmBody;

  /// No description provided for @settingsLogOutConfirmAction.
  ///
  /// In en, this message translates to:
  /// **'Log out and erase'**
  String get settingsLogOutConfirmAction;

  /// No description provided for @settingsCancelAction.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get settingsCancelAction;

  /// No description provided for @settingsEraseAccountTitle.
  ///
  /// In en, this message translates to:
  /// **'Erase this account'**
  String get settingsEraseAccountTitle;

  /// No description provided for @settingsEraseAccountSummary.
  ///
  /// In en, this message translates to:
  /// **'Delete everything the server holds for this account. This cannot be undone.'**
  String get settingsEraseAccountSummary;

  /// No description provided for @eraseAccountConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Erase this account?'**
  String get eraseAccountConfirmTitle;

  /// No description provided for @eraseAccountServerScope.
  ///
  /// In en, this message translates to:
  /// **'Everything the server holds for this account is deleted: your devices, your keys, your published identity, your profile, and every message still waiting to be delivered to you.'**
  String get eraseAccountServerScope;

  /// No description provided for @eraseAccountPeerCopies.
  ///
  /// In en, this message translates to:
  /// **'The copies other people hold are not erased. Every message you sent was decrypted on the phone of the person you sent it to and is stored there. Nothing in this reaches another device.'**
  String get eraseAccountPeerCopies;

  /// No description provided for @eraseAccountAttachments.
  ///
  /// In en, this message translates to:
  /// **'Files you uploaded stay on the server for up to {days} days, until the retention window ends. Nothing stored with a file names your account, so there is no set of them this can delete.'**
  String eraseAccountAttachments(int days);

  /// No description provided for @eraseAccountUsernameFreed.
  ///
  /// In en, this message translates to:
  /// **'Your username becomes free again at once. Someone else may register it.'**
  String get eraseAccountUsernameFreed;

  /// No description provided for @eraseAccountPasswordLabel.
  ///
  /// In en, this message translates to:
  /// **'Your password'**
  String get eraseAccountPasswordLabel;

  /// No description provided for @eraseAccountPasswordPurpose.
  ///
  /// In en, this message translates to:
  /// **'The password is sent with this one request and is stored nowhere.'**
  String get eraseAccountPasswordPurpose;

  /// No description provided for @eraseAccountAction.
  ///
  /// In en, this message translates to:
  /// **'Erase account'**
  String get eraseAccountAction;

  /// No description provided for @eraseAccountWorkingAction.
  ///
  /// In en, this message translates to:
  /// **'Erasing…'**
  String get eraseAccountWorkingAction;

  /// No description provided for @eraseAccountResponseLostMessage.
  ///
  /// In en, this message translates to:
  /// **'We did not receive an answer. To retry erasing your account, enter your password and submit again.'**
  String get eraseAccountResponseLostMessage;

  /// No description provided for @eraseAccountWrongPassword.
  ///
  /// In en, this message translates to:
  /// **'That password is wrong. {used} of {allowed} tries used. After {allowed} wrong tries this username is locked for fifteen minutes — here and on the sign-in screen, on every device.'**
  String eraseAccountWrongPassword(int used, int allowed);

  /// No description provided for @eraseAccountThrottled.
  ///
  /// In en, this message translates to:
  /// **'Too many attempts. Try again in {wait}.'**
  String eraseAccountThrottled(String wait);

  /// No description provided for @eraseAccountThrottledUnknownWait.
  ///
  /// In en, this message translates to:
  /// **'Too many attempts. Try again later.'**
  String get eraseAccountThrottledUnknownWait;

  /// No description provided for @eraseAccountWaitMinutes.
  ///
  /// In en, this message translates to:
  /// **'{minutes} minutes'**
  String eraseAccountWaitMinutes(int minutes);

  /// No description provided for @eraseAccountWaitSeconds.
  ///
  /// In en, this message translates to:
  /// **'{seconds} seconds'**
  String eraseAccountWaitSeconds(int seconds);

  /// No description provided for @appearanceTitle.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get appearanceTitle;

  /// No description provided for @appearanceLocalOnlyNotice.
  ///
  /// In en, this message translates to:
  /// **'These two settings stay on this phone. They are not sent anywhere and nobody else can see them.'**
  String get appearanceLocalOnlyNotice;

  /// No description provided for @appearanceThemeSection.
  ///
  /// In en, this message translates to:
  /// **'Theme'**
  String get appearanceThemeSection;

  /// No description provided for @appearanceThemeSystem.
  ///
  /// In en, this message translates to:
  /// **'Follow my phone'**
  String get appearanceThemeSystem;

  /// No description provided for @appearanceThemeLight.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get appearanceThemeLight;

  /// No description provided for @appearanceThemeDark.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get appearanceThemeDark;

  /// No description provided for @appearanceContrastNotice.
  ///
  /// In en, this message translates to:
  /// **'High contrast follows your phone’s accessibility settings and has no switch here.'**
  String get appearanceContrastNotice;

  /// No description provided for @appearanceLanguageSection.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get appearanceLanguageSection;

  /// No description provided for @appearanceLanguageSystem.
  ///
  /// In en, this message translates to:
  /// **'Follow my phone'**
  String get appearanceLanguageSystem;

  /// No description provided for @appearanceLanguageEnglish.
  ///
  /// In en, this message translates to:
  /// **'English'**
  String get appearanceLanguageEnglish;

  /// No description provided for @appearanceLanguagePersian.
  ///
  /// In en, this message translates to:
  /// **'فارسی'**
  String get appearanceLanguagePersian;

  /// No description provided for @appearanceNotStoredNotice.
  ///
  /// In en, this message translates to:
  /// **'This phone could not save the choice. It applies now and goes back to following your phone when the app restarts.'**
  String get appearanceNotStoredNotice;

  /// No description provided for @securitySettingsTitle.
  ///
  /// In en, this message translates to:
  /// **'Security & recovery'**
  String get securitySettingsTitle;

  /// No description provided for @securityRecoveryTitle.
  ///
  /// In en, this message translates to:
  /// **'Recovery secret'**
  String get securityRecoveryTitle;

  /// No description provided for @securityRecoveryBody.
  ///
  /// In en, this message translates to:
  /// **'A recovery secret is shown once, when it is made, and this app never keeps a copy — so it cannot be shown again. If you have lost yours, or somebody else may have seen it, make a new one here. The server holds only an unreadable backup of your identity, never your messages.'**
  String get securityRecoveryBody;

  /// No description provided for @securityRecoveryAction.
  ///
  /// In en, this message translates to:
  /// **'Make a new recovery secret'**
  String get securityRecoveryAction;

  /// No description provided for @securitySafetyNumbersTitle.
  ///
  /// In en, this message translates to:
  /// **'Safety numbers'**
  String get securitySafetyNumbersTitle;

  /// No description provided for @securitySafetyNumbersSummary.
  ///
  /// In en, this message translates to:
  /// **'Which contacts you have checked in person, and which you have not'**
  String get securitySafetyNumbersSummary;

  /// No description provided for @safetyNumbersReviewBody.
  ///
  /// In en, this message translates to:
  /// **'Open a contact to compare their safety number in person or over another channel you trust. Until you do, messaging with them is withheld.'**
  String get safetyNumbersReviewBody;

  /// No description provided for @recoveryRotationTitle.
  ///
  /// In en, this message translates to:
  /// **'New recovery secret'**
  String get recoveryRotationTitle;

  /// No description provided for @recoveryRotationExplain.
  ///
  /// In en, this message translates to:
  /// **'This makes a new secret for the identity you already have. Your contacts stay verified and your other devices stay linked — only the secret that unlocks your identity backup changes.'**
  String get recoveryRotationExplain;

  /// No description provided for @recoveryRotationCost.
  ///
  /// In en, this message translates to:
  /// **'The secret you have now stops working as soon as the new one is made. Write the new one down before you leave this screen: it is shown once and this app keeps no copy.'**
  String get recoveryRotationCost;

  /// No description provided for @recoveryRotationNoHistoryNotice.
  ///
  /// In en, this message translates to:
  /// **'A recovery secret brings back who you are, never what was said. Message history lives on your devices and nowhere else.'**
  String get recoveryRotationNoHistoryNotice;

  /// No description provided for @recoveryRotationStartAction.
  ///
  /// In en, this message translates to:
  /// **'Make the new secret'**
  String get recoveryRotationStartAction;

  /// No description provided for @recoveryRotationWorking.
  ///
  /// In en, this message translates to:
  /// **'Making a new secret…'**
  String get recoveryRotationWorking;

  /// No description provided for @recoveryRotationDoneTitle.
  ///
  /// In en, this message translates to:
  /// **'Write this down now'**
  String get recoveryRotationDoneTitle;

  /// No description provided for @recoveryRotationShownOnce.
  ///
  /// In en, this message translates to:
  /// **'This is the only time this secret is shown. The old one no longer works.'**
  String get recoveryRotationShownOnce;

  /// No description provided for @recoveryRotationScreenshotNotice.
  ///
  /// In en, this message translates to:
  /// **'Screenshots are blocked on this screen, and a copy is cleared from the clipboard after a minute.'**
  String get recoveryRotationScreenshotNotice;

  /// No description provided for @recoveryRotationCopyAction.
  ///
  /// In en, this message translates to:
  /// **'Copy the secret'**
  String get recoveryRotationCopyAction;

  /// No description provided for @recoveryRotationCopiedMessage.
  ///
  /// In en, this message translates to:
  /// **'Copied. It will be cleared in a minute.'**
  String get recoveryRotationCopiedMessage;

  /// No description provided for @recoveryRotationCopyUnavailable.
  ///
  /// In en, this message translates to:
  /// **'This build cannot use the clipboard safely, so copying is switched off. Write the secret down instead.'**
  String get recoveryRotationCopyUnavailable;

  /// No description provided for @recoveryRotationFinishAction.
  ///
  /// In en, this message translates to:
  /// **'I have written it down'**
  String get recoveryRotationFinishAction;

  /// No description provided for @recoveryRotationFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Nothing changed'**
  String get recoveryRotationFailedTitle;

  /// No description provided for @recoveryRotationFailedBody.
  ///
  /// In en, this message translates to:
  /// **'The new secret was not saved on the server, so your current recovery secret still works. Try again when you have a connection.'**
  String get recoveryRotationFailedBody;

  /// No description provided for @recoveryRotationUnavailableBody.
  ///
  /// In en, this message translates to:
  /// **'This device has no completed identity to protect, so there is nothing to replace. Finish setting up encryption first.'**
  String get recoveryRotationUnavailableBody;

  /// No description provided for @aboutVersionLabel.
  ///
  /// In en, this message translates to:
  /// **'Version'**
  String get aboutVersionLabel;

  /// No description provided for @aboutDisclosureLabel.
  ///
  /// In en, this message translates to:
  /// **'Statement revision'**
  String get aboutDisclosureLabel;

  /// No description provided for @aboutLocalOnlyNotice.
  ///
  /// In en, this message translates to:
  /// **'Everything on this screen was read from this phone. Nothing was fetched and nothing was sent.'**
  String get aboutLocalOnlyNotice;

  /// No description provided for @diagnosticsTitle.
  ///
  /// In en, this message translates to:
  /// **'Diagnostics report'**
  String get diagnosticsTitle;

  /// No description provided for @diagnosticsSummary.
  ///
  /// In en, this message translates to:
  /// **'A short technical report you can copy and send to whoever runs your server'**
  String get diagnosticsSummary;

  /// No description provided for @diagnosticsExplain.
  ///
  /// In en, this message translates to:
  /// **'This is everything the report contains, exactly as it will be copied. It carries no message, no name, no address, no key and no identifier — only settings, states and rough counts.'**
  String get diagnosticsExplain;

  /// No description provided for @diagnosticsNothingSentNotice.
  ///
  /// In en, this message translates to:
  /// **'Copying puts it on this phone’s clipboard. The app sends it nowhere; where it goes next is your choice.'**
  String get diagnosticsNothingSentNotice;

  /// No description provided for @diagnosticsLoadingTitle.
  ///
  /// In en, this message translates to:
  /// **'Reading this device…'**
  String get diagnosticsLoadingTitle;

  /// No description provided for @diagnosticsCopyAction.
  ///
  /// In en, this message translates to:
  /// **'Copy the report'**
  String get diagnosticsCopyAction;

  /// No description provided for @diagnosticsCopiedMessage.
  ///
  /// In en, this message translates to:
  /// **'Report copied.'**
  String get diagnosticsCopiedMessage;

  /// No description provided for @diagnosticsCopyFailed.
  ///
  /// In en, this message translates to:
  /// **'This phone did not let the app use the clipboard.'**
  String get diagnosticsCopyFailed;

  /// No description provided for @diagnosticsRefreshAction.
  ///
  /// In en, this message translates to:
  /// **'Read again'**
  String get diagnosticsRefreshAction;

  /// No description provided for @chatSearchTruncatedNotice.
  ///
  /// In en, this message translates to:
  /// **'Showing the first {shown} matches. Type more of the message to narrow it down.'**
  String chatSearchTruncatedNotice(int shown);

  /// No description provided for @chatSearchResultCount.
  ///
  /// In en, this message translates to:
  /// **'{count} matches on this phone'**
  String chatSearchResultCount(int count);

  /// No description provided for @chatClearHistoryTitle.
  ///
  /// In en, this message translates to:
  /// **'Clear this conversation?'**
  String get chatClearHistoryTitle;

  /// No description provided for @chatClearHistoryBody.
  ///
  /// In en, this message translates to:
  /// **'Every message in this conversation is removed from this phone and cannot be brought back here. The other person keeps their copy, and your other devices keep theirs.'**
  String get chatClearHistoryBody;

  /// No description provided for @chatClearHistoryAction.
  ///
  /// In en, this message translates to:
  /// **'Clear on this phone'**
  String get chatClearHistoryAction;

  /// No description provided for @linkedDevicesRefreshAction.
  ///
  /// In en, this message translates to:
  /// **'Refresh'**
  String get linkedDevicesRefreshAction;

  /// No description provided for @linkedDevicesLabelsEncrypted.
  ///
  /// In en, this message translates to:
  /// **'Device names are encrypted on this phone'**
  String get linkedDevicesLabelsEncrypted;

  /// No description provided for @linkedDevicesLoadingTitle.
  ///
  /// In en, this message translates to:
  /// **'Loading your devices'**
  String get linkedDevicesLoadingTitle;

  /// No description provided for @linkedDevicesUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'Device list unavailable'**
  String get linkedDevicesUnavailableTitle;

  /// No description provided for @linkedDevicesUnavailableMessage.
  ///
  /// In en, this message translates to:
  /// **'This device could not read the list. Check your connection and try again.'**
  String get linkedDevicesUnavailableMessage;

  /// No description provided for @linkedDevicesEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No other devices'**
  String get linkedDevicesEmptyTitle;

  /// No description provided for @linkedDevicesThisDevice.
  ///
  /// In en, this message translates to:
  /// **'This device'**
  String get linkedDevicesThisDevice;

  /// No description provided for @linkedDevicesUnnamed.
  ///
  /// In en, this message translates to:
  /// **'Unnamed device'**
  String get linkedDevicesUnnamed;

  /// No description provided for @linkedDevicesCurrentSubtitle.
  ///
  /// In en, this message translates to:
  /// **'The device you are using now'**
  String get linkedDevicesCurrentSubtitle;

  /// No description provided for @linkedDevicesAdded.
  ///
  /// In en, this message translates to:
  /// **'Added: {date}'**
  String linkedDevicesAdded(String date);

  /// No description provided for @linkedDevicesRenameAction.
  ///
  /// In en, this message translates to:
  /// **'Rename'**
  String get linkedDevicesRenameAction;

  /// No description provided for @linkedDevicesRemoveAction.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get linkedDevicesRemoveAction;

  /// No description provided for @linkedDevicesRenameTitle.
  ///
  /// In en, this message translates to:
  /// **'Rename device'**
  String get linkedDevicesRenameTitle;

  /// No description provided for @linkedDevicesRenameLabel.
  ///
  /// In en, this message translates to:
  /// **'Device name'**
  String get linkedDevicesRenameLabel;

  /// No description provided for @linkedDevicesSaveAction.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get linkedDevicesSaveAction;

  /// No description provided for @linkedDevicesRemoveTitle.
  ///
  /// In en, this message translates to:
  /// **'Remove this device?'**
  String get linkedDevicesRemoveTitle;

  /// No description provided for @linkedDevicesRemoveSelfTitle.
  ///
  /// In en, this message translates to:
  /// **'Remove the device you are using?'**
  String get linkedDevicesRemoveSelfTitle;

  /// No description provided for @linkedDevicesRemoveBody.
  ///
  /// In en, this message translates to:
  /// **'The device stops being able to read new messages, and this cannot be undone. Everything it holds stays on it until it is signed out or erased.'**
  String get linkedDevicesRemoveBody;

  /// No description provided for @linkedDevicesRemoveSelfBody.
  ///
  /// In en, this message translates to:
  /// **'This phone is signed out and everything on it is erased, including your messages and the keys that decrypt them. This cannot be undone.'**
  String get linkedDevicesRemoveSelfBody;

  /// No description provided for @linkedDevicesAddTitle.
  ///
  /// In en, this message translates to:
  /// **'Add another device'**
  String get linkedDevicesAddTitle;

  /// No description provided for @linkedDevicesAddBody.
  ///
  /// In en, this message translates to:
  /// **'Install the app on the other device, sign in there, and enter your recovery secret when it asks. It appears in this list once it is signed. Keep this phone online afterwards so it can send your history across; the server has no copy to send.'**
  String get linkedDevicesAddBody;

  /// No description provided for @voiceRoomsLoadingTitle.
  ///
  /// In en, this message translates to:
  /// **'Loading your rooms'**
  String get voiceRoomsLoadingTitle;

  /// No description provided for @voiceRoomsLoadingBody.
  ///
  /// In en, this message translates to:
  /// **'Reading the rooms stored on this device.'**
  String get voiceRoomsLoadingBody;

  /// No description provided for @voiceRoomsEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No voice rooms yet'**
  String get voiceRoomsEmptyTitle;

  /// No description provided for @voiceRoomsEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'A voice room is a standalone room for calls. It lives on its members\' devices, and the server never holds it.'**
  String get voiceRoomsEmptyBody;

  /// No description provided for @voiceRoomsCreateAction.
  ///
  /// In en, this message translates to:
  /// **'Create a room'**
  String get voiceRoomsCreateAction;

  /// No description provided for @voiceRoomsOfflineNotice.
  ///
  /// In en, this message translates to:
  /// **'Offline — showing the rooms saved on this device. A call cannot start until the server is reachable.'**
  String get voiceRoomsOfflineNotice;

  /// No description provided for @voiceRoomsNoVoiceTitle.
  ///
  /// In en, this message translates to:
  /// **'This server does not offer voice'**
  String get voiceRoomsNoVoiceTitle;

  /// voice_configured is false. The compose button is hidden as well (docs/ui/SCREENS.md, Voice Rooms list).
  ///
  /// In en, this message translates to:
  /// **'It has no relay to carry a call, so rooms cannot be created or joined here. No other service is used in its place.'**
  String get voiceRoomsNoVoiceBody;

  /// No description provided for @voiceRoomsErrorBody.
  ///
  /// In en, this message translates to:
  /// **'The rooms on this device could not be read.'**
  String get voiceRoomsErrorBody;

  /// The room of the call this device is in, with the devices it counts in it. No other room can read as live: a device not in a call is told about none.
  ///
  /// In en, this message translates to:
  /// **'Live now · {count}'**
  String voiceRoomStateLive(int count);

  /// Means this device has not been told about a call, not that nobody is talking (docs/ui/SCREENS.md, Voice Rooms list).
  ///
  /// In en, this message translates to:
  /// **'Empty'**
  String get voiceRoomStateEmpty;

  /// No description provided for @voiceRoomStateWaiting.
  ///
  /// In en, this message translates to:
  /// **'Asking a member for its state'**
  String get voiceRoomStateWaiting;

  /// No description provided for @voiceRoomStateConflict.
  ///
  /// In en, this message translates to:
  /// **'Paused by conflicting changes'**
  String get voiceRoomStateConflict;

  /// No description provided for @voiceRoomStateLeft.
  ///
  /// In en, this message translates to:
  /// **'You left this room'**
  String get voiceRoomStateLeft;

  /// No description provided for @voiceRoomStateRemoved.
  ///
  /// In en, this message translates to:
  /// **'You were removed from this room'**
  String get voiceRoomStateRemoved;

  /// No description provided for @voiceRoomCreateTitle.
  ///
  /// In en, this message translates to:
  /// **'New voice room'**
  String get voiceRoomCreateTitle;

  /// No description provided for @voiceRoomCreateStep.
  ///
  /// In en, this message translates to:
  /// **'Step {step} of 3'**
  String voiceRoomCreateStep(int step);

  /// No description provided for @voiceRoomNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Room name'**
  String get voiceRoomNameLabel;

  /// No description provided for @voiceRoomNamePrivacyNote.
  ///
  /// In en, this message translates to:
  /// **'Encrypted on this device. The server never sees it.'**
  String get voiceRoomNamePrivacyNote;

  /// No description provided for @voiceRoomStandaloneNote.
  ///
  /// In en, this message translates to:
  /// **'A voice room stands on its own. It is not attached to a chat or a group, and everyone you invite joins as an equal: any member can invite, remove or rename.'**
  String get voiceRoomStandaloneNote;

  /// No description provided for @voiceRoomNameEmpty.
  ///
  /// In en, this message translates to:
  /// **'Give the room a name.'**
  String get voiceRoomNameEmpty;

  /// No description provided for @voiceRoomNameTooLong.
  ///
  /// In en, this message translates to:
  /// **'This name is too long. Shorten it to 100 characters or fewer.'**
  String get voiceRoomNameTooLong;

  /// No description provided for @voiceRoomContinueAction.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get voiceRoomContinueAction;

  /// No description provided for @voiceRoomInviteStepTitle.
  ///
  /// In en, this message translates to:
  /// **'Who to invite'**
  String get voiceRoomInviteStepTitle;

  /// No description provided for @voiceRoomSelectedCount.
  ///
  /// In en, this message translates to:
  /// **'{count} selected'**
  String voiceRoomSelectedCount(int count);

  /// No description provided for @voiceRoomNoVerifiedTitle.
  ///
  /// In en, this message translates to:
  /// **'Nobody to invite yet'**
  String get voiceRoomNoVerifiedTitle;

  /// Verification precedes inviting (docs/ui/SCREENS.md, Core rules that shape the whole UI).
  ///
  /// In en, this message translates to:
  /// **'You can invite only contacts whose safety number you have checked, and none are verified yet.'**
  String get voiceRoomNoVerifiedBody;

  /// No description provided for @voiceRoomVerifyContactAction.
  ///
  /// In en, this message translates to:
  /// **'Verify a contact'**
  String get voiceRoomVerifyContactAction;

  /// No description provided for @voiceRoomSelectAtLeastOne.
  ///
  /// In en, this message translates to:
  /// **'Choose at least one person to invite.'**
  String get voiceRoomSelectAtLeastOne;

  /// No description provided for @voiceRoomMemberLimit.
  ///
  /// In en, this message translates to:
  /// **'A room holds at most 50 members, you included.'**
  String get voiceRoomMemberLimit;

  /// No description provided for @voiceRoomReviewTitle.
  ///
  /// In en, this message translates to:
  /// **'Ready to create'**
  String get voiceRoomReviewTitle;

  /// No description provided for @voiceRoomReviewBody.
  ///
  /// In en, this message translates to:
  /// **'Creating signs the room on this device and sends it, encrypted, to everyone you chose. Each of them has the room once their device receives it, and the server never holds it.'**
  String get voiceRoomReviewBody;

  /// No description provided for @voiceRoomReviewMembers.
  ///
  /// In en, this message translates to:
  /// **'People invited: {count}'**
  String voiceRoomReviewMembers(int count);

  /// No description provided for @voiceRoomCreateAction.
  ///
  /// In en, this message translates to:
  /// **'Create room'**
  String get voiceRoomCreateAction;

  /// No description provided for @voiceRoomCreatingState.
  ///
  /// In en, this message translates to:
  /// **'Signing the room and queueing it for the people you chose…'**
  String get voiceRoomCreatingState;

  /// No description provided for @voiceRoomCreateFailed.
  ///
  /// In en, this message translates to:
  /// **'The room could not be created. Nothing was sent.'**
  String get voiceRoomCreateFailed;

  /// No description provided for @voiceRoomInfoTitle.
  ///
  /// In en, this message translates to:
  /// **'Room info'**
  String get voiceRoomInfoTitle;

  /// No description provided for @voiceRoomRenameAction.
  ///
  /// In en, this message translates to:
  /// **'Rename'**
  String get voiceRoomRenameAction;

  /// No description provided for @voiceRoomRenameTitle.
  ///
  /// In en, this message translates to:
  /// **'Rename this room'**
  String get voiceRoomRenameTitle;

  /// No description provided for @voiceRoomRenameBody.
  ///
  /// In en, this message translates to:
  /// **'The new name is signed on this device and sent to every member, who see it when their device next receives messages.'**
  String get voiceRoomRenameBody;

  /// No description provided for @voiceRoomSaveAction.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get voiceRoomSaveAction;

  /// No description provided for @voiceRoomCancelAction.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get voiceRoomCancelAction;

  /// No description provided for @voiceRoomRenameFailed.
  ///
  /// In en, this message translates to:
  /// **'The room was not renamed. Nothing was sent.'**
  String get voiceRoomRenameFailed;

  /// No description provided for @voiceRoomStartCallAction.
  ///
  /// In en, this message translates to:
  /// **'Start a call'**
  String get voiceRoomStartCallAction;

  /// No description provided for @voiceRoomReturnToCallAction.
  ///
  /// In en, this message translates to:
  /// **'Return to the call'**
  String get voiceRoomReturnToCallAction;

  /// No description provided for @voiceRoomJoinOffline.
  ///
  /// In en, this message translates to:
  /// **'A call cannot start while the server is unreachable.'**
  String get voiceRoomJoinOffline;

  /// No description provided for @voiceRoomJoinWaits.
  ///
  /// In en, this message translates to:
  /// **'Joining waits for the room\'s state.'**
  String get voiceRoomJoinWaits;

  /// No description provided for @voiceRoomJoinPaused.
  ///
  /// In en, this message translates to:
  /// **'Joining is paused until the room is settled.'**
  String get voiceRoomJoinPaused;

  /// No description provided for @voiceRoomJoinOtherCall.
  ///
  /// In en, this message translates to:
  /// **'You are in a call in another room. Leave it before you start one here.'**
  String get voiceRoomJoinOtherCall;

  /// No description provided for @voiceRoomMembersCount.
  ///
  /// In en, this message translates to:
  /// **'{count} members'**
  String voiceRoomMembersCount(int count);

  /// No description provided for @voiceRoomYou.
  ///
  /// In en, this message translates to:
  /// **'You'**
  String get voiceRoomYou;

  /// No description provided for @voiceRoomInviteAction.
  ///
  /// In en, this message translates to:
  /// **'Invite people'**
  String get voiceRoomInviteAction;

  /// No description provided for @voiceRoomLeaveAction.
  ///
  /// In en, this message translates to:
  /// **'Leave room'**
  String get voiceRoomLeaveAction;

  /// No description provided for @voiceRoomLeaveTitle.
  ///
  /// In en, this message translates to:
  /// **'Leave this room?'**
  String get voiceRoomLeaveTitle;

  /// Honest wording is a release rule (docs/ui/SCREENS.md, Voice Room Info screen): a signed event the others apply, no deletion, and a fresh invitation to return.
  ///
  /// In en, this message translates to:
  /// **'Leaving is a signed change that the other members apply. It ends your membership and your access to this room\'s calls. It does not delete the room: the others keep it, and the server holds nothing to delete. Coming back needs a fresh invitation from one of them.'**
  String get voiceRoomLeaveBody;

  /// No description provided for @voiceRoomChangeFailed.
  ///
  /// In en, this message translates to:
  /// **'The change could not be committed. The room is unchanged.'**
  String get voiceRoomChangeFailed;

  /// No description provided for @voiceRoomWaitingNotice.
  ///
  /// In en, this message translates to:
  /// **'Changes to this room may have been lost while this device was away. A member has been asked for its current state, and joining, inviting, renaming and leaving resume when it arrives.'**
  String get voiceRoomWaitingNotice;

  /// No description provided for @voiceRoomConflictNotice.
  ///
  /// In en, this message translates to:
  /// **'Two members changed this room at the same moment. The room is paused and the app will not choose between them: joining, inviting, renaming and leaving wait until it is settled outside the app, if need be with a new room.'**
  String get voiceRoomConflictNotice;

  /// No description provided for @voiceRoomControlQuarantineNotice.
  ///
  /// In en, this message translates to:
  /// **'A change to this room could not be accepted, so the room is paused. Joining, inviting, renaming and leaving wait until it is settled outside the app.'**
  String get voiceRoomControlQuarantineNotice;

  /// No description provided for @voiceRoomRemovedByNotice.
  ///
  /// In en, this message translates to:
  /// **'{name} removed you from this room. What you saw stays on this device, but you have no access to its calls. Coming back needs a fresh invitation.'**
  String voiceRoomRemovedByNotice(String name);

  /// No description provided for @voiceRoomRemovedNotice.
  ///
  /// In en, this message translates to:
  /// **'A member removed you from this room. What you saw stays on this device, but you have no access to its calls. Coming back needs a fresh invitation.'**
  String get voiceRoomRemovedNotice;

  /// No description provided for @voiceRoomLeftNotice.
  ///
  /// In en, this message translates to:
  /// **'You left this room. Coming back needs a fresh invitation from a member.'**
  String get voiceRoomLeftNotice;

  /// No description provided for @voiceRoomNoVoiceNotice.
  ///
  /// In en, this message translates to:
  /// **'This server does not offer voice, so no call can start in this room.'**
  String get voiceRoomNoVoiceNotice;

  /// No description provided for @voiceRoomPrivacyNote.
  ///
  /// In en, this message translates to:
  /// **'The room\'s name and members exist only on its members\' devices. The server stores neither and could not read either.'**
  String get voiceRoomPrivacyNote;

  /// No description provided for @voiceRoomNotFoundTitle.
  ///
  /// In en, this message translates to:
  /// **'This room is not on this device'**
  String get voiceRoomNotFoundTitle;

  /// No description provided for @voiceRoomNotFoundBody.
  ///
  /// In en, this message translates to:
  /// **'This device holds no room with this link.'**
  String get voiceRoomNotFoundBody;

  /// No description provided for @voiceRoomVerified.
  ///
  /// In en, this message translates to:
  /// **'Verified'**
  String get voiceRoomVerified;

  /// No description provided for @voiceRoomNotVerified.
  ///
  /// In en, this message translates to:
  /// **'Not verified'**
  String get voiceRoomNotVerified;

  /// No description provided for @voiceRoomVerifyAction.
  ///
  /// In en, this message translates to:
  /// **'Verify safety number'**
  String get voiceRoomVerifyAction;

  /// No description provided for @voiceRoomNotVerifiedNote.
  ///
  /// In en, this message translates to:
  /// **'You have not checked this person\'s safety number, so nothing proves the key belongs to them.'**
  String get voiceRoomNotVerifiedNote;

  /// No description provided for @voiceRoomRemoveMemberAction.
  ///
  /// In en, this message translates to:
  /// **'Remove from room'**
  String get voiceRoomRemoveMemberAction;

  /// No description provided for @voiceRoomRemoveMemberTitle.
  ///
  /// In en, this message translates to:
  /// **'Remove {name}?'**
  String voiceRoomRemoveMemberTitle(String name);

  /// All peers are equal (ADR-077 D1): the cost is stated, not designed away.
  ///
  /// In en, this message translates to:
  /// **'Removing is a signed change every member applies. {name}\'s connections to this room\'s calls close, and coming back needs a fresh invitation. Any member can remove any other, and the only remedy for a removal is a new room.'**
  String voiceRoomRemoveMemberBody(String name);

  /// No description provided for @voiceRoomInviteTitle.
  ///
  /// In en, this message translates to:
  /// **'Invite to {roomName}'**
  String voiceRoomInviteTitle(String roomName);

  /// No description provided for @voiceRoomInviteNoneLeftTitle.
  ///
  /// In en, this message translates to:
  /// **'No one left to invite'**
  String get voiceRoomInviteNoneLeftTitle;

  /// No description provided for @voiceRoomInviteNoneLeftBody.
  ///
  /// In en, this message translates to:
  /// **'Everyone whose safety number you have checked is already in this room.'**
  String get voiceRoomInviteNoneLeftBody;

  /// No description provided for @voiceRoomInviteSubmit.
  ///
  /// In en, this message translates to:
  /// **'Invite the people chosen ({count})'**
  String voiceRoomInviteSubmit(int count);

  /// No description provided for @voiceRoomInvitingState.
  ///
  /// In en, this message translates to:
  /// **'Signing the invitation and queueing it…'**
  String get voiceRoomInvitingState;

  /// No description provided for @voiceRoomInviteFailed.
  ///
  /// In en, this message translates to:
  /// **'Nobody was added. The room is unchanged.'**
  String get voiceRoomInviteFailed;

  /// No description provided for @voiceRoomInviteTooLong.
  ///
  /// In en, this message translates to:
  /// **'This room\'s signed history is too long to hand to a new member in one message, so nobody was added.'**
  String get voiceRoomInviteTooLong;

  /// No description provided for @voiceRoomInviteNote.
  ///
  /// In en, this message translates to:
  /// **'Each person you invite is sent the room\'s whole signed history, so their device can check it for itself.'**
  String get voiceRoomInviteNote;

  /// No description provided for @voiceRoomInviteRoomFull.
  ///
  /// In en, this message translates to:
  /// **'This room has 50 members, the most it can hold.'**
  String get voiceRoomInviteRoomFull;

  /// Devices this device counts in the call, itself included: what it has been told, and no more.
  ///
  /// In en, this message translates to:
  /// **'{count} in the call'**
  String voiceCallCount(int count);

  /// Shown while the signalling connection is down: joins and leaves are not reaching this device.
  ///
  /// In en, this message translates to:
  /// **'{count} in the call · last known'**
  String voiceCallCountStale(int count);

  /// No description provided for @voiceCallMinimizeAction.
  ///
  /// In en, this message translates to:
  /// **'Keep the call and go back'**
  String get voiceCallMinimizeAction;

  /// No description provided for @voiceCallPreJoinTitle.
  ///
  /// In en, this message translates to:
  /// **'Join the call?'**
  String get voiceCallPreJoinTitle;

  /// No description provided for @voiceCallPreJoinBody.
  ///
  /// In en, this message translates to:
  /// **'Joining sends your microphone to each person in this call. Your phone asks for the microphone next, if it has not already.'**
  String get voiceCallPreJoinBody;

  /// No description provided for @voiceCallJoinAction.
  ///
  /// In en, this message translates to:
  /// **'Join'**
  String get voiceCallJoinAction;

  /// No description provided for @voiceCallNotNowAction.
  ///
  /// In en, this message translates to:
  /// **'Not now'**
  String get voiceCallNotNowAction;

  /// No description provided for @voiceCallAskingMicrophone.
  ///
  /// In en, this message translates to:
  /// **'Waiting for your answer about the microphone…'**
  String get voiceCallAskingMicrophone;

  /// No description provided for @voiceCallStartingService.
  ///
  /// In en, this message translates to:
  /// **'Getting the call ready…'**
  String get voiceCallStartingService;

  /// No description provided for @voiceCallConnectingTitle.
  ///
  /// In en, this message translates to:
  /// **'Connecting to the call'**
  String get voiceCallConnectingTitle;

  /// No description provided for @voiceCallConnectingBody.
  ///
  /// In en, this message translates to:
  /// **'Nothing from your microphone is sent until a connection is up.'**
  String get voiceCallConnectingBody;

  /// No description provided for @voiceCallMicDeniedTitle.
  ///
  /// In en, this message translates to:
  /// **'Microphone access is off'**
  String get voiceCallMicDeniedTitle;

  /// No description provided for @voiceCallMicDeniedBody.
  ///
  /// In en, this message translates to:
  /// **'This room is audio only, so there is nothing to join without a microphone. Nothing was sent.'**
  String get voiceCallMicDeniedBody;

  /// No description provided for @voiceCallMicDeniedPermanentlyBody.
  ///
  /// In en, this message translates to:
  /// **'This room is audio only, so there is nothing to join without a microphone. Android will not ask again here: you can allow the microphone for this app in the system settings.'**
  String get voiceCallMicDeniedPermanentlyBody;

  /// No description provided for @voiceCallOpenSettingsAction.
  ///
  /// In en, this message translates to:
  /// **'Open settings'**
  String get voiceCallOpenSettingsAction;

  /// No description provided for @voiceCallTryAgainAction.
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get voiceCallTryAgainAction;

  /// No description provided for @voiceCallBackToRoomsAction.
  ///
  /// In en, this message translates to:
  /// **'Back to rooms'**
  String get voiceCallBackToRoomsAction;

  /// No description provided for @voiceCallServiceRefusedTitle.
  ///
  /// In en, this message translates to:
  /// **'The call could not start'**
  String get voiceCallServiceRefusedTitle;

  /// No description provided for @voiceCallServiceNotInForegroundBody.
  ///
  /// In en, this message translates to:
  /// **'A call can start only while this app is on screen. Nothing was sent.'**
  String get voiceCallServiceNotInForegroundBody;

  /// No description provided for @voiceCallServiceRefusedBody.
  ///
  /// In en, this message translates to:
  /// **'Your phone did not let the call keep the microphone while you use other apps, so the call was not started and nothing was sent.'**
  String get voiceCallServiceRefusedBody;

  /// No description provided for @voiceCallFullTitle.
  ///
  /// In en, this message translates to:
  /// **'This call is full'**
  String get voiceCallFullTitle;

  /// The ceiling and its reason (§N rule 10, ADR-077 D2).
  ///
  /// In en, this message translates to:
  /// **'Ten people are already in it, and a call holds ten at most, because every phone sends its audio to every other phone. You can try again when someone leaves.'**
  String get voiceCallFullBody;

  /// No description provided for @voiceCallNoVoiceTitle.
  ///
  /// In en, this message translates to:
  /// **'Voice is not set up on this server'**
  String get voiceCallNoVoiceTitle;

  /// No description provided for @voiceCallNoVoiceBody.
  ///
  /// In en, this message translates to:
  /// **'Your server has no voice relay configured. Nothing else can carry the call, and nothing will be substituted.'**
  String get voiceCallNoVoiceBody;

  /// No description provided for @voiceCallThrottledTitle.
  ///
  /// In en, this message translates to:
  /// **'Too many attempts'**
  String get voiceCallThrottledTitle;

  /// No description provided for @voiceCallThrottledBody.
  ///
  /// In en, this message translates to:
  /// **'The server asked this device to wait before joining again.'**
  String get voiceCallThrottledBody;

  /// No description provided for @voiceCallTryAgainIn.
  ///
  /// In en, this message translates to:
  /// **'Try again in {seconds}s'**
  String voiceCallTryAgainIn(int seconds);

  /// No description provided for @voiceCallOfflineTitle.
  ///
  /// In en, this message translates to:
  /// **'No connection to the server'**
  String get voiceCallOfflineTitle;

  /// No description provided for @voiceCallOfflineBody.
  ///
  /// In en, this message translates to:
  /// **'A call cannot start while the server is unreachable. Nothing else will be tried in its place.'**
  String get voiceCallOfflineBody;

  /// No description provided for @voiceCallWaitingTitle.
  ///
  /// In en, this message translates to:
  /// **'Waiting for this room\'s state'**
  String get voiceCallWaitingTitle;

  /// No description provided for @voiceCallWaitingBody.
  ///
  /// In en, this message translates to:
  /// **'This device may be missing a change to the room, so a call waits until a member answers.'**
  String get voiceCallWaitingBody;

  /// No description provided for @voiceCallConflictTitle.
  ///
  /// In en, this message translates to:
  /// **'Joining is paused'**
  String get voiceCallConflictTitle;

  /// No description provided for @voiceCallConflictBody.
  ///
  /// In en, this message translates to:
  /// **'This room is paused until its members settle a change to it outside the app.'**
  String get voiceCallConflictBody;

  /// No description provided for @voiceCallRemovedTitle.
  ///
  /// In en, this message translates to:
  /// **'You were removed from this room'**
  String get voiceCallRemovedTitle;

  /// No description provided for @voiceCallLeftRoomTitle.
  ///
  /// In en, this message translates to:
  /// **'You left this room'**
  String get voiceCallLeftRoomTitle;

  /// No description provided for @voiceCallEndedChatDropped.
  ///
  /// In en, this message translates to:
  /// **'The call ended, and its chat was dropped.'**
  String get voiceCallEndedChatDropped;

  /// No description provided for @voiceCallLocalFailureTitle.
  ///
  /// In en, this message translates to:
  /// **'This phone could not open its microphone or a connection'**
  String get voiceCallLocalFailureTitle;

  /// No description provided for @voiceCallLocalFailureBody.
  ///
  /// In en, this message translates to:
  /// **'The call ended. Nothing more was sent.'**
  String get voiceCallLocalFailureBody;

  /// No description provided for @voiceCallAlreadyInCallTitle.
  ///
  /// In en, this message translates to:
  /// **'You are already in a call'**
  String get voiceCallAlreadyInCallTitle;

  /// No description provided for @voiceCallAlreadyInCallBody.
  ///
  /// In en, this message translates to:
  /// **'Leave it before you join another.'**
  String get voiceCallAlreadyInCallBody;

  /// Every path crosses the self-hosted relay, which forwards packets it cannot open (docs/ui/SCREENS.md, Live Voice Room Screen).
  ///
  /// In en, this message translates to:
  /// **'Your audio crosses this server\'s relay rather than going straight between phones, so its path is longer than a direct one. The relay passes it on and cannot hear it.'**
  String get voiceCallRelayNote;

  /// Deliberately calm: the audio is unaffected (docs/ui/SCREENS.md, Live Voice Room Screen).
  ///
  /// In en, this message translates to:
  /// **'Audio is fine. Room chat, joins and leaves are not updating until the connection to the server returns.'**
  String get voiceCallSocketDegraded;

  /// A stated outcome, never a retry loop (docs/ui/SCREENS.md, Live Voice Room Screen).
  ///
  /// In en, this message translates to:
  /// **'Notifications are off for this app, so the call\'s notice is not in your notifications. Android still lists the call among the active apps in quick settings.'**
  String get voiceCallNotificationHidden;

  /// No description provided for @voiceCallAloneTitle.
  ///
  /// In en, this message translates to:
  /// **'You are the only one here'**
  String get voiceCallAloneTitle;

  /// No description provided for @voiceCallAloneBody.
  ///
  /// In en, this message translates to:
  /// **'The call stays open. Invite someone, or wait for a member to join.'**
  String get voiceCallAloneBody;

  /// No description provided for @voiceCallWaitingForOthers.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the others to answer…'**
  String get voiceCallWaitingForOthers;

  /// No description provided for @voiceCallMuteAction.
  ///
  /// In en, this message translates to:
  /// **'Mute'**
  String get voiceCallMuteAction;

  /// No description provided for @voiceCallUnmuteAction.
  ///
  /// In en, this message translates to:
  /// **'Unmute'**
  String get voiceCallUnmuteAction;

  /// No description provided for @voiceCallInviteAction.
  ///
  /// In en, this message translates to:
  /// **'Invite'**
  String get voiceCallInviteAction;

  /// No description provided for @voiceCallLeaveAction.
  ///
  /// In en, this message translates to:
  /// **'Leave'**
  String get voiceCallLeaveAction;

  /// No description provided for @voiceCallMicOn.
  ///
  /// In en, this message translates to:
  /// **'Your microphone is on'**
  String get voiceCallMicOn;

  /// No description provided for @voiceCallMicMuted.
  ///
  /// In en, this message translates to:
  /// **'You are muted'**
  String get voiceCallMicMuted;

  /// No description provided for @voiceCallPeopleTab.
  ///
  /// In en, this message translates to:
  /// **'People'**
  String get voiceCallPeopleTab;

  /// No description provided for @voiceCallChatTab.
  ///
  /// In en, this message translates to:
  /// **'Room chat'**
  String get voiceCallChatTab;

  /// No description provided for @voiceCallReturnBanner.
  ///
  /// In en, this message translates to:
  /// **'Return to the call'**
  String get voiceCallReturnBanner;

  /// No description provided for @voiceTileAnotherDevice.
  ///
  /// In en, this message translates to:
  /// **'{name} (another device)'**
  String voiceTileAnotherDevice(String name);

  /// No description provided for @voiceTileMuted.
  ///
  /// In en, this message translates to:
  /// **'Muted'**
  String get voiceTileMuted;

  /// No description provided for @voiceTileMicOn.
  ///
  /// In en, this message translates to:
  /// **'Microphone on'**
  String get voiceTileMicOn;

  /// No description provided for @voiceTileConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting'**
  String get voiceTileConnecting;

  /// No description provided for @voiceTileConnected.
  ///
  /// In en, this message translates to:
  /// **'Connected'**
  String get voiceTileConnected;

  /// No description provided for @voiceTileReconnecting.
  ///
  /// In en, this message translates to:
  /// **'Reconnecting'**
  String get voiceTileReconnecting;

  /// No description provided for @voiceTileNotReachable.
  ///
  /// In en, this message translates to:
  /// **'Not reachable'**
  String get voiceTileNotReachable;

  /// No description provided for @voiceTileIdentityBlocked.
  ///
  /// In en, this message translates to:
  /// **'Safety number changed'**
  String get voiceTileIdentityBlocked;

  /// No description provided for @voiceTileIncompatible.
  ///
  /// In en, this message translates to:
  /// **'Needs a newer app'**
  String get voiceTileIncompatible;

  /// No description provided for @voiceTileRestartingIce.
  ///
  /// In en, this message translates to:
  /// **'Renewing its connection'**
  String get voiceTileRestartingIce;

  /// No description provided for @voiceTileConnectingBody.
  ///
  /// In en, this message translates to:
  /// **'An encrypted connection with {name} is being set up.'**
  String voiceTileConnectingBody(String name);

  /// No description provided for @voiceTileConnectedBody.
  ///
  /// In en, this message translates to:
  /// **'Audio between you and {name} is encrypted end to end by your two phones.'**
  String voiceTileConnectedBody(String name);

  /// No description provided for @voiceTileReconnectingBody.
  ///
  /// In en, this message translates to:
  /// **'The path to {name} dropped. Audio with them stops until it comes back.'**
  String voiceTileReconnectingBody(String name);

  /// No description provided for @voiceTileNotReachableBody.
  ///
  /// In en, this message translates to:
  /// **'{name}\'s device did not answer after several tries, so there is no audio between you. Your audio with the others carries on.'**
  String voiceTileNotReachableBody(String name);

  /// No description provided for @voiceTileIdentityBlockedBody.
  ///
  /// In en, this message translates to:
  /// **'{name}\'s safety number changed. Audio between you has stopped until you check the new number. Your audio with the others carries on.'**
  String voiceTileIdentityBlockedBody(String name);

  /// No description provided for @voiceTileIncompatibleBody.
  ///
  /// In en, this message translates to:
  /// **'{name}\'s app speaks a version of calls this one does not, so there is no audio between you. One of you needs to update.'**
  String voiceTileIncompatibleBody(String name);

  /// An ICE restart in progress, after the relay credential was refreshed.
  ///
  /// In en, this message translates to:
  /// **'The relay connection to {name} is being renewed. The audio keeps its old path meanwhile.'**
  String voiceTileRestartingIceBody(String name);

  /// Ephemeral text is best-effort; copy never says it disappears forever (docs/architecture/OVERVIEW.md, Ephemeral room text).
  ///
  /// In en, this message translates to:
  /// **'Temporary and best-effort. Cleared when the call ends; others may keep what they read.'**
  String get voiceChatNote;

  /// No description provided for @voiceChatEmpty.
  ///
  /// In en, this message translates to:
  /// **'Nothing said yet. Messages here are gone when the call ends.'**
  String get voiceChatEmpty;

  /// No description provided for @voiceChatStale.
  ///
  /// In en, this message translates to:
  /// **'This chat is not updating. Your messages are not being delivered, and new ones will not appear.'**
  String get voiceChatStale;

  /// No description provided for @voiceChatHint.
  ///
  /// In en, this message translates to:
  /// **'Message the call'**
  String get voiceChatHint;

  /// No description provided for @voiceChatSendAction.
  ///
  /// In en, this message translates to:
  /// **'Send'**
  String get voiceChatSendAction;

  /// The limit is the largest published signal bucket under a regular header, or the record's 2,000 scalar values and 8,000 bytes, whichever is smaller.
  ///
  /// In en, this message translates to:
  /// **'That message is too long to send. Shorten it by {count} characters.'**
  String voiceChatTooLong(int count);

  /// No description provided for @voiceChatUnsendable.
  ///
  /// In en, this message translates to:
  /// **'That message holds characters that cannot be sent.'**
  String get voiceChatUnsendable;

  /// No description provided for @voiceChatNotSent.
  ///
  /// In en, this message translates to:
  /// **'That message was not sent.'**
  String get voiceChatNotSent;

  /// No description provided for @voiceChatUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Chat unavailable'**
  String get voiceChatUnavailable;

  /// No description provided for @contactsNewVoiceRoomUnavailable.
  ///
  /// In en, this message translates to:
  /// **'This server does not offer voice.'**
  String get contactsNewVoiceRoomUnavailable;

  /// No description provided for @voiceRoomsErrorTitle.
  ///
  /// In en, this message translates to:
  /// **'Rooms are unavailable'**
  String get voiceRoomsErrorTitle;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'fa'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'fa':
      return AppLocalizationsFa();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
