# UI screens

> Android is the sole target. Wide layouts describe viewport sizes. The
> [frontend status matrix](../STATUS.md) records implementation and release gaps.
>
> **Backend authority note.** Backend `API.md` contracts take precedence wherever this
> UI specification implies an unavailable endpoint, stronger server guarantee, or
> different limit. Client-only behavior must remain compatible with the backend's blind,
> opaque transport model.

> **Purpose.** This is a **layout and screen-flow specification** for the Flutter client
> on Android. It describes screen layout, actions and states. The binding contacts,
> presence, receipts and voice contracts linked below also apply.
>
> **Scope boundary — read this.**
> - This document specifies **layout structure and screen content**: the arrangement of
>   top bar / body / bottom bar, what components exist, their order, and the navigation
>   between screens.
> - It does **NOT** duplicate visual styling. Colors, typography, spacing, theming,
>   component treatment, and motion are defined by
>   [`DESIGN-SYSTEM.md`](DESIGN-SYSTEM.md).
> - It does **NOT** duplicate cryptographic protocol detail (key exchange, ratchets,
>   key-backup internals). Those rules live in
>   [`CRYPTO.md`](../contracts/CRYPTO.md) and
>   [`MESSAGES.md`](../contracts/MESSAGES.md). Where
>   the UI must respect a privacy or honesty rule, it is stated inline and flagged
>   **[PRIVACY]** — you can build the screen correctly from that flag alone.
>
> **The product in one paragraph.** A private, self-hosted, real-time chat app for a small
> circle of friends. It has exactly **three peer features**: **DMs** (1-on-1 chat),
> **Group chats** (named, invite-only, up to ~50 people, roles), and **Voice rooms**
> (standalone audio rooms with ephemeral text). Flat model — no Discord-style
> server/channel hierarchy. Everything is end-to-end encrypted: the server is a blind
> relay that stores only unreadable ciphertext and can never read messages, names, files,
> or audio. It may run on a self-hosted server inside a country during an internet
> shutdown, so the client uses **no foreign services** — no Google/Apple push, no CDNs, no
> external fonts/JS, no third-party analytics. Telegram is an interaction reference; the
> product's visual identity is defined in [`DESIGN-SYSTEM.md`](DESIGN-SYSTEM.md).

---

## Core rules that shape the whole UI (read once, applies everywhere)

These recur across screens. They are stated here so the individual screens can stay short.

- **The server can never read content.** Messages, files, images, voice audio, and even
  group/room **names, photos, and descriptions** are encrypted on the device before they
  leave it. The UI decrypts them locally for display. Never build a screen that assumes
  the server can provide readable content, search results, or a plaintext name.
- **Presence, typing, and read/delivery receipts are private, encrypted signals.** They
  travel inside the encrypted channel. Accepted tradeoff: they may **lag slightly** vs. a
  normal chat app. Design for a small delay; don't treat them as instant.
