"""Write a single offline Browser Studio HTML file, embedding its scripts, typefaces and licenses."""
import argparse
import base64
from pathlib import Path
import subprocess


def bundle(destination):
    web = Path(__file__).resolve().parent
    checkout = web.parents[1]
    css = (web / "studio.css").read_text(encoding="utf-8")
    for font in ("atkinson-regular.woff2", "atkinson-bold.woff2"):
        source = (checkout / "docs/fonts" / font).read_bytes()
        embedded = "data:font/woff2;base64," + base64.b64encode(source).decode("ascii")
        css = css.replace("../../docs/fonts/" + font, embedded)
    html = (web / "index.html").read_text(encoding="utf-8")
    html = html.replace('<link rel="stylesheet" href="studio.css">', "<style>" + css + "</style>")
    for script in ("vendor/jszip.min.js", "studio.js"):
        source = (web / script).read_text(encoding="utf-8").replace("</script", "<\\/script")
        html = html.replace(f'<script src="{script}"></script>', "<script>" + source + "</script>")
    for tool in ("StreamMonitor.html", "CreatorRehearsal.html"):
        content = base64.b64encode((web / tool).read_bytes()).decode("ascii")
        html = html.replace(f'href="{tool}"', f'href="data:text/html;base64,{content}"')
    font_license = checkout / "Resources/Fonts/OFL.txt"
    if font_license.is_file():
        font_text = font_license.read_text(encoding="utf-8")
    else:
        # A sparse Studio checkout may omit the top-level Resources directory.
        font_text = subprocess.check_output(["git", "-C", str(checkout), "show", "HEAD:Resources/Fonts/OFL.txt"], text=True)
    licenses = font_text + "\nJSZip license\n" + (web / "vendor/JSZip-LICENSE.md").read_text(encoding="utf-8")
    destination.write_text(html + "\n<!-- Embedded licenses\n" + licenses.replace("--", "–") + "\n-->\n", encoding="utf-8")


if __name__ == "__main__":
    arguments = argparse.ArgumentParser(description=__doc__)
    arguments.add_argument("destination", type=Path)
    bundle(arguments.parse_args().destination)
