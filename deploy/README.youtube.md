# Isolated YouTube release build

Choose a new candidate tag (do not overwrite a retained release); for example run
`python3 deploy/build_youtube.py --tag videomorph:youtube-igshare-20261207`
from a checkout containing the reviewed source. Docker must use the local daemon
that has the retained `videomorph:instagram-429-20261122` release. The builder
verifies its exact image ID before and after building; a missing/mismatched base
is a hard stop. Do not use an unrelated remote builder: it cannot access this
private local base unless the verified release is deliberately made available.
Destination tags must use `videomorph:youtube-<release>`; reserved base tags and
ambiguous registry aliases are rejected before any Docker operation.

The helper copies only the explicit source allowlist into a temporary context;
`.env`, cookie jars, Git metadata and production state are never included.
It downloads the two official wheels with SHA-256 verification, then builds with
network disabled. `--wheelhouse /path/to/wheels` reuses already downloaded wheels;
pip still validates their locked hashes during installation. The temporary
context is removed automatically. BuildKit receives a named base image reference,
not a bare local image ID interpreted as a Docker Hub repository/tag.
The wheel downloader runs as the calling user's effective UID/GID, so it can
access the private mode-0700 staging directory without elevated capabilities.

YouTube uses `yt-dlp-youtube`: yt-dlp `2026.11.23`, required EJS `0.8.0`, and the
parent's supported Node runtime. Python packages are installed only under
`/opt/youtube-packages`; the shared `/opt/venv` and original `yt-dlp` stay untouched.
The parent also pins ffmpeg, Ruby, Telegram gems and other Python dependencies.

The upstream fix is documented in the
[2026.11.23 release](https://github.com/yt-dlp/yt-dlp/releases/tag/2026.11.23)
and [YouTube challenge issue 18123](https://github.com/yt-dlp/yt-dlp/issues/18123).
No automatic runtime update or remote JavaScript component download is enabled.

The current checkout also packages Instagram's single-probe downloader, cooldown
messages and loopback regression test. Use the source commit recorded in
`DEPLOYMENT.md` when reproducing an earlier release.
This command only builds. Run the offline suite, runtime smoke, download-only live
checks, independent verifier and built-in Code Review before deployment. Push the
reviewed source first; follow `DEPLOYMENT.md` for state backup, pinned launcher,
systemd rollout, health checks and rollback without restoring stale state.
