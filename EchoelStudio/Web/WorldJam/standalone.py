"""Bundle the same World Jam page that ships in the iOS app for use in a browser."""
import argparse
import base64
import hashlib
from pathlib import Path


def with_flow(html, director):
    # Explicit, local opt-in. The same reviewed Director function is the sole
    # source of the visuals. Refuse changes to that input before embedding JS.
    flow = Path(__file__).resolve().parent / "Flow"
    data = director.read_bytes()
    if hashlib.sha256(data).hexdigest() != "3df89b543b01794657b923df04109b5cf29228746b2b9898e5fc27b923d231ee":
        raise ValueError("Expected DirectorVisuals.html from Film Director 8fbac7a1")
    source = data.decode("utf-8")

    def index(text, marker):
        if text.count(marker) != 1:
            raise ValueError("Review layout before building the Flow edition")
        return text.index(marker)

    start = index(source, "function createEchoWorlds(){")
    end = index(source, "// The first 12.8 s of an explicitly chosen WAV.")
    engine = source[start:end].strip()
    if not engine.endswith("}") or "</script" in engine.lower():
        raise ValueError("Unexpected engine boundary")
    a, b, c, d = [index(html, marker) for marker in (
        '<header><span>Echoelmusic</span><a class="skip"', '<section aria-labelledby="pair-title"',
        '<section aria-labelledby="instrument"', '<section id="resonance"')]
    if not a < b < c < d:
        raise ValueError("Unexpected jam layout")
    panel = (flow / "panel.html").read_text(encoding="utf-8")
    panel = panel.replace("@@POSTER@@", base64.b64encode((flow / "Poster.jpg").read_bytes()).decode())
    html = html[:a] + panel + html[c:d] + html[b:c] + html[d:]
    html = html.replace("<title>World Jam — Echoelmusic</title>", "<title>World Jam · Elbe Tiefenstrom</title>")
    html = html.replace("</style>", (flow / "panel.css").read_text(encoding="utf-8") + "</style>", 1)
    i = index(html, '<script src="jam.js"></script>')
    code = (flow / "flow.js").read_text(encoding="utf-8")
    return html[:i] + "<script>\n" + code + "\n" + engine + "\n</script>\n" + html[i:]


def bundle(output, director=None):
    root = Path(__file__).resolve().parent / "WorldJamClient"
    html = (root / "index.html").read_text(encoding="utf-8")
    html = html.replace('<link rel="stylesheet" href="jam.css">',
                        "<style>" + (root / "jam.css").read_text(encoding="utf-8") + "</style>")
    if director is not None:
        html = with_flow(html, director)
    for script in ("score.js", "package.js", "sync.js", "together.js", "resonance.js", "quality.js", "jam.js"):
        source = (root / script).read_text(encoding="utf-8").replace("</script", "<\\/script")
        html = html.replace(f'<script src="{script}"></script>', "<script>" + source + "</script>")
    output.write_text(html, encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--director", type=Path, help="Local DirectorVisuals.html from 8fbac7a1 to enable Elbe flow")
    args = parser.parse_args()
    bundle(args.output, args.director)
