# Production deployment

The production bot is on `root@2.24.29.59` in the Docker container
`videomorph-production`. The host was supplied by the owner and verified on
2026-11-01: `videomorph.service` is enabled/running and Telegram `getMe` confirms
`VideoMorph_bot`. The active release is described below.

The previous host `root@5.61.91.77` was rechecked on 2026-11-01: its service is
inactive/disabled, with no bot container or `bot.rb` process. Do not start that
retired instance or update its credentials; the active consumer is on `2.24.29.59`.

## Active release — silent YouTube duration skips (2026-12-14)

`videomorph:youtube-silent-20261214` is pinned as
`sha256:fc7f38751d9475a48fd894b6258bb12c2a44152d82a754ec9b06f80b16767262`.
All 16 build inputs match `d0d51fa3b878f73d738d7b8f6fb6bf5ce39f53c0`,
verified on GitHub main before rollout. YouTube videos confirmed over 300 seconds
are skipped without a reply, including in mixed batches and after the file check.
Exactly 300 seconds remains eligible. Unknown duration and access errors are
still reported.

The image passed 278 Ruby tests, 36 Python tests and nine smoke checks.
Both anonymous YouTube probes required sign-in. With a disposable copy of
the normal cookie jar, the Shorts control downloaded as a 37.227-second
H.264/AAC MP4. The 2,836-second example needed one probe, no media download
and no reply attempt. No test messages were sent to Telegram.

The service started at 14:49:15 UTC with the bot, media workers and feed ready,
no startup errors or automatic restarts, the same environment and mounts, and
seven valid JSON stores. The pre-cutover launcher, private snapshots and reports
are in `/etc/videomorph/runtime-backups/youtube-silent-20261214T144914Z/`.

## Previous release — Instagram share downloads (2026-12-07)

`videomorph:youtube-igshare-20261207` is pinned as
`sha256:a3e7a12bfc71fbda0e02e0a7f89d8cf4560fa768a62827b885cd43aa7a36a56f`.
Its 16 release inputs match source commit `524ac500e1dcba5dfef74356a7d54937d457b29f`,
pushed to GitHub main before the service switched.
The 28 offline checks passed (277 Ruby tests, 36 Python tests and nine smokes),
including one post fetch, quality fallback, and stopping on a manifest, media
or split-track fragment 429. Cookies and production state were not mounted.

The reported share URL returned HTTP 429 on the first anonymous request at
18:24 UTC on an earlier candidate; its video was not verified. A separate
control Reel also returned 429 at 18:32 and 18:48 UTC. At 19:45 UTC, that same
control Reel downloaded on the production host: one metadata probe, followed
by a download from those metadata without reopening the post. The file was a
55.403-second, 38,896,334-byte H.264/AAC MP4. No account cookies were used and
no Telegram test message was sent. Do not rotate credentials on 429.

After an independent verifier cleared the live-check blocker, the service
started on the new image at 19:51:42 UTC. The bot, media workers and feed were
ready; bot identity, environment, mounts and all seven JSON stores were
preserved. Private pre-cutover backups, the approval manifest and reports
are in `/etc/videomorph/runtime-backups/instagram-share-20261207T195141Z/`.

## Previous release — YouTube extraction and metadata diagnostics (2026-12-04)

`videomorph:youtube-fix-20261204`, pinned as
`sha256:f81275d3f43e41452b8eb242445c81131d609c72331a19d6dd86f518bfea558a`,
contains source commit `616c6a59fb9cef265d6df3a4acd8223f8e817ee1`, pushed to
GitHub before deployment. It layers the reviewed YouTube files and a separate,
hash-locked yt-dlp `2026.11.23` / EJS `0.8.0` installation over the retained
Instagram cooldown image below. YouTube uses `yt-dlp-youtube`; the original
yt-dlp `2026.10.26`, other providers' plugins/dependencies and Node `v24.21.0`
remain unchanged. See [the reproducible build instructions](deploy/README.youtube.md).

The reported Shorts `XNFV7z2G_Ew` reproduced the old extractor's JavaScript
`addOnDisposeCallback` failure, leaving only storyboard formats. The pinned
YouTube update fixes that upstream incompatibility. Metadata probes now tolerate
missing formats only to inspect duration/access information; actual downloads
never use that relaxation. Known durations over 300 seconds are rejected before
media download. Unknown/nonfinite duration and live/archive streams remain
blocked, and the downloaded file's duration is checked again. Specific access,
CAPTCHA/challenge and rate-limit failures get useful YouTube explanations;
failed YouTube probes/downloads log classified reasons, not raw signed URLs.

