"""A census of render-thread hazards in Studio's audio code (Studio law 5, matrix row ST-118).

Studio law 5 says the render thread takes no locks, allocates nothing, sends no Objective-C
messages, does no file I/O and no GCD. This script counts the places where the text of a render
function matches one of its hazard spellings (`HAZARDS`). It reads Swift as Swift: comments and
string contents are blanked first (`swift_imports.strip`), so a doc line that names `append` is
not a hit.

What it is NOT, and says so in every report:
- not complete: it knows spellings, not meaning. A class created by its own name (`Voice()`)
  reads like a struct's initializer, and a message to an Objective-C object reads like any
  Swift call, so neither is seen. No hit means that none of its patterns matched, never that
  the code keeps the law;
- not a call graph: a hazard inside a helper that `render` calls is not seen, and a hit in a
  branch that never runs on the audio thread is still counted;
- not a gate: it prints, and exits 0 unless `--max N` is given and the count passes N;
- not a timing measurement: p99 render time needs a device (`.claude/auto_memory.md` §4).

A render function is any `func` whose name starts with render, process or tick, in the
kernels, the engine, the host library, the DSP library and the plug-ins' shared code, plus the
blocks Studio law 5 names: the app's source node and input sink node, and every closure an
Audio Unit's `internalRenderBlock` returns. A function such a block calls under another name
(the sink's `receive`) is not read: there is no call graph. Each of those blocks must be found
and read. A node or getter whose closure the census cannot find, or a number of them that
differs from `LAW5_BLOCKS`, exits 2: a census that silently reads less is not a measurement.
CI only: nothing here ships, and no test reads source (Law 8); the tests feed it fixtures.

    python3 EchoelStudio/Support/CI/render_hazards.py              # census of the tree
    python3 EchoelStudio/Support/CI/render_hazards.py --json       # one object per hit
    python3 EchoelStudio/Support/CI/render_hazards.py --max 40     # exit 1 past 40 hits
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
# The source and sink nodes render in a closure passed to their initializer. This finds the
# name; `node_blocks` decides whether it is a call and where that closure is.
NODE = re.compile(r"\b(AVAudioSourceNode|AVAudioSinkNode)\b")
# Written as a type, not called: `-> AVAudioSourceNode {`, `x as? AVAudioSinkNode {`, `extension …`.
NODE_AS_TYPE = re.compile(r"(?:->|==|\bas[?!]?|\bis|\bextension)\s*$")
# A declaration's colon: `var node: AVAudioSourceNode {` is a computed property, not a call.
NODE_DECLARED = re.compile(r"\b(?:var|let|class|struct|enum|actor|protocol)\s+\w+(?:\s*<[^<>]*>)?\s*:\s*$")
# The closure each node's initializer takes, when it is written inside the parentheses.
NODE_LABEL = re.compile(r"\b(?:renderBlock|receiverBlock)\s*:\s*\{")
# An Audio Unit's render block is every closure its `internalRenderBlock` getter returns; the
# getter's own lines run once, on the host's thread, and are not counted.
AU_RENDER = re.compile(r"\bvar\s+internalRenderBlock\s*:[^{=\n]*(?:\n\s*)?\{")
RETURN_CLOSURE = re.compile(r"\breturn\s*\{")
# The blocks Studio law 5 names, as counted on main on 2026-12-18: one source node, one input
# sink node, three Audio Units. Another count exits 2; when a block is added or removed on
# purpose, change its number here in the same commit.
LAW5_BLOCKS = {"AVAudioSourceNode": 1, "AVAudioSinkNode": 1, "internalRenderBlock": 3}

# class -> pattern, matched on code with comments and string contents blanked.
HAZARDS = {
    "allocation": re.compile(
        r"\.append\s*\(|\.insert\s*\(|\.removeAll\s*\(\s*\)"
        r"|\b(?:Array|ContiguousArray|Dictionary|Set|String|Data)\s*\("
        r"|\b(?:Array|ContiguousArray|Dictionary|Set)\s*<[^(){}\n]*>\s*\("
        r"|\[\s*[A-Z]\w*(?:\s*:\s*[A-Z]\w*)?\s*\]\s*\("
        r"|=\s*\[\s*\]|=\s*\[\s*:\s*\]|\.joined\s*\(|\.reserveCapacity\s*\("
        r"|\.allocate\s*\(|\.deallocate\s*\(|(?<![.\w])(?:malloc|calloc|realloc|free|posix_memalign)\s*\("
        # An array or dictionary literal with elements. After `=`, `return`, `(` or `,` anything
        # but a bare type (`[Float]`, which the initializer pattern covers); after a label's colon
        # only elements that cannot start a type (`f(gains: [a, b])`, not `x: [Float]`).
        r"|(?:[=(,]|\breturn)\s*\[(?![A-Z][\w.]*\s*(?::\s*[A-Z][\w.]*\s*)?\])(?=[^\]\n]*[^\s\]])"
        r"|:\s*\[(?=\s*[a-z0-9_.\"$-])"),
    # On an array these allocate a new one; on an Optional (`lines.flatMap { … }`) they do not.
    # The text cannot tell the receiver's type, so they are their own class: read the receiver.
    "collection_op": re.compile(
        r"(?<=[\w)\]])\.(?:map|filter|compactMap|flatMap|sorted|reversed)\s*[({]|\.reduce\s*\(\s*into"),
    "lock": re.compile(
        r"\b(?:NSLock|NSRecursiveLock|NSCondition|os_unfair_lock\w*|pthread_mutex\w*|DispatchSemaphore)\b"
        r"|(?<=[\w)\]])\.(?:lock|unlock|wait)\s*\(|(?<=[\w)\]])\.withLock\s*[({]"),
    "gcd_or_task": re.compile(
        r"\b(?:DispatchQueue|DispatchGroup|DispatchWorkItem|OperationQueue)\b"
        r"|(?<=[\w)\]])\.(?:async|sync|asyncAfter|asyncAndWait)\s*[({]"
        r"|\bTask\s*(?:\.detached\s*)?(?:\([^)]*\)\s*)?\{|\bawait\b|\basync\s+let\b"),
    "log_or_print": re.compile(r"\b(?:print|NSLog|os_log|debugPrint|dump)\s*\(|\bLogger\s*\("
                              r"|\b(?:logger|log)\.(?:debug|info|notice|warning|error|fault|critical|trace)\s*\("),
    "file_io": re.compile(
        r"\b(?:FileHandle|FileManager|fopen|fclose|fwrite|fread|InputStream|OutputStream)\b"
        r"|\b(?:AVAudioFile|ExtAudioFile\w*|AudioFile(?:Open|Read|Write|Create|Close|Get|Set|Optimize)\w*)\b"
        r"|\b(?:Data|NSData|String)\s*\(\s*contentsOf|\.write\s*\(\s*(?:to|contentsOf)\s*:"),
    # Selectors, NSObject and NotificationCenter by name. A message to an Objective-C object reads
    # like any Swift call and is not seen.
    "objc_runtime": re.compile(r"#selector\s*\(|\bperform\s*\(\s*#selector|\bNSObject\b|\bNotificationCenter\b"),
}


# Files whose NAME says they render offline (export, bake). Only a tag from the file name: the
# census does not know which thread calls a function, so it never drops such a hit.
OFFLINE_FILE = re.compile(r"Offline|Bake|Export")


def _matching(code, open_index, opener, closer):
    """Index just past the `closer` that closes the `opener` at `open_index`, in blanked code."""
    depth = 0
    for k in range(open_index, len(code)):
        if code[k] == opener:
            depth += 1
        elif code[k] == closer:
            depth -= 1
            if depth == 0:
                return k + 1
    return len(code)


def _block_end(code, open_brace):
    """Index just past the brace that closes the one at `open_brace`, in blanked code."""
    return _matching(code, open_brace, "{", "}")


def _skip_space(code, k):
    while k < len(code) and code[k] in " \t\n":
        k += 1
    return k


def node_blocks(code):
    """(kind, offset, brace) for every source or sink node the code creates. `brace` opens the
    closure the node renders with: its trailing closure, or the one passed as `renderBlock:` or
    `receiverBlock:`. None means the node is created with a closure written somewhere the census
    does not read (a stored block, a function's result)."""
    out = []
    for m in NODE.finditer(code):
        before = code[max(0, m.start() - 160):m.start()]
        if NODE_AS_TYPE.search(before) or NODE_DECLARED.search(before):
            continue
        k = _skip_space(code, m.end())
        if k >= len(code) or code[k] not in "({":
            continue  # a type somewhere else: `[AVAudioSourceNode]`, `AVAudioSinkNode?`, `.self`
        if code[k] == "{":
            out.append((m.group(1), m.start(), k))
            continue
        close = _matching(code, k, "(", ")")
        label = NODE_LABEL.search(code, k, close)
        if label:
            out.append((m.group(1), m.start(), label.end() - 1))
            continue
        j = _skip_space(code, close)
        out.append((m.group(1), m.start(), j if j < len(code) and code[j] == "{" else None))
    return out


def au_blocks(code):
    """(offset, braces) for every `internalRenderBlock` getter: each closure it returns, by
    `return {` or as its only expression. An empty list means the getter returns a block the
    census does not read (a stored one, a function's result)."""
    out = []
    for m in AU_RENDER.finditer(code):
        getter = m.end() - 1
        end = _block_end(code, getter)
        inner = code[getter + 1:end - 1]
        if re.fullmatch(r"\s*get(?:\s+set)?\s*", inner):
            continue  # a protocol requirement has no block
        braces = []
        implicit = re.match(r"\s*\{", inner)
        if implicit:
            braces.append(getter + implicit.end())
        for r in RETURN_CLOSURE.finditer(code, getter + 1, end):
            brace = r.end() - 1
            # A closure returned inside one already read is part of that one.
            if not any(b < brace < _block_end(code, b) for b in braces):
                braces.append(brace)
        out.append((m.start(), braces))
    return out


def render_bodies(source):
    """The blanked code, every render function body and law-5 block as (name, start, end), and
    every law-5 block the code creates as (kind, offset, read), `read` False when its closure is
    not where the census reads it."""
    code = swift.strip(source)
    out, blocks = [], []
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
    for kind, offset, brace in node_blocks(code):
        blocks.append((kind, offset, brace is not None))
        if brace is not None:
            out.append((kind + " block", brace, _block_end(code, brace)))
    for offset, braces in au_blocks(code):
        blocks.append(("internalRenderBlock", offset, bool(braces)))
        for brace in braces:
            out.append(("internalRenderBlock", brace, _block_end(code, brace)))
    return code, out, blocks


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


def survey(path, source):
    """The hazard hits in `source` (dicts with file, line, function, class and text), the number of
    bodies read, and its law-5 blocks (dicts with file, line, kind and read)."""
    code, bodies, law5 = render_bodies(source)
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
    blocks = [{"file": path, "line": line_of(offset), "kind": kind, "read": read} for kind, offset, read in law5]
    return hits, len(bodies), blocks


def census(path, source):
    """Every hazard hit in `source`, and the number of bodies read."""
    hits, count, _ = survey(path, source)
    return hits, count


def tree_census():
    hits, functions, files, blocks = [], 0, 0, []
    for name in swift.files(*ROOTS):
        files += 1
        found, count, law5 = survey(name, swift.read(name))
        hits += found
        functions += count
        blocks += law5
    return hits, functions, files, blocks


def block_problems(blocks):
    """One line for each law-5 block that was not read, and for each kind whose number differs from
    `LAW5_BLOCKS`; empty when every block the law names was found and read."""
    problems = [f"{b['file']}:{b['line']}: {b['kind']} is created here, but its closure is not where the "
                "census reads it (a trailing closure, renderBlock: or receiverBlock:, a closure the "
                "getter returns)" for b in blocks if not b["read"]]
    for kind, expected in LAW5_BLOCKS.items():
        found = sum(1 for b in blocks if b["kind"] == kind)
        if found != expected:
            problems.append(f"{kind}: found {found}, LAW5_BLOCKS expects {expected}; when one was added or "
                            "removed on purpose, change the number in the same commit")
    return problems


LIMITS = ("A census of spellings, not of meaning: a class created by its own name and a message to an "
          "Objective-C object read like any Swift call and are not seen, so no hit means that none of its "
          "patterns matched, never that the code keeps the law. Not a call graph: helpers that a render "
          "function calls are not followed, and a hit on a path that never runs on the audio thread still "
          "counts. Timing (p99) needs a device.")

USAGE = "usage: render_hazards.py [--json] [--max N] | --selftest"


def parse_args(argv):
    """The options as a dict (json, max, selftest), or a message when an argument is not understood."""
    opts = {"json": False, "max": None, "selftest": False}
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg == "--json":
            opts["json"] = True
        elif arg == "--selftest":
            opts["selftest"] = True
        elif arg == "--max" or arg.startswith("--max="):
            if arg == "--max":
                i += 1
                value = argv[i] if i < len(argv) else ""
            else:
                value = arg[len("--max="):]
            if not re.fullmatch(r"[0-9]+", value):
                return "--max needs a whole number"
            opts["max"] = int(value)
        else:
            return f"unknown argument {arg!r}"
        i += 1
    return opts


def selftest():
    cases = [
        ("allocates", "func render(frames: Int) {\n    buffer.append(1)\n}\n", {"allocation"}),
        ("locks", "func process(_ x: Float) -> Float {\n    lock.lock(); defer { lock.unlock() }\n    return x\n}\n",
         {"lock"}),
        ("dispatches", "func tick() {\n    DispatchQueue.main.async { }\n}\n", {"gcd_or_task"}),
        ("a stored queue", "func tick() {\n    worker.async { flush() }\n}\n", {"gcd_or_task"}),
        ("prints", "func renderVoices() {\n    print(\"x\")\n}\n", {"log_or_print"}),
        ("interpolates", "func render() {\n    let s = \"n \\(count)\"\n}\n", {"allocation"}),
        ("reads a file", "func processChunk() {\n    let h = FileHandle(forReadingAtPath: p)\n}\n", {"file_io"}),
        ("opens an audio file", "func render() {\n    let f = try? AVAudioFile(forReading: u)\n}\n", {"file_io"}),
        ("reads an ext audio file", "func render() {\n    ExtAudioFileRead(file, &n, list)\n}\n", {"file_io"}),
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
        ("allocate and deallocate", "func render() {\n    let p = UnsafeMutablePointer<Float>.allocate(capacity: n)\n"
         "    p.deallocate()\n}\n", {"allocation"}),
        ("malloc and free", "func process() {\n    let p = malloc(64)\n    free(p)\n}\n", {"allocation"}),
        ("a pool's free is not the C call", "func tick() {\n    pool.free(voice)\n}\n", set()),
        ("generic initializer", "func render() {\n    let a = Array<Float>(repeating: 0, count: n)\n}\n",
         {"allocation"}),
        ("array literal with elements", "func render() {\n    let gains = [left, right]\n}\n", {"allocation"}),
        ("literal passed with a label", "func render() {\n    mix(gains: [0.5, 1])\n}\n", {"allocation"}),
        ("a type annotation is not a literal", "func render(_ x: [Float]) {\n    let t: [Float] = x\n"
         "    let u: [String: Int] = d\n}\n", set()),
        ("a subscript is not a literal", "func render() {\n    out[i] = gain[i] * input[i]\n}\n", set()),
        ("a capture list is not a literal", "func render() {\n    let f = { [state] in state.n }\n}\n", set()),
        ("sink node block", "let n = AVAudioSinkNode { _, f, l in\n    q.append(1)\n    return noErr\n}\n",
         {"allocation"}),
        ("labelled node closure", "let n = AVAudioSourceNode(format: f, renderBlock: { _, _, n, l in\n"
         "    q.append(1)\n    return noErr\n})\n", {"allocation"}),
        ("a node passed as an argument", "engine.attach(node: AVAudioSourceNode { _, _, n, l in\n"
         "    q.append(1)\n    return noErr\n})\n", {"allocation"}),
        ("a stored block does not swallow the next body", "let n = AVAudioSourceNode(format: f, renderBlock: b)\n"
         "func idle() {\n    names.append(1)\n}\n", set()),
        ("a cast is not a block", "if let s = node as? AVAudioSinkNode {\n    names.append(1)\n}\n", set()),
        ("an extension is not a block", "extension AVAudioSourceNode {\n    func helper() { names.append(1) }\n}\n",
         set()),
        ("AU render block, not its getter", "override var internalRenderBlock: AUInternalRenderBlock {\n"
         "    let names = [String]()\n    return { f, t, n, _, o, e, p in\n        q.append(1)\n        return 0\n    }\n}\n",
         {"allocation"}),
        ("every closure the getter returns", "override var internalRenderBlock: AUInternalRenderBlock {\n"
         "    if bypass { return { _, _, _, _, _, _, _ in\n        a.append(1)\n        return 0\n    } }\n"
         "    return { _, _, _, _, _, _, _ in\n        print(1)\n        return 0\n    }\n}\n",
         {"allocation", "log_or_print"}),
        ("the getter's only expression", "override var internalRenderBlock: AUInternalRenderBlock {\n"
         "    { _, _, _, _, _, _, _ in\n        q.append(1)\n        return 0\n    }\n}\n", {"allocation"}),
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
    # label, source, the law-5 blocks it creates as (kind, read)
    block_cases = [
        ("trailing closure", "let n = AVAudioSinkNode { _, f, l in\n    return noErr\n}\n", [("AVAudioSinkNode", True)]),
        ("closure after the arguments", "let n = AVAudioSourceNode(format: f) { _, _, n, l in\n    return noErr\n}\n",
         [("AVAudioSourceNode", True)]),
        ("a stored block is created but not read", "let n = AVAudioSourceNode(format: f, renderBlock: b)\n",
         [("AVAudioSourceNode", False)]),
        ("a getter that returns a stored block", "override var internalRenderBlock: AUInternalRenderBlock {\n"
         "    return stored\n}\n", [("internalRenderBlock", False)]),
        ("a getter's only expression", "override var internalRenderBlock: AUInternalRenderBlock {\n    { _, _, _, _, _, _, _ in 0 }\n}\n",
         [("internalRenderBlock", True)]),
        ("a requirement has no block", "protocol P {\n    var internalRenderBlock: AUInternalRenderBlock { get }\n}\n", []),
        ("types are not nodes", "var node: AVAudioSourceNode {\n    made\n}\nlet m = x as? AVAudioSinkNode\n"
         "func make() -> AVAudioSourceNode {\n    made\n}\nextension AVAudioSinkNode {\n}\n"
         "private var sink: AVAudioSinkNode?\n", []),
    ]
    failed = 0
    for label, source, expected in cases:
        hits, _ = census("fixture.swift", source)
        got = {h["class"] for h in hits}
        if got != expected:
            failed += 1
            print(f"FAIL {label}: expected {sorted(expected)}, got {sorted(got)} {hits}")
    for label, source, expected in block_cases:
        _, _, blocks = survey("fixture.swift", source)
        got = [(b["kind"], b["read"]) for b in blocks]
        if got != expected:
            failed += 1
            print(f"FAIL {label}: expected blocks {expected}, got {got}")
    # The nested case must find exactly one hit, on line 3, not the one in idle().
    hits, _ = census("f.swift", cases[-1][1])
    if [h["line"] for h in hits] != [3]:
        failed += 1
        print(f"FAIL nested: expected line [3], got {[h['line'] for h in hits]}")
    total = len(cases) + len(block_cases) + 1
    print(f"render_hazards selftest: {total - failed} of {total} passed")
    return failed == 0


def main(argv):
    opts = parse_args(argv)
    if isinstance(opts, str):
        print(f"render_hazards: {opts}\n{USAGE}", file=sys.stderr)
        return 2
    if opts["selftest"]:
        return 0 if selftest() else 1
    try:
        hits, functions, files, blocks = tree_census()
    except (OSError, subprocess.CalledProcessError) as error:
        print(f"render_hazards: could not list the files ({error}); run it from the repository root", file=sys.stderr)
        return 2
    if files == 0 or functions == 0:
        # A census that read nothing is a finding, never a pass (context rules §2).
        print(f"render_hazards: read {files} files and {functions} render functions; nothing to count",
              file=sys.stderr)
        return 2
    problems = block_problems(blocks)
    if problems:
        # A block the law names and the census did not read is the same finding as reading nothing.
        for line in problems:
            print(f"render_hazards: {line}", file=sys.stderr)
        return 2
    if opts["json"]:
        print(json.dumps({"files": files, "render_functions": functions, "law5_blocks": blocks, "hits": hits,
                          "limits": LIMITS}, indent=1))
    else:
        by_class = {}
        for h in hits:
            by_class[h["class"]] = by_class.get(h["class"], 0) + 1
        offline = sum(1 for h in hits if h["offline"])
        print(f"Render-hazard census: {files} files, {functions} render functions, {len(hits)} hits "
              f"({offline} in files named Offline, Bake or Export)")
        print("Law-5 blocks read: " + ", ".join(f"{kind} {n}" for kind, n in LAW5_BLOCKS.items()))
        for cls in HAZARDS:
            print(f"  {cls}: {by_class.get(cls, 0)}")
        for h in hits:
            tag = " offline-file" if h["offline"] else ""
            print(f"{h['file']}:{h['line']} [{h['class']}{tag}] {h['function']}: {h['text']}")
        print(LIMITS)
    if opts["max"] is not None and len(hits) > opts["max"]:
        print(f"render_hazards: {len(hits)} hits pass the limit {opts['max']}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
