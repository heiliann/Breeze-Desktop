#!/usr/bin/env python3
"""User-triggered download. A marker prevents partial models becoming selectable."""
import argparse
import json
import os
from pathlib import Path
import threading
import time

PRESETS = {'mlx-community/Breeze-TTS-2-mlx-4bit', 'mlx-community/Breeze-TTS-2-mlx-8bit', 'mlx-community/Breeze-TTS-2-mlx'}


def emit(status, progress=None, message=None):
    print(json.dumps(dict(status=status, progress=progress, message=message)), flush=True)


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--repo', required=True, choices=sorted(PRESETS))
    p.add_argument('--destination', required=True)
    args = p.parse_args()
    parent = os.getppid()
    def watch_parent():
        while True:
            time.sleep(1)
            if os.getppid() != parent:
                os._exit(1)
    threading.Thread(target=watch_parent, daemon=True).start()
    os.environ.setdefault("HF_HUB_DISABLE_XET", "1")
    from huggingface_hub import HfApi, snapshot_download
    target = Path(args.destination)
    target.mkdir(parents=True, exist_ok=True)
    marker = target / '.breeze-downloading'
    if not marker.exists() and (target / 'config.json').exists():
        # Never overwrite an existing model, even one whose layout needs review.
        raise RuntimeError('Existing model directory: import it or choose a fresh download directory')
    marker.write_text(args.repo)
    parent = os.getppid()
    stopped = threading.Event()
    emit('connecting', 0, '读取文件清单')
    info = HfApi(token=False).model_info(args.repo, files_metadata=True)
    files = {x.rfilename: x.size for x in info.siblings if x.size}
    total = sum(files.values())

    def progress():
        while not stopped.wait(.5):
            if os.getppid() != parent:
                os._exit(1)
            actual = sum(min((target / name).stat().st_size, size) for name, size in files.items() if (target / name).is_file())
            cache = target / '.cache/huggingface/download'
            partial = sum(x.stat().st_size for x in cache.rglob('*.incomplete') if x.is_file()) if cache.exists() else 0
            emit('downloading', min(.99, (actual + partial) / max(1, total)), '下载模型 · 可取消并重试')
    thread = threading.Thread(target=progress, daemon=True)
    thread.start()
    try:
        snapshot_download(args.repo, local_dir=target, revision=info.sha, max_workers=3, token=False)
        marker.unlink(missing_ok=True)
        emit('complete', 1, '下载完成')
    except Exception:
        emit('error', message='下载失败，可重试；已保留下载缓存')
        raise SystemExit(1)
    finally:
        stopped.set()


if __name__ == '__main__':
    main()