The final immutable image passed 272 Ruby tests, 36 Python tests, six native
Telegram serialization smokes, one real yt-dlp/ffmpeg merge smoke and one runtime
isolation smoke: 27 commands, no failures/skips, no network or production-state
mounts in the offline suite. Independent `task_verifier` approval and built-in
Code Review were obtained before rollout. All review findings were fixed and the
affected changes rechecked; the final review had no blocking findings. Additional
independent checks covered ten duration/access priority combinations and
`YTDLP_FORMAT=best`. No Telegram test messages or announcements were sent.

The final image downloaded the exact Shorts from the production server as a
37.227-second, 2,797,380-byte H.264/AAC Telegram-ready MP4. The long example
`m5nuau0ZH4s` (2836 seconds) was rejected with the five-minute message after one
metadata probe and zero media downloads. Both checks cleaned up their temporary
files and used only a private disposable cookie copy, never writable bot state.
This verifies downloading/conversion, not a real Telegram upload or universal
availability of all YouTube videos.

Rollout succeeded at `2026-12-04 13:33:30 UTC`. Private snapshots of the seven
state files, credentials, environment and launcher, plus the approval manifest,
test/live/review/verifier reports and rollback-capable rollout script are retained
at `/etc/videomorph/runtime-backups/youtube-fix-20261204T133329Z/`.
The atomic launcher update preserved bot identity, environment, cookie/state
mounts and all seven valid JSON stores. Source hashes matched all 12 reviewed
build inputs. Service, media workers and feed were ready with exactly one feed
enable event, no startup error markers and `NRestarts=0`. The existing 45-second
metadata timeout, privacy/publication controls and pending-update policy were
not changed.

Rollback may pin the retained Instagram cooldown image below and restart through
systemd. No state migration/restoration is needed; never overwrite newer user
activity with old snapshots. That rollback removes this YouTube runtime fix.

## Previous release — Instagram HTTP 429 cooldown (2026-11-22)

`videomorph:instagram-429-20261122`, pinned as
`sha256:c9d93832831b23bcbc661b2e744a44bf11b7fe7e751e42069cc054940ee6390b`,
adds source commit `f2eae3e` to the feed-retry image below. The commit was pushed
to GitHub before deployment. Dependencies, environment, cookies, mounts and all
seven state files were preserved. yt-dlp remains `2026.10.26`; the existing
45-second metadata timeout was not changed by this release.

The reported reel `Df-ezO_x6yP` logged HTTP 429 from Instagram, repeated requests
for different formats, then HTTP 400 during authenticated fallback. An explicit
Instagram 429 now stops format, cookie and legacy fallback immediately and
removes partial files. A thread-safe, monotonic, process-local 120-second cooldown
is shared across media workers and checked before metadata and format attempts.
Incoming links do not extend it; new observed 429 responses do. Already in-flight
requests may complete. Other providers are unaffected. Users see the remaining
pause and must resend afterwards: no sleeping worker, queued replay or automatic
publication is added. Restart resets this in-memory cooldown.

The final image passed 240 Ruby tests, 33 Python tests, six native Telegram
serialization smokes and one real yt-dlp/ffmpeg merge smoke in 25 commands, with
network disabled and no production-state mounts. Regression coverage includes
metadata/download/authenticated 429, no cookie/legacy fallback, partial-file
cleanup, shared worker state, expiry without extending the pause and unaffected
other providers. No real Telegram test messages or announcements were sent.

The exact reported URL downloaded locally without cookies using yt-dlp
`2026.10.26` (13.04 seconds, 3,358,878 bytes). The candidate's isolated server-side
check still received 429: exactly one failed metadata command, no download
attempt and no authenticated fallback, with the new 120-second pause message.
That check used a private temporary copy of the cookie jar and sent nothing to
Telegram. Successful downloading from the production server is **not confirmed**;
this release prevents excess retries, not Instagram's restriction itself, and
does not establish that the configured authenticated session is valid.

Rollout succeeded at `2026-11-22 11:28:20 UTC`. Private state/environment/cookie/
launcher snapshots and sanitized test/live-check/rollout reports are retained at
`/etc/videomorph/runtime-backups/instagram429-20261122T112819Z/`.
Post-start checks confirmed the same bot, environment and mounts, all seven valid
JSON state files and matching source hashes. Service, media workers and feed were
ready, with one feed enable event, no startup error markers and `NRestarts=0`.

