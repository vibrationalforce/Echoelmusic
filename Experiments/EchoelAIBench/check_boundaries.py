"""Run from any directory. Check direct dependencies and calls in the shipped products."""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "EchoelStudio/Support/CI"))
import swift_imports

BENCH = re.compile(r"\b(?:MLX\w*|BenchCore|EchoelAIBench|LLMModelFactory|mlxSample)\b")
MODEL = re.compile(r"\b(?:BrainBackend|EchoelModelPlanner|FoundationModelsBrain|LanguageModelSession|SystemLanguageModel)\b")
HOT_ROOTS = [
    "Sources/Echoelmusic/" + name for name in ("Audio", "DSP", "Bio", "Sync", "Stream", "Video")
] + [
    "EchoelStudio/" + name for name in ("DSP/Sources", "Engine/Sources", "App/Engine",
                                        "App/Body", "App/Connections", "App/Streaming", "App/Field")
]
HOT_FILES = [
    "Sources/Echoelmusic/Sequencer/PatternEngine.swift", "Sources/Echoelmusic/Sequencer/ClipLaunchEngine.swift",
]
MANIFESTS = ["Package.swift", "project.yml", "EchoelStudio/project.yml",
             "EchoelStudio/Core/Package.swift", "EchoelStudio/DSP/Package.swift", "EchoelStudio/Engine/Package.swift"]

def check():
    failures = []
    inputs = 0
    for root in ("Sources", "EchoelStudio"):
        for path in (ROOT / root).rglob("*.swift"):
            relative = path.relative_to(ROOT)
            if set(relative.parts) & {".build", "Tests", "DerivedData"}:
                continue
            inputs += 1
            code = swift_imports.strip(path.read_text())
            if BENCH.search(code):
                failures.append(str(relative))
            hot = relative.as_posix() in HOT_FILES or any(relative.is_relative_to(h) for h in HOT_ROOTS)
            if hot and MODEL.search(code):
                failures.append(str(relative))
    for relative in MANIFESTS:
        # Keep dependency strings, ignore whole-line comments.
        lines = (ROOT / relative).read_text().splitlines()
        data = "\n".join(l for l in lines if not l.lstrip().startswith(("//", "#")))
        if re.search(r"mlx-swift|EchoelAIBench|BenchCore|Experiments/", data, re.IGNORECASE):
            failures.append(relative)
    for name in HOT_ROOTS + HOT_FILES:
        if not (ROOT / name).exists():
            failures.append(name)
    if failures or not inputs:
        sys.exit(f"Review model dependency: {', '.join(failures)}")
    print(f"Checked {inputs} product Swift files and {len(MANIFESTS)} build manifests.")

if __name__ == "__main__":
    check()
