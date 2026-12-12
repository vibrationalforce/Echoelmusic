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
APPLE_ID = "6757957358"
START = '<!-- storefront:start -->'
END = '<!-- storefront:end -->'
INDENT = '\n            '


def offer(config):
    if config == {'state': 'invitation'}:
        return ('echoelai/', 'Open music tools',
                'Free in your browser · <a href="beta.html#request">iPhone beta</a>')
    if config.get('state') != 'approved':
        raise ValueError('Unknown or incomplete storefront state')
    # Public commit references attest to review, not the contents of a transaction.
    for field in ('release_evidence', 'fulfilment_evidence', 'approval_evidence'):
        if not re.fullmatch('[a-f0-9]{40}', config.get(field, '')):
            raise ValueError('Missing review for ' + field)
    address = config['checkout']
    url = urlsplit(address)
    if url.scheme != 'https' or url.fragment or not address.isascii() or url.geturl() != address:
        raise ValueError('Use the exact published HTTPS listing or checkout')
    if config.get("kind") == "ios" and url.netloc == "apps.apple.com" and not url.query and re.fullmatch(
            r'/app/(?:echoelmusic[a-z0-9-]*/)?id' + APPLE_ID, url.path):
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
    base = 'Edit a song or turn your own recording into a stereo WAV. Open the free tools in your browser.'
    tail = ' Request access to the free TestFlight beta.'
    banner = f'    <meta name="apple-itunes-app" content="app-id={APPLE_ID}">\n'
    html = html.replace(banner, '')
    if config.get('kind') == 'ios':
        html = html.replace('    <!-- Apple -->', '    <!-- Apple -->\n' + banner.rstrip())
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