Rollback may pin the retained feed-retry image below and restart through systemd.
No state migration or snapshot restoration is needed; preserve newer activity.
That rollback removes the Instagram 429 cooldown and restores the excess retries.

## Previous release — recover feed startup after network failures (2026-11-19)

`videomorph:feed-retry-20261119`, pinned as
`sha256:14816631ed01a20f75e782a9f0aad6d92fd769359304cad857867c01d8864f9c`,
adds source commit `aa0fa63` to the YouTube image below. The commit was pushed to
GitHub before deployment. Dependencies, environment, cookies, mounts and all
seven state files were preserved.

Diagnosis on November 19 confirmed that the November 18 process logged
`Video feed disabled: Faraday::TimeoutError` at `18:38:33 UTC`. Its `/privacy`
reply said the feed was disabled; the channel target, state and administrator
permissions were still valid. The old one-shot initializer never retried after
that transient failure, so per-video publication controls disappeared.

The feed now initializes in one background worker on a dedicated HTTP connection
with 20-second request and 5-second connection timeouts. Network failures and
429/5xx responses retry with 5–300 second exponential backoff, respecting longer
Telegram `retry_after` values. `/privacy` distinguishes pending reconnection from
a permanent disablement. Invalid state, missing permissions and permanent API
rejections fail closed without a state reset. Once ready, the existing store and
publisher are retained: ambiguous sends still become `uncertain`, never retried
by the startup supervisor. Links received without feed context during an outage
are not backfilled; resend them after recovery for new publication buttons.

The final image passed 226 Ruby tests, 33 Python tests, six native Telegram
serialization smokes and one real yt-dlp/ffmpeg merge smoke without network or
production-state mounts. The new native smoke simulates a timeout, 503 and 429,
then verifies real Telegram types, recovered `/privacy` and button attachment,
preserved opt-outs/bans/published receipts, and no unauthorized publication or
reset on corrupt state. No real Telegram test messages or announcements were sent.

Rollout succeeded at `2026-11-19 12:43:38 UTC`. Private snapshots and sanitized
rollout, suite and health reports are retained at
`/etc/videomorph/runtime-backups/feed-retry-20261119T124337Z/`.
Post-start `getMe` confirmed the same bot; service, media workers and feed were
ready. The new process logged exactly one feed enable event, no connection retry
was needed on this healthy start, and startup/polling-conflict markers were absent
with `NRestarts=0`. Runtime source hashes matched the commit. Temporary build and
test files were removed after verification. The prior image and backup remain.

Rollback may pin the retained YouTube image below and restart through systemd.
No state migration or snapshot restoration is needed; never overwrite newer
activity with old state. That image retains the one-shot initialization bug.

## Previous release — YouTube up to five minutes and reaction routing (2026-11-06)

`videomorph:youtube-5min-20261106`, pinned as
`sha256:df7469c3d93c0cca9d3d00aa54a77da903331184e2b9c9eb1f44168897d54c3b`,
contains source commit `9a628e7` and the previously prepared reaction fix
`74af374`. GitHub SSH authentication as `streeet25` worked again on November 6;
all pending commits were pushed before deployment. Dependencies, environment,
credentials, mounts and all seven state files were preserved.

YouTube watch, short-share, Shorts and embed links use the existing download and
publication pipeline. Only individual videos are selected, with a hard ceiling
of 300 seconds checked in metadata and again against the downloaded file.
Unknown duration fails closed; overlong videos are rejected, not trimmed. Existing
live-stream restrictions, upload compression and download resource limits remain.
Equivalent YouTube links share a stable video-ID dedup key compatible with old
Shorts receipts. In-message variants merge before consent, with minus winning.
Privacy, buttons, 30-second delay, moderation and anonymous feed publication are
unchanged. Unavailable YouTube videos return a visible explanation, not the
text-only Twitter silent-skip behavior.

The final image passed 216 Ruby tests, 33 Python tests, five native Telegram
serialization smokes and one real yt-dlp/ffmpeg merge smoke with no network or
production state. No real Telegram test sends or announcements were performed.
Live download verification is **not successful yet**: the public test ID
`BaW_jenozKc` was unavailable, and the public short video `jNQXAC9IVRw` returned
YouTube's sign-in/bot-confirmation requirement from this server. These checks used
no cookies and sent nothing to Telegram. No YouTube credentials were installed;
Instagram cookies were not modified. Obtain an authorized YouTube cookie file
and keep it separate from Instagram before claiming a verified live download.

