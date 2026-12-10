"""A census of render-thread hazards in Studio's audio code (Studio law 5, matrix row ST-118).

Studio law 5 says the render thread takes no locks, allocates nothing, sends no Objective-C
messages, does no file I/O and no GCD. This script COUNTS where the text of a render function
breaks that rule. It reads Swift as Swift: comments and string contents are blanked first
(`swift_imports.strip`), so a doc line that names `append` is not a hit.

What it is NOT, and says so in every report:
- not a call graph: a hazard inside a helper that `render` calls is not seen, and a hit in a
  branch that never runs on the audio thread is still counted;
- not a gate: it prints, and exits 0 unless `--max N` is given and the count passes N;
- not a timing measurement: p99 render time needs a device (`.claude/auto_memory.md` §4).

A render function is any `func` whose name starts with render, process or tick, in the
kernels, the engine, the host library, the DSP library and the plug-ins' shared code, plus the
blocks Studio law 5 names: the app's source node and input sink node, and the closure an Audio
Unit's `internalRenderBlock` returns. A function such a block calls under another name (the
sink's `receive`) is not read: there is no call graph.
CI only: nothing here ships, and no test reads source (Law 8); the tests feed it fixtures.

    python3 EchoelStudio/Support/CI/render_hazards.py              # census of the tree
    python3 EchoelStudio/Support/CI/render_hazards.py --json       # one object per hit
    python3 EchoelStudio/Support/CI/render_hazards.py --selftest
"""

import json
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import swift_imports as swift  # noqa: E402

ROOTS = (
    "EchoelStudio/Engine/Sources/EchoelKernels/*.swift",
    "EchoelStudio/Engine/Sources/EchoelEngine/*.swift",
    "EchoelStudio/Engine/Sources/EchoelHost/*.swift",
    "EchoelStudio/DSP/Sources/EchoelDSP/*.swift",
    "EchoelStudio/Plugins/Shared/*.swift",
    "EchoelStudio/App/Engine/AudioEngine.swift",
    "EchoelStudio/App/Engine/InputRecorder.swift",
)

RENDER_FUNC = re.compile(r"\bfunc\s+((?:render|process|tick)\w*)\s*(?:<(?:[^<>{]|<[^<>{]*>)*>)?\s*\(")
# The source and sink nodes' blocks are closures, not funcs (a return type `-> AVAudioSourceNode {` is not one).
RENDER_BLOCK = re.compile(r"(?<![>:]\s)(?<![>:])(AVAudioSourceNode|AVAudioSinkNode)\s*(?:\([^{]*)?\{")
# An Audio Unit's render block is the closure its `internalRenderBlock` getter returns; the getter's
# own lines before `return` run once, on the host's thread, and are not counted.
AU_RENDER = re.compile(r"\bvar\s+internalRenderBlock\s*:[^{]*\{")

# class -> pattern, matched on code with comments and string contents blanked.
HAZARDS = {
    "allocation": re.compile(
        r"\.append\s*\(|\.append\s*\(contentsOf|\.insert\s*\(|\.removeAll\s*\(\s*\)"
        r"|\b(?:Array|ContiguousArray|Dictionary|Set|String|Data)\s*\("
        r"|\[\s*[A-Z]\w*(?:\s*:\s*[A-Z]\w*)?\s*\]\s*\("
        r"|=\s*\[\s*\]|=\s*\[\s*:\s*\]|\.joined\s*\(|\.reserveCapacity\s*\("),
    # On an array these allocate a new one; on an Optional (`lines.flatMap { … }`) they do not.
    # The text cannot tell the receiver's type, so they are their own class: read the receiver.
    "collection_op": re.compile(
        r"(?<=[\w)\]])\.(?:map|filter|compactMap|flatMap|sorted|reversed)\s*[({]|\.reduce\s*\(\s*into"),
    "lock": re.compile(
        r"\b(?:NSLock|NSRecursiveLock|NSCondition|os_unfair_lock\w*|pthread_mutex\w*|DispatchSemaphore)\b"
        r"|(?<=[\w)\]])\.(?:lock|unlock|wait)\s*\(|(?<=[\w)\]])\.withLock\s*[({]"),
    "gcd_or_task": re.compile(r"\bDispatchQueue\b|\bTask\s*(?:\.detached\s*)?(?:\([^)]*\)\s*)?\{|\bawait\b|\basync\s+let\b"),
    "log_or_print": re.compile(r"\b(?:print|NSLog|os_log|debugPrint|dump)\s*\(|\bLogger\s*\("
                              r"|\b(?:logger|log)\.(?:debug|info|notice|warning|error|fault|critical|trace)\s*\("),
    "file_io": re.compile(
        r"\b(?:FileHandle|FileManager|fopen|fclose|fwrite|fread|InputStream|OutputStream)\b"
        r"|\b(?:Data|NSData|String)\s*\(\s*contentsOf|\.write\s*\(\s*(?:to|contentsOf)\s*:"),
    "objc": re.compile(r"#selector\s*\(|\bperform\s*\(\s*#selector|\bNSObject\b|\bNotificationCenter\b"),
}


