"""Offline build orchestration regressions; only the external Docker boundary is faked."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('youtube_builder', ROOT / 'deploy/build_youtube.py')
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)


class YoutubeBuildTest(unittest.TestCase):
    def test_reserved_or_ambiguous_destination_is_rejected_before_docker(self):
        # Removing early destination validation would let docker build retag the base.
        for tag in ('videomorph:instagram-429-20261122',
                    'docker.io/library/videomorph:instagram-429-20261122',
                    'library/videomorph:instagram-429-20261122', '--pull=true'):
            with self.subTest(tag=tag), patch.object(sys, 'argv', ['builder', '--tag=' + tag]), \
                    patch.object(builder.subprocess, 'check_output', return_value=json.dumps([{'Id': builder.BASE_ID}]).encode()) as inspect, \
                    patch.object(builder.subprocess, 'run') as run:
                with self.assertRaises(SystemExit):
                    builder.main()
                inspect.assert_not_called()
                run.assert_not_called()

    def test_download_uses_caller_identity_and_private_allowlisted_context(self):
        # Hard-coding UID0 breaks non-root rootful-Docker builds with cap-drop ALL.
        commands, contexts = [], []

        def docker(command, **kwargs):
            commands.append(command)
            if command[:2] == ['docker', 'run']:
                mount = command[command.index('--mount') + 1]
                context = Path(mount.split('src=', 1)[1].split(',dst=', 1)[0])
                contexts.append(context)
                self.assertEqual(context.stat().st_mode & 0o777, 0o700)
                self.assertTrue((context / 'deploy/requirements-youtube.txt').is_file())
                # The shared downloader relies on the updated cooldown classes;
                # the release context must also carry their regression checks.
                for name in ('lib/telegram_instwitter_bot/media_errors.rb',
                             'lib/telegram_instwitter_bot/ytdlp_rate_limit.rb',
                             'test/ytdlp_rate_limit_test.rb', 'test/instagram_share_smoke.py'):
                    self.assertTrue((context / name).is_file(), name)
                self.assertEqual({p.relative_to(context).as_posix() for p in context.rglob('*') if p.is_file()},
                                 set(builder.FILES))
                self.assertNotIn('--privileged', command)
                self.assertIn('--cap-drop=ALL', command)
            else:
                self.assertEqual(command[:2], ['docker', 'build'])
                self.assertIn('--network=none', command)
                self.assertIn('--pull=false', command)

        with patch.object(sys, 'argv', ['builder', '--tag', 'videomorph:youtube-test']), \
                patch('os.geteuid', return_value=1001), patch('os.getegid', return_value=1002), \
                patch.object(builder, 'image_id', side_effect=[builder.BASE_ID, builder.BASE_ID, 'sha256:candidate']), \
                patch.object(builder.subprocess, 'run', side_effect=docker), \
                contextlib.redirect_stdout(io.StringIO()):
            builder.main()
        self.assertIn('--user=1001:1002', commands[0])
        self.assertTrue(all(not context.exists() for context in contexts))

    def test_wrong_base_stops_before_download_or_build(self):
        with patch.object(sys, 'argv', ['builder', '--tag', 'videomorph:youtube-test']), \
                patch.object(builder, 'image_id', return_value='sha256:wrong'), \
                patch.object(builder.subprocess, 'run') as run:
            with self.assertRaisesRegex(SystemExit, 'Base image mismatch'):
                builder.main()
            run.assert_not_called()


if __name__ == '__main__':
    unittest.main()