Rollout succeeded at `2026-11-06 10:16:29 UTC`. Private snapshots, suite results
and sanitized rollout/health reports are retained at
`/etc/videomorph/runtime-backups/youtube-5min-20261106T101628Z/`.
Post-start `getMe` confirmed the same bot. Service, media workers and feed were
healthy, with no startup/polling-conflict markers and `NRestarts=0`; the effective
300-second YouTube limit, 49 MiB upload limit and new update subscription were
verified in the running image. The current task's temporary build/check files
were removed after verification; the earlier reaction preparation is retained.

Rollback may pin the retained upload413 image below through systemd. No state
migration or restoration is needed; do not replace newer user activity with an
old snapshot. The old client inherits Telegram's last `allowed_updates` filter;
do not reset pending updates. That rollback removes regular YouTube handling.

## Preparation history — reaction/update routing (2026-11-04)

Local source commit `74af374` prevents edited-message and reaction updates from
re-entering the ordinary message handler. `TelegramUpdateClient` subscribes to
new messages, channel/business messages and callbacks, and also filters pending
updates locally while advancing their offsets. Genuine text/URL edits do not
start a new download; the user must send a new message. Callback payloads remain
eligible even when their nested message has an `edit_date`. No state migration,
history replay or pending-update reset is involved.

Candidate `videomorph:reaction-routing-20261104` is
`sha256:044cb56df3e2b29ec5d4119a88413be597b18519fd4baafe27744333f862ae65`.
Its isolated build and test report are retained at
`/root/videomorph-reaction-u73wnd9a/{build,checks}` on `2.24.29.59`.
All 204 Ruby tests, 33 Python tests, five native Telegram serialization smokes
and the real yt-dlp/ffmpeg merge smoke passed with no network or production-state
mounts. The new smoke reproduces the old edited-message route and checks reactions,
removal/count updates, metadata edits without `edit_date`, restart, new messages,
photos, callbacks and polling offsets. No test sends or announcements were made.

This candidate was not deployed independently: on November 4 both SSH identities
were rejected, HTTPS lacked credentials and the connected GitHub account had
read-only access. No production restart occurred that day. Its code was pushed
and deployed together with YouTube support on November 6, as recorded above.

## Previous release — upload size / HTTP 413 protection (2026-11-01)

`videomorph:upload413-20261101`, pinned as
`sha256:13844c562c2199d03a8b52a4ccdbad16a643050e9ab827faccd4e1f0d8c90eea`,
adds source commit `9960c87` on top of the GIF release below. The commit was
pushed before rollout. Dependencies, cookies, environment and all seven state
files were preserved; yt-dlp remains `2026.10.26`.

The public API upload limit now has a safe 49 MiB ceiling, including with the
existing environment value `YTDLP_MAX_FILESIZE_MB=96`. Lower positive limits are
respected. Oversized singles are compressed before upload. A structured Telegram
or HTTP 413 allows exactly one further, smaller encode and upload attempt;
ambiguous timeouts and unrelated errors are never retried. Only confirmed sends
enter history and feed controls. Original and compressed fingerprints remain
available for deduplication. Repeated size rejection returns a plain explanation,
not the raw API error. Albums are not automatically retried or split. GIF manual
publication, privacy choices, clean captions and all earlier behavior are retained.

The candidate passed 204 Ruby tests, 33 Python tests, four native Telegram
serialization smokes and one real yt-dlp/ffmpeg merge smoke without network or
production state. The new smoke uses real multipart serialization, a stubbed 413
response and real ffmpeg to verify a smaller retry, exactly-once history/feed
effects, cleanup and no timeout retry. No Telegram test sends or announcements
were performed.

The reported Instagram reel `De_3fLgR-DS` downloaded successfully as a
7,692,939-byte, 73.794-second, 406×720 H.264/AAC MP4. Its original failed upload
size was not logged; the reported live 413 was not reproduced and its exact
cause remains unconfirmed. A simulated 413 on this downloaded file produced one
3,495,258-byte, 270×480 Telegram-ready retry file. This was a download/compression
check only, not an actual Telegram upload.