# Files whose NAME says they render offline (export, bake). Only a tag from the file name: the
# census does not know which thread calls a function, so it never drops such a hit.
OFFLINE_FILE = re.compile(r"Offline|Bake|Export")


def _block_end(code, open_brace):
    """Index just past the brace that closes the one at `open_brace`, in blanked code."""
    depth = 0
    for k in range(open_brace, len(code)):
        if code[k] == "{":
            depth += 1
        elif code[k] == "}":
            depth -= 1
            if depth == 0:
                return k + 1
    return len(code)


def render_bodies(source):
    """(name, start, end) of every render function body and source-node block in `source`."""
    code = swift.strip(source)
    out = []
    for m in RENDER_FUNC.finditer(code):
        brace = code.find("{", m.end())
        if brace < 0:
            continue
        # A protocol requirement has no body: another declaration or the end of the type comes
        # before any brace. A body on the next line (`)\n{`) is still a body.
        between = code[m.end():brace]
        if re.search(r"\)\s*(?:->\s*[^\n{]*)?\n\s*(?:func|var|let|static|subscript|init|}|@)", between):
            continue
        out.append((m.group(1), brace, _block_end(code, brace)))
    for m in RENDER_BLOCK.finditer(code):
        brace = m.end() - 1
        out.append((m.group(1) + " block", brace, _block_end(code, brace)))
    for m in AU_RENDER.finditer(code):
        getter_end = _block_end(code, m.end() - 1)
        r = re.compile(r"\breturn\s*\{").search(code, m.end(), getter_end)
        if r:
            brace = r.end() - 1
            out.append(("internalRenderBlock", brace, _block_end(code, brace)))
    return code, out


def interpolations(source, code, start, end):
    """Offsets of string interpolations inside [start, end). The blanking keeps the code inside an
    interpolation, so a `\\(` whose first following character survived is one; in a comment or after
    an escaped backslash everything after it is blanked too."""
    hits = []
    for k in range(start, end - 1):
        if source[k] != "\\" or source[k + 1] != "(" or code[k] != " ":
            continue
        j = k + 2
        while j < end and source[j] in " \t":
            j += 1
        if j < end and source[j] != ")" and code[j] != " ":
            hits.append(k)
    return hits


def census(path, source):
    """Every hazard hit in `source`, as dicts with file, line, function, class and text."""
    code, bodies = render_bodies(source)
    hits = []

    def line_of(k):
        return source.count("\n", 0, k) + 1

    def line_text(k):
        a = source.rfind("\n", 0, k) + 1
        b = source.find("\n", k)
        return source[a:(len(source) if b < 0 else b)].strip()

    offline = bool(OFFLINE_FILE.search(os.path.basename(path)))
    seen = set()
    for name, start, end in bodies:
        body = code[start:end]
        for cls, pattern in HAZARDS.items():
            for m in pattern.finditer(body):
                k = start + m.start()
                key = (line_of(k), cls)
                if key in seen:
                    continue
                seen.add(key)
                hits.append({"file": path, "line": key[0], "function": name, "class": cls,
                             "offline": offline, "text": line_text(k)[:160]})
        for k in interpolations(source, code, start, end):
            key = (line_of(k), "allocation")
            if key not in seen:
                seen.add(key)
                hits.append({"file": path, "line": key[0], "function": name, "class": "allocation",
                             "offline": offline, "text": line_text(k)[:160]})
    hits.sort(key=lambda h: (h["file"], h["line"], h["class"]))
    return hits, len(bodies)


def tree_census():
    hits, functions, files = [], 0, 0
    for name in swift.files(*ROOTS):
        files += 1
        found, count = census(name, swift.read(name))
        hits += found
        functions += count
    return hits, functions, files


LIMITS = ("A census, not a call graph: helpers that a render function calls are not followed, "
          "and a hit on a path that never runs on the audio thread still counts. "
          "Timing (p99) needs a device.")


