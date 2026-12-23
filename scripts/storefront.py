"""One primary route. Render offline before deploy. No visitor or payment data here."""
import argparse
from html import escape
import json
from pathlib import Path
import re
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
CONFIG = ROOT / 'scripts/storefront.json'
HOME = ROOT / 'docs/index.html'
ICON = ('<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" '
        'aria-hidden="true"><path d="M5 19 19 5M5 5h14v14"/></svg>')
INVITE = ('mailto:echoel@tropicaldrones.com?subject=Echoelmusic%20%E2%80%94%20TestFlight%20access'
          '&body=Device%3A%20%0AiOS%20version%3A%20')
START = '<!-- storefront:start -->'
END = '<!-- storefront:end -->'
INDENT = '\n            '


def offer(config):
    if config == {'state': 'invitation'}:
        return (INVITE, 'Request free access',
                'By email · iOS 18+ · <a href="beta.html#request">TestFlight details</a>')
    if config.get('state') != 'approved':
        raise ValueError('Unknown or incomplete storefront state')
    # Public commit references attest to review, not the contents of a transaction.
    for field in ('release_evidence', 'fulfilment_evidence', 'approval_evidence'):
        ref = config.get(field)
        if not isinstance(ref, str) or not re.fullmatch('[a-f0-9]{40}', ref) or ref == '0' * 40:
            raise ValueError('Missing review for ' + field)
    address = config['checkout']
    url = urlsplit(address)
    if url.scheme != 'https' or url.fragment or not address.isascii() or url.geturl() != address:
        raise ValueError('Use the exact published HTTPS listing or checkout')
    if config.get("kind") == "ios" and url.netloc == "apps.apple.com" and not url.query and re.fullmatch(
            r'/app/(?:echoelmusic[a-z0-9-]*/)?id[1-9][0-9]{6,11}', url.path):
        return address, 'View on the App Store', 'Echoelmusic for iPhone · Local pricing in the store'
    # Separate direct sales of downloadable desktop products from in-app purchases.
    if config.get('kind') != 'desktop':
        raise ValueError('An iOS purchase must link to the App Store')
    stripe = url.netloc == 'buy.stripe.com' and not url.query and re.fullmatch(r'/[A-Za-z0-9]+', url.path)
    gumroad = (re.fullmatch(r'[a-z0-9]+(?:-[a-z0-9]+)*\.gumroad\.com', url.netloc)
               and re.fullmatch(r'/l/[A-Za-z0-9_-]+', url.path) and url.query == 'wanted=true')
    if not (stripe or gumroad):
        raise ValueError('Unsupported checkout')
    for field in ('product', 'price_label', 'licence'):
        if not isinstance(config.get(field), str) or not config[field].strip():
            raise ValueError('Missing desktop offer information')
    return address, f"Buy {config['product']} · {config['price_label']}", escape(config['licence'])


def render(html, config):
    if html.count(START) != 1 or html.count(END) != 1 or html.index(END) < html.index(START):
        raise ValueError('Expected exactly one offer')
    url, label, details = offer(config)
    content = (f'<a class="button" href="{escape(url)}">{escape(label)} {ICON}</a>'
               f'{INDENT}<p class="availability">{details}</p>')
    html = html.partition(START)[0] + START + INDENT + content + INDENT + END + html.partition(END)[2]
    base = 'Record and mix music on your iPhone. Keep your song on your device and export WAV, stems or MIDI.'
    tail = ' Request access to the free TestFlight beta.'
    return html.replace(base + tail, base).replace(base, base + (tail if config['state'] == 'invitation' else ''))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write', action='store_true')
    args = parser.parse_args()
    page = HOME.read_text()
    expected = render(page, json.loads(CONFIG.read_text()))
    if args.write:
        HOME.write_text(expected)
    elif expected != page:
        raise SystemExit('Homepage differs from the reviewed storefront')
