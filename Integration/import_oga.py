"""Read selected Open Generative AI video JSON as editable local prompts.

The adapter does not resolve references or execute workflows. See README.md
for the exact upstream source locations and interchange contract.
"""

import json
import os
import stat
import sys
import unicodedata


MAX_BYTES = 1_048_576
MAX_HISTORY = 30
MAX_PROMPT = 3_000
VIDEO_TYPES = frozenset({
    "t2v_1.3B", "t2v_2_2", "i2v_2_2", "hunyuan_1_5_480_t2v",
    "ltx2_22B_distilled",
})


class ImportProblem(ValueError):
    """Messages are safe to present without disclosing file contents."""


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ImportProblem("The file contains a duplicate JSON key.")
        result[key] = value
    return result


def invalid_number(_value):
    raise ImportProblem("The file contains a nonstandard JSON number.")


def load_json(path):
    flags = os.O_RDONLY | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_NOFOLLOW", 0)
    if not stat.S_ISREG(os.lstat(path).st_mode):
        raise ImportProblem("Choose a regular JSON file.")
    with os.fdopen(os.open(path, flags), "rb") as source:
        if not stat.S_ISREG(os.fstat(source.fileno()).st_mode):
            raise ImportProblem("Choose a regular JSON file.")
        data = source.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise ImportProblem("Choose a JSON file up to 1 MiB.")
    return json.loads(data.decode("utf-8-sig"), object_pairs_hook=unique_object,
                      parse_constant=invalid_number)


def clean(value):
    if not isinstance(value, str):
        raise ImportProblem("Expected plain text in every video prompt.")
    if len(value) > MAX_PROMPT:
        raise ImportProblem("Each prompt must fit within 3,000 characters.")
    if any(unicodedata.category(c) in ("Cc", "Cs") and c not in "\n\r\t" for c in value):
        raise ImportProblem("A prompt contains an invalid text character.")
    return value.strip()


def parse_prompts(data):
    warnings = ["Only prompts are imported. Choose local settings and attach any references separately."]
    draft = ""
    history = []
    if isinstance(data, dict) and "model_type" in data:
        model = data["model_type"]
        if not isinstance(model, str) or model not in VIDEO_TYPES:
            raise ImportProblem("This model is outside the supported Wan2GP video catalog.")
        draft = clean(data.get("prompt"))
        if model == "i2v_2_2" or data.get("image_start"):
            warnings.append("The source used an image. Select the starting frame again in MAS Studio.")
    elif isinstance(data, dict) and "localHistory" in data:
        history = data["localHistory"]
        draft = clean(data.get("prompt", ""))
    elif isinstance(data, list):
        history = data
    else:
        raise ImportProblem("Choose a Video Studio history, saved state, or Wan2GP video settings file.")

    if not isinstance(history, list) or len(history) > MAX_HISTORY:
        raise ImportProblem("Expected a Video Studio history of up to 30 entries.")
    prompts = []
    skipped = 0
    # Both upstream studios prepend new history entries. Preserve repeated
    # takes, including deliberately identical prompts, in work order.
    for row in reversed(history):
        if not isinstance(row, dict) or not isinstance(row.get("model"), str):
            raise ImportProblem("Expected a video model and prompt in every history entry.")
        value = clean(row.get("prompt", ""))
        if value:
            prompts.append(value)
        else:
            skipped += 1
    if skipped:
        warnings.append(f"Skipped {skipped} history entries with no prompt.")
    if draft and draft not in prompts:
        prompts.append(draft)
    if not prompts:
        raise ImportProblem("No usable video prompts were found.")
    return {
        "source": "Open-Generative-AI",
        "shots": [{"title": f"Shot {i}", "prompt": p} for i, p in enumerate(prompts, 1)],
        "warnings": warnings,
    }


def main(argv):
    try:
        if len(argv) != 1:
            raise ImportProblem("Choose one local JSON file.")
        result = parse_prompts(load_json(argv[0]))
    except ImportProblem as problem:
        print(problem, file=sys.stderr)
    except OSError:
        print("Cannot open the selected JSON file.", file=sys.stderr)
    except (ValueError, RecursionError):
        print("Choose a valid UTF-8 JSON document.", file=sys.stderr)
    else:
        payload = json.dumps(result, ensure_ascii=False, separators=(",", ":"))
        sys.stdout.buffer.write(payload.encode("utf-8") + b"\n")
        return 0
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
