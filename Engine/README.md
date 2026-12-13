# Rendering locally on Apple Silicon

The worker validates files before starting the installed stable-diffusion.cpp CLI. It does not download or replace any runtime. The default installation root is `~/Desktop/MagicAstra`. The paths below are relative to that folder. A custom root is available to the CLI through `--root`.

| Local file | Source |
| --- | --- |
| `Models/MetalRuntime/sd-cli` and `libstable-diffusion.dylib` | [stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp) · tested Apple Silicon runtime from build baf0da0 |
| `Models/Wan-5B/Wan2.2-TI2V-5B-Q4_K_S.gguf` | [Standard Wan 2.2](https://huggingface.co/QuantStack/Wan2.2-TI2V-5B-GGUF) |
| `Models/Wan-5B/FastWan2.2-TI2V-5B-Q6_K.gguf` or a selected file | [FastWan 2.2](https://huggingface.co/PatiPix/FastWan2.2-TI2V-5B-GGUF/tree/8dd948e84ba5342cf3bf1cc0fcb3ce654100a611) |
| `Models/Wan-5B/umt5-xxl-encoder-Q4_K_M.gguf` | [Text encoder](https://huggingface.co/city96/umt5-xxl-encoder-gguf) |
| `Models/Wan-5B/split_files/vae/wan2.2_vae.safetensors` | [VAE](https://huggingface.co/Comfy-Org/Wan-2.2) |
| `Models/Wan-5B/TAE/taew2_2.safetensors` | [TAEHV preview decoder](https://github.com/madebyollin/taehv) |

The exact SHA-256 values are listed in [render.py](render.py). The signed app is tested with this specific set of files. Other builds, including freshly compiled binaries, will have different hashes and require separate verification and a reviewed change to the pins. An existing verified installation is needed for generation. The importer, scene editor, technical audit and assembly with supplied footage work independently.

## Verify a local installation

Connect AC power. Run only one worker at a time. Preflight checks the model and runtime hashes, FFmpeg, power and the renderer process. A dry run also validates output paths and requested settings. Both print newline-delimited JSON.

```sh
/opt/homebrew/bin/python3.13 -I -B Engine/render.py preflight --model standard
/opt/homebrew/bin/python3.13 -I -B Engine/render.py render --model fast --frames 49 --width 384 --seed 1024 --prompt "A blue feather floats down a stream." --output "$PWD/feather.mp4" --dry-run
```

Remove `--dry-run` to generate a real clip. Set `--fast-model` for a non-default FastWan location. Use `--image` with a local absolute reference path for image conditioning. Larger sizes and longer runs need more memory. The tested baseline is 384 × 672 at 16 fps. Higher presets are experimental. Keep the computer plugged in. MAS stops the renderer on power loss, cancellation or timeout. After a render it decodes the video and checks dimensions, duration and frame changes before assigning an output hash.

The optional Hindi synthesizer expects a separately installed Supertonic 3 directory matching `Models/VoiceAudition-Supertonic3.*` with its Python environment, model license, helper, ONNX files and M1 or M3 voice style. Verify those inputs independently before use. See [voice loader](../Sources/local_voice.py) for the layout. Include AI disclosures in public work.

## Full decoding and optional detail restoration

In Motion choose **Full VAE**, or pass `--decoder full` to the renderer for preflight and generation. The full decoder uses 384-pixel tiles with 25% overlap to manage memory. Preview uses the small decoder and remains the default for older projects. Changing the decoder invalidates the earlier generation fingerprint. Check the raw frame quality before attempting restoration.

For the optional second pass use a local Python 3.11+ environment with NumPy and [MLX](https://github.com/ml-explore/mlx) at `~/Desktop/MagicAstra/Engine/.venv/bin/python`. Install the original [general](https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesr-general-x4v3.pth) and [weak denoising](https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesr-general-wdn-x4v3.pth) weight files, under their original names, in `~/Desktop/MagicAstra/Models/Real-ESRGAN`. The application checks both digests before unpacking numerical arrays. It does not execute pickle data. This implementation follows [Real-ESRGAN’s SRVGG architecture](https://github.com/xinntao/Real-ESRGAN/blob/master/realesrgan/archs/srvgg_arch.py). See the [upstream license](https://github.com/xinntao/Real-ESRGAN/blob/master/LICENSE).

```sh
~/Desktop/MagicAstra/Engine/.venv/bin/python -I -B Engine/detail.py --input "$PWD/feather.mp4" --output "$PWD/feather-detail.mp4"
```

Use an upright, square-pixel, single-stream MP4 at a constant 1–60 fps with 2–241 frames. Source width must be 64–512 and height 96–896 in portrait orientation. The worker preserves cadence, uses reflected edge padding, fits the restored clip inside 1080 × 1920 and retains 20% of the scaled original image. It creates a matching review receipt and leaves existing files intact. The edit step handles final framing, narration and caption compositing. Source dimensions in the audit are evidence about enlargement and cannot measure acting quality or face fidelity.
