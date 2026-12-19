"""Bundle the same World Jam page that ships in the iOS app for use in a browser."""
import argparse
from pathlib import Path


def bundle(output):
    root = Path(__file__).resolve().parent / "WorldJamClient"
    html = (root / "index.html").read_text(encoding="utf-8")
    html = html.replace('<link rel="stylesheet" href="jam.css">',
                        "<style>" + (root / "jam.css").read_text(encoding="utf-8") + "</style>")
    for script in ("score.js", "package.js", "sync.js", "together.js", "resonance.js", "quality.js", "jam.js"):
        source = (root / script).read_text(encoding="utf-8").replace("</script", "<\\/script")
        html = html.replace(f'<script src="{script}"></script>', "<script>" + source + "</script>")
    output.write_text(html, encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    bundle(parser.parse_args().output)
