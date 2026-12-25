"""Bundle the same World Jam page that ships in the iOS app for use in a browser."""
import argparse
from pathlib import Path


def bundle(output):
    root = Path(__file__).resolve().parent / "WorldJamClient"
    html = (root / "index.html").read_text(encoding="utf-8")
    html = html.replace('<link rel="stylesheet" href="jam.css">',
                        "<style>" + (root / "jam.css").read_text(encoding="utf-8") + "</style>")
    html = html.replace('<script src="jam.js"></script>',
                        "<script>" + (root / "jam.js").read_text(encoding="utf-8") + "</script>")
    output.write_text(html, encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    bundle(parser.parse_args().output)