def selftest():
    cases = [
        ("allocates", "func render(frames: Int) {\n    buffer.append(1)\n}\n", {"allocation"}),
        ("locks", "func process(_ x: Float) -> Float {\n    lock.lock(); defer { lock.unlock() }\n    return x\n}\n",
         {"lock"}),
        ("dispatches", "func tick() {\n    DispatchQueue.main.async { }\n}\n", {"gcd_or_task"}),
        ("prints", "func renderVoices() {\n    print(\"x\")\n}\n", {"log_or_print"}),
        ("interpolates", "func render() {\n    let s = \"n \\(count)\"\n}\n", {"allocation"}),
        ("reads a file", "func processChunk() {\n    let h = FileHandle(forReadingAtPath: p)\n}\n", {"file_io"}),
        ("optional map is its own class", "func render() {\n    let x = lines.flatMap { at($0) }\n}\n",
         {"collection_op"}),
        ("enum case unlock is not a lock", "func tick() -> Step {\n    return .unlock(flush: .none)\n}\n", set()),
        ("static split is not a hazard", "func process() {\n    (a, b) = Self.split(x)\n}\n", set()),
        ("append(contentsOf:) is not file I/O", "func render() {\n    out.append(contentsOf: p)\n}\n",
         {"allocation"}),
        ("comment with interpolation is not code", "func render() {\n    // writes \\(n) frames\n}\n", set()),
        ("escaped backslash is not interpolation", "func render() {\n    let a = \"a\\\\(b\"\n}\n", set()),
        ("body on the next line", "func render(frames: Int)\n{\n    x.append(1)\n}\n", {"allocation"}),
        ("nested generics", "func render<T: Sequence<Float>>(_ t: T) {\n    x.append(1)\n}\n", {"allocation"}),
        ("withLock closure", "func render() {\n    state.withLock { $0 = 1 }\n}\n", {"lock"}),
        ("logger method", "func process() {\n    logger.error(\"x\")\n}\n", {"log_or_print"}),
        ("task with priority", "func tick() {\n    Task(priority: .high) { }\n}\n", {"gcd_or_task"}),
        ("sink node block", "let n = AVAudioSinkNode { _, f, l in\n    q.append(1)\n    return noErr\n}\n",
         {"allocation"}),
        ("AU render block, not its getter", "override var internalRenderBlock: AUInternalRenderBlock {\n"
         "    let names = [String]()\n    return { f, t, n, _, o, e, p in\n        q.append(1)\n        return 0\n    }\n}\n",
         {"allocation"}),
        ("a return type is not the block", "func make() -> AVAudioSourceNode {\n    names.append(1)\n}\n", set()),
        ("clean", "func render(frames: Int) {\n    for i in 0..<frames { out[i] = gain * input[i] }\n}\n", set()),
        ("comment is not code", "func render() {\n    // buffer.append(1) print(x)\n}\n", set()),
        ("string is not code", "func render() {\n    let s = \"append( print(\"\n}\n", set()),
        ("other funcs are not render", "func prepare() {\n    buffer.append(1)\n}\n", set()),
        ("protocol requirement", "protocol K {\n    func render(frames: Int)\n    var x: Int { get }\n}\n", set()),
        ("source node block", "let node = AVAudioSourceNode { _, _, n, l in\n    names.append(\"x\")\n    return noErr\n}\n",
         {"allocation"}),
        ("nested braces stay inside", "func render() {\n    if a { b() }\n    tmp.append(2)\n}\nfunc idle() { log.append(3) }\n",
         {"allocation"}),
    ]
    failed = 0
    for label, source, expected in cases:
        hits, _ = census("fixture.swift", source)
        got = {h["class"] for h in hits}
        if got != expected:
            failed += 1
            print(f"FAIL {label}: expected {sorted(expected)}, got {sorted(got)} {hits}")
    # The nested case must find exactly one hit, on line 3, not the one in idle().
    hits, _ = census("f.swift", cases[-1][1])
    if [h["line"] for h in hits] != [3]:
        failed += 1
        print(f"FAIL nested: expected line [3], got {[h['line'] for h in hits]}")
    print(f"render_hazards selftest: {len(cases) + 1 - failed} of {len(cases) + 1} passed")
    return failed == 0


def main(argv):
    if "--selftest" in argv:
        return 0 if selftest() else 1
    limit = None
    if "--max" in argv:
        i = argv.index("--max")
        if i + 1 >= len(argv) or not argv[i + 1].isdigit():
            print("--max needs a whole number", file=sys.stderr)
            return 2
        limit = int(argv[i + 1])
    try:
        hits, functions, files = tree_census()
    except (OSError, subprocess.CalledProcessError) as error:
        print(f"render_hazards: could not list the files ({error}); run it from the repository root", file=sys.stderr)
        return 2
    if files == 0 or functions == 0:
        # A census that read nothing is a finding, never a pass (context rules §2).
        print(f"render_hazards: read {files} files and {functions} render functions; nothing to count",
              file=sys.stderr)
        return 2
    if "--json" in argv:
        print(json.dumps({"files": files, "render_functions": functions, "hits": hits, "limits": LIMITS},
                         indent=1))
    else:
        by_class = {}
        for h in hits:
            by_class[h["class"]] = by_class.get(h["class"], 0) + 1
        offline = sum(1 for h in hits if h["offline"])
        print(f"Render-hazard census: {files} files, {functions} render functions, {len(hits)} hits "
              f"({offline} in files named Offline, Bake or Export)")
        for cls in HAZARDS:
            print(f"  {cls}: {by_class.get(cls, 0)}")
        for h in hits:
            tag = " offline-file" if h["offline"] else ""
            print(f"{h['file']}:{h['line']} [{h['class']}{tag}] {h['function']}: {h['text']}")
        print(LIMITS)
    if limit is not None and len(hits) > limit:
        print(f"render_hazards: {len(hits)} hits pass the limit {limit}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
