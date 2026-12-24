"""Compare an exported Breeze WAV with an independently captured BlackHole WAV."""

import argparse
import subprocess

import numpy as np

RATE = 8000


def decode(path):
    pcm = subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", path, "-ac", "1", "-ar", str(RATE),
        "-f", "f32le", "-",
    ])
    return np.frombuffer(pcm, dtype="<f4").astype(np.float64)


def verify(source, capture):
    if len(source) < RATE * 2 or len(capture) < len(source):
        raise ValueError("源音频须至少 2 秒，录音须覆盖完整播放")
    if not np.isfinite(source).all() or not np.isfinite(capture).all():
        raise ValueError("音频包含无效采样")
    size = 1 << (len(capture) + len(source) - 2).bit_length()
    correlation = np.fft.irfft(
        np.fft.rfft(capture, size) * np.fft.rfft(source[::-1], size), size
    )[len(source) - 1:len(capture)]
    offset = int(np.argmax(np.abs(correlation)))
    aligned = capture[offset:offset + len(source)]
    peak = np.max(np.abs(source))
    if peak < 0.01:
        raise ValueError("源音频过于安静")
    active = []
    for begin in range(0, len(source), RATE // 10):
        ref = source[begin:begin + RATE // 10]
        recorded = aligned[begin:begin + len(ref)]
        energy = np.linalg.norm(ref)
        if energy < 0.015 * np.sqrt(len(ref)) * peak:
            continue
        active.append(begin)
        recorded_energy = np.linalg.norm(recorded)
        score = abs(np.dot(ref, recorded)) / (energy * recorded_energy) if recorded_energy else 0
        if score < 0.75 or recorded_energy < 0.05 * energy:
            raise ValueError(f"{begin / RATE:.2f} 秒处的有效信号缺失或不匹配")
    if not active or active[-1] - active[0] < RATE:
        raise ValueError("源音频需要覆盖首尾和中间的有效信号")
    return offset / RATE, len(active)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source")
    parser.add_argument("capture")
    args = parser.parse_args()
    try:
        offset, windows = verify(decode(args.source), decode(args.capture))
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"回环验证失败：{error}\n")
    print(f"回环验证通过：起点 {offset:.3f} 秒，{windows} 个有效信号窗口全部匹配")


if __name__ == "__main__":
    main()
