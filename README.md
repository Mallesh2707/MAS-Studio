# MAS Studio

**A native Apple Silicon workspace for making vertical videos with local models.** Turn a prompt or reference image into a shot, keep alternative takes separate, assemble a narrated cut and verify the exported movie. The editor uses SwiftUI, Python and FFmpeg. Rendering uses stable-diffusion.cpp on Metal. No cloud generation account or hosted inference key is required.

[Episode 09 production results](Docs/Episode-09.md) · [Open Generative AI interchange](Integration/README.md) · [Local renderer](Engine/README.md)

[![Six frames of a kingfisher in motion over water](Docs/Frames.jpg)](Docs/Kingfisher.mp4)

[Watch the local test take](Docs/Kingfisher.mp4) · AI-generated from the first bundled sample prompt on Apple Metal. FastWan 2.2 at 384 × 672, 49 frames, 16 fps, seed 1024. The run took 48.5 seconds on the test Mac. The stills show the raw motion and the imperfect wing and bill detail. The public clip has the same decoded picture as the desktop render with local metadata removed.

## Getting started

Use a recent Apple Silicon Mac with the Xcode command line tools. The current build expects Homebrew Python 3.13 at `/opt/homebrew/bin/python3.13` and `ffprobe` and `ffmpeg` with libass and libx264 in the same folder. The app builds from source and uses an ad hoc local signature. There is no notarized installer.

```sh
sh build.sh
sh Tests/check.sh
open ".build/MAS Studio.app"
```

Choose **Motion → Try sample project** to load two editable prompts with no automatic generation. **Import prompts** reads a selected JSON file. **Export Wan2GP settings** calls the bundled [Open Generative AI](https://github.com/Anil-matcha/Open-Generative-AI/tree/03160dc4748417dee03d06c7d3bbf73873aac294) catalog in JavaScriptCore. It writes a vertical text-to-video settings file for a separate Wan2GP installation. The importer and exporter do not call an online endpoint. [Interchange details and supported inputs](Integration/README.md).

## Version 2.2 · Royal court narration

Open **Scenes**, enable **Cinematic Mythology** and select **Royal court · M3** under **Hindi voice**. Enter up to 300 characters of original Hindi in Devanagari, one spoken beat per line. Choose **Generate local Hindi WAV**. Listen to the new take before setting scene end times. Keep the AI narration disclosure in the finished film.

New projects default to Royal court. It uses the installed Supertonic 3 model and `styles/M3.json`. The stock **M1** and **M3** choices remain available. Older projects keep their saved choice and use M1 if the original file omitted it. Changing the picker leaves the current recording in place until you generate or import another WAV.

## Version 2.1 · Detail and source review

Choose **Full VAE** in Motion to decode a new performance with the original Wan decoder. Existing projects retain Preview until you switch. **Restore detail** runs a local Real-ESRGAN pass on a short, silent portrait clip, saving a new take with its own receipt. Play the new take at full size before choosing **Use take**. Inspect hair, eyes, hands and fine texture through movement. An upscaler can invent contours and smooth skin.

**Source detail** shows the measured resolution and, when a matching edit receipt is available, the original source dimensions and percentage of the moving timeline enlarged. It excludes the cover from that percentage. See [engine setup](Engine/README.md) for dependencies. To check a cut from Terminal, run `".build/MAS Studio.app/Contents/MacOS/MASStudio" --source-detail /absolute/path/to/movie.mp4`.

## Make a video

1. **Start a project.** Use the included example, open a MagicAstra scene project or build a reusable concept in ConceptKit. A project contains local paths. Keep the referenced files in place. Review imported projects before running them.
2. **Choose the engine.** Set FastWan 2.2 for three-step takes or Wan 2.2 for ten-step takes. Select your own verified FastWan weights if needed. Check the engine while on AC power. Start at 384 × 672 and 49 frames. The renderer produces 16 fps portrait motion.
3. **Compare takes.** Edit the prompt, attach an optional local reference and change the seed for a retake. Generate a single take or draft pending scenes sequentially. Review the filmstrip and play the movie in the system player. Assign a take only when its performance fits. Changing generation settings changes the draft fingerprint.
4. **Edit scenes.** Supply distinct motion footage, one or two lines of English text per shot, and narration. The cinematic preset uses one WAV, cumulative scene ends, and an adjustable opening card. Its 30-frame default is 1.25 seconds at 24 fps. Allow for the cover in the recording. The voice tool supports the stock Supertonic 3 M1 and M3 styles when the corresponding local model pack and Python environment are installed. An imported WAV also works.
5. **Export and check.** The editor exports MP4, a poster and a technical receipt. Open Cuts, choose the destination folder, play the output on demand and compare SHA-256 against the receipt. Run Pre-publish audit for the media checks. Separately confirm sources, permissions, disclosure, mobile playback and destination settings.

## Local project data

Projects, generation history and exports live in `~/Library/Application Support/MAS Studio` or an explicit project location. Keep the optional engine and model pack under `~/Desktop/MagicAstra` as described in [Engine](Engine/README.md). Model weights, third-party runtimes, voices, account data and personal media are excluded. Existing exports can be audited without model weights. You can point Cuts at a directory of complete edits with companion `.edl.json` or `.review.json` receipts.

The scheduling panel is a local planning tool. The app does not publish, buy credits or change account settings. Model licenses and rights to footage and audio must be checked separately. App availability does not grant a license to any studio film or third-party model.

## Provenance

The upstream Wan2GP catalog and its [MIT license](Integration/Upstream/LICENSE) are included unmodified. [stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp), [Wan 2.2](https://github.com/Wan-Video/Wan2.2), [FastWan](https://huggingface.co/PatiPix/FastWan2.2-TI2V-5B-GGUF), [Supertonic 3](https://huggingface.co/Supertone/supertonic-3) and [FFmpeg](https://ffmpeg.org/) are separate projects. No hosted Higgsfield service or proprietary model is included.
