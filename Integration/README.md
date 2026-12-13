# Open Generative AI prompt import

Bring a local copy of your video prompts into MAS Studio, review them, then choose the local render settings and reattach any reference frames. This adapter reads JSON from the [Open Generative AI desktop and web studios](https://github.com/Anil-matcha/Open-Generative-AI/tree/03160dc4748417dee03d06c7d3bbf73873aac294). The code for the [Open-Higgsfield fork](https://github.com/Autom8AI/Open-Higgsfield-AI) was unavailable during verification. Compatibility with that specific fork remains untested.

## Try the example

From the repository root, use Python 3.9 or newer. Only the standard library is needed.

```sh
python3 -I -B Integration/import_oga.py Integration/examples/video_history.json
python3 -I -B Integration/import_oga.py Integration/examples/settings.json
python3 -I -B Integration/test_import_oga.py -v
```

The first example gives two editable prompts, beginning with a kingfisher taking flight. The second gives one bell shot. Both fixtures are original synthetic examples.

## Supported files

Supply one of these JSON values as a regular file. The upstream formats are internal state and job settings. There is no dependency on an upstream project export button.

| File | Imported fields | Verified source |
| --- | --- | --- |
| Video Studio history | A newest-first JSON array of entries with a model name and prompt. MAS presents the oldest first, keeping repeated takes. | [Desktop history writer](https://github.com/Anil-matcha/Open-Generative-AI/blob/03160dc4748417dee03d06c7d3bbf73873aac294/src/components/VideoStudio.js#L1078-L1085) and [local video entry](https://github.com/Anil-matcha/Open-Generative-AI/blob/03160dc4748417dee03d06c7d3bbf73873aac294/src/components/VideoStudio.js#L1335-L1354) |
| Video Studio saved state | A JSON object with a `localHistory` array in the same format. A distinct current `prompt` is appended after the history. | [Saved state](https://github.com/Anil-matcha/Open-Generative-AI/blob/03160dc4748417dee03d06c7d3bbf73873aac294/packages/studio/src/components/VideoStudio.jsx#L1411-L1437) and [ordering](https://github.com/Anil-matcha/Open-Generative-AI/blob/03160dc4748417dee03d06c7d3bbf73873aac294/packages/studio/src/components/VideoStudio.jsx#L2068-L2072) |
| Wan2GP video run settings | One `settings.json` object containing a supported video `model_type` and a `prompt`. An image-conditioned job adds a reminder to select the reference locally. | [Settings writer](https://github.com/Anil-matcha/Open-Generative-AI/blob/03160dc4748417dee03d06c7d3bbf73873aac294/electron/lib/wan2gpLocal.js#L125-L132) and [video catalog and field mapping](https://github.com/Anil-matcha/Open-Generative-AI/blob/03160dc4748417dee03d06c7d3bbf73873aac294/electron/lib/wan2gpCatalog.js#L34-L138) |

Model names identify the source format. Imported settings never select a renderer, execute a workflow, open a media file or start a generation. Review the prompt text itself for private details before sharing. The adapter ignores other fields, including media locations, seeds, negative prompts, render dimensions and account data. It reads only the selected file and never looks up browser storage or contacts a service.

The input limit is 1 MiB of UTF-8 JSON, 30 history items plus one current draft and 3,000 characters per prompt. Empty prompts are skipped with a warning. Unsupported documents, duplicate JSON keys, malformed prompts and empty results produce an error. The CLI emits a single JSON object containing `source`, `shots` and `warnings` to standard output. Each shot contains only `title` and `prompt`. Errors exit with status 2 and a short message on standard error.

## Apple Silicon video

[Upstream’s desktop engine table](https://github.com/Anil-matcha/Open-Generative-AI/blob/03160dc4748417dee03d06c7d3bbf73873aac294/README.md#L185-L195) assigns local video to a Wan2GP machine with CUDA or ROCm. MAS can keep the prompts on the Mac and use its own Metal video worker. [The stable-diffusion.cpp Wan guide](https://github.com/leejet/stable-diffusion.cpp/blob/da52b0f2ccd6310d0466acc3add1402bdde4d3ed/docs/models/wan.md#L131-L158) documents the FastWan 2.2 three-step preset. A locally generated shot can differ substantially from the original provider’s output.

For future comparison, [MLX-Video](https://github.com/Blaizzy/mlx-video/blob/87db56a51758fefb748a359b90a5283bb8ba4837/README.md#L18-L39) documents Wan 2.2 and [LTX-2-MLX](https://github.com/dgrauet/ltx-2-mlx/blob/fb838fbdde30b8f93b6bdf27099528946181c524/README.md#L3-L38) documents LTX-2.5. Each requires a compatible model pack, separate license review and a measured test on the target machine. Neither is required or installed by this importer.

## Export from the desktop

**Export Wan2GP settings** invokes the [original upstream catalog and builder](https://github.com/Anil-matcha/Open-Generative-AI/blob/03160dc4748417dee03d06c7d3bbf73873aac294/electron/lib/wan2gpCatalog.js) through macOS JavaScriptCore. The [vendored module](Upstream/wan2gpCatalog.js) and [MIT license](Upstream/LICENSE) are unmodified. Their Git blob IDs are `1283105d05d7b8ed8f7604f93050bfe43e4fb09c` and `84757c5a0a50431775311bfe496c780d67e87baf`. Swift checks the SHA-256 of the bundled module at runtime. Prompts are function arguments. The app does not evaluate imported text as code.

The export targets Wan2GP's vertical `wan2gp:wan22-t2v` model. It carries the effective prompt, seed, frame count and upstream resolution. Image references, local model paths and credentials are excluded. The receiving 14B engine and local 5B renderer use different weights. The desktop smoke test verifies the builder and import round trip. Running a separate Wan2GP server is outside this test.
