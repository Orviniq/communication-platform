# Attachments

## Security model

The server stores an encrypted, exactly bucket-padded byte stream under an unguessable
capability ID. The attachment key, original name, MIME type, dimensions, checksum, and
caption exist only inside end-to-end encrypted message content.

Possession of the capability permits any authenticated full-scope account to download
the ciphertext, so capability IDs are treated as secrets and never logged, included in
analytics, copied into diagnostics, or exposed in notification previews.

## Phase 1: direct chats (ADR-089)

*Accepted 2026-10-11; built over five prompts on `frontend-dm-attachments`.* Attachments work
in a direct chat and in Saved Messages. A group chat gets none in this phase: its paperclip opens
the attachment sheet with the "not built" notice. The rules below are binding client behaviour;
ADR-089 holds the reasons, the rejected alternatives and the Android sources.

1. **Pickers.** No picker package. The application's own Android code
   (`AttachmentChannel.kt`) starts system intents: the photo picker,
   `MediaStore.ACTION_PICK_IMAGES`, on API 33 and later and on API 30 to 32 with R extension 2
   or more, else `Intent.ACTION_GET_CONTENT` with `image/*`; `Intent.ACTION_OPEN_DOCUMENT` with
   `*/*` for a file; `MediaStore.ACTION_IMAGE_CAPTURE` into a `FileProvider` URI in the private
   cache for the camera. The application asks for no permission and declares no `CAMERA`
   permission, because a declared and refused one makes the capture intent fail with a
   `SecurityException`.
2. **Copy.** The chosen content is copied on a worker thread into
   `secure_attachment_cache/outgoing/<random id>/<safe name>`, counting the bytes, and the copy
   stops at the byte limit Dart gives: the largest plaintext that fits the largest bucket both the
   deployment and the crypto protocol hold (`attachmentPlaintextLimit`). The name and the size
   come from `OpenableColumns` and the type from the content resolver; the declared size is never
   what lets a copy through. Dart does not trust the type: `safeMimeType` decides it, and
   `safeAttachmentName` the name.
3. **Photo processing.** Photo and Camera re-encode the picture: the EXIF orientation is applied
   once, the longest side is at most 2048 px and the picture is never enlarged, it is drawn on
   opaque white, and it is written as a JPEG of quality 82 with no metadata, which removes the
   location and the camera data. A GIF stays unchanged. File sends the exact bytes. A picture the
   device cannot decode is refused, with the advice to send it as a file.
4. **Send.** One attachment per message. A preview step shows the picture or the file name, the
   size, the upload size, today's remainder and a caption of at most 1,024 characters; the
   descriptor's authenticated metadata stays at or below 4,096 bytes. Send starts an upload job.
   The jobs live in memory and one upload runs at a time: a job encrypts, uploads, then calls
   `sendAttachments`, which commits the message, and the outgoing copy becomes this device's
   cached copy. A tray above the composer shows each job with Cancel, Retry and Discard. A process
   death drops the jobs, so in this phase the retention *Send pipeline* asks for below holds for
   the life of the process only; the durable queue that would carry it across a restart is
   deferred.
5. **Allowance.** An upload whose bucket is larger than today's remainder is refused before a
   byte is sent. The preview step states the remainder, and a `quota_exceeded` refusal states when
   the UTC day turns, in local time.
6. **Receive.** A received attachment shows as "not downloaded", with its name and its size. A
   tap downloads it, one download at a time, then verifies and decrypts it. A ready picture shows
   inline, decoded at a bounded size; a ready file or picture opens a details sheet with Open, Save
   and Share. No download starts without a tap.
7. **Open, Save and Share.** The native side accepts only a regular file whose canonical path is
   inside `secure_attachment_cache/plain/`, applies its MIME allowlist, and refuses anything else.
8. **Cache.** Decrypted files go to `secure_attachment_cache/plain/<random id>/<safe name>`. The
   `attachments` row holds the random id and an expiry. An entry expires 7 days after its last
   open, the cache holds at most 256 MiB and evicts the least recently opened entry first, and an
   evicted, expired or missing entry returns to "not downloaded". The native wipe deletes the
   private cache at logout and at revocation.
9. **Persisted states.** Of the values 0 to 8 the CHECK of `attachments.transfer_state` allows,
   the client persists only `queued` (meaning "not downloaded"), `ready` and `expired`. Each other
   state lives in memory. The schema does not change.
