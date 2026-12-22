"""Static GitHub Pages fallback for known retired URLs. Run with --write to regenerate."""
from pathlib import Path
import sys

DOCS = Path(__file__).resolve().parents[1] / 'docs'
# These were home pages before ef1d7714 consolidated the site into English.
LOCALES = 'ar de es fr hi it ja ko pt ru zh'.split()
# Explicit allowlist. Never turn working-file exclusions or arbitrary 404s into pages.
ALIASES = {
    '/app': ('/', '302'), '/download': ('/', '302'),
    '/datenschutz': ('/privacy.html', '301'), '/agb': ('/terms.html', '301'),
    '/hilfe': ('/support.html', '301'), '/barrierefreiheit': ('/accessibility.html', '301'),
    '/gesundheit': ('/health.html', '301'), '/sicherheit': ('/security.html', '301'),
    '/beratung': ('/', '301'), '/consulting.html': ('/', '301'),
}


def redirects():
    """Map output filenames to their only permitted content, independently of the sitemap."""
    for path, (target, status) in {**ALIASES, **{'/' + loc: ('/', '301') for loc in LOCALES}}.items():
        name = path[1:] if path.endswith('.html') else path[1:] + '/index.html'
        # Instant refresh is permanent to Google. Keep the two store shortcuts temporary.
        delay = 1 if status == '302' else 0
        yield name, f'''<!DOCTYPE html>
<html lang="en-US">
<head>
    <meta charset="UTF-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; base-uri 'none'; form-action 'none'; upgrade-insecure-requests">
    <meta name="referrer" content="no-referrer">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Page moved — Echoelmusic</title>
    <meta name="description" content="Continue to the current Echoelmusic page.">
    <link rel="canonical" href="https://echoelmusic.com{target}">
    <meta http-equiv="refresh" content="{delay}; url={target}">
</head>
<body><p><a href="{target}">Continue to Echoelmusic</a></p></body>
</html>
'''


if __name__ == '__main__':
    if sys.argv[1:] != ['--write']:
        raise SystemExit('Usage: python3 scripts/site_redirects.py --write')
    for filename, html in redirects():
        dest = DOCS / filename
        if dest.resolve() != dest or not dest.is_relative_to(DOCS):
            raise SystemExit(f'Refusing to follow an alias outside its expected location: {dest}')
        if dest.exists() and dest.read_text() != html and '<title>Page moved — Echoelmusic</title>' not in dest.read_text():
            raise SystemExit(f'Refusing to overwrite an unrelated page: {dest}')
        dest.parent.mkdir(exist_ok=True)
        dest.write_text(html, encoding='utf-8')