Rollout succeeded at `2026-11-01 14:00:38 UTC`. Private pre-release snapshots and
the sanitized result are retained in
`/etc/videomorph/runtime-backups/upload413-20261101T140037Z/`. Post-start `getMe`
confirmed the same bot; the service, workers and feed were healthy, with no startup
or polling-conflict markers and `NRestarts=0`. Runtime source hashes matched the
commit, and the live effective upload cap was verified as 49 MiB. The existing
environment value did not need changing. The temporary test/build directory and
downloaded test media were removed after verification.

Rollback can pin the retained GIF image below and restart through systemd; it
understands the same state schema, so no state migration or snapshot restoration
is needed. That older image does not clamp the legacy 96 MiB setting: explicitly
use `YTDLP_MAX_FILESIZE_MB=49` if rolling back. Do not restore old state over newer
user activity. Older pre-GIF images still require the downgrade precautions below.

## Previous release — Twitter GIF animations (2026-11-01)

`videomorph:twitter-gif-20261101`, pinned as
`sha256:4eecad3fd6a9b8886adca8ee804df253b1ac6499ae8b8258c9c0fa6b6db0002b`,
adds source commit `9846095` on top of the Twitter text-only image below. The
commit was pushed before deployment. Dependencies, environment, credentials and
the existing seven state files were preserved; yt-dlp remains `2026.10.26`.

Twitter's native `animated_gif` media type now survives extraction as a per-entry
marker. The bot sends these silent MP4s through `sendAnimation`, including manual
channel publication by animation file ID. Ordinary unmarked GIFs stay private
until **Опубликовать в Побочку** is pressed, even after general consent or restart.
`+` retains immediate explicit one-off permission; `-` retains exclusion until an
explicit later button click. Mixed batches preserve order, with animations sent
individually and only adjacent ordinary videos grouped into albums. GIF IDs do
not enter video-album history. Deduplication, bans, clean captions and preferences
are unchanged. Follow the GIF downgrade precautions under runtime notes below
before rolling back to a pre-GIF image.

The final candidate passed 195 Ruby tests, 33 Python tests, three native Telegram
serialization smokes (including multipart GIF upload, actual Animation callback
types and anonymous file-ID publication) and the real yt-dlp/ffmpeg merge smoke.
These checks used no external network or production state; no live GIF URL was
provided, and no test messages or announcements were sent to Telegram.

An initial post-start validation assertion triggered a rollback; the exact failed
assertion was not retained. The old service was confirmed healthy before retrying
with environment/mount comparisons independent of enumeration order. Final
rollout succeeded at `2026-11-01 13:27:18 UTC`. Its private backup and sanitized
result are in `/etc/videomorph/runtime-backups/twitter-gif-20261101T132718Z/`.
The earlier attempt's backup `twitter-gif-20261101T132333Z` is also retained.
Post-start `getMe` confirmed the same bot identity; service, worker and feed startup
were healthy, with no startup/polling-conflict markers and `NRestarts=0`. All six
runtime source hashes matched the committed files. No old state was restored.

## Previous release — Twitter text-only posts (2026-11-01)

`videomorph:twitter-text-20261101`, pinned as
`sha256:b392e9028f6bda18e9cc2d494898aa13fa71048cff3c80374204aeca4cea9214`,
adds source commit `be88b38` on top of the retained Instagram anonymous-first
image below. The commit was pushed before rollout. No dependency or environment
changes were made; yt-dlp remains `2026.10.26`.

The Twitter extractor now removes ordinary external-link fallback and article
preview cards from a copy of fetched tweet metadata. Confirmed text/photo-only
posts therefore use the existing silent no-video path, instead of following an
article URL and reporting an extraction error. Native videos/GIFs, player cards,
own-before-quoted ordering, credentials and Twitter extractor arguments are
preserved. API/access failures, timeouts and genuine extraction errors remain
visible. The official version-pinned Twitter source reproduces the article-link
fallback in offline fixtures; the user's exact failing tweet URL was not supplied.

The final candidate passed 184 Ruby tests, 31 Python tests, both native Telegram
serialization smokes and the real yt-dlp/ffmpeg merge smoke, without network or
production state. The Twitter CLI test verifies actual plugin selection, not
`--list-extractors` (which exits before plugin loading in this yt-dlp version).