- **Chat and contact-list search are local.** The Chats search page matches names,
  usernames and one preview line per chat. In-conversation search reads that
  conversation's local history ([Search](#search-client-side-only)). Explicit exact-username discovery uses
  the server lookup described in [Contacts / New Chat](#contacts--new-chat).
- **Foreground delivery uses the app's own server; Android background delivery is
  best-effort — never Google/Apple push.** By default that is deferred polling; a user may
  additionally opt into keeping the app connected while closed ([Settings](#settings-settings-tab--home)). Production
  offers this as best effort with no delivery-time promise.
  Uncollected envelopes expire after the window published in `GET /api/v1/config`.
  An affected group shows that it awaits state. Direct-chat gap UI remains outstanding.
- **Honesty over false comfort.** Several actions are **best-effort, not guarantees**, and
  the UI must say so plainly (detailed at each spot): *Delete for everyone*, voice-room
  *ephemeral* text, and history recovery. Never word a dialog to imply a stronger promise
  than the system can keep.
- **Two maturity labels, and they only read down.** A surface may be badged
  **Experimental** (it really transmits, nothing about it is reviewed or standardised,
  and its state is disposable) or **Not built yet** (routed and visible, nothing behind
  it). There is no badge meaning supported, stable, verified or audited, and none may be
  added: an unbadged surface is covered by the application-level label and by nothing
  stronger. Both words come from `SurfaceMaturity`; a screen that invents its own
  maturity wording is a defect ([ADR-045](../architecture/decisions/045-maturity-disclosure.md)).
- **A feature that does not work does not offer itself.** Where an action cannot
  succeed - no adapter is composed, no picker exists - the screen says so and disables
  the action. It never presents a control that fails into a generic error.
- **Two separate secrets, never conflated.** A **login password** authenticates to the
  server; a **recovery secret** protects cross-signing private identity material. Neither
  recovers message history from the server because the server stores none.
- **Logs and diagnostics never expose secrets or content.** Logs and diagnostics MUST
  exclude plaintext, identifiers, tokens, keys, ciphertext bodies, URLs carrying
  capabilities, and attachment metadata. Revoked devices lose tokens, queued content,
  local session access, and future group access.
- **Verification precedes messaging.** The implemented Safety Number flow verifies
  a contact's master key out of band on one side. The
  [contacts and trust contract](../../../docs/client/CLIENT_CONTACTS_AND_TRUST.md)
  requires `MUTUAL` before direct content. The contact code is an additional verification
  path specified for §4. Unsigned devices,
  master-key changes, and device-log forks are blocking security states.

---

## Global layout and navigation

### Adaptive shell
One adaptive shell changes structure by viewport width; see [Adaptive layout](ADAPTIVE-LAYOUT.md#adaptive-shell) for width classes, insets, and resizing guarantees.

- **Mobile (narrow):** a **bottom tab bar** with three tabs: **Chats**, **Voice Rooms**,
  **Settings**. Tapping a list item pushes a detail screen over the whole screen, the tab
  bar included; back gesture/button pops it.
- **Expanded Android viewport (wide):** a **two-pane layout**. A **left rail** holds the same three
  destinations plus the list for the selected one; the **right pane** shows the open
  conversation/room/detail. Selecting a list item swaps the right pane in place.
- **Tablet / medium:** two panes when wide enough, otherwise mobile behavior.

The destination set is identical across form factors; only the container differs.

**The tab bar and the rail belong to the three tab roots** — the Chats list ([Chats List](#chats-list-home--chats-tab)), the Voice
Rooms list ([Voice Rooms list](#voice-rooms-list-voice-rooms-tab)) and Settings ([Settings](#settings-settings-tab--home)) — and to no other screen. Every screen above a tab
root is a **full-screen page**, at every width: a conversation, Saved Messages, a contact,
a voice room and its call, each Settings screen, and each screen behind those. It covers
the tab bar, or the rail at medium and wide width, and back returns to the screen below it
or to the tab root, which keeps its place in its list. As built (2026-10-08), the two panes
above are not built: a tab root shows the rail beside it at medium and wide width, and a
screen it opens covers the rail too. A full-screen page keeps its controls clear of the
status bar, the gesture bar and the navigation buttons, and its colour still reaches every
edge of the screen.

### Persistent elements
- **Active voice-room banner.** Whenever the user is in a call, a thin persistent banner
  shows the room name, a live mic-state icon, and a "return to room" tap target. It stays
  on every screen until the user leaves the call; tapping it opens the Live Voice Room
  ([Live Voice Room Screen](#live-voice-room-screen)). Membership of a room does not raise it — only a call in progress does. It has
  three places:
  - on a tab root at narrow width ([Adaptive shell](#adaptive-shell)), above the bottom tab bar;
  - on a tab root at medium and wide width, at the top of the rail;
  - on every full-screen page ([Adaptive shell](#adaptive-shell)), at the top of the page: below the status bar, whose
    inset it takes, and above the page's own top bar.

  The call's own screen ([Live Voice Room Screen](#live-voice-room-screen)) shows no banner, because there it would only point at
  itself; the call screen of another room shows it. The bootstrap and sign-in screens —
  Connection ([Splash / Connection Screen](#splash--connection-screen)), Login ([Login Screen](#login-screen)), Register and Pending activation ([Register Screen](#register-screen--pending-activation-state)), Encryption setup
  ([Encryption Setup](#encryption-setup-first-run-on-a-device)) and the session-restoring screen — show none. As built (2026-10-02), its
  microphone icon reads muted or on, in words for a screen reader as well. As built
  (2026-10-08, phase 8 prompt 2), a full-screen page keeps its state when a call starts
  or ends while it is open, a draft in the composer included.
- **No connection strip.** The shell draws none. The connection and sync status is the
  Chats title's ([Chats List](#chats-list-home--chats-tab)): it shows what the delivery engine is doing once the engine has been
  unsettled for a second, and it clears when the engine settles. As built (2026-10-09,
  phase 10 prompt 2), the strip of earlier builds is deleted ([ADR-087](../architecture/decisions/087-chat-status.md)): it
  showed on the Chats tab root only, after a start without the server, and nothing
  cleared it when the connection came back.

### Global "new" affordance
- **Mobile:** a floating compose button (FAB) on the Chats and Voice Rooms lists; its
  action depends on the active tab ([Compose behavior recap](#compose-behavior-recap)).
- **Desktop:** a compose "+" at the top of the left rail's list header.

---

## Splash / Connection Screen

**Purpose.** First screen on launch. Decides whether the app has a stored identity, whether
it can reach the server, and where to route. Also loads the pre-installed server-trust
setup the app was provisioned with.

**Layout.**
- Centered app name/logo placeholder (you supply the mark).
- A status line reflecting boot state.
- No top bar, no bottom bar — a standalone gate.

**Boot logic & routing.**
- Stored identity + reachable server → **Chats** ([Chats List](#chats-list-home--chats-tab)), already signed in.
- Stored identity + expired credential → **Login** ([Login Screen](#login-screen)), username pre-filled.
- No stored identity → **Login** ([Login Screen](#login-screen)) with a Register path.
- Server unreachable with no usable local identity → stay here in the unreachable state.
- Server unreachable with a usable Android identity → open cached Chats in offline mode;
  queued sends wait for reconnection.

**States.**
- *Loading* — "Starting…" while local keys/trust load.
- *Reachable* — brief; auto-advances.
- *Unreachable* — "Can't reach the server" + **Retry**. **[PRIVACY]** No detail beyond
  reachable/unreachable; the app never pings any foreign service to test connectivity.
- *Not provisioned* — if the app was never set up with its server-trust config, show a
  blocking message that it must be installed from a trusted source, with no bypass.

---

## Login Screen

**Purpose.** Sign an existing user in with username + password.

**Layout (top → bottom).**
1. Back/close only if reached from deeper; otherwise none.
2. App name/logo placeholder.
3. **Username** field.
4. **Password** field with show/hide toggle.
5. **Log In** primary button.
6. **Create account** link → Register ([Register Screen](#register-screen--pending-activation-state)).
7. Footer link **"Security & how this app protects you"** → Security Notice ([Security Notice](#security-notice-honest-safety-boundary)), viewable
   before login.

**Actions.**
- **Log In** → on success, if this device has no encryption identity yet, go to Encryption
  Setup ([Encryption Setup](#encryption-setup-first-run-on-a-device)); otherwise go to Chats ([Chats List](#chats-list-home--chats-tab)).
- **Create account** → Register ([Register Screen](#register-screen--pending-activation-state)).

**States.**
- *Idle* — Log In disabled until both fields filled.
- *Submitting* — busy button, fields locked.
- *Invalid credentials* — generic inline error ("Username or password is incorrect").
  **[PRIVACY]** No hint which field was wrong or whether the username exists.
- *Account inactive* — distinct message: the account exists but the owner hasn't activated
  it yet (see Pending-Activation under Register Screen).
- *Server unreachable* — banner; Log In disabled.

**[PRIVACY]** The password only signs the user in; it never protects or recovers message
content. Nothing here should imply otherwise.

---

## Register Screen (+ Pending-Activation state)

**Purpose.** Create a new account with minimal personal info — **username + password
only**.

**Layout (top → bottom).**
1. Back → Login.
2. Title "Create account".
3. **Username** field (inline format validation). Availability is checked only when the
   registration request is submitted because the backend exposes no availability probe.
4. **Password** field with show/hide + strength hint.
5. **Confirm password** field.
6. **Create account** primary button.
7. Footer link to Security Notice ([Security Notice](#security-notice-honest-safety-boundary)).

**Actions.**
- **Create account** → account is created **inactive** (the owner must manually approve
  new accounts before they can be used). Route to **Pending-Activation** (below).

**Pending-Activation screen.**
- **Purpose.** Tell the user the account exists but is waiting for the owner to activate
  it.
- **Layout.** Centered text ("Your account is waiting for the owner to activate it"), a
  **Check again** button, a **Back to login** link. Check Again returns to Login with the
  username prefilled and asks for the password again; the pending screen does not retain
  the password or call a nonexistent activation-status endpoint.
- **States.** *Still pending* (unchanged on re-check) / *Now active* (route to Login Login Screen or
  into Encryption Setup Encryption Setup).

**States (Register form).**
- *Idle / validating / submitting*.
- *Username taken* — inline error.
- *Passwords don't match* — inline error under Confirm.
- *Server unreachable* — banner; submit disabled.

---

## Encryption Setup (First Run on a Device)

**Purpose.** The first installation creates account cross-signing keys plus independent
X25519 and ML-KEM-768 device material. No MLS device material is created: a group is a
set of pairwise sessions. A new account creates a
recovery-protected identity backup; an existing account restores that identity material.
Message history is a later transfer from an existing online device, not part of the
backup.

**Enrollment order.** Register the new device without `cross_sig`/`bundle_version`, then
use the returned device ID and full-scope tokens to finish cross-signing through the
prekey endpoint. For an existing account, retrieve and unwrap the identity backup only
after that response. While this second phase is pending, show "Finishing secure device
setup", support safe retry/resume, and withhold messaging; never offer an unsigned or
placeholder-key bypass.

### Step — Generating identity
- **Layout.** Centered status ("Setting up encryption on this device") + progress
  indicator.
- **Behavior.** Device-private keys remain on this device. Cross-signing private keys may
  leave only inside the recovery-encrypted backup. Auto-advances when secure enrollment
  is possible; no user action.

### Step — Recovery

**New-account branch — Your recovery secret.** Show the newly generated recovery secret
**once** and make the user save it.
- **Layout (top → bottom).**
  1. Title "Your recovery secret".
  2. Explanation: this restores the account's cross-signing identity if devices are
     lost. It does **not** restore messages; losing every device that holds history makes
     that history permanently unavailable because the server has no copy.
  3. The recovery secret in a clearly presented block.
  4. **Copy** button and, where the platform allows, **Download / Save**.
  5. **Continue** — disabled until the user copies/downloads or ticks an "I've saved it"
     checkbox.
- **[PRIVACY]** This recovery secret is **separate from the login password**, and the
  server never sees it. State that plainly on-screen.

**Existing-account branch — Restore identity.** Ask for the recovery secret, download
the opaque key backup, and decrypt cross-signing identity locally. Show wrong-secret,
restoring, and Retry states. History remains a separate online-device transfer.

### Step — Confirm or restore
- **New-account purpose.** Stop users skipping the save.
- **Layout.** Either re-enter part of the secret, or an explicit "Yes, I've stored my
  recovery secret somewhere safe" checkbox + **Confirm**, plus a **Back** link to view it
  again during this onboarding flow only.
- **Existing-account purpose.** Show authenticated identity-restore progress and
  completion; never display or persist the entered recovery secret after the backup is
  unwrapped.

### Step — Security notice handoff
- On completing setup, route into the **Security Notice** ([Security Notice](#security-notice-honest-safety-boundary)) as a mandatory full-screen
  step before entering the app.

**States across the flow.** Standard loading/error. If uploading the user's public setup
fails (server unreachable), the flow **blocks with a retry** and never proceeds as if setup
succeeded.

---

## Security Notice (Honest Safety Boundary)

**Purpose.** Tell the user plainly what the app does and does not protect. **This screen is
required and must be shown** — it is not optional marketing, and its "does NOT protect"
section must not be softened or omitted.

**When shown.**
- As a **mandatory full-screen step** at the end of first-run onboarding ([Step — Security notice handoff](#step--security-notice-handoff)), with an
  explicit acknowledge action to proceed.
- **Re-viewable anytime** from Settings ([Settings](#settings-settings-tab--home)) and from the pre-login footer links (Login, Register).

**Layout (top → bottom).**
1. Title, e.g. "What this app protects — and what it doesn't".
2. **What it DOES protect** — what the user writes is encrypted on the device before it
   leaves it, and is unreadable to the server, to anyone watching the network, and to
   anyone who seizes the server. **It must name no feature.** This section is permanent
   and outlives any feature list, so an enumeration goes stale by default: until
   [ADR-052](../architecture/decisions/052-accurate-capability-claims.md) it promised "messages, files, and voice audio" in an artifact
   that could send no file and carry no audio, and a test now forbids feature words here.
3. **What it does NOT protect** — stated plainly, and **in the reader's vocabulary rather
   than the project's**:
   - **when** the user connects, **from where**, **how much** they send, and **who they
     talk to** — whoever runs the server sees all of it, even though not *what* was said;
   - that a new contact is really who they say they are, until the two of them compare the
     **safety number** — by the name the app's own screen uses for it ([Live Voice Room Screen](#live-voice-room-screen)), not "SAS",
     "fingerprint" or "out of band";
   - messages **already open on a phone somebody else has taken or broken into**.
   Wording must not imply the app makes communication "safe from the government"; it makes
   **content** unreadable — the rest is the user's informed risk. A limitation the reader
   cannot decode is a limitation that has not been disclosed (ADR-052).
4. **What this build is** — the deployment disclosure required by
   [ADR-045](../architecture/decisions/045-maturity-disclosure.md), whose exact points and order are
   `DeploymentDisclosure.distributed`. Present **only** in a build that is handed to
   someone: since [ADR-076](../architecture/decisions/076-production-signing.md) that is the production flavor, and development
   carries none. At revision 9 that is eight short facts, ordered by consequence — no
   independent review; how and when messages arrive while the app is closed, and that none
   of it is guaranteed; that messages left waiting on the server are deleted unread and
   never arrive; history stored only on this device; recovery restores identity and never
   messages; group messages use the same encryption as direct messages, their signed
   membership changes are unreviewed, each is one encrypted copy for each device of each
   member, and a group whose state this phone loses waits for another member to send it
   ([Group Chat Screen](#group-chat-screen)); parts of the interface are not built; who the build is and is not for. Revision 9
   removed the opt-in delivery tier, which ADR-053's gate then withheld from production,
   and every claim of the closed-beta MLS track that revisions 6 and 7 had carried.
   Revision 10 (ADR-094) offers the tier again, with its battery cost, its permanent notice
   and the statement that it is untested, and narrows the unbuilt parts to what the code
   still lacks: group chats cannot send files, and the profile is not published. Revision 11
   ([ADR-098](../architecture/decisions/098-presence-and-typing.md)) adds the ninth fact:
   verified contacts can see online, typing, open-chat, and last-seen status (read by
   no server, switchable off for one phone in Settings). Revision 12
   ([ADR-107](../architecture/decisions/107-profile-publishing.md)) updates the unbuilt-surfaces
   point now that encrypted display name and avatar style publishing is live (`ProfilePublishing.available`):
   profile photos and file sharing in group chats remain unavailable.
   **[PRIVACY]** No cryptographic identifiers, draft names, or registry state here — they
   are true and unreadable, and they would bury the facts that matter. Sections 2 and 3
   are permanent and stay true in a public release; this section describes a build handed
   to named people, which is not one ([ADR-076](../architecture/decisions/076-production-signing.md) D1), and a public release
   decides it again.
5. In onboarding: an **"I understand"** button (required to proceed). From Settings: a
   plain **Close/Back**. In the re-presentation (below): the same **"I understand"**.

**One notice, three entry points.** The onboarding step, the Settings entry ([Settings](#settings-settings-tab--home)) and
the pre-login links (Login, Register) render the same sections in the same order. A shorter or
differently-titled variant at any entry point is a defect: a user re-reading what they
acknowledged must find the statement they acknowledged.

**Not repeated.** Acknowledgement happens once per device, in onboarding. The notice is
never re-shown on a schedule or after an ordinary update; ADR-045 records the measured
evidence that repetition destroys a warning and degrades the app's other blocking
security states. Re-acknowledgement is triggered only by the disclosure content
changing.

**Shown again, once, when the content does change.** The revision the user accepted is
recorded on the device, so a build whose disclosure revision is higher re-presents the
statement on the first launch after the update ([ADR-052](../architecture/decisions/052-accurate-capability-claims.md)). It is a
**full screen**, not a banner and not a notification: the app posts message alerts ([Settings](#settings-settings-tab--home))
and can post a permanent service notice, and habituation to routine notifications
transfers to warnings that resemble them. It renders **the same sections in the same
order** as every other entry point, adds a heading saying the statement has changed, and
marks the points that moved with a **labelled badge** — never colour alone, because the
mark is the reason the screen exists and a screen reader must reach it. A reader with no
recorded revision is shown the whole statement with **nothing** marked: marking every
point marks none of them, and no record means the app does not know what they saw. It is
never shown before enrollment completes, and never shown at all if the record cannot be
read — an honesty mechanism must not lock somebody out of their messages.

---

## Chats List (Home / Chats tab)

**Purpose.** Telegram-style unified list of all DMs and group chats, plus any active voice
rooms pinned at top. The primary hub.

**Layout.**
- **Top bar:** left — title "Chats" (or an avatar/menu affordance opening Settings on
  mobile); center/right — the **search** icon and, on desktop, the compose "+".
- **Title status.** As built (2026-10-09, phase 10 prompt 2, [ADR-087](../architecture/decisions/087-chat-status.md)), the
  title carries the connection and sync status. It is "Chats" while the delivery engine is
  **settled**: online, or no state read yet. Once the engine has been in any other state
  for **one second** without a break, the title is that state in place of the name:
  **Connecting…** and **Syncing…**, each with a small spinner before the words, and
  **Waiting to reconnect…** with no indicator. With animations off the spinner is the still
  `AppIcons.connecting` icon. The words are the same in English and Persian as the line
  they replace.
  - **Four states.** The nine phases of the engine collapse to settled, connecting,
    syncing and waiting, as [ADR-060](../architecture/decisions/060-delivery-latency.md) D11 decided: every terminal phase
    — revoked, circuit open, origin rejected — reads as waiting, because the
    session-level surfaces own those. The status is content-free: no counts, identifiers
    or timings. The title reads the live phase only; how the session was opened does not
    change when the connection returns, so it is not read.
  - **The second.** It runs from the moment the engine stops being settled, and a change
    between two other states does not start it again. Once the title has left its name,
    such a change shows at once, and the name is back the moment the engine settles. It
    keeps a cycle that ends within the second off the title and leaves a stalled engine on
    it. The title is the only place that says it: the list holds no notice.
  - **Layout and screen readers.** One line, ending in an ellipsis when the status is
    longer than the title has room for, at 200 % text as well. The title stays a header
    in every state. Only the status is a live region, so a screen reader announces each
    change of it once and does not announce "Chats" again when the engine settles.
- **Search:** tapping the search icon opens the search page ([Search](#search-client-side-only)), a full-screen page
  ([Adaptive shell](#adaptive-shell)). The icon is the only search entry: the body holds no search field.
- **Body:** the scrollable list, and nothing above it. Order: pinned items first (including
  active voice rooms and pinned conversations), then the rest by most recent activity.
- **A row for a sender whose messages are held or who sent an unauthenticated verification claim** ([ADR-093](../architecture/decisions/093-held-first-message.md) D18, [ADR-102](../architecture/decisions/102-unknown-user-names.md), [ADR-106](../architecture/decisions/106-mutual-verification-and-admission.md)).
  One merged row per unblocked peer for whom this phone holds held envelopes **or** a live
  unauthenticated claim (`from_snapshot = false`, never for blocked or already-`verified` peers):
  - With a live claim and conversation state `KEY_CHANGED`: `"@username's safety number changed. @username says they verified you again."`
  - With a live claim: `"@username says they verified you. Verify them to start messaging."`
  - Without a live claim (held envelopes only): `"@username sent you N messages. Verify to read them."` (`"1 message. Verify to read it."` for one).
  Names use `@username` from contacts/co-member names or `"Unknown user"` (`"کاربر ناشناس"`) without `@`, with an avatar seeded from the user id. The row shows no preview, time, badge, menu, or one-tap "verify back" action. It sorts among conversations by its latest activity time below pinned rows, and a single tap opens `/contacts/:userId/safety`. The search page ([Search](#search-client-side-only)) lists no such row.
- **Bottom (mobile):** the tab bar (Chats / Voice Rooms / Settings) + FAB. Both belong to
  this list: a screen it opens covers them ([Adaptive shell](#adaptive-shell)).
- **Active voice-room banner** ([Persistent elements](#persistent-elements)) sits above the tab bar when applicable.

**Each conversation item shows:**
- Avatar (contact photo for DMs; group photo for groups — decrypted locally; id-seeded avatar for an unknown DM peer).
- Title (contact/group name — decrypted locally; "Unknown user" when a DM peer is absent from contacts, waiting for the contacts store's first answer).
- Last-message preview (decrypted locally). Non-`MUTUAL` direct conversations substitute their preview ([`CLIENT_CONTACTS_AND_TRUST.md`](../../../docs/client/CLIENT_CONTACTS_AND_TRUST.md) §5.11): `"Not verified yet"` (`unverified` / `peerSaysVerified`), `"Waiting for @x to verify you"` (`awaitingPeer`), `"Safety number changed"` (`keyChanged`), `"Blocked"` (`blocked`), or the existing security warning label (`deviceProblem`).
- Timestamp of last activity.
- Unread count badge.
- Mute icon if muted. A mute that expires while the list is on screen clears the icon at the
  moment it expires ([ADR-064](../architecture/decisions/064-incremental-rebuild.md)) — the row is not left claiming a mute that has
  ended until something else happens to redraw it.
- Pin marker if pinned.
- Optional delivery/read state on the last outgoing message.

**Item interactions.**
- **Tap** → DM ([DM Chat Screen](#dm-chat-screen)), Group ([Group Chat Screen](#group-chat-screen)) or Saved Messages ([Saved Messages](#saved-messages)) chat screen, a full-screen page
  ([Adaptive shell](#adaptive-shell)). Back returns to the list at the same place.
- **Long-press (mobile) / right-click (desktop)** → context menu: **Pin/Unpin**,
  **Mute/Unmute** (opens mute options Global Dialogs, Sheets & Menus), **Mark as read/unread**, **Delete chat**
  (→ confirm). For a DM, explain that the chat and history will disappear from this
  phone, unsent work will be cancelled and already submitted messages may still
  arrive. Show a failure if the local operation fails.

**FAB / compose ([Global "new" affordance](#global-new-affordance))** → **Contacts / New** ([Contacts / New Chat](#contacts--new-chat)).

**States.**
- *Loading* — skeleton list while the local store loads and the connection comes up.
- *Empty* — friendly empty state with "Start a chat" → Contacts ([Contacts / New Chat](#contacts--new-chat)).
- *Offline* — the title shows it ("Connecting…" or "Waiting to reconnect…", after one
  second; see Title status above) and the list carries no notice of its own. Cached
  conversations still show and are fully readable (content is stored and decrypted
  locally). New sends queue (DM Chat states).

### Search (client-side only)
**Purpose.** Find the user's own conversations, contacts and messages. **[PRIVACY] The
server never indexes or assists — nothing searchable ever leaves the device, and neither
does the query.**

Search is built, and it is **two separate surfaces with two different scopes**. Each must
state its own scope; borrowing the other's is a false promise ([ADR-052](../architecture/decisions/052-accurate-capability-claims.md)).

- **The search page (`/chats/search`).** As built (2026-10-09, phase 10 prompt 1), the
  search icon in the Chats top bar ([Chats List](#chats-list-home--chats-tab)) opens it as a full-screen page ([Adaptive shell](#adaptive-shell)). It replaces
  the box that sat above the Chats list.
  - **Top bar:** back, and the query field as the title. The field takes the focus as the
    page opens, so the keyboard comes up; a clear control shows while the query is not
    empty. A screen reader names the field "Search chats and contacts".
  - **Scope:** **chat names, the latest message of each chat, and contact names and
    usernames**, without regard to case. A contact's display name counts only once the
    contact is verified, the rule Contacts/New uses ([Contacts / New Chat](#contacts--new-chat)). The hint and the scope statement
    say so, say that older messages are searched inside a conversation, and say that the
    search stays on the phone.
  - **Results:** a **Chats** section, then a **Contacts** section, each under a header. A
    section with no match does not show. A contact whose direct chat is listed under Chats
    is not listed again. A chat row looks like a row of the Chats list and opens the
    conversation as the list does; a contact row shows the avatar, the name and the
    username, and opens the direct chat (`/chats/direct/<userId>`). Back from either
    returns to the page with its query and its results. There is no long-press menu.
  - **No Messages section.** A chat's summary carries its latest message only. The bodies
    before it sit in the `messages` table and are read one conversation at a time, so a
    search across every conversation's history would be a new storage query with its own
    cost, cap and scope words: it needs its own design, and is not built here. Older
    messages are found by the in-conversation search below.
  - **States:** an empty query shows the scope statement; a query with no match shows the
    no-results state and the scope statement.
  - **[PRIVACY]** It reads only the conversation summaries and the contact list already on
    the phone. It makes no network call and does not refresh the directory. It stores no
    query and keeps no search history, and it asks the keyboard not to learn the query.
- **In-conversation search (DM Chat Screen, Group Chat Screen, Saved Messages).** One surface, opened from the overflow of
  every conversation kind — direct, saved and group. It reads **that conversation's loaded
  local history** — the message stream carries a window since [ADR-062](../architecture/decisions/062-timeline-window.md), and
  what is loaded grows as the reader pages backwards — and a matching result scrolls the
  timeline to the message, loading it first if it sits outside the window. Its notice says
  the search covers only messages stored on this phone, and that the server never sees them
  or the query. It shows at most 30 matches at a time and **says so** when it is showing
  that many, because a silently capped result set misdescribes the scope the notice just
  promised ([ADR-057](../architecture/decisions/057-measured-settings.md)).
- **States.** Empty query, no results, the match count, the truncation notice, and the
  scope note belonging to that surface.

Contacts are also filtered where they are listed ([Contacts / New Chat](#contacts--new-chat)), with the same contact rule as the
search page, so the two cannot disagree. That is the third and last search surface.

**[PRIVACY]** There is no separate search index. The encrypted database is the index:
the decrypted message projection lives inside it, under the Keystore-wrapped key, and a
search is a filter over rows that are already there. A second structure would hold a
second copy of every message body ([ADR-057](../architecture/decisions/057-measured-settings.md)).

---

## Contacts / New Chat

**Purpose.** Start a DM, create a group, or create a voice room. Reached via compose
([Global "new" affordance](#global-new-affordance)) or the empty-state CTA.

**Layout.**
- **Top bar:** back/close; title "New".
- **Action rows at top:** **New Group** → Create Group ([Create Group flow](#create-group-flow)); **New Voice Room** →
  Create Voice Room ([Create Voice Room flow](#create-voice-room-flow)).
- **Contacts list:** the user's local contacts. Each row shows the authenticated
  profile avatar/display name when available, or the reliable local username (localized
  "Unknown user" if absent) and deterministic local avatar, plus its §5.11 trust status badge
  (*"Verified each other"*, *"You verified"*, *"Says they verified you"*, *"Not verified"*,
  *"Safety number changed"*, or *"Blocked"*); unverified cached profile content never replaces
  the fallback.

**Interactions.**
- **Tap a contact** → open/create a DM ([DM Chat Screen](#dm-chat-screen)).
- **Search field** filters by username, and by display name once a contact is verified —
  the contact rule of the search page ([Search](#search-client-side-only)).

**States.** *Loading*, *empty* (no local contacts).

The exact-username lookup section makes one explicit `POST /api/v1/users/lookup`
on submit (never on screen open or typing), validates `^[a-z0-9_]{3,32}$`
locally first, shows one uniform no-match message for missing, inactive, and
hidden accounts, rounds `429 Retry-After` waits up, surfaces transient errors
with retry, and notes that a matched account still requires out-of-band safety
number verification. **Add to contacts** saves the returned account. The result shows
saved and blocked status. Saved blocked contacts carry a **Blocked** badge.
[ADR-108](../architecture/decisions/108-explicit-mutual-contact-addition.md)
makes **Open chat** navigation only and keeps saving behind **Add to contacts**.
Both §4 contact-code paths remain pending. See
[discovery and contact status](../STATUS.md#platform-identity-and-content).

### Compose behavior recap
- On **Chats**, compose opens **Contacts / New** ([Contacts / New Chat](#contacts--new-chat)) → DM, or branch into New Group /
  New Voice Room.
- On **Voice Rooms**, compose opens **Create Voice Room** ([Create Voice Room flow](#create-voice-room-flow)) directly.

---

## DM Chat Screen

**Purpose.** 1-on-1 encrypted conversation, text and attachments, with the full chat
experience.

**Layout (top → bottom).**
1. **Top bar:**
   - Left: back. The screen is a full-screen page at every width ([Adaptive shell](#adaptive-shell)): neither the tab
     bar nor the rail shows on it.
   - Center: contact avatar + name + one status line (**[PRIVACY]** encrypted, volatile
     signal; a lower bound, may lag).
     - The line, by precedence (ADR-098 D11, amended by [ADR-106](../architecture/decisions/106-mutual-verification-and-admission.md)): "typing…" while the peer types; else "online"
       while a device of theirs has sent this phone a presence frame in the last 40 s; else
       "last seen today at 2:05 PM", "last seen yesterday at 11:30 PM" or "last seen Mon, Oct 12"
       by this phone's local days; else nothing, never "offline". It is one line, cut with an
       ellipsis, and it shows only for a `MUTUAL` peer and only while "Show my online status"
       ([Settings](#settings-settings-tab--home), *Show my online status*) is on. Saved Messages has none. Built; not run on a phone.
   - Tapping name/avatar → **Contact Profile** ([Contact Profile](#contact-profile--safety-number-verification)).
   - Right: overflow (**⋮**) → **Search in chat**, **Mute** ([Global Dialogs, Sheets & Menus](#global-dialogs-sheets--menus)), **Verify safety number**
     ([Safety Number screen](#safety-number-screen)), **Clear history** (→ confirm local removal, keep the DM listed and sends active), **Block/Unblock**.
     Whenever `DirectConversationTrustState != mutual`, the composer is replaced by the §5.11 panel ([ADR-106](../architecture/decisions/106-mutual-verification-and-admission.md)):
     `unverified` / `peerSaysVerified` / `keyChanged` (plus unauthenticated-claim sentence when present) / `deviceProblem`
     offer **Compare safety numbers** → `/contacts/:userId/safety`, `awaitingPeer` offers **Notify again** (disabled as
     *"Sent today"* once sent that UTC day), and `blocked` offers **Unblock** (while unbuilt §4 QR actions are omitted).
     A non-blocking advisory `protocol.notice` banner shows when `peerProtocolNoticeVersion` differs from `1`.
2. **Message list (body):** scrollable oldest→newest, sticky date separators.
   - **Message bubble:** text (decrypted locally), timestamp, outgoing delivery/read state,
     an **edited** marker if edited, a reply-quote block if it's a reply, reaction chips
     beneath, a star marker if starred.
   - **Attachment message** (a DM and Saved Messages, [ADR-089](../architecture/decisions/089-direct-attachments.md) D7): one
     **tile** for each attachment the message carries, then the **caption** below them. The
     caption is the message's text, so an edit changes it; its direction follows its first
     strong character. A message deleted for everyone or for me shows no tile.
   - **Tile:** the kind's icon (a picture, a video or a file; a `file` with a video type draws
     the video icon and is announced as "Encrypted video", with no thumbnail and no inline
     playback, [ADR-097](../architecture/decisions/097-direct-video.md) V5), the name (at most two lines), the size in the locale's unit,
     and the state, at most 260 logical px wide and never lower than the minimum touch
     target. The states and what a tap on the tile does:

     | State | Shown as | Tap |
     |---|---|---|
     | not downloaded | *Not downloaded*, with a download mark | downloads |
     | waiting | *Waiting to download*, with a bar | cancels |
     | downloading | *Downloading, n%*, with a bar | cancels |
     | verifying | *Verifying, n%*, with a bar | cancels |
     | ready | *Downloaded and verified* | opens the details sheet ([Attachment sheet](#attachment-sheet)) |
     | expired | *Expired: the server no longer keeps this file* | nothing |
     | damaged | *Damaged: this file did not pass the check, and nothing was kept* | nothing |
     | failed | *The download failed*, with a retry mark | downloads again |

     A tile with nothing to do takes the tap and does nothing; a tap on the bubble outside
     every tile opens the context menu as on any message. Downloads run one at a time, the
     oldest first, and none starts without a tap. A tile listens to its own download, so a
     percent that moves redraws that tile alone.
   - **Inline picture:** a ready JPEG, PNG, WebP or GIF sent as a picture shows in its tile,
     decoded no wider than the tile in device pixels and never wider than 1,024 px. Until it
     is ready, a placeholder of the same size keeps its place: the descriptor's aspect ratio,
     kept between 1:2 and 2:1, at most 260 × 320 logical px, so the timeline does not jump.
     A picture that cannot be decoded says *This picture cannot be shown*, and its tile still
     opens the details sheet. A ready picture whose file the cache no longer holds is *not
     downloaded* again.
   - **Accessibility:** each tile is one semantic node. Its label holds the kind, the name,
     the size and the state; its hint names what a tap does (*Download*, *Cancel the
     download*, *Try the download again*, *Show Open, Save and Share*), and an expired or
     damaged tile has none.
   - **Pinned banner** atop the list if any message is pinned; tap to jump; expand → all
     pinned messages ([Pinned messages screen](#pinned-messages-screen)).
3. **Upload tray** (a DM and Saved Messages), between the list and the input bar, while the
   conversation has upload jobs ([ADR-089](../architecture/decisions/089-direct-attachments.md) D5). One row for each job: the
   kind's icon, the file name, the state — *Waiting*, *Encrypting, n%*, *Uploading, n%*,
   *Sending* — a progress bar, and **Cancel**. A failed row names its reason instead: today's
   upload allowance is spent, with the local time it resets; the file is too large for the
   server; the server's storage is full; too many transfers; no connection; or the upload
   failed. It offers **Retry** and **Discard**, and Discard alone for a size the server never
   takes.
   - Uploads run one at a time, the oldest first, and in memory: a process that dies drops
     them, and the user sends again.
   - Cancel stops a job at its next check and deletes its copy. Once its message is being
     committed a job can no longer be cancelled, and its Cancel is disabled.
   - A failure after the upload keeps the upload: Retry commits the message without
     uploading the file again.
   - The message shows in the timeline when it is committed, and its row leaves at the same
     moment.
   - Each state is a live region that changes with the state and the reason, not with the
     percent, so a screen reader hears each change once; the progress bar carries the
     percent.
   - The tray takes at most 30% of the screen's height; more rows scroll.
4. **Input bar (bottom):**
   - **Attachment** button → attachment sheet ([Attachment sheet](#attachment-sheet)). Disabled when this device has no
     private cache to keep attachment files in.
   - Text input (multiline, grows).
   - **Emoji** — always present; opens the full emoji picker and inserts the chosen
     glyph at the caret. Dismissing the picker leaves the draft untouched.
   - **Send** (appears when text present, beside the emoji button rather than in place
     of it).
   - When replying/editing, a **context strip** above the input shows the quoted/edited
     message with a cancel (×).
   - **Draft.** An unsent draft is kept per conversation and restored when it is reopened.
     It is written down on a short trailing pause rather than on every character
     ([ADR-064](../architecture/decisions/064-incremental-rebuild.md)), and it is written down *immediately* on every way out of the
     composer: losing focus, leaving the screen, the application leaving the foreground, and
     sending. So a draft is never lost by backgrounding or by leaving, and sending never
     leaves the sent text behind as a draft. What is on screen is always the draft; the
     debounce is about when storage catches up, and nothing the user can do reads the stored
     copy back over what they are typing. Clear history and Delete chat discard
     the DM draft and pending draft writes. Removing a source message dismisses
     its actions and clears any edit or reply context. Quotes, search results and
     accessibility labels must omit the removed content.

**Message interactions.** A **single tap** or a right-click opens the context menu with the
**reaction selector** floating above it, anchored to the message. A **double tap** sets 👍
straight away, or removes it when it is already this user's, and opens nothing. There is no
long-press.

- **React** — the floating selector: twenty-four common reactions in one horizontally
  scrollable row, the current user's marked as selected, tapping it again removes it, and
  an expand control at the trailing edge that opens the full emoji picker. Reactions are a
  set operation per `(message, user)`, so choosing a second one replaces the first.
  **[PRIVACY]** the reaction is encrypted, and the server never sees the emoji. No control
  anywhere sends a fixed emoji ([ADR-059](../architecture/decisions/059-emoji-surface.md)).
- **Reply** — sets the reply strip. A reply to an attachment message with no caption quotes
  the name of its first attachment.
- **Edit** (own messages) — loads the message into the input with an edit strip.
- **Forward** — Forward target picker ([Forward target picker](#forward-target-picker)). An attachment message forwards its
  attachments with their caption. The server's copy is not copied, so a forwarded
  attachment expires on the date of the first send ([ADR-089](../architecture/decisions/089-direct-attachments.md) D11).
- **Copy** — local clipboard. An attachment message copies its caption, and one with no
  caption does not offer Copy.
- **Star/Unstar** — client-side flag.
- **Pin/Unpin**.
- **Delete** → **Delete dialog** with two clearly labeled options: **Delete for me** (local
  only) and **Delete for everyone** (**best-effort**). **[PRIVACY]** The dialog must state
  honestly that *Delete for everyone* cannot force other devices to forget content they've
  already received and decrypted. The dialog of an attachment message adds one sentence: the
  encrypted copy on the server stays until it expires, up to N days, and nobody can read it
  without the key in the message. N is the server's `attachment_ttl_days`; there is no
  server delete.

**States.**
- *Loading* — history loads locally; older messages page in on scroll-up. The timeline holds
  a window rather than the whole conversation ([ADR-062](../architecture/decisions/062-timeline-window.md)): reaching the top of
  what is drawn widens the drawn range first and then asks local storage for an older page,
  the marker at the top shows loading and offers a retry when that page fails, and a message
  arriving joins the timeline without moving the line being read. A jump — from the pinned
  banner, a reply quote or a search result — loads its target when it is older than anything
  loaded, scrolls to it, and pulses it: the bubble background takes an accent tint that fades over
  about 1.5 s, and then nothing stays, no border and no tint. A second tap on the same quote jumps
  and pulses again. With reduced motion the tint shows steady for about 1 s and clears. A direct
  chat, Saved Messages and a group chat behave the same.
- *Empty* — new-conversation placeholder.
- *Sending / queued* — pending state; **offline** sends queue locally and flush on the
  next active connection or background poll; there is no foreign push. (`ChatUndeliveredHint`,
  `ADR-093` D19, was withdrawn by [ADR-106](../architecture/decisions/106-mutual-verification-and-admission.md) because direct messages send only in `MUTUAL`.)
- *Failed send* — retry affordance on the message. An attachment message is retried with its
  attachments and its caption, never with its caption alone ([ADR-089](../architecture/decisions/089-direct-attachments.md) D11).
- *Uploading* — the upload tray (above) shows each attachment until its message is
  committed.
- *Downloading* — a received attachment's tile shows its download (above); the download goes
  on when the chat is closed, and ends with the session.
- *Offline* — the composer says that a send waits in the queue; existing history fully
  readable; composing allowed, sends queued.

### Attachment sheet

*As built 2026-10-10 and 2026-10-11 ([ADR-089](../architecture/decisions/089-direct-attachments.md) D1, D5, D6, D7).* The sheet has
three modes:

- **Choose** — a DM and Saved Messages: **Photo or video**, **File** and **Camera**, then
  Cancel. Photo or video offers pictures and videos ([ADR-097](../architecture/decisions/097-direct-video.md) V2).
- **Not built** — a group chat ([Group Chat Screen](#group-chat-screen)): "Group chats cannot send files yet. Files can be sent in
  direct chats and in Saved Messages.", the *Not built yet* badge, and Cancel.
- **Details** — a ready attachment, from a tap on its tile ([DM Chat Screen](#dm-chat-screen)): see *Details* below.

**Choice.** A choice closes the sheet and opens the system photo picker, the file picker or
the camera app ([ADR-089](../architecture/decisions/089-direct-attachments.md) D2) under a byte limit: the largest file that fits
the largest upload size both the server publishes and the client holds (64 MB with the
default sizes). Closing the picker says nothing. Every other outcome says why, in a snack
bar: another picker is already open; the file is too large to send, with the largest size;
the picture cannot be read on this phone, so send it as a file; the file could not be read;
no camera app; the phone refused the file; or the picker gave an answer the app does not
accept.

**Preview step.** A second sheet, opened after a successful pick:

- a picture, decoded no wider than the sheet in device pixels and never wider than 1,024 px,
  or a file's icon; then the name the message carries;
- the file's size, the upload size (the padded size the server receives), and what is left
  of today's upload allowance;
- when the upload is larger than what is left, a sentence that says so, with the local time
  the server's UTC day turns, and Send disabled; a size the server does not take is said
  the same way, with Send disabled;
- an optional **caption** of at most 1,024 characters (Unicode scalar values; a longer paste
  is cut). The file's authenticated details — its name, type, size in pixels, kind and the
  caption — stay within 4,096 bytes: a caption that passes that is refused with the reason,
  and Send is disabled. A counter shows from 90% of each limit. The caption's direction
  follows its first strong character;
- **Send**, which closes the step and adds an upload job (DM Chat Screen, upload tray), and **Cancel**,
  which deletes the copy the pick made, as the barrier and Back do.

**Details.** *As built 2026-10-11 ([ADR-089](../architecture/decisions/089-direct-attachments.md) D7, D8).* The name, the type
and the size; one sentence, "The server keeps the encrypted copy for up to N days after it
was sent.", N being the server's `attachment_ttl_days`; then **Open**, **Save** and
**Share**, and Cancel. Each action first opens the cached file, which moves its expiry to
seven days from now, then hands it to the system: Open to the app that views the type, Save
to the document the user creates, Share to the app the user picks. While one action is with
the system the others wait. A failure is said on the sheet, in a live region:

- no app on this phone can open the file — save it instead;
- the file could not be saved;
- the file is no longer on this phone — download it again from its message (the cache
  evicted or expired it, and its tile is *not downloaded* again);
- the phone did not take the file (any other refusal).

A save the user closed says nothing.

Both sheets keep their controls above the keyboard and the gesture bar, and scroll when they
are taller than their room. An attachment message carries no reply reference: a reply the
input bar holds stays for the next text message. **[PRIVACY]** Files and images are encrypted
on the device before upload; the server stores only ciphertext padded to one of six sizes.

### Pinned messages screen
- All pinned messages in the conversation. Each row: preview + jump-to + **Unpin**. In a group
  **Unpin** is on the rows of the owner and the admins only ([ADR-096](../architecture/decisions/096-group-moderation.md) D6).

### Forward target picker
- **Purpose.** Choose where to forward a message. **[PRIVACY]** Forwarding re-encrypts the
  message for the new recipients — it is not a server-side copy.
- **Layout.** Searchable list of DMs and groups (and Saved Messages). Multi-select; a
  **Forward** confirm button.

---

## Group Chat Screen

**Purpose.** Named, invite-only encrypted group chat, full chat experience. Persistent
history; up to ~50 members; roles **owner → admins → members**.

**Layout.** Same skeleton as the DM screen ([DM Chat Screen](#dm-chat-screen)), with group differences:
1. **Top bar:**
   - Header: the group avatar, the group name and the member count (decrypted locally), each
     name and count on one line, cut with an ellipsis when it does not fit.
     - Typing names: while members type, the count gives way to "Alice is typing…", "Alice and
       Bob are typing…" or "Alice and 2 others are typing…", each by the name on their messages
       (ADR-098 D3). Built; not run on a phone.
     - "N online": beside the member count, "12 members · 3 online", when at least one other
       member is online (ADR-098 D4, D11). N counts the other members with an online device whom
       this user has verified, never this account, so it is a lower bound; a group of more than 32
       members and a phone with the switch off show the count alone. Typing names replace both
       while members type. This is the implemented behavior. The
       [presence contract](../../../docs/client/CLIENT_PRESENCE_AND_RECEIPTS.md)
       requires coverage through 50 members, subject to the account audience.
   - The whole bar between the back button and **Search** is one target for the header, as high
     as the bar: a tap anywhere on it → **Group Info** ([Group Info screen](#group-info-screen)). To a screen reader it is one
     button that reads the name and the count once and names Group Info as its result.
     There is no separate Info button.
   - **Search in chat** is the one action button; it opens the in-conversation search sheet.
   - Overflow (**⋮**) — **not built.** The entries once planned for it (**Mute**, **Leave
     group**, **Add members**, **Edit group**) are all in Group Info ([Group Info screen](#group-info-screen)).
2. **Message list:** as [DM Chat Screen](#dm-chat-screen), read through the same projection ([ADR-090](../architecture/decisions/090-group-timeline.md) D1).
   The first bubble of each run from another member carries that member's display name from
   the contacts store, or "Unknown member" for a sender the store does not name ([ADR-102](../architecture/decisions/102-unknown-user-names.md)); there is
   no avatar beside a bubble. A reply quotes the name of the member who wrote the replied
   message. The pinned banner of [DM Chat Screen](#dm-chat-screen) shows above the list to every member: it counts the
   group's pinned messages, a tap jumps to the first, and *View all* lists them, with *Unpin*
   only for the owner and the admins ([ADR-096](../architecture/decisions/096-group-moderation.md) D6).
   Inline system lines for membership changes ("X was added", "Y left") are **not built**.
3. **Input bar:** as [DM Chat Screen](#dm-chat-screen), with no upload tray: a group chat sends no attachment in this phase,
   and its attachment button opens the sheet in its not-built mode (Attachment sheet,
   [ADR-089](../architecture/decisions/089-direct-attachments.md) D1). By default all members can post; if you implement any
   posting restriction, disabled states must explain why. A send never replaces it: the bar
   keeps its focus, and the keyboard stays up, while a message is sent and between messages
   ([ADR-088](../architecture/decisions/088-group-composer.md)). A group keeps a draft on this phone, as a direct chat does: an
   unsent text is still in the bar when the group is opened again.

**Message interactions** ([ADR-090](../architecture/decisions/090-group-timeline.md)): **Reply**, **React**, **Forward**,
**Copy**, **Star** and **Delete for me**, each as in [DM Chat Screen](#dm-chat-screen). A reaction goes to each member, under
the rule of a group send. Forward lists every other conversation and Saved Messages; a
message forwarded into a group goes through the group's own send, and the picker of an
attachment message lists no group, because a group sends no attachment. A forward to several
conversations goes on past one that refuses it, and then says that the action failed.
**Delete for everyone** is offered on an own message that is not deleted, as in [DM Chat Screen](#dm-chat-screen), and goes
to each member under the rule of a group send ([ADR-096](../architecture/decisions/096-group-moderation.md) D4). It is offered on
another member's message only where the roles of the roster allow it: the owner on any
member's or admin's message, an admin on a member's, and nobody on the owner's (D5); for
anyone else that message's delete dialog offers *Delete for me* only. **Pin** and **Unpin**
are offered to the owner and the admins only (D6). What the sheet offers follows the roster
as this phone holds it, and nothing is offered while the group waits for its state. **Edit**
is not offered in a group (D8).

**Read on this phone.** An open group chat marks its messages read on this phone, as a direct
chat does: when it becomes visible with the application in front, and when a message arrives
while it is visible. Its unread count clears, and no alert sounds for the group on screen.
While this account may send into the group, the read also sends one read receipt for each
sender of the messages read, to that sender alone ([ADR-091](../architecture/decisions/091-group-receipts.md)); a group this
account left, or one waiting for its state, is read on this phone alone.

**Role-gated actions** (owner/admins only): the member actions appear on member rows within
Group Info ([Group Info screen](#group-info-screen)); on a message, only Pin, Unpin and Delete for everyone of another
member's message depend on the role (above).

**States.** As DM Chat Screen, plus: *left* and *removed*: the group is deleted from this phone with its
history, and an open group chat or Group Info returns to Chats ([ADR-096](../architecture/decisions/096-group-moderation.md) D1,
D3), on each device of the account; *waiting for group state*; and *forked* (members hold
conflicting histories, so the group is quarantined). Waiting for group state follows a queue gap, or
an event this device cannot yet place. It disables the composer and group changes until a
member confirms the group's current control state, and it never asks members to remove and
re-add this device.

**Copies.** A group message is one encrypted copy for each device of each member
([ADR-075](../architecture/decisions/075-pairwise-groups.md)). While any copy is still owed, the message shows the sending mark
and nothing beside it, so its bubble keeps one width from the send to the end
([ADR-088](../architecture/decisions/088-group-composer.md), which withdrew the count that ADR-075 had put there). It takes the
accepted mark only when none is still owed. A copy for a device the server reports as gone
is no longer owed; a copy for a device whose mailbox is full stays owed until it is
accepted. A failed send offers a retry of the same message.

**Read ticks** ([ADR-091](../architecture/decisions/091-group-receipts.md)). An own group message shows two ticks
(`AppIcons.read`) as soon as one member, other than its sender, has read it. It does not wait
for the other members, and it does not wait for owed copies. A failed message keeps its failed
mark and its **Retry**, because a retry is the only way to reach the members whose copy
failed. Without a read, the message shows the clock while a copy is owed, and one tick when no
copy is owed. A group has no delivered mark: it sends no delivered receipt. Read receipts are
always on, as in a direct chat, and there is no setting.

**Reader list** ([ADR-091](../architecture/decisions/091-group-receipts.md)). The message sheet of an own group message that is
not deleted shows a row above its actions: **Seen by N**, where N is the number of members who
read it, or **Not seen yet**. The row follows the database while the sheet is open, and it is
one button with the count in its label. A tap on it closes the sheet and opens the reader list
in a sheet of its own, titled **Seen by**. The list shows each member who read the message once:
the member's avatar, the member's display name, or "Unknown member" for a member the
contacts store does not name ([ADR-102](../architecture/decisions/102-unknown-user-names.md)), and the read time. The time is written as a message time is, with the
date before it when the read was not today. A member whose read time could not be placed shows
**Time unknown**. The newest read is first. A member read on several devices shows the earliest
time. The list changes while it is open, and with no reader it says **Not seen yet**. A screen
reader reads each entry as one item, the name and the time. Only the sender of the message sees
the list: the message sheet of a message from another member shows neither line, because only
the sender of a message gets its read receipts, and a direct chat shows no row and no list.
The read time is the reader's phone clock when the read was recorded, corrected as a message
time is, and it is a display value as a message time is. It never shows earlier than the
message's own time: a reader whose clock is further behind than that correction shows the
message's time.

---

## Live Voice Room Screen

**Purpose.** The active audio call inside a **standalone, audio-only** voice room with an
**ephemeral** alongside text chat. The implemented v1 room has equal active
members. The [voice roles contract](../../../docs/client/CLIENT_VOICE_ROLES.md)
requires owner/admin/member permissions and in-call moderation in v2 if voice ships.

**As built, 2026-10-02** (phase 6 prompt 9): `VoiceCallPage` at
`/voice-rooms/:roomId/call`, where `:roomId` is the room's 32-byte id in lowercase hex. It
reads the call through `VoiceCallController`, which owns the join below, and asks for
nothing when it opens.

**As built, 2026-10-08** (phase 8 prompt 1): the call is a full-screen page ([Adaptive shell](#adaptive-shell)), and
neither the tab bar nor the rail shows on it. Its top bar runs up under the status bar and
its control bar down under the gesture bar or the navigation buttons; the controls of both
stay clear of them.

**Layout (top → bottom).**
1. **Top bar:** a **minimize** control that keeps the call and returns to the previous
   screen, where the persistent banner ([Persistent elements](#persistent-elements)) leads back; the room name; the **count of
   devices this device knows in the call**, itself included ("3 in the call"); and a
   **Room info** affordance ([Voice Room Info screen](#voice-room-info-screen)). The bar grows with the text rather than truncating the
   count.
2. **Participants area (main):** this device's own tile first, then one tile for each other
   device of the call — avatar (seeded from the user id), name from the local contacts store (or "Unknown user" when absent, waiting for the store's first answer; [ADR-102](../architecture/decisions/102-unknown-user-names.md)), and a status line that is always an icon and a word,
   never colour alone. **[PRIVACY]** Each tile is its own connection, encrypted end to end
   between the two devices by DTLS-SRTP. **There is no media server.** Every path crosses
   the self-hosted relay, which forwards packets it cannot open and which sees only who is
   talking to whom, at what size and at what time. The screen says that the audio crosses
   the relay, so its path is longer than a direct one, in one quiet line below the tiles,
   and before the join as well. A call holds at most **ten joined devices**, because every
   phone sends its audio to every other phone. A person on two devices is two tiles, and
   the second reads "(another device)": no device id is ever shown.
3. **Room chat:** a **People | Room chat** tab on a narrow page, and a 360-pixel side panel
   once the page is at least 720 pixels wide. Messages here **disappear when the call ends**
   and are never stored on the server; the panel says plainly that it is temporary and
   best-effort and that others may keep what they read. Simplified input (text + send); no
   pin, star, reply, edit or receipts. The draft survives a resize that moves the panel.
4. **Bottom control bar:** **Mute/Unmute**, **Invite** ([Voice Room invite picker](#voice-room-invite-picker)) and **Leave** (leaves the
   call; the room stays and anyone can start another). Each control is an icon and a word
   at one shared height, and the words wrap at a large text size rather than truncate, so
   Mute and Leave stay on screen.

**Joining.** The pre-join panel says that joining sends the microphone to each person in the
call and that the phone asks for the microphone next, with **Join** and **Not now**; Room
Info's **Start a call** starts the same join. A join asks for the microphone, and nothing
else does: not start-up, not the room list, not a screen opening. On a grant it starts the
call's foreground service, and it joins only once that service runs.
- *Microphone denied* — says so, and that nothing was sent; **Try again** asks again only
  when tapped.
- *Microphone denied for good* — Android shows no dialog any more, so the screen says the
  microphone can be allowed for this app in the system settings and offers **Open
  settings**, which opens this app's own settings page and reads nothing back. It is offered
  only after a join the user asked for, never on its own and never to change a mind.
- *The call could not start* — the service did not start (the app was not on screen, or the
  phone refused it), so the call did not either: without the service Android takes the
  microphone away when the user opens another app, and the others would hear silence with
  nothing to tell them why.
- *Notifications off* — a stated outcome inside the call, never a retry loop: the call's
  notice is not in the notification shade, and Android still lists the call among the
  active apps. The join does not ask for the notification permission.

**Interactions.**
- Tapping a participant tile → a sheet on a narrow page and a dialog on a wider one, with
  the name, whether the safety number is verified, what the tile's state means, **Verify
  safety number** ([Safety Number screen](#safety-number-screen)) when it is not verified or has changed, and *Try again* for a
  device that is not reachable.
- **Leave** stops the call service and returns to the previous screen; the banner goes.
- **Mute** silences this device's one capture, so every connection sends silence and nothing
  is renegotiated. Only this device's own mute is shown: no frame carries a peer's mute in
  this version, so a peer's tile shows its connection, never its microphone.

**Trouble is per person.** One tile can be unreachable, stopped by a changed safety number
or on another version, while everybody else keeps talking. Nothing pauses when one
connection fails and nothing pauses when somebody leaves: a connection's keys die with it,
so there is no shared key to rotate and no *negotiating encryption* step to show.

**States as built.**
- *Connecting* — asking for the microphone, getting the call ready, then announcing: a
  progress bar, and the statement that nothing from the microphone is sent until a
  connection is up.
- *Connected* — the tile reads *Connected*, and the count follows the tiles.
- *Reconnecting* — that tile reads *Reconnecting*.
- *Alone in the call* — the own tile, "You are the only one here", and **Invite people**;
  while this device's announcement is still being retried it reads "Waiting for the others
  to answer" instead.
- *Participant not reachable* — that device did not answer after four tries over about
  twenty seconds. **That tile only** reads *Not reachable*, with *Try again*; the rest of
  the call carries on.
- *Participant's safety number changed* — **that tile only**, with **Verify safety
  number**; audio with that one person stays stopped until the user checks the new number.
- *Participant on another version* — that tile only, *Needs a newer app*.
- *Renewing its connection* — an ICE restart after the relay credential's refresh, on that
  tile; the audio keeps its old path meanwhile.
- *Socket degraded* — the server connection dropped while the audio is fine. Deliberately
  quiet: one calm line says the audio is fine and that room chat, joins and leaves are not
  updating; the count reads *last known*; the chat panel says loudly that it has stopped
  updating and takes no line.
- *Everyone has left* — the alone state; the call's text goes when the call ends.
- *Call full* — ten joined devices already, or this device sorted outside the ten: the
  ceiling, its reason, and *Try again*. The current message says *ten people* even
  though the call counts devices.
- *Voice not set up on this server* — `voice_configured` false, or `503
  voice_unconfigured`. Honest and **not retryable**: no call control is offered at all, and
  no foreign fallback is substituted.
- *Too many attempts* — `429` on the relay route: *Try again in N s* counts down to the
  `Retry-After` moment.
- *Offline / can't reach the server* — a session that started offline shows Join disabled,
  with the reason; a join whose credential could not be fetched says no connection to the
  server was reached, that nothing else will be tried in its place, and offers *Try again*.
- *Waiting for its state*, *Joining is paused*, *You were removed*, *You left this room* —
  the room cannot hold a call: no Join, and the room's own reason ([Voice Room Info screen](#voice-room-info-screen)).

**Live regions.** Announced: a tile becoming not reachable, blocked by a changed safety
number or on another version, and a tile's ICE restart; the socket-degraded line and the
chat's stale notice; every pre-join, refusal and ended panel. Not announced: joins, leaves
and the count, which change too often for a screen reader to stay usable. Speaking is not
shown, so it is not announced either.

**Not built.** Speaking indicators, because nothing measures a stream's audio level; a
peer's mute, which no frame carries; audio output selection;
*Relay not answering*, which the call does not report (it reports each peer instead);
controls in the call's notification; the notification permission request at the
join; and a screen of its own for a device revoked mid-call. A call ends with its
session: a logout, an erasure or a revocation leaves the call, closing every connection and
stopping the service, and the user lands where the session's end sends them.

---

## Contact Profile (+ Safety-Number Verification)

**Purpose.** View a peer, manage the contact entry and block state, and verify their identity key.

**Layout (top → bottom).**
1. **Top bar:** back; overflow if needed.
2. **Header:** large avatar, display name, and §5.11 trust status badge (*"Verified each other"*, *"You verified"*, *"Says they verified you"*, *"Not verified"*, *"Safety number changed"*, *"Blocked"*, or device-problem notice). The specified presence/last-seen line remains unbuilt.
3. **Action rows:**
   - **Message** → DM ([DM Chat Screen](#dm-chat-screen)).
   - **Mute** → mute options ([Global Dialogs, Sheets & Menus](#global-dialogs-sheets--menus)).
   - **Verify safety number** → Safety Number screen ([Safety Number screen](#safety-number-screen)) (disabled while the peer is blocked).
   - **Shared media/files** → a media grid from this DM, decrypted locally ([Shared media screen](#shared-media-screen)). Not
     built: the row is drawn disabled.
   - **Clear history** → the same confirmation and action as in [DM Chat Screen](#dm-chat-screen).
   - **Add to contacts** in [ADR-108](../architecture/decisions/108-explicit-mutual-contact-addition.md)
     applies to a selected unsaved, unblocked peer with locally derived `MUTUAL` trust. Use the stable
     peer ID and show the reliable local username when known or localized "Unknown user"
     when the peer otherwise has no name. Ask for explicit confirmation before saving.
     Explain that the peer can receive the user's current published profile and updates
     while eligible, even after a shared group or room ends. Under the specified
     **My contacts** setting, this also makes the peer eligible for reciprocal presence
     if their settings allow it. The account-wide presence choices remain pending.
     Recheck the active owner, selected peer, trust and block state at the write.
   - **Find by username** is the fallback when direct addition is unavailable.
     Open the empty [lookup form](#contacts--new-chat) and require exact user input.
     Saving the returned match is a separate action.
   - **Remove from contacts** asks for confirmation and explains that chat history
     and verification stay on this phone.
   - **Block/Unblock** updates private state across the user's own devices.
     The block confirmation explains that direct messages, receipts, alerts, and
     online status are hidden, the other person receives no notice and can still
     submit ciphertext, and shared groups continue to work.

### Safety Number screen

Implements mutual verification confirmation ([ADR-106](../architecture/decisions/106-mutual-verification-and-admission.md)) while keeping the existing
`CP-SAFETY-V1` QR widget until §4 (`CP-CONTACT-V1` camera scanner and **My code**) lands in a
separate phase ([contacts and trust](../../../docs/client/CLIENT_CONTACTS_AND_TRUST.md)).

- **Purpose.** Compare a contact's key fingerprint to make sure no one — not even a
  malicious server — is impersonating them or intercepting messages.
- **Layout.** SAS emoji/number text derived from both users' exact master keys, the `CP-SAFETY-V1`
  QR widget, an "I compared these" checkbox + **Confirm verified** action (hidden when the peer is
  blocked), and instructions to compare in person or over another trusted channel. Confirmation
  cross-signs the peer's exact master-key bytes with the user's user-signing key and dispatches a
  `CPCTV001` kind-3 notice to the peer and own devices, then displays *"You verified {peer}."*
  (and *"Messages start once {peer} verifies you too."* while `awaitingPeer`).
- **States.** *Unverified — messaging withheld*, *verified* (with awaiting-peer notice until `MUTUAL`),
  **master key changed**, **unsigned/invalid device**, **device-log fork**, and **blocked**. The
  latter states block sending; they are not dismissible warnings or automatic TOFU resets.

### Shared media screen
*Not built ([ADR-089](../architecture/decisions/089-direct-attachments.md) D1).* No route opens it: the *Shared media and files* row
of Contact Profile ([Contact Profile](#contact-profile--safety-number-verification)) is drawn disabled, and Group Info ([Group Info screen](#group-info-screen)) offers no entry to it. A
received attachment is reached from its message ([DM Chat Screen](#dm-chat-screen)).
- A grid of images/files from the conversation, decrypted locally, with tap-to-open and
  jump-to-message.

---

## Groups — Create & Info

### Create Group flow
Reached from Contacts ([Contacts / New Chat](#contacts--new-chat)). Multi-step:
1. **Pick members** — searchable contact list, multi-select, **Next**. (~50 cap guidance.)
2. **Group details** — set **name** and optional **description**. **[PRIVACY]** Both are
   encrypted; the server stores only ciphertext. The step states what a group message
   costs: one encrypted copy for each device of each member, about 150 copies for 50
   people with three devices each (Group Chat Screen, Copies).
3. **Create** — the creator becomes **owner**; opens the Group chat ([Group Chat Screen](#group-chat-screen)).
- **States.** validating name, creating, error/offline.

### Group Info screen
**Purpose.** View/manage a group. Some controls are visible only to owner/admins.

**Layout (top → bottom).**
1. **Top bar:** back; an **Edit** affordance for owner/admins → Edit Group screen.
2. **Header:** group photo, name, description, member count.
3. **Members section:** each row — avatar, name, a **role tag** (owner/admin/member), and a
   verified-key indicator if verified, with name and verification state resolved from the local
   contacts store ([ADR-102](../architecture/decisions/102-unknown-user-names.md),
   [ADR-103](../architecture/decisions/103-group-member-fields.md)).
   - **Tap a member** → sheet with **Message** (DM), **Verify safety number** ([Safety Number screen](#safety-number-screen)), and
     **owner/admin-only**: **Remove from group** (→ confirm). **[PRIVACY]** Removing a
     member cuts off their access to future messages.
   - **Add members** (visible per the group's invite policy) → member picker (like Create Group flow
     step 1).
   - The same statement of what a group message costs as [Create Group flow](#create-group-flow) step 2.
4. **Leave group** (all members) → confirm. The confirmation says that the group and its
   history are deleted from this phone and that the other members keep their copies. A Leave
   that commits returns to Chats; a refused one stays here and says the action failed. Being
   removed by an admin deletes the group the same way ([ADR-096](../architecture/decisions/096-group-moderation.md) D1 to D3). If
   the account is added again, the group comes back to Chats with no old history (D2).

Group Info has **no quick-action row**. **Mute** is set from the Chats list ([Global Dialogs, Sheets & Menus](#global-dialogs-sheets--menus)), and
**Search in chat** from the conversation's own app bar; **Shared media** (a grid like Shared media screen)
is not built. A button that is disabled for good, or that only returns to the screen it was
opened from, is a control that can never succeed, which the core rules forbid, so none is
drawn until its destination exists.

### Edit Group screen (owner/admin)
**Purpose.** Edit group identity and settings. These are owner/admin powers.

**Controls.**
- **Group name** field (encrypted).
- **Group photo** picker (encrypted).
- **Description** field (encrypted).
- **Invite policy** — **the owner sets who may add new members** (present as a selectable
  policy; you'll implement the exact options the backend supports).
- **History for new members** toggle — an **owner, per-group** setting, **default = show
  past history**. Include an honest note: when on, an existing member's device **re-shares
  the backlog** to the newcomer (the server can't, since it only holds ciphertext the
  newcomer can't read), and this is an intentional, accepted tradeoff.
- **Save** / **Cancel**.
- **States.** saving, error, permission-denied (if the user's role changed underneath).

---

## Voice Rooms — List, Create & Info

**The server holds no room.** A room is client state — a name and a roster built by
signed control events over ordinary envelopes, exactly as a group is. There is no room
row, no capability, no join token and no live count, so none of the three screens below
calls a server room endpoint for create, rename, invite or leave. Each action
produces a signed event that the client fans out through the envelope endpoint.

The actions in this section describe v1. For v2 role-gated room actions and
migration, follow the [voice roles contract](../../../docs/client/CLIENT_VOICE_ROLES.md).

**As built, 2026-10-02** (phase 6 prompt 9): `lib/features/voice/presentation/`. Every
screen reads rooms through `RoomStateReadPort` and signs a change through the room use
cases; none calls the server and none asks for the microphone. A room's route is
`/voice-rooms/:roomId`, its 32-byte id in lowercase hex, with `/call` ([Live Voice Room Screen](#live-voice-room-screen)) and `/invite`
([Voice Room invite picker](#voice-room-invite-picker)) below it. The Chats list ([Chats List](#chats-list-home--chats-tab)) does not pin a room in a call: the banner ([Persistent elements](#persistent-elements)) is
the way back to it.

**As built, 2026-10-08** (phase 8 prompt 1): the list ([Voice Rooms list](#voice-rooms-list-voice-rooms-tab)) is the Voice Rooms tab root,
with the tab bar and the compose button. Create ([Create Voice Room flow](#create-voice-room-flow)), Info ([Voice Room Info screen](#voice-room-info-screen)), the invite picker
([Voice Room invite picker](#voice-room-invite-picker)) and the call ([Live Voice Room Screen](#live-voice-room-screen)) are full-screen pages ([Adaptive shell](#adaptive-shell)).

### Voice Rooms list (Voice Rooms tab)
- **Layout.** A list of the rooms this device holds. Each row: avatar, room name (held
  locally) and a state line that is an icon and words — **Live now · N** for the room of
  the call this device is in, with the devices it counts in that call; **Empty** for any
  other room; *Asking a member for its state*; *Paused by conflicting changes*; *You left
  this room*; *You were removed from this room*. Any room the user is currently in also
  drives the persistent banner ([Persistent elements](#persistent-elements)).
- **Ordering (new).** The call's room first, then the rooms this device may act in, then
  the paused ones, then the rooms it left or was removed from, each by name.
- **Interactions.** Tap → Voice Room Info ([Voice Room Info screen](#voice-room-info-screen)), whatever the room's state: a tap never
  joins, so only an explicit join ever asks for the microphone. Compose (Compose behavior recap) → Create
  Voice Room.
- **States.** loading, empty ("No voice rooms yet", with **Create a room**), offline (the
  saved rooms, and a notice that a call waits for the server), a room *waiting for its
  state* after a queue gap, a room *quarantined* by conflicting changes, and *no voice on
  this server* when `voice_configured` is false or a join has met `503 voice_unconfigured`
  — which also hides the compose button and **Create a room**.

*Empty* means this device has not been told about a call, not that nobody is talking.
Nothing on the server counts participants, and a device that is not in a call is told
about none, so a row never claims more than the device knows: only the room of this
device's own call can read as live.

### Create Voice Room flow
Reached from Contacts ([Contacts / New Chat](#contacts--new-chat)) or the Voice Rooms tab compose. Three steps, each marked
"Step N of 3":
1. **Room details** — the **room name**, at most 100 Unicode scalar values; a longer name
   is refused in the field and **Continue** waits for a valid one. Voice rooms are
   standalone, not tied to any DM or group, and every member is an equal peer who may
   invite, remove and rename.
2. **Invite members** — a searchable multi-select of **verified** contacts only, because
   verification precedes inviting; at most 49 besides the creator. With nobody verified,
   *Nobody to invite yet* routes to Contacts, where a contact is verified.
3. **Create** — names the room and the number invited, and says the room is signed on this
   device and sent encrypted; **Create room** signs the create event, fans it out and opens
   the room's info. A create that fails says that nothing was sent.

On a server with no voice the flow offers no room to create.

### Voice Room Info screen
**Purpose.** View and manage a room outside a call.

**Layout (top → bottom).**
1. **Top bar:** back; **Rename** for every active member, with no admin gating — a sheet on
   a narrow page and a dialog on a wider one, the same 100-scalar limit refused in the
   field.
2. **Header:** avatar, room name, and a state line (**Live now · N** in this device's call,
   **Empty**, or the room's paused or ended state).
3. **Primary action:** **Return to the call** in this room's call; otherwise **Start a
   call**, which starts the join ([Live Voice Room Screen](#live-voice-room-screen)) and opens the call. When a call cannot start here
   the button is disabled and the reason is stated beside it: the room is waiting for its
   state, the room is paused until it is settled, the session started offline, or a call
   runs in another room.
   With no voice on the server there is no button, only that statement.
4. **Members list:** "N members", this account as *You*, then each member by name from the local contacts store (or "Unknown user" when absent, waiting for the store's first answer; [ADR-102](../architecture/decisions/102-unknown-user-names.md)) with
   *Verified* or *Not verified* as an icon and a word; **Invite people** → picker ([Voice Room invite picker](#voice-room-invite-picker))
   while the room holds fewer than 50. No role tags: every active member may add a member,
   remove a member and rename the room. Tapping a member → a sheet or dialog with the
   verification state, **Verify safety number** ([Safety Number screen](#safety-number-screen)) and **Remove from room**, whose
   confirmation states that removing is a signed change every member applies and that any
   member can remove any other, the only remedy for a removal being a new room.
5. **Leave room** for an active member. The confirmation explains that leaving is a signed
   event the other members apply; that it ends this account's membership and its access to
   calls; that it does **not** delete the room, which the remaining members keep, and
   deletes nothing on the server because the server holds nothing; and that returning
   requires a fresh invitation.

**States** additionally include *waiting for its state* — changes may have been lost while
this device was away, a member has been asked, and joining, inviting, renaming and leaving
resume when the answer arrives; *conflicting changes*, where two members changed the room
at the same revision and the app will not choose between them; *a change that could not
be accepted*; and *removed*, which names the member who signed the removal and says that
returning needs a fresh invitation. A conflict or a refused change pauses joining,
inviting, renaming and leaving until it is settled out of band, and a paused room offers
none of the four, because it takes no signed change from this device until then. Each
state is announced as it appears.

**Not built.** The conflict names neither the two changes nor their signers, because the
room's read port carries the quarantine and not the two events. A change's envelopes in
flight, a `429` on their fan-out, and which members' devices a change has not reached are
not shown: they surface in the pairwise outbox after the change is signed and committed,
not at the screen that signed it.

**[PRIVACY]** The room's name and roster exist only on its members' devices. The server
stores neither and could not decrypt either. The alongside text chat exists only during a
call and is dropped when the call ends.

### Voice Room invite picker
- `/voice-rooms/:roomId/invite`: a searchable multi-select of **verified** contacts who
  are not members, and **Invite** confirm. Inviting signs one `add members` event and sends
  each new member the whole signed transcript, so a room holds at most 50 members, and a
  member whose transcript would not fit one payload is not added — the picker says that
  nobody was added and why. With nobody left to invite it routes to Contacts. Per-contact
  delivery status is not built, for the reason [Voice Room Info screen](#voice-room-info-screen) gives.

---

## Saved Messages

**Purpose.** A personal self-conversation to save/keep your own messages, encrypted to your
own device keys.

**Layout.** Same skeleton as the DM chat ([DM Chat Screen](#dm-chat-screen)), with the "contact" being the user
themselves. Supports the features that make sense solo: send text/files, star, pin, search,
forward (into other chats), delete-for-me. No receipts/presence (no other participant).

**Access.** From Settings ([Settings](#settings-settings-tab--home)) and as a target in the Forward picker ([Forward target picker](#forward-target-picker)). May also
appear pinned in the Chats list.

---

## Settings (Settings tab / home)

**Purpose.** Account, security, devices, and app preferences hub.

The list is the Settings tab root, with the tab bar. Every screen it opens, and each screen
behind those, is a full-screen page ([Adaptive shell](#adaptive-shell)): Edit profile, Saved Messages, Linked Devices,
Security settings with the two screens behind it, Receiving while closed, Appearance, the
Security notice, and About with Diagnostics behind it.

**Layout (top → bottom list):**
1. **Profile header** — the user's authenticated display name and avatar style alongside `@username` when published (else `@username` and placeholder avatar); tap → **Edit profile** ([Edit Profile](#edit-profile)).
2. **Saved Messages** → Saved Messages.
3. **Linked Devices** → Linked Devices.
4. **Security & recovery** → Security settings ([Security settings](#security-settings)).
5. **Notifications** — what the operating system will actually do, read from the operating
   system rather than from a stored preference (ADR-048). Three states: **on**, with a line
   stating that an alert says only that something arrived, never who sent it or what it
   says. Alerts can follow a foreground or background drain. **Off**, with one
   action that asks Android and falls through to this app's system notification settings
   when asking changes nothing, because a second refusal is permanent and the app can no
   longer prompt; and **not available in this build**, on any target with no alert
   implementation behind it.
   **[PRIVACY]** Active-app delivery uses the self-hosted connection and Android
   background delivery is best-effort, **not** Google/Apple push. Do not offer
   push-service or always-instant options, and do not offer a decrypted-preview switch
   without the reviewed bilingual lock-screen warning that has to accompany it. Per-
   conversation mute already lives on the conversation, not here.
5b. **Receiving while closed** — the opt-in capability that keeps the app connected while
   it is not in use (ADR-051). A row stating the current state, and one screen behind it.
   The screen states, in this order and before any switch: what it does; what it costs —
   more battery, and a permanent notice anyone who unlocks the phone can see, which stays
   until it is turned off; what it cannot promise — the phone may stop it at any time
   without saying so, and a force-stop or a "restricted" battery setting ends it entirely.
   Then the three things the phone needs: notifications, the battery-optimization
   exemption, and, on Samsung and Xiaomi, exclusion from the manufacturer's own
   app-sleeping — the last stated plainly as something **only the user can do and this app
   cannot check**, with one button that opens the phone's own screen and reports nothing
   back. Every degraded state has a sentence of its own: notifications withheld, exemption
   withdrawn (which can happen by itself after a phone update), not running, not available
   in this build. **Off is the default and a complete state**: nothing runs, nothing is
   requested, nothing appears anywhere, and the row says so. This surface is reached only
   from Settings and is never suggested, prompted or advertised elsewhere. See
   [background delivery status](../STATUS.md#presence-voice-and-delivery) for the
   current production offer and evidence.
5c. **Show my online status** — one switch row after Receiving while closed, on by default,
   for this phone alone (ADR-098 D9). The line under the title says what it does in both
   directions: "Off on this phone: nobody sees when you are online or typing, and you do not see
   anyone's." Off, the phone sends no presence frame and shows no online state, last seen or
   typing of anyone, and deletes the last seen it holds; typing goes with it. A screen reader reads
   the title and the line as one switch with its state. A choice that cannot be stored is reported
   in a snackbar. The switch takes no tap until the stored choice has been read, and the row is left
   out where Settings is drawn without the providers. This is the implemented
   per-phone control. The
   [presence and receipts contract](../../../docs/client/CLIENT_PRESENCE_AND_RECEIPTS.md)
   requires **Who can see my online status** with **Everyone I share a chat with**,
   **My contacts**, and **Nobody**, applied reciprocally across the account's devices.
5d. **Read receipts** — required account-wide setting for direct chats, on by default.
   Off suppresses sends to the peer and hides peer seen state across the account's
   devices. Own-device read sync, delivered receipts and group reader lists keep their
   existing roles. This setting is outstanding.
5e. **Let people find me by my username** — implemented default-on account setting
   directly below Show my online status, backed by `GET`/`PUT /api/v1/me/discoverability`
   (`{"discoverable": bool}`). Turning it off hides the account from exact-username
   lookup. Contacts and shared group or voice-room members who already hold its
   user ID can still reach it, and registration still reports the username as
   taken. Before `GET` settles the row shows a loading state without faking a
   switch position, failed reads offer Retry, and failed saves roll back with a
   snackbar. Omitted when Settings renders without providers or an authenticated
   REST client.
6. **Appearance** — client-only display preferences (the option *set* is your call; no
   styling prescribed here).
7. **Security notice** — re-open the honest boundary screen ([Security Notice](#security-notice-honest-safety-boundary)).
8. **Log out** → confirm. **[PRIVACY]** The confirm clearly states whether local
   history/keys are wiped. The recovery secret can recover cross-signing identity, not
   messages; history returns only from another device that still has it.
9. **About** — app/version info (all local; no external calls): the build's own name,
   the packaged version, which build it is, and the revision of the statement this
   build carries. It states that nothing on it was fetched. Behind it sits
   **Diagnostics** ([Diagnostics](#diagnostics)).
10. **Erase this account** → confirm ([Erase this account](#erase-this-account)). Last in the list, marked destructive, and
   separated from log out by a gap of its own: the two are not a pair, and a thumb that
   missed the reversible one must not land on the irreversible one.

### Edit Profile
- Pre-loads the current cached/published own display name and avatar style without overwriting edits in progress, and triggers a background own-profile refresh on open.
- Set display name (1–64 Unicode scalar values) and one of eight avatar styles (profile photo upload remains unbuilt).
- States clearly the bilingual §7 audience and revocation rules: display name and avatar style are end-to-end encrypted and shared only with mutually verified contacts and active members of shared groups or voice rooms; blocking or removing someone rotates future updates away from them, though unblocked shared group/room members retain access until blocked or the group/room ends. (Keep personal info minimal.)
- Production and development builds compose `ProfilePublishing.available` when native crypto and identity storage are present; the `Not built yet` fallback appears only in stripped compositions lacking profile ports.

### Security settings
- **Recovery secret** — replacement guidance; an already-saved secret is never re-shown
  because the app does not retain it. An unlocked device may generate a fresh secret,
  rewrap the same cross-signing identity material, upload a higher backup version, show
  the new secret once, and invalidate the old secret. Honest note: the server holds only
  an **unreadable identity backup** and no message history.
- **Safety numbers** — a shortcut to review verified contacts ([Safety Number screen](#safety-number-screen)): every known
  contact with the trust state the conversation screens gate on, tapping through to that
  contact's Safety Number screen. An unverified row never renders cached profile
  identity.
- **Security notice** link ([Security Notice](#security-notice-honest-safety-boundary)).

**Replacement flow states.** *Explain* (what it does, what it costs, and that a recovery
secret restores identity and never history) → *working* → *shown once* → *done*, with a
single *failed* state. Screen capture is blocked in the whole app (ADR-092), and a
copy goes through the clipboard path that expires; a build without that path says copying
is unavailable rather than using a clipboard that never clears. **The new secret is shown
only after the server has accepted the higher backup version.** Every failure says the
current secret still works, because it does ([ADR-057](../architecture/decisions/057-measured-settings.md)).

### Diagnostics

**Purpose.** A short technical report the user can copy and hand to whoever runs their
server. Reached from About and from nowhere else.

**[PRIVACY]** The report cannot contain a message, a name, an address, a key, a token or
any identifier — not by review but by construction: its values are booleans,
enumerations, order-of-magnitude counts and compile-time constants, and there is no way
to put text into one. Counts are bucketed and the timestamp is an hour, because an exact
description of one person's usage is a needlessly precise thing to put in a document they
may pass on.

**Layout.** The explanation, a statement that the application sends it nowhere, the
**complete report text exactly as it will be copied**, and a Copy action. What is on the
screen and what reaches the clipboard are the same bytes; showing a summary and copying
something larger would ask a person to share a document they have not read. The report
itself is locale-independent ASCII — its recipient may not read the sender's language —
while the chrome around it is translated.

**States.** *Reading this device*, *report*, *copied*, *clipboard refused*, and a re-read
action.

### Erase this account

**Purpose.** Leave. `DELETE /api/v1/me` deletes the account and every row that depends
on it — devices, prekeys, published identity, key backup, device-list log, profile
blob, and every queued envelope of every device. Until the client offered it, a user who
wanted to go had to ask the operator, who could only deactivate.

**The confirmation asks for the account password.** It is the only authenticated route in
this API that does, because a session token lives thirty days and nothing detects its
theft, so the one irreversible act asks for the secret a stolen token does not carry. The
password goes in the request body and is stored, cached and logged nowhere. The
ten-character rule this client applies when a password is *created* is deliberately not
applied here: an account whose password predates that rule must still be able to leave.

**[PRIVACY] The wording is the requirement, not decoration around it.** `SECURITY.md`
§ "Best-effort features, worded honestly" keeps three deletion meanings apart — a
remote-deletion request, server ciphertext deletion, and cryptographic erasure — and
none may ever be described as another. A dialog reading "delete my data" or "erase my
messages" claims the third and performs the second. All four statements below are
present before the field, and none may be dropped, summarised into another, or moved
behind a "more" affordance:

1. **What it erases** — everything the server holds for this account.
2. **What it does not** — the copies other people hold. Every message this account sent
   was decrypted on the recipient's device and is stored there; nothing in this call
   reaches another device. This is the load-bearing sentence and carries the emphasis.
3. **Attachments** — they stay on the server until the retention window expires them,
   stated as *up to N days*. Nothing on a stored attachment names an account, so there is
   no set of them this call could identify as the account's. `N` is 30 while it is a
   constant in client code; a later phase reads `attachment_ttl_days` from
   `GET /api/v1/config`, which an operator may change.
4. **The username** — free again at once, and another person may register it.

**States.** *Confirm* (the four statements, the password field, erase and cancel) →
*working* → gone. Cancel is a complete outcome and the barrier is not a way out: a form
holding a typed password may not be dismissed by a stray tap beside it.

**Failure states**, each in reviewed application strings and never a server `detail`:

- **Wrong password** — said plainly, with the tries counted, and with the cost of the
  last one stated *before* it is spent: five wrong tries lock the username for fifteen
  minutes on this route and on the sign-in route alike, on every device. The count is
  this client's own tally, so an attempt from another device is absent from it and the
  server may lock sooner than the number suggests.
- **Throttled** — the `Retry-After` wait, rounded *up*, because naming a moment the
  server still refuses costs the user a second refusal. The same `throttled` code carries
  both the account's ordinary rate limit and the per-name lock, and only the `detail`
  text tells them apart — which is not a thing to branch on — so one wording holds for
  both.

**After it lands.** The local store is cleared the way a log-out clears it and the user
arrives at the sign-in screen. A retry whose first answer was lost gets `401
token_revoked`; the device that token named went with the account, so that is the same
outcome and is never reported as a revoked session.

---

## Linked Devices

**Purpose.** Manage the user's Android devices. Add a device, authorize it, and
optionally transfer locally held history.

**Layout (top → bottom).**
1. **Top bar:** back; title "Linked Devices".
2. **This device** row — current device, marked.
3. **Other devices** list — each row: device label and **Remove device** (→ confirm).
   The server removed `last_active_date` and the client no longer displays it.
   Removal revokes the device. Removing *this* device has a separate confirmation
   because it also erases everything on this phone.
4. **Add device** — an explanation, not a button. The flow in [Add Device flow](#add-device-flow) starts on the *other*
   device, so this screen has nothing to start; what it says is what the other device
   needs, and that this one should stay online afterwards so it can send its history
   across, because the server has none to send ([ADR-057](../architecture/decisions/057-measured-settings.md)).

### Add Device flow
- **Purpose.** Bring a new device online, recover/cross-sign identity, then optionally
  transfer encrypted history from an existing online device.
- **Steps.**
  1. On the **new** device, login and enter Encryption Setup ([Encryption Setup](#encryption-setup-first-run-on-a-device)).
  2. After unsigned registration returns full-scope tokens, restore cross-signing
     identity using the recovery secret and finish the device cross-signature through
     the prekey endpoint.
  3. Establish fresh hybrid sessions. A group reaches the new device when one of its
     members sends it the group's current control state; nobody removes and re-adds it.
  4. Ask an existing online device to send its locally held history through ordinary
     encrypted envelopes. Show the source device and whether its history is partial.
- **States.** *registering device*, *awaiting secret*, *restoring identity*, *wrong
  secret*, *finishing secure setup*, *identity recovered*, *waiting for existing
  device*, *transferring history*, *no history source online*, *groups arrive from their
  members*, *queue gap recovery*, and *done*. **[PRIVACY]** The server supplies no
  ciphertext history and the recovery secret cannot reconstruct it.

---

## Global Dialogs, Sheets & Menus

The recurring modal surfaces and their contents:

- **Delete message dialog** ([DM Chat Screen](#dm-chat-screen)) — two labeled options, *Delete for me* / *Delete for
  everyone*, with the honest note that "for everyone" is best-effort. In a group, *Delete for
  everyone* is on an own message, and on another member's where the owner or an admin may
  delete it ([ADR-096](../architecture/decisions/096-group-moderation.md) D4, D5).
- **Confirm dialogs** — Leave group, Remove member, Remove device, Clear history, Log out:
  each states the consequence plainly, including irreversibility where true.
- **Mute options sheet** — durations / until toggled.
- **Emoji reactor** ([DM Chat Screen](#dm-chat-screen)) — the floating reaction selector, which opens with the message
  context menu and is drawn above it, plus the full emoji picker its expand control opens.
  The same picker serves the composer's emoji button ([ADR-059](../architecture/decisions/059-emoji-surface.md)).
- **Attachment sheet** ([Attachment sheet](#attachment-sheet)).
- **Context menus** — message long-press menu ([DM Chat Screen](#dm-chat-screen), [Group Chat Screen](#group-chat-screen)) and conversation-list item menu ([Chats List](#chats-list-home--chats-tab)).
- **Forward target picker** ([Forward target picker](#forward-target-picker)).
- **Member/participant sheets** — group member sheet ([Group Info screen](#group-info-screen)), voice participant sheet
  ([Live Voice Room Screen](#live-voice-room-screen)).

Every sheet keeps each control above the bottom system inset and above the keyboard, its
surface reaches the screen edge, and its content scrolls when it does not fit; only
`app_modals.dart` opens a sheet ([Adaptive layout](ADAPTIVE-LAYOUT.md#sheets)).

Every dialog that performs an irreversible or best-effort action must carry honest wording
— no dialog may imply a stronger guarantee than the app can keep.

---

## Screen Inventory

1. Splash / Connection ([Splash / Connection Screen](#splash--connection-screen))
2. Login ([Login Screen](#login-screen))
3. Register ([Register Screen](#register-screen--pending-activation-state))
4. Pending-Activation ([Register Screen](#register-screen--pending-activation-state))
5. Encryption Setup — Generating ([Step — Generating identity](#step--generating-identity))
6. Encryption Setup — Recovery ([Step — Recovery](#step--recovery))
7. Encryption Setup — Confirm or restore ([Step — Confirm or restore](#step--confirm-or-restore))
8. Security Notice ([Security Notice](#security-notice-honest-safety-boundary))
9. Chats List ([Chats List](#chats-list-home--chats-tab))
10. Search ([Search](#search-client-side-only))
11. Contacts / New ([Contacts / New Chat](#contacts--new-chat))
12. DM Chat ([DM Chat Screen](#dm-chat-screen))
13. Attachment sheet ([Attachment sheet](#attachment-sheet))
14. Pinned messages ([Pinned messages screen](#pinned-messages-screen))
15. Forward target picker ([Forward target picker](#forward-target-picker))
16. Group Chat ([Group Chat Screen](#group-chat-screen))
17. Live Voice Room ([Live Voice Room Screen](#live-voice-room-screen))
18. Contact Profile ([Contact Profile](#contact-profile--safety-number-verification))
19. Safety Number ([Safety Number screen](#safety-number-screen))
20. Shared media ([Shared media screen](#shared-media-screen)) — not built
21. Create Group ([Create Group flow](#create-group-flow))
22. Group Info ([Group Info screen](#group-info-screen))
23. Edit Group ([Edit Group screen](#edit-group-screen-owneradmin))
24. Voice Rooms list ([Voice Rooms list](#voice-rooms-list-voice-rooms-tab))
25. Create Voice Room ([Create Voice Room flow](#create-voice-room-flow))
26. Voice Room Info ([Voice Room Info screen](#voice-room-info-screen))
27. Voice Room invite picker ([Voice Room invite picker](#voice-room-invite-picker))
28. Saved Messages ([Saved Messages](#saved-messages))
29. Settings home ([Settings](#settings-settings-tab--home))
30. Edit Profile ([Edit Profile](#edit-profile))
31. Security settings ([Security settings](#security-settings))
32. Appearance ([Settings](#settings-settings-tab--home))
33. Recovery-secret replacement ([Security settings](#security-settings))
34. Safety-number review ([Security settings](#security-settings))
35. About ([Settings](#settings-settings-tab--home))
36. Diagnostics ([Diagnostics](#diagnostics))
37. Linked Devices ([Linked Devices](#linked-devices))
38. Add Device ([Add Device flow](#add-device-flow))
39. Global dialogs/sheets/menus ([Global Dialogs, Sheets & Menus](#global-dialogs-sheets--menus))
