# Local final-frame continuity

Episode 09 revision 4 demonstrated that carrying the previous selected frame into
the reaction shot prevented jewellery from returning to the wrong hand. This
feature makes the handoff available in Motion and Scenes, without starting a render.

## On the Mac

From the MAS-Studio checkout, with the existing Xcode command-line tools and
Homebrew FFmpeg dependencies installed:

    git fetch origin
    git switch feature/shot-continuity-reference
    sh build.sh
    ".build/MAS Studio.app/Contents/MacOS/MASStudio" --test-continuity "$PWD/Docs/Kingfisher.mp4"
    sh Tests/check.sh
    open ".build/MAS Studio.app"

The continuity regression command copies the existing repository sample to a
temporary directory, exercises decoding and the model, and cleans up only its
own temporary files. It does not generate footage, access models, spend credits,
or publish. The full check script runs the repository's existing tests as well.
No Mac test result is asserted by this change; run the commands on the Mac.

1. Open a **copy** of an existing project (or a new two-scene test project).
2. In the first scene, play and explicitly select a finished take using Use take,
   or import an existing local MP4, MOV or M4V. Inspect the ending.
3. Select the second scene. In Motion or Scenes, click **Use previous final frame…**.
   Confirm the preceding assigned footage is approved. If a reference is already
   attached, the confirmation explains that the pointer will be replaced, not
   the previous file. The target's assigned movie is not changed.
4. Inspect the extracted preview at full size using Open reference. Check
   jewellery, faces, hands, costumes, props, pose, orientation and framing.
   If the shot is a deliberate cutaway or the ending is blurred, use a manual
   reference instead; the black-frame heuristic cannot judge artistic quality.
5. Save, close, reopen and inspect the thumbnail and provenance. Refresh once;
   the old PNG must still exist and the same pixels and source must retain the
   same draft identity.
6. Change the preceding assigned take, reorder scenes or remove the extracted
   PNG in a disposable test copy. A linked stale reference must not be accepted
   for new generation or draft reuse; refresh it or clear it. Do not press
   Generate for this acceptance test; the regression command tests validation
   without invoking the renderer.
7. Confirm an older take with no matching continuity signature remains playable,
   but cannot replace the target's assigned footage while the link is active.
   Replacing/clearing a reference manually removes the provenance. Save only
   the copy until the feature has been reviewed.

## Design and limits

- Only the immediately preceding scene's assigned footage is used. Explicit
  approval is needed even for imported or automatically assigned full renders.
  A matching generated take receipt must be Finished and its SHA-256 must match.
- FFmpeg scans 64×64 grayscale samples in decoded order, ignoring frames with
  at least 98% of pixels at or below luma 24. It extracts the last accepted
  frame by its zero-based decoded index at original display resolution as PNG.
  This handles variable frame rate without seeking to an estimated duration;
  decode failures and all-black footage are rejected. Long clips require two
  decoding passes. No creative sharpness, identity or continuity score is implied.
- Original movies, older reference files and selected takes are never rewritten.
  Each attachment uses a new local PNG under
  ~/Library/Application Support/MAS Studio/ContinuityReferences/<project UUID>/.
  Project Save persists the pointer and provenance. Keep this directory with
  project backups; paths are local to the Mac.
- The project stores source scene ID, canonical path, source checksum, decoded
  frame number/count and image checksum. A stale/missing source or altered PNG
  blocks linked generation and matching-draft reuse. The reference contributes
  its stable signature and bytes to the existing fingerprint. Re-extracting
  the same frame from the same take does not invalidate matching draft cache
  entries just because the PNG filename changes. Manual reference fingerprints
  retain the old behavior.
- Generation records carry the reference signature independently of seed and
  model settings, so alternative takes with the same handoff remain selectable.
  Restored takes inherit that signature only from a matching verified source
  record. Older takes remain in history and on disk. A pre-existing assigned
  target movie stays assigned; the new reference applies to future generation.
  Queued jobs use their saved project snapshots, not live edits; this preview's
  scheduler remains paused.
- While a local job is busy, adding and reordering scenes in Scenes is disabled.
  Before a pending draft is reused or started, the live handoff must still
  match the snapshot. A changed source, order or reference stops the sequence.
  The attachment also rejects changed source/target assignments and duplicate
  source/target IDs. The regression suite exercises these guards without
  invoking the renderer.
- Cancellation discards the unattached result. The scanner checks cancellation
  between frames and passes; a blocked decoder read may delay cancellation.
  No automatic generation, rendering, publishing,
  installation or model download is part of this handoff.
