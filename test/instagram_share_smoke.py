"""Regression for reopening an Instagram share URL. Loopback only; no account or Telegram."""
import collections
import http.server
import os
from pathlib import Path
import subprocess
import tempfile
import threading


RUBY = """
require_relative 'lib/telegram_instwitter_bot/config'
require_relative 'lib/telegram_instwitter_bot/runtime_helpers'
require_relative 'lib/telegram_instwitter_bot/ytdlp'
require_relative 'lib/telegram_instwitter_bot/media_jobs'
begin
  path = download_instagram_video(ARGV.fetch(0))
  raise 'expected media 429' unless ARGV[1] == 'ok'
  raise 'invalid video' unless telegram_ready_mp4?(path)
  codecs = probe_media_streams(path).fetch('streams').map { |s| s['codec_name'] }
  raise 'lost video or audio' unless codecs.sort == %w[aac h264]
rescue YtdlpRateLimited
  raise if ARGV[1] == 'ok'
  begin
    download_instagram_video(ARGV.fetch(0))
    raise 'cooldown should stop the next request'
  rescue YtdlpRateLimited
  end
ensure
  cleanup_media_path(path)
end
"""


def main():
    counts = collections.Counter()
    with tempfile.TemporaryDirectory(prefix='ig-share-smoke-') as directory:
        video_path = Path(directory) / 'fixture.mp4'
        subprocess.run(['ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'color=s=64x64:r=10:d=1',
                        '-f', 'lavfi', '-i', 'sine=duration=1', '-c:v', 'libx264', '-pix_fmt',
                        'yuv420p', '-c:a', 'aac', str(video_path)], check=True, timeout=20)
        video = video_path.read_bytes()

        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, *_args):
                pass

            def do_GET(self):
                counts[self.path] += 1
                if self.path in ('/share/ok', '/share/limited', '/share/segments', '/share/manifest') and counts[self.path] == 1:
                    key = self.path.rsplit('/', 1)[1]
                    fallback = '<source src="/media/unused.mp4" type="video/mp4">' if key == 'manifest' else ''
                    body = (f'<html><head><title>Fixture</title></head><body><video controls>'
                            f'<source src="/{key}.mpd" type="application/dash+xml">'
                            f'{fallback}</video></body></html>').encode()
                    status, kind = 200, 'text/html'
                elif self.path in ('/ok.mpd', '/limited.mpd', '/segments.mpd'):
                    key = self.path[1:-4]
                    location = (('<SegmentList timescale="1" duration="1">'
                                 + ''.join(f'<SegmentURL media="/seg/{i}.mp4"/>' for i in (1, 2, 3))
                                 + '</SegmentList>') if key == 'segments' else f'<BaseURL>/media/{key}.mp4</BaseURL>')
                    audio = '' if key != 'segments' else (
                        '<AdaptationSet mimeType="audio/mp4"><Representation id="audio" bandwidth="16000" codecs="mp4a.40.2">'
                        '<SegmentList timescale="1" duration="1">'
                        + ''.join(f'<SegmentURL media="/audio/{i}.m4a"/>' for i in (1, 2, 3))
                        + '</SegmentList></Representation></AdaptationSet>')
                    body = (f'<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" '
                            f'mediaPresentationDuration="PT{3 if key == "segments" else 1}S"><Period><AdaptationSet mimeType="video/mp4">'
                            f'<Representation id="video" bandwidth="64000" codecs="avc1.42001E" width="64" height="64">'
                            f'{location}</Representation></AdaptationSet>{audio}</Period></MPD>').encode()
                    status, kind = 200, 'application/dash+xml'
                elif self.path in ('/media/ok.mp4', '/seg/1.mp4', '/seg/3.mp4') or self.path.startswith('/audio/'):
                    status, kind, body = 200, 'video/mp4', video
                elif self.path.startswith('/share/') or self.path in ('/media/limited.mp4', '/seg/2.mp4', '/manifest.mpd'):
                    status, kind, body = 429, 'text/plain', b'Too Many Requests'
                else:
                    status, kind, body = 404, 'text/plain', b'Not found'
                self.send_response(status)
                self.send_header('Content-Type', kind)
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        with http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                for key in ('ok', 'limited', 'segments', 'manifest'):
                    post = '/share/' + key
                    url = f'http://127.0.0.1:{server.server_port}{post}'
                    env = dict(os.environ, TELEGRAM_BOT_TOKEN='000:offline', VIDEO_FEED_CHANNEL='',
                               YTDLP_FORMAT='', YTDLP_COOKIES_FILE='', YTDLP_COOKIES_FROM_BROWSER='',
                               NO_PROXY='127.0.0.1', no_proxy='127.0.0.1', ENABLE_INSTAGRAM_LEGACY_FETCH='0')
                    proc = subprocess.run(['bundle', '_2.6.7_', 'exec', 'ruby', '-e', RUBY, url, key],
                                          cwd=Path(__file__).resolve().parents[1], env=env,
                                          capture_output=True, text=True, timeout=60)
                    if counts[post] != 1:
                        raise AssertionError(f'{post}: expected one page GET, saw {counts[post]}')
                    if key == 'segments':
                        if [counts[f'/seg/{i}.mp4'] for i in (1, 2, 3)] != [1, 1, 0]:
                            raise AssertionError(f'fragment retry/skip: {counts}')
                        if any(p.startswith('/audio/') for p in counts):
                            raise AssertionError(f'audio requested after video fragment 429: {counts}')
                    elif key == 'manifest':
                        if counts['/manifest.mpd'] != 1 or counts['/media/unused.mp4']:
                            raise AssertionError(f'manifest 429 bypassed: {counts}')
                    elif counts[f'/media/{key}.mp4'] != 1:
                        raise AssertionError(f'expected a single video GET: {counts}')
                    if proc.returncode:
                        raise RuntimeError(proc.stderr + proc.stdout)
            finally:
                server.shutdown()
                thread.join(timeout=2)
    print('PASS: one page GET, valid H.264/AAC; complete and segmented downloads stop on the first 429')


if __name__ == '__main__':
    main()