The launcher digest was replaced atomically after stopping the old service.
Seven state files, environment, cookies, container user and mounts were preserved.
The private pre-release backup is
`/etc/videomorph/runtime-backups/twitter-text-20261101T123018Z`.
After restart, `getMe` confirmed `VideoMorph_bot`; the service, media workers and
feed were ready, with no startup/polling-conflict markers. Runtime source hashes
matched the committed files. No Telegram test sends or announcements were made.
Rollback targets the retained Instagram image below; do not restore old state
over newer user activity. The temporary build directory was removed; the private
backup and previous release image remain available.

## Previous release — Instagram anonymous-first (2026-11-01)

`videomorph:instagram-anonymous-20261101`, pinned as
`sha256:c1992410029366016bf8f915d9c4282d26c7a1dc2e0c2f9b5f915ce155701a91`,
contains source commit `fd862cf`, the previously prepared format-selector fix,
and `yt-dlp[default]==2026.10.26`. The source commit was pushed before rollout.
The complete offline suite passed: 179 Ruby tests, 18 Python tests, two native
Telegram serialization smokes, and the real yt-dlp/ffmpeg merge smoke.

Instagram now attempts extraction/download without account cookies and without
external yt-dlp configuration, then retries once with configured cookies on an
extraction failure. Successful public downloads never open the cookie jar. Safety
stops (timeouts, duration/size limits including yt-dlp's successful filesize skip)
and confirmed posts without video do not retry. A known audience restriction
survives an uninformative authenticated HTTP 400. `media_errors.rb` must be included
alongside `config.rb` and `ytdlp.rb`; other providers still catch the same base
error types. No state schema, publication policy, credentials or account settings
were changed; no announcements or test Telegram sends were performed.

The launcher was switched atomically after stopping the old container. The seven
state files, environment and cookie file were preserved; environment, mounts and
Telegram identity were checked after restart. The root-only pre-release backup is
`/etc/videomorph/runtime-backups/instagram-anonymous-20261101T120756Z`.
For rollback, pin the retained clean-caption image below and restart through
systemd; do not restore old state over newer user activity.

Live download-only checks in the candidate succeeded anonymously for
`De6RRGNtKMa` (12 seconds, 1440x2560, 9,924,285 bytes) and `Db8NHvWo46E`
(41 seconds, 1080x1920, 20,779,050 bytes). `DaDAth8giB6` remained audience-restricted
after both public and authenticated attempts; this is reported clearly, not
claimed fixed. Cookie-copy hashes were unchanged for anonymous successes.
After rollout, the exact `De6RRGNtKMa/?vrfl=...` link was also downloaded through
the running production image: 12 seconds, 1440x2560, Telegram-ready MP4, no
authenticated retry and no cookie-copy changes. The service and workers were
ready, the feed initialized successfully, and no startup/polling-conflict markers
were present. The temporary build directory was removed; both release images and
the private rollback backup remain.

## Format-fix preparation history

On 2026-10-27, an offline candidate was built on the old host `5.61.91.77` as
`videomorph:formats-ytdlp20261026-candidate-20261027`, digest
`sha256:426fa440f1da722384b4859fd89ba98aed4cbf3b5039964511b04a5ec0b1318f`.
It contains the shared format-selector fix and
[`yt-dlp[default]==2026.10.26`](https://github.com/yt-dlp/yt-dlp/releases/tag/2026.10.26),
upgraded from 2026.08.19; the image still runs as `10001:10001`.
The complete offline suite passed against both yt-dlp versions: 162 Ruby tests,
18 Python tests, two native Telegram serialization smokes and one real
yt-dlp/ffmpeg merge smoke, all without network access or production state.

The regression reproduces failure of the old selectors when only separate video
and audio tracks exist. The corrected selectors merge both into MP4 and reject
audio-only formats, following the official
[format-selection rules](https://github.com/yt-dlp/yt-dlp/blob/2026.08.19/README.md#format-selection).
The user's specific URL for the 2026-10-27 format error has not been supplied or
verified. That preparation did not change any live service, launcher, cookies or
state. Its selector fix and yt-dlp update are now included in the active release
above. Do not replace the active image with this older candidate, which lacks the
anonymous-first behavior.

## Verified active runtime

- Application code inside the container: `/opt/app`
- Persistent bot state: `/var/lib/videomorph` on the host, mounted at the same path
- Cookies file: `/etc/videomorph/cookies/cookies.txt` on the host, available at `/run/videomorph/cookies.txt` inside the container
- The cookies directory is mounted read-write because yt-dlp updates its cookie jar. Keep the file mode `0600`, owned by the container user `10001:10001`.
- Supervisor: `videomorph.service`, which runs `/usr/local/libexec/videomorph-run.py`
- The launcher pins the active image by digest. The immediate rollback target is `videomorph:youtube-igshare-20261207`, digest `sha256:a3e7a12bfc71fbda0e02e0a7f89d8cf4560fa768a62827b885cd43aa7a36a56f`. Restore only the launcher from the December 14 backup and restart through systemd; leave current state, environment and cookies in place. This restores the duration reply without losing the Instagram single-probe downloader.
- Older downgrades are not the immediate rollback target: `videomorph:feed-retry-20261119` additionally loses the Instagram cooldown; `videomorph:youtube-5min-20261106` also lacks feed reconnection. Upload413 and GIF images additionally lack regular YouTube handling; GIF needs the upload-cap precaution recorded above. Older Twitter-text/Instagram/clean-caption images do not support animation publication: follow the GIF downgrade precautions below before using them. Pre-button images additionally require the unpublished-control migration.

The clean-caption release no longer appends publication status to video captions,
including after publication, cancellation, consent or a duplicate result. Controls
and callback feedback remain; album status stays in separate reply messages.
Telegram's HTTP 400 "message is not modified" during refresh is a harmless no-op;
other UI failures remain logged. Existing captions are cleaned only when their
controls are refreshed, with no startup history sweep, data migration or broadcast.

The bundled directory `/opt/app/ytdlp_plugins/videomorph/yt_dlp_plugins/extractor/`
contains `videomorph_threads.py` and `videomorph_twitter.py`. Preserve it in the
image, not just Ruby files. Threads and Twitter calls explicitly enable it through
`--plugin-dirs`; each plugin only matches its own provider. Threads uses public
preview data without the Instagram cookie jar. Twitter preserves its existing
cookies and `--extractor-args twitter:...` settings, while skipping text/article
links instead of attempting to download an unrelated external page. Real access
and network failures remain visible. Verify with `/opt/venv/bin/python
/opt/app/test/threads_extractor_test.py` and `twitter_extractor_test.py` (the system
Python does not include yt-dlp), the Ruby tests and both Telegram smoke tests.
The supplied `katia_lok/DeWshaKHBhY` post downloaded as a 12-second 720×1280 MP4
in the candidate without Telegram sends. No data migration or announcement is
part of this release; preserve all existing state, privacy settings and receipts.

Once the active production host and polling ownership are confirmed, use
`systemctl restart videomorph.service` to restart production. Do not manage the
container lifecycle directly: the launcher uses `docker run --rm`, and systemd
may recreate a stopped container. Changes copied into a running container are not
persistent; deploy a validated image and update the launcher's pinned digest.

Twitter GIF support adds optional `media_type: "animation"` to feed control jobs;
missing `media_type` still means video. Keep this field across restarts so queued
manual GIF publications use `sendAnimation`, not `sendVideo`. Unmarked animations
stay `awaiting_choice` with no general-consent link or automatic timer. For a
rollback to a pre-GIF image, stop the service, privately back up state, cancel
unfinished animation jobs and expire their controls before restarting: the old
publisher cannot send animation file IDs correctly, and its old controls must
not re-queue them. Preserve all already-published history and other jobs. Never
replace current state with an older snapshot to perform this downgrade.

Photo-post state is saved as `/var/lib/videomorph/photo_history.json` (mode `0600`)
when the first photo is received. Preserve this file alongside the existing runtime
state when deploying. It contains private Telegram file IDs and captions, not image
downloads. Never put runtime state into an image or a Git commit.

The anonymous feed is enabled with `VIDEO_FEED_CHANNEL=@pobo4ka_ink` in
`/etc/videomorph/environment`. It covers new successful group downloads and
private-chat downloads only after that user's consent. `/privacy` disables all
of a user's publications until they opt back in. Keep `/var/lib/videomorph/video_feed.json`
(mode `0600`, owner `10001:10001`) in private state backups: it contains the durable
queue, deduplication keys, moderation mapping, bans and privacy choices. Never
reset it on restart. The startup line `Video feed enabled:` confirms initialization;
`Video feed disabled:` means fail-closed initialization and requires investigation.
Do not call `getUpdates` alongside production, and do not seed the feed from old
media history. Validate serialization with offline smoke tests; channel rights
can be checked read-only. Changes to the public channel need scoped authorization.

Deduplication aliases and the `duplicates_skipped` counter live in `video_feed.json`.
Keep the existing file on rollout: its published-video keys are the baseline for
future duplicate suppression. The publisher rechecks queued items against known
aliases immediately before sending. This update does not delete existing posts.
Visual signatures are optional, versioned fields in the same jobs; older state
remains compatible. The visual index is built from newly delivered media, with
no historical download/backfill. On an authorized exact repeat, an old record
without a signature can be enriched. Retain original exemplars and all privacy
choices/bans. Run `ruby test/video_fingerprint_test.rb` in the candidate image;
it generates local fixtures and tests re-encoding, resizing and edge cropping.
It requires the existing ffmpeg/ffprobe, not network access or new packages.

First-link consent requests are stored in the same state file and include a
submitter-bound token with a 24-hour expiry. Successfully delivered initial
videos wait as `awaiting_consent`; approval of their specific prompt releases
them without re-downloading. Existing preferences/bans and generic old buttons
retain their meaning. The rollout does not recover or republish videos discarded
by the previous version; affected users can resubmit their original link once.

Per-link `+` permissions persist as `one_off` with a privacy revision; an absent
field preserves the old default behavior. `-` items have no feed context and are
never queued. A new explicit global off revokes pending one-off permissions,
even when the default was already off. No deployment changes existing choices.

Per-video button records use optional `control_*` fields on feed jobs. Unmarked
auto-publications start their 30-second window only after control attachment is
confirmed; `control_ready: false` fails closed after an interrupted attachment.
Preserve all fields on restart. `awaiting_choice` records are private, expire in
24 hours and are excluded from public deduplication. Existing state/history is
not backfilled. No announcement command is part of this release or its startup.
For rollback to a pre-button image, stop the service and conservatively change
unpublished control jobs (`queued`, `failed`, `awaiting_consent`, `awaiting_choice`)
to `opted_out` before starting the old image: it does not understand the new
attachment gate. Keep sent/uncertain history, preferences, bans and receipts.

The user-authorized private link-control announcement is an explicit maintenance
command, not part of startup: from `/var/lib/videomorph`, run
`bundle _2.6.7_ exec ruby /opt/app/scripts/announce_link_controls.rb` for a read-only
recipient-count preview, adding `--send` only to send the approved update.
Preserve `/var/lib/videomorph/link_controls_announcement.json` (0600, 10001:10001)
alongside other private state backups; it prevents duplicate announcements.
Interrupted/ambiguous deliveries are not automatically retried. It never sends
to groups or the feed channel and does not alter user privacy preferences.

New photo entries include the original Telegram message timestamp (`sent_at`, Unix
seconds). Existing undated entries are preserved without guessing their dates; use
plain/count commands for them. "Today" uses UTC+3, regardless of the host timezone.
Group photos are now collected without a mention when Telegram delivers them. Photos
ignored by an older version must be resent; changing the image does not replay history.

For cookie updates, stop the service first, back up the cookie jar outside the
mounted directory with root-only access, replace only the requested provider's
cookies, and preserve other providers' entries. Replace the file atomically in
the same directory with the permissions above, then start the service. Instagram
cookie backups are stored in `/etc/videomorph/cookie-backups` on the host. Verify
an actual download through the application's downloader, without sending test
messages to user chats.

The 2026-11-01 Instagram cookie rotation was applied on `2.24.29.59`: eight new
Instagram cookies (including `sessionid`) replaced six old Instagram entries;
all 101 non-Instagram cookie rows were preserved byte-for-byte during the update.
The runtime file remains `0600`, owned by `10001:10001`. The root-only backup is
`/etc/videomorph/cookie-backups/cookies-before-instagram-20261031T222522Z-a24322.txt`
(the filename uses UTC). The service was stopped only for the atomic replacement
and then started; `getMe` and active/running status were verified. No code/image,
feed preferences, or state were changed, and temporary credential copies were
removed locally and remotely.

A download-only verification through the running image's Ruby downloader, using
a private temporary cookie copy, succeeded for Instagram `Db8NHvWo46E`: 41 seconds,
720x1280, 7,690,375 bytes, Telegram-ready MP4. No Telegram messages were sent.
The older `DecRcFkx6hh` link still returned HTTP 400 during metadata extraction;
that individual link is not claimed fixed by this credential update.

Never store the bot token, API credentials, or cookies in this repository. Preserve the
container environment and both mounts whenever replacing the production container.