10. **Projection.** An attachment row keeps its state, its cache id and its expiry when its
    message is written again. The rows go when the message is deleted for everyone or for me, or
    when an id leaves the message. A message with an attachment and no caption shows the file name
    as its Chats list preview.

Not in this phase: group chats, the Shared media screens, thumbnails, automatic download, a
durable upload queue and video (video follows in *Phase 2: video*).

## Phase 2: video (ADR-097)

*Accepted 2026-10-19; built in one prompt on `frontend-dm-video`.* A direct chat and Saved
Messages send a video. A group chat still sends no attachment (ADR-089 D1). The wire format does
not change.

1. **Picker.** The Photo option, **Photo or video**, starts `MediaStore.ACTION_PICK_IMAGES` with
   no type where the device has the photo picker, which offers pictures and videos; elsewhere
   `Intent.ACTION_GET_CONTENT` with `*/*` and `EXTRA_MIME_TYPES` of `image/*` and `video/*`.
2. **Copy.** `copyAndProcess` re-encodes only a picture that is not a GIF. A video of an allowed
   type is copied as its exact bytes under its own name, counted against the same byte limit,
   and answered as a `file`.
3. **Types.** `video/mp4`, `video/webm`, `video/3gpp` and `video/quicktime` are on the three
   type lists, which stay equal: `safeMimeType`, the allowlist of the descriptor and
   `safeShareMime`. A video of another type from the photo picker is refused as a picture that
   cannot be read; from the File option it travels as `application/octet-stream`.
4. **Media kind.** A video is `file`, with its real type and no dimensions.
5. **Tile.** A `file` with a video type draws the video icon and says "Encrypted video"; the
   states and taps are those of any attachment. Open hands the file to the system player. No
   in-app player, thumbnail or inline playback.
6. **Limits.** The 64 MiB bucket limit (about 63.98 MiB of video), the 256 MiB daily allowance,
   one upload at a time, uploads lost with the process, and the server's 120 seconds for an
   upload. A video over the limit is refused with the sentence that names the largest size.

Not verified on a phone (ADR-097).

## Remaining §8 file-name, metadata, and warning work

Under [`CLIENT_CONTACTS_AND_TRUST.md`](../../../docs/client/CLIENT_CONTACTS_AND_TRUST.md) §8
(audited against `AttachmentChannel.kt` and `AttachmentPreviewSheet`), the following §8
requirements remain unimplemented:

- **Neutral names (§8.1):** Camera captures already use `photo.jpg` (`CAPTURED_PHOTO_NAME`),
  but picked photos still use `jpegName(displayName)` (keeping the original base name),
  and Photo GIF and Photo video picks still keep their provider display names instead of
  `animation.gif` and `video.mp4` / `video.mov` / `video.3gp` / `video.webm`. File picks
  keep their own cleaned display name.
- **Metadata removal and proof (§8.2–§8.3):** Re-encoded photos already strip metadata,
  but `AttachmentChannel.kt` currently copies GIF, ISO BMFF (`MP4`, `MOV`, `3GP`, `M4A`),
  `MP3`, and `PNG` files verbatim. In-place box/time/handler stripping for ISO BMFF (plus
  timed-metadata track detection -> W1), block/chunk stripping for GIF, MP3, and PNG, and
  pre-send verification with `MediaExtractor` (ISO BMFF, MP3) or `ImageDecoder` (GIF, PNG)
  falling back to the unstripped copy with W1 on failure remain to be built.
- **Preview warnings (§8.4):** `AttachmentPreviewSheet`
  (`lib/features/attachments/presentation/attachment_preview_sheet.dart`) does not yet
  display **W1** (file can carry hidden details, plus the extra sentence for images picked
  with File) or **W2** (hidden details removed; name kept) above **Send**.

## Send pipeline

1. User selects a file through a platform picker.
2. Copy/read it through a bounded stream; do not trust extension or declared MIME.
3. Enforce product plaintext limits before encryption.
4. Generate a random 256-bit attachment key.
5. Encrypt with libsodium `secretstream_xchacha20poly1305` using fixed plaintext chunks
   and a final tag.
6. Construct an authenticated encrypted-file header containing protocol version and
   format metadata needed for streaming verification.
7. Add CSPRNG padding so the final uploaded bytes equal the smallest backend attachment
   bucket: 64 KiB, 256 KiB, 1 MiB, 4 MiB, 16 MiB, or 64 MiB.
