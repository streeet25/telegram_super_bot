"""Offline release-image check: YouTube upgrades must not replace other runtimes."""
import json
import os
from pathlib import Path
import subprocess


def output(*command, env=None):
    return subprocess.check_output(command, text=True, env=env, timeout=15).strip()


assert output('yt-dlp', '--version') == '2026.10.26'
assert output('yt-dlp-youtube', '--version') == '2026.11.23'
code = """
import importlib.metadata, json, yt_dlp, yt_dlp_ejs
print(json.dumps({'version':importlib.metadata.version('yt-dlp'),
 'ejs_version':importlib.metadata.version('yt-dlp-ejs'),
 'path':yt_dlp.__file__, 'ejs_path':yt_dlp_ejs.__file__}))
"""
original_env = dict(os.environ)
original_env.pop('PYTHONPATH', None)
original = json.loads(output('/opt/venv/bin/python', '-c', code, env=original_env))
youtube = json.loads(output('/opt/venv/bin/python', '-c', code,
                            env=dict(original_env, PYTHONPATH='/opt/youtube-packages')))
assert original['version'] == '2026.10.26'
assert original['path'].startswith('/opt/venv/')
assert youtube['version'] == '2026.11.23' and youtube['ejs_version'] == '0.8.0'
assert youtube['path'].startswith('/opt/youtube-packages/')
assert youtube['ejs_path'].startswith('/opt/youtube-packages/')
node = '/opt/venv/lib/python3.11/site-packages/playwright/driver/node'
assert int(output(node, '--version').lstrip('v').split('.')[0]) >= 22
assert '--ignore-no-formats-error' in output('yt-dlp-youtube', '--help')
assert Path('/opt/app/ytdlp_plugins/videomorph/yt_dlp_plugins/extractor/videomorph_twitter.py').is_file()
assert Path('/opt/app/ytdlp_plugins/videomorph/yt_dlp_plugins/extractor/videomorph_threads.py').is_file()
print('PASS: pinned YouTube runtime, EJS and Node available; original yt-dlp/plugins retained')
