"""No downloads or model changes: simulate the Hugging Face client."""
import importlib.util
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location('download_model', Path(__file__).with_name('download_model.py'))
module = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(module)


class DownloadTests(unittest.TestCase):
    def run_helper(self, directory, fail=False):
        def download(repo, local_dir, revision, max_workers, token):
            self.assertFalse(token)
            self.assertEqual(revision, 'pinned-revision')
            (local_dir / 'partial-cache').write_text('cache')
            if fail:
                raise OSError('simulated disconnect')
            (local_dir / 'config.json').write_text('{}')
        api = SimpleNamespace(model_info=lambda *a, **k: SimpleNamespace(sha='pinned-revision', siblings=[]))
        client = SimpleNamespace(HfApi=lambda **kwargs: api, snapshot_download=download)
        args = ['download_model.py', '--repo', 'mlx-community/Breeze-TTS-2-mlx-4bit', '--destination', str(directory)]
        with patch.dict(sys.modules, {'huggingface_hub': client}), patch.object(sys, 'argv', args), patch.object(module, 'emit'):
            module.main()

    def test_complete_removes_marker(self):
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp)
            self.run_helper(target)
            self.assertFalse((target / '.breeze-downloading').exists())
            self.assertTrue((target / 'config.json').exists())

    def test_failure_keeps_marker_and_retry_completes(self):
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp)
            with self.assertRaises(SystemExit):
                self.run_helper(target, fail=True)
            self.assertTrue((target / '.breeze-downloading').exists())
            self.assertTrue((target / 'partial-cache').exists())
            self.run_helper(target)
            self.assertFalse((target / '.breeze-downloading').exists())

    def test_existing_model_is_never_overwritten(self):
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp)
            original = target / 'config.json'
            original.write_text('original')
            with self.assertRaises(RuntimeError):
                self.run_helper(target)
            self.assertEqual(original.read_text(), 'original')


if __name__ == '__main__':
    unittest.main()
