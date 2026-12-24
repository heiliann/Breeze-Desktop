# Breeze Desktop


A native SwiftUI speech workstation for Apple Silicon. Enter text, synthesize speech locally with Breeze TTS 2 and route playback to a selected output without changing the macOS default. Online chat is optional and sends prompts to the configured provider.

## Try it on macOS

Requires macOS 14+, Swift 6, Python and an Apple Silicon Mac. From the repository root:

~~~sh
python3 -m venv .venv
.venv/bin/python -m pip install -r voice-webui/requirements.txt 'mlx-audio==0.6.3' huggingface_hub
bash scripts/build-desktop.sh
open "dist/Breeze Desktop.app"
~~~

Select the workspace containing `.venv` and `models`. Import a compatible model or download one through the app. The [8-bit model](https://huggingface.co/mlx-community/Breeze-TTS-2-mlx-8bit) is distributed separately and subject to its own terms. Start with a short sentence in **朗读文本**. The first synthesis loads the model.

## How playback works

- A local Python service starts on a loopback port. SwiftUI manages synthesis and playback separately.
- A 10 ms RMS window and adaptive thresholds identify silence. The processor shortens internal pauses longer than 0.8 seconds while preserving the beginning and end. Processing failures fall back to the original audio.
- Cancelling a countdown invalidates the pending task. Callbacks check the task ID before starting playback.

## Tests

Run `bash scripts/test-desktop.sh` from the root for Swift and Python tests. For a manual check, start a delayed playback, switch clips before the timer expires and confirm only the selected clip plays.

Model weights, private recordings, generated audio and credentials are excluded. Use only voices you have permission to use.
