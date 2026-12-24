#!/usr/bin/env python3
"""Opt-in real inference audit; artifacts remain ignored by Git."""
import argparse
import io
import json
from pathlib import Path
import subprocess
import tempfile
import time
import uuid
import wave
import httpx


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--name', default='audit')
    p.add_argument('--model', default='models/Breeze-TTS-2-mlx-8bit')
    p.add_argument('--ref-audio')
    p.add_argument('--ref-text')
    p.add_argument('--authorized', action='store_true')
    args = p.parse_args()
    if args.ref_audio and (not args.authorized or not args.ref_text):
        p.error('Reference audio requires --authorized and --ref-text')
    root = Path(__file__).resolve().parent.parent
    out = root / 'desktop/test-results'
    out.mkdir(parents=True, exist_ok=True)
    token = str(uuid.uuid4())
    started = time.monotonic()
    with tempfile.TemporaryDirectory(prefix='breeze-audit-') as tmp:
        ready = Path(tmp) / 'ready.json'
        with (out / f'{args.name}.log').open('w') as log:
            process = subprocess.Popen([str(root / '.venv/bin/python'),
                str(root / 'scripts/desktop_service.py'), '--ready', str(ready), '--token', token],
                stdout=log, stderr=log, cwd=root)
            try:
                with httpx.Client(timeout=600) as client:
                    deadline = time.monotonic() + 90
                    while time.monotonic() < deadline:
                        if process.poll() is not None:
                            raise RuntimeError('Service exited; inspect ignored inference.log')
                        if ready.exists():
                            base = f'http://127.0.0.1:{json.loads(ready.read_text())["port"]}'
                            try:
                                r = client.get(base + '/desktop/health', timeout=1)
                                if r.status_code == 200 and r.json()['instance'] == token:
                                    break
                            except httpx.RequestError:
                                pass
                        time.sleep(.15)
                    else:
                        raise RuntimeError('Service readiness timeout')
                    body = {'model': str((root / args.model).resolve()), 'input': '你好，这是桌面版的语音测试。',
                            'instruct': '自然、亲切地说话。', 'voice': 'S0', 'response_format': 'wav', 'stream': False}
                    if args.ref_audio:
                        body.update(ref_audio=str(Path(args.ref_audio).resolve()), ref_text=args.ref_text)
                    response = client.post(base + '/v1/audio/speech', json=body)
                    response.raise_for_status()
                    with wave.open(io.BytesIO(response.content)) as audio:
                        duration = audio.getnframes() / audio.getframerate()
                        assert duration > 0 and audio.getnchannels() > 0
                        result = {'duration_seconds': duration, 'sample_rate': audio.getframerate(),
                                  'bytes': len(response.content), 'elapsed_seconds': round(time.monotonic()-started, 2),
                                  'reference_used': bool(args.ref_audio), 'model': body['model']}
                    (out / f'{args.name}.wav').write_bytes(response.content)
                    (out / f'{args.name}.json').write_text(json.dumps(result, indent=2))
                    print(json.dumps(result, ensure_ascii=False))
            finally:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()


if __name__ == '__main__':
    main()