8. Upload as the single multipart field `blob`.
9. Store the returned capability and size only in protected local state.
10. Send an encrypted attachment descriptor to recipients.

The encrypted descriptor contains capability ID, key, secretstream header, real encrypted
length, plaintext size, media metadata, safe display name, and optional thumbnail. It is
authenticated by the surrounding pairwise message.

If upload succeeds but message send fails, retain the outbox operation until backend TTL
or explicit local cancellation. The backend has no delete endpoint, so UI does not claim
immediate server deletion of abandoned uploads.

### As built (ADR-089 D5, D6, D11)

*Built 2026-10-10, prompt 3 of the phase.* `AttachmentUploads`
(`lib/features/attachments/application/attachment_uploads.dart`) is the upload queue of one
session, one for each `MessagingScope`, composed in `attachment_providers.dart`. The tray and
the preview step are in [DM Chat Screen](../ui/SCREENS.md#dm-chat-screen) and
[Attachment sheet](../ui/SCREENS.md#attachment-sheet).

1. **Pick.** The cache's first sweep runs before the picker opens, and no sweep runs while
   it is open (`AttachmentOutgoingHolds.pickOpen`): nothing holds the copy the picker is
   writing until it answers. The byte limit is `attachmentPlaintextLimit` of the largest
   bucket both `attachment_buckets` and the protocol hold. The copy is held from the answer
   until it is adopted or deleted.
2. **Preview.** The step states the file's length, its bucket, and what is left of today on
   this device's count, and refuses a bucket the deployment does not take or one larger
   than what is left. A caption is trimmed; it has at most 1,024 Unicode scalar values, and
   the authenticated metadata — name, type, width, height, kind and caption, joined by NUL —
   at most 4,096 bytes.
3. **Name.** The descriptor carries the safe name cut to 128 bytes of UTF-8 on whole
   characters (`attachmentDescriptorName`). The protocol reads a name of at most 128 bytes
   and 128 scalar values, in the Rust core and in this client's own reader, while the
   picker's safe name allows 128 characters, up to 512 bytes: a longer name would have been
   refused when the message was encoded, after the upload.
4. **Job.** Send adds an in-memory `AttachmentUploadJob` (`AttachmentUploads.enqueue`, moving
   the copy's hold in `AttachmentOutgoingHolds` out of `_previews`). Jobs live in memory and
   run one at a time, the oldest first (`AttachmentUploads._pump` -> `_run` -> `_attempt`).
   A job:
   1. waits for the cache's first sweep (`AttachmentOutgoingFilesPort.beforeTransfer`);
   2. fails with no network call (`_refusedLocally`) when its bucket is not one the
      deployment publishes (*too large*, no retry) or is larger than today's remainder
      (*allowance spent*, with the next 00:00 UTC);
   3. encrypts the outgoing copy to a temporary file and uploads it
      (`AttachmentTransferService.createAndUpload`), reporting the share encrypted, then
      the share of the request body sent, and retains the returned `AttachmentDescriptor` on
      the in-memory job;
   4. transitions to `AttachmentUploadState.sending` and performs the **first durable
      message commit** by calling `AttachmentMessagePort.send`
      (`SendConversationEvents.sendAttachments` ->
      `PairwiseApplicationFanoutAdapter.commitLocalEcho` ->
      `DriftPairwiseTransportStore.commitLocalEcho`), which commits
      `pairwise_local_applications`, `pending_send_preparations`, and
      `DriftApplicationEventProjector` (`conversations`, `message_events`,
      `stored_application_events`, `messages`, and `attachments` in `queued` state) in one
      Drift transaction before any message network call (ADR-061);
   5. reads the `attachments` row (`DriftAttachmentLocalState.read`), which the commit
      wrote, and calls `_adopt` -> `AttachmentOutgoingFilesPort.adoptOutgoing`
      (`AttachmentFileCache`), moving the outgoing copy into `plain/` as this device's
      cached copy and marking the row `ready` with an expiry seven days on, then removes
      the job from `_jobs` and releases its hold. Should the row be missing, the copy is
      not adopted — adopting it would delete it — and the next sweep deletes it. A test
      through the real send path shows the row is there when `sendAttachments` answers.
   (Until step 4 commits, a process death drops every in-memory job and the next process's
   first sweep deletes the `outgoing/` copy; once step 4 commits, durable outbox preparation
   and delivery proceed from `pending_send_preparations`.)
5. **Failures.** `413 quota_exceeded` is *allowance spent*; `413 payload_too_large` and
   `400 bad_bucket` are *too large*; `503 storage_full` is *storage full*; `429 throttled`
   is *too many transfers*; a transport failure other than a refused certificate is *no
   connection*; anything else, a commit that failed after the upload included, is *failed*.
   A job keeps its descriptor once the upload succeeded, so Retry commits the message
   without uploading again: an upload is not idempotent, and each stores another copy.
6. **Cancel and Discard.** Cancel removes a waiting job at once and stops a running one at
   its next check — between chunks while it encrypts, the request while it uploads, and
   between the steps — and deletes its copy. A job committing its message runs on. Discard
   deletes a failed job and its copy. Bytes that already reached the server stay there
   until they expire.
   **Delete chat** also cancels older jobs for that DM after its local transaction
   commits. The job carries the DM's deletion version. The local echo checks that
   version in its own transaction, so a late upload cannot recreate a deleted chat.
   If the echo committed first, [outbox cancellation](../architecture/SYNC.md#outbox)
   applies. Clear history and Delete for me leave uploads alone. All three actions
   remove affected message cache references for the next sweep (ADR-089 D10).
7. **End of session.** When the session ends (`attachmentSessionActiveProvider`, the rule
   of `voiceSessionActiveProvider`), the queue cancels every job, deletes every copy, a
   preview step's too, and takes no more.
8. **Retry and forward.** `retrySend` re-arms the durable send of a failed message; with
   nothing left to re-arm, an attachment message is sent again with the same descriptors
   and its caption, never the caption alone. Forward sends the descriptors and the caption
   to each target. Neither uploads again, and the server does not copy an upload, so a
   forwarded attachment expires on the date of the first send. An attachment message
   carries no reply reference.

The retention the paragraph above asks for holds for the life of the process: a process that
dies drops its jobs, and the user sends again (ADR-089, Consequences).

## Receive pipeline

*Corrected 2026-10-07 (server ADR-0020):* this section said Web downloads used blob URLs,
a download disposition, an allowlist of inline image and audio formats, and timely URL
revocation. There is no Web client: the server serves no browser surface, and the
client's web target was removed on 2026-09-08 ([The web target](../STATUS.md#the-web-target)).

1. Validate the descriptor and bucket before allocating.
2. Download ciphertext as a stream; development direct-to-Daphne empty-body behavior is
   not treated as a valid production download. A download of the two largest buckets
   that stops part-way is taken up where it stopped (see *Resuming a download*).
3. Verify and decrypt each secretstream chunk before exposing it.
4. Stop and delete temporary output on any authentication, length, or final-tag failure.
5. Verify authenticated declared length and metadata.
6. Render only through safe, platform-owned decoders with bounded dimensions/resources.

Never open active content directly in the application origin. Android shares files
through a scoped content URI, not a raw path.

### As built (ADR-089 D7, D8, D9)

*Built 2026-10-11, prompt 4 of the phase.* `AttachmentDownloads`
(`lib/features/attachments/application/attachment_downloads.dart`) is the download queue of
one session, one for each `MessagingScope`, composed in `attachment_providers.dart`. The
tiles and the details sheet are in [DM Chat Screen](../ui/SCREENS.md#dm-chat-screen) and
[Attachment sheet](../ui/SCREENS.md#attachment-sheet).

1. **Tap.** No download starts without a tap on a tile. A tap adds a job for that
   attachment id, and a second request for an id that has a job does nothing. Jobs live in
   memory and run one at a time, the oldest first.
2. **Job.** A job:
   1. waits for the cache's first sweep;
   2. reads its row, and stops with no network call when the row is gone (its message was
      deleted) or says `expired`;
   3. downloads, verifies and decrypts the bucket (`downloadAndDecrypt`), reporting the
      share of the bucket fetched, then the share of the plaintext checked, in whole
      percents;
   4. reads its row again, and deletes the decrypted file when the row is gone: the message
      was deleted while the job ran;
   5. hands the file to the cache (`adoptDecrypted`), which moves it to
      `plain/<random id>/<safe name>`, marks the row `ready` with an expiry seven days on,
      then holds the 256 MiB bound.
3. **Which step failed.** `downloadAndDecrypt` answers the step a failure came from: the
   download, or the verification. The transport and the crypto service both answer
   `malformedServerResponse`, so the failure alone could not say whether the bytes never
   arrived whole or arrived and were not the file.
4. **Outcomes.**

   | What happened | The row | The job |
   |---|---|---|
   | finished | `ready`, seven days | leaves |
   | `404`, or an `ETag` that moved: the server copy is gone | `expired` | leaves |
   | the bytes arrived and did not verify | not downloaded | *damaged*, until a retry or a restart |
   | no connection, `429`, `500`, `503`, a token the server refused, a broken length or range | not downloaded | *failed*; a tap retries |
   | the disk, while the file was decrypted | not downloaded | *failed* |
   | cancelled, or the session ended | not downloaded | leaves |

   No decrypted file outlives a job that did not finish. The download's `500` is
   `server_error` and its `503` is `unavailable`, as `backend/openapi.json` lists them for the
   route; both keep the bytes already fetched for the next attempt (ADR-083).
5. **Cancel.** A cancel removes a waiting job at once and stops a running one at its next
   check: the request while it downloads, between two chunks while it verifies. A large
   download's partial bytes stay with the transport, and the next download of the same
   attachment in the session goes on from them.
6. **Open.** Open, Save and Share first ask the queue to open the file: the cache gives it
   and moves its expiry to seven days from now. A file that went missing or expired returns
   its row to "not downloaded", and the sheet says the file is no longer on the phone. An
   inline picture is looked at, not opened: the look moves no expiry and writes nothing.
7. **End of session.** When the session ends (`attachmentSessionActiveProvider`), the queue
   cancels every job and takes no more. Both queues hear the end through the provider
   container rather than through their provider's own `ref.listen`: Riverpod 3 pauses the
   subscriptions of a provider nothing listens to, and a transfer goes on after its chat is
   closed, when nothing does.
8. **The timeline.** A download, an open, an eviction and an expiry write the attachment row
   and not the message. The timeline's query watches the messages, so the page is projected
   again after a write that changed the attachment rows alone; a write that touched both
   tables is one emission, as before.

## Resuming a download

Implemented 2026-10-07 (ADR-083), on the behaviour the
[attachments API](../../../backend/attachments/API.md) documents under **Resuming**. A
download of the two largest buckets, 16 MiB and 64 MiB, takes up where it stopped. Below
them a download starts again from zero: the largest of the rest is 4 MiB, a quarter of the
smallest bucket that resumes, and costs less to fetch again than the bookkeeping costs to
keep.

- **The call.** When a partial file exists for the capability, the request carries
  `Range: bytes=<bytes already written>-` and `If-Range: <ETag of the first answer>`. Only
  a strong tag is kept, because RFC 9110 forbids a weak one in `If-Range`, so an answer
  without one can be downloaded and not resumed.
- **The status.** `206` is accepted beside `200`, and only as an exact continuation:
  `Content-Range: bytes <offset>-<bucket - 1>/<bucket>`. A `200` in answer to a range is the
  whole object, so the partial file is emptied and the answer written from its first byte.
- **The length.** Bytes are counted from the resume offset, and what ends on disk is
  exactly one bucket, however many answers it took to collect.
- **The partial file.** It is kept only while the tag matches. An answer under another tag
  means the retention sweep deleted the object, so the partial file is deleted and the
  attachment reported gone, as a `404` reports it. The file is kept after a dropped
  connection, a cancellation or a refusal, and deleted after a `404`, a `416`, an answer
  that breaks the range or length rule, or a failed write.

The record of a partial download names a capability, so it lives in the transport's memory
and nowhere else: one at a time, replaced by the next download that stops, and lost with the
process. A restart therefore downloads from zero, and the file it leaves stays in the private
cache directory until the first sweep of the next process deletes it, as it deletes every
temporary file of a killed process (see *Caching*).

A development client that talks to the application directly cannot test this. The range
is nginx's work, from the internal location the download redirects to; the application
answers `200` with an empty body and does nothing with `Range`.

## Caching

*Built 2026-10-10 (ADR-089 D8, D9, D10, prompt 2 of the phase). The table, the projection and
the sweeps are in [Local data model](../architecture/LOCAL-DATA.md#attachment-rows-and-decrypted-files).*

- **Where.** Every attachment file lives under `secure_attachment_cache` in the application's
  cache directory, never in shared external storage. The native wipe deletes that directory at
  logout and at revocation. When the platform names no such directory, attachments are not
  available; there is no fallback directory.
- **Layout.** `plain/<cache id>/<safe name>` holds one decrypted, verified file;
  `outgoing/<id>/<safe name>` holds a copy the picker made; `<cache id>.tmp` at the top level
  is a temporary file of encryption or download. A cache id is 32 random lowercase
  hexadecimal characters, so no path holds a capability, and no temporary name holds a display
  name. The safe name is `safeAttachmentName` cut to 255 bytes of UTF-8.
- **Ownership.** `AttachmentFileCache` adopts an outgoing copy after its message is sent, or a
  decrypted temporary file after its download is verified, by moving it under a new cache id,
  and records the cache id and an expiry in the attachment's row in the same step.
- **Bounds.** An entry expires 7 days after its last open; `plain/` holds at most 256 MiB and
  evicts the least recently opened entry first. An evicted, expired or missing entry returns
  to "not downloaded", and a second download fetches it again while the server keeps it.
- **Deletion.** Deleting a message for me or for everyone, or clearing a conversation, deletes
  its attachment rows, and the sweep that follows deletes the files. A message a peer deletes
  for everyone loses its rows at once and its file at the next sweep.
- **Ciphertext.** No ciphertext is cached. A partial download of the two largest buckets is
  kept for a resume within the process (see *Resuming a download*), and the first sweep of the
  next process deletes what a killed one left.
- **Thumbnails.** None are made in this phase (ADR-089, rejected alternatives).

The outgoing copies a sweep keeps are the ones `AttachmentOutgoingHolds` names: each copy of a
preview step and of an upload job. A copy the picker is still writing is not named yet, so the
first sweep runs before a picker opens and a sweep after a deletion does not run while one is
open (*Send pipeline*, as built).

## UI states

*As built 2026-10-11 (ADR-089 D7, D9).* The database keeps three states (`queued`, `ready`,
`expired`); the rest live in memory, with the job that has them. An upload's states are the
tray's (*Send pipeline*, as built): waiting, encrypting, uploading, sending, and failed with
its reason. A received attachment's tile reads its row, what the cache holds and its
download job as one presentation state, `ChatAttachmentTileState`, which is not an
`AttachmentTransferState`: that one's index is what the database stores, and its CHECK
allows nothing past 8.

| Tile state | From | What a tap does |
|---|---|---|
| not downloaded | `queued` and no job; a `ready` row whose picture the cache no longer holds; every value the client never writes | downloads |
| waiting | a waiting job | cancels |
| downloading, n% | a downloading job | cancels |
| verifying, n% | a verifying job | cancels |
| ready | `ready` and no job | opens the details sheet |
| expired | `expired` and no job | nothing; the state says the server no longer keeps the file |
| damaged | a damaged job | nothing; the state says the file did not pass the check |
| failed | a failed job | retries |

A job decides while it exists, because it is the newest thing known. The tile listens to its
own job, so a percent that moves redraws one tile and not its bubble (ADR-064). A transfer's
progress shows only inside the application: no notification carries it. The details sheet states how many days the server keeps the encrypted copy
(`attachment_ttl_days`), and so does the delete dialog of an attachment message.

## Limits and testing

- Reject content that cannot fit the largest bucket after encryption overhead.
- Fuzz headers, chunk boundaries, truncation, reordered chunks, duplicate final tags,
  oversized dimensions, decompression bombs, and malicious filenames.
- Test cancellation/process death at every pipeline stage.
- Test constant bucket sizing and ensure temporary plaintext never survives failure.

*As tested 2026-10-11 (ADR-089, Verified by).* Host tests cover the header vector, malicious
names, types and dimensions, a bucket that is not the smallest, truncated, reordered and
corrupted chunks and a missing final tag, each of which deletes the output, a cancel at each
stage of an upload and a download, the bucket sizes, the resumed download, and a file sent
from one simulated device and opened on another through one in-memory server. Not tested:
a process that dies part-way, beyond the first sweep that deletes what one left; fuzzing;
and decompression bombs, because pictures are decoded by Android code that no host test
runs. Since 2026-10-12 the Rust core's own tests encode and decode messages that carry
descriptors (ADR-089, Not verified).

## API reference

- [Attachments API](../../../backend/attachments/API.md)
