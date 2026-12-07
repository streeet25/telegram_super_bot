"""Build from a verified local release with a secret-free, temporary context."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

BASE_TAG = 'videomorph:instagram-429-20261122'
BASE_ID = 'sha256:c9d93832831b23bcbc661b2e744a44bf11b7fe7e751e42069cc054940ee6390b'
FILES = (
    'README.md',
    'lib/telegram_instwitter_bot/youtube.rb', 'lib/telegram_instwitter_bot/ytdlp.rb',
    'lib/telegram_instwitter_bot/media_errors.rb', 'lib/telegram_instwitter_bot/ytdlp_rate_limit.rb',
    'test/youtube_video_test.rb', 'test/ytdlp_download_test.rb', 'test/youtube_runtime_smoke.py',
    'test/youtube_build_test.py', 'test/ytdlp_rate_limit_test.rb', 'test/instagram_share_smoke.py',
    'deploy/Dockerfile.youtube', 'deploy/requirements-youtube.txt', 'deploy/yt-dlp-youtube',
    'deploy/build_youtube.py', 'deploy/README.youtube.md',
)
WHEELS = ('yt_dlp-2026.11.23-py3-none-any.whl', 'yt_dlp_ejs-0.8.0-py3-none-any.whl')


def image_id(name):
    return json.loads(subprocess.check_output(['docker', 'image', 'inspect', name]))[0]['Id']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--tag', required=True)
    parser.add_argument('--wheelhouse', type=Path, help='Optional previously downloaded official wheels')
    args = parser.parse_args()
    # A narrow destination namespace cannot alias or overwrite the retained base.
    if not re.fullmatch(r'videomorph:youtube-[A-Za-z0-9_][A-Za-z0-9_.-]{0,118}', args.tag):
        raise SystemExit('Destination must be videomorph:youtube-<release>; retained base tags are forbidden')
    if image_id(BASE_TAG) != BASE_ID:
        raise SystemExit('Base image mismatch; do not build against an unverified release')
    source = Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory(prefix='videomorph-youtube-build-') as directory:
        context = Path(directory)
        for relative in FILES:
            src, dst = source / relative, context / relative
            if not src.is_file() or src.is_symlink():
                raise SystemExit('Missing or symlinked build input: ' + relative)
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dst)
        wheels = context / 'wheelhouse'
        wheels.mkdir()
        if args.wheelhouse:
            for filename in WHEELS:
                shutil.copyfile(args.wheelhouse / filename, wheels / filename)
        else:
            subprocess.run([
                'docker', 'run', '--rm', f'--user={os.geteuid()}:{os.getegid()}', '--cap-drop=ALL',
                '--security-opt=no-new-privileges:true', '--memory=768m', '--cpus=1',
                '--mount', f'type=bind,src={context},dst=/staging',
                '--entrypoint', '/opt/venv/bin/python', BASE_ID, '-m', 'pip', 'download',
                '--no-cache-dir', '--no-deps', '--only-binary=:all:', '--require-hashes',
                '-r', '/staging/deploy/requirements-youtube.txt', '-d', '/staging/wheelhouse',
            ], check=True)
        # pip verifies the wheel hashes inside the build, including copied wheels.
        subprocess.run([
            'docker', 'build', '--network=none', '--pull=false',
            '--build-arg', f'BASE_IMAGE={BASE_TAG}',
            '-f', str(context / 'deploy/Dockerfile.youtube'), '-t', args.tag, str(context),
        ], check=True)
        if image_id(BASE_TAG) != BASE_ID:
            raise SystemExit('Base tag changed during build; candidate must not be deployed')
        hashes = {name: hashlib.sha256((context / name).read_bytes()).hexdigest() for name in FILES}
        print(json.dumps({'image': image_id(args.tag), 'base_image': BASE_ID, 'source_hashes': hashes}))


if __name__ == '__main__':
    main()
