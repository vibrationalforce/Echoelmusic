"""Generate the private listening page without the Jam host, its network stack or a data store."""
import argparse
import base64
import hashlib
from pathlib import Path


def build(path, language):
    root = Path(__file__).parent / "WorldJamClient"
    css = (root / "jam.css").read_text(encoding="utf-8")
    script = (root / "resonance.js").read_text(encoding="utf-8") + "\nechoelResonance();"
    digest = base64.b64encode(hashlib.sha256(script.encode()).digest()).decode()
    html = f"""<!doctype html>
<html lang="{language}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'sha256-{digest}'; style-src 'unsafe-inline'; connect-src 'none'; form-action 'none'; base-uri 'none'">
<title>Echoel Resonance · Echoelmusic</title>
<style>{css}
main {{max-width:36rem}}
#resonance {{margin-top:0;border-top:0;padding-top:0}}
body {{background:linear-gradient(150deg,#112020,#0c1015); min-height:100vh}}
</style>
</head>
<body><main><section id="resonance" aria-labelledby="r-title"></section></main>
<script>{script}</script>
</body></html>"""
    path.write_text(html, encoding="utf-8")


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("output", type=Path)
    cli.add_argument("--lang", choices=["en", "de"], default="en")
    args = cli.parse_args()
    build(args.output, args.lang)
