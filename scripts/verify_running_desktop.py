#!/usr/bin/env python3
"""Verify the service of an already Finder-launched desktop instance."""
import io
import json
from pathlib import Path
import tempfile
import time
import wave
import httpx


def main():
    root = Path(__file__).resolve().parent.parent
    out = root / 'desktop/test-results'
    out.mkdir(parents=True, exist_ok=True)
    deadline = time.monotonic() + 60
    with httpx.Client(timeout=600, trust_env=False) as client:
        while time.monotonic() < deadline:
            candidates = []
            for file in Path(tempfile.gettempdir()).glob('breeze-*/ready.json'):
                try:
                    port = json.loads(file.read_text()).get('port')
                    if not port:
                        continue
                    base = f'http://127.0.0.1:{port}'
                    health = client.get(base + '/desktop/health', timeout=1)
                    if health.status_code == 200 and health.json().get('ready'):
                        candidates.append(base)
                except (OSError, ValueError, httpx.RequestError):
                    pass
            if len(candidates) == 1:
                break
            time.sleep(.15)
        else:
            raise RuntimeError('Expected exactly one desktop-owned ready service; close extra test instances and retry')
        response = client.post(candidates[0] + '/v1/audio/speech', json={
            'model': str(root / 'models/Breeze-TTS-2-mlx-8bit'),
            'input': '你好，很高兴和你聊天。', 'voice': 'S0',
            'instruct': '日常聊天中的年轻女性，说话自然随意，音色柔和但不过分甜美。像和熟悉的朋友面对面交流，语气真实克制，不使用播音腔。',
            'response_format': 'wav', 'stream': False})
        response.raise_for_status()
        with wave.open(io.BytesIO(response.content)) as audio:
            result = dict(finder_launched_service_ready=True, sample_rate=audio.getframerate(),
                          duration_seconds=audio.getnframes()/audio.getframerate(), wav_bytes=len(response.content))
            assert result['duration_seconds'] > 0
        (out / 'final-finder.wav').write_bytes(response.content)
        (out / 'final-finder-generation.json').write_text(json.dumps(result, indent=2))
        print(json.dumps(result))


if __name__ == '__main__':
    main()
