"""No network or real orders. Run python3 scripts/tests/test_storefront.py."""
from html.parser import HTMLParser
import json
from pathlib import Path
import re
import sys
import unittest
from urllib.parse import urlsplit
from xml.etree import ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import storefront as sf

HOME = sf.HOME.read_text()
BASE = {'state': 'approved', 'kind': 'desktop', 'checkout': 'https://buy.stripe.com/LocalFixture123',
        'release_evidence': 'a' * 40, 'approval_evidence': 'b' * 40, 'fulfilment_evidence': 'c' * 40,
        'product': 'Test <Instrument>', 'price_label': 'USD 10', 'licence': 'Windows & Mac'}


class StorefrontTests(unittest.TestCase):
    def test_exact_published_route(self):
        config = json.loads(sf.CONFIG.read_text())
        self.assertEqual(sf.render(HOME, config), HOME)
        self.assertEqual(HOME.count('class="button"'), 1)
        if config['state'] == 'informational':
            self.assertIn('Explore Studio', HOME)
            self.assertNotIn('Request free access', HOME)
            self.assertNotRegex(HOME, r'PreOrder|buy\.stripe|gumroad\.com|apps\.apple\.com|Buy ')
            self.assertNotRegex(HOME, r'<audio|<video|sketch\.js')

    def test_desktop_offer_and_withdrawal(self):
        checked = sf.render(HOME, BASE)
        self.assertEqual(checked.count(BASE['checkout']), 1)
        self.assertIn('Buy Test &lt;Instrument&gt; · USD 10', checked)
        self.assertIn('Windows &amp; Mac', checked)
        self.assertNotIn('Request free access', checked)
        self.assertNotIn('free TestFlight beta', checked)
        self.assertEqual(sf.render(checked, json.loads(sf.CONFIG.read_text())), HOME)

    def test_apple_listing(self):
        result = sf.render(HOME, dict(BASE, checkout='https://apps.apple.com/app/echoelmusic/id123456789', kind='ios'))
        self.assertIn('View on the App Store', result)
        self.assertNotIn('USD 10', result)
        self.assertNotIn('Request free access', result)

    def test_missing_evidence_and_unreviewed_routes(self):
        for key in ('approval_evidence','fulfilment_evidence','release_evidence','price_label','licence','product'):
            with self.subTest(key), self.assertRaises(ValueError):
                sf.render(HOME, dict(BASE, **{key: ''}))
        for invalid in [dict(state='open'), dict(kind='ios'), dict(checkout='https://buy.stripe.com.test/a'),
                        dict(checkout='https://buy.stripe.com/test_sandbox'),dict(checkout='https://apps.apple.com/app/not-us/id123456789'),
                        dict(checkout='https://apps.apple.com/app/id123456789#test'), dict(checkout='javascript:test')]:
            with self.subTest(invalid), self.assertRaises(ValueError):
                sf.render(HOME, dict(BASE, **invalid))

    def test_two_product_paths_and_two_reachable_concepts(self):
        class ProductLinks(HTMLParser):
            def __init__(self):
                super().__init__()
                self.choices, self.concepts = [], []
                self.heading = self.concept_nav = False

            def handle_starttag(self, tag, attrs):
                attrs = dict(attrs)
                if tag == 'h2':
                    self.heading = True
                elif tag == 'nav':
                    self.concept_nav = attrs.get('aria-label') == 'Concepts in development'
                elif tag == 'a' and self.heading:
                    self.choices.append(attrs.get('href'))
                elif tag == 'a' and self.concept_nav:
                    self.concepts.append(attrs.get('href'))

            def handle_endtag(self, tag):
                if tag == 'h2':
                    self.heading = False
                elif tag == 'nav':
                    self.concept_nav = False

        overview = (sf.HOME.parent / 'products/index.html').read_text()
        links = ProductLinks()
        links.feed(overview)
        links.close()
        self.assertEqual(links.choices, ['/studio/', '/plugins/'])
        self.assertEqual(links.concepts, ['/instrument/', '/bodyvibe/'])
        if json.loads(sf.CONFIG.read_text())['state'] == 'informational':
            self.assertIn('Nothing is on sale today.', overview)
            for url in links.choices + links.concepts + ['/products/']:
                page = (sf.HOME.parent / url.strip('/') / 'index.html').read_text()
                self.assertNotRegex(page, r'buy[.]stripe|gumroad[.]com|apps[.]apple[.]com|<form\b')

    def test_product_guides_are_local_and_lightweight(self):
        docs = sf.HOME.parent
        for slug in ('products', 'studio', 'plugins', 'instrument', 'bodyvibe'):
            with self.subTest(slug=slug):
                source = (docs / slug / 'index.html').read_text()
                self.assertNotRegex(source, r'(?i)<(?:audio|video|iframe|form|script|embed|object)\b')
                for attr in re.findall(r'(?:href|src)="([^"]+)"', source):
                    target = urlsplit(attr)
                    if target.scheme or target.netloc:
                        self.assertEqual(attr, f'https://echoelmusic.com/{slug}/')
        overview = (docs / 'products/index.html').read_text()
        studio = (docs / 'studio/index.html').read_text()
        for anchor in ('echoelai', 'social-video'):
            self.assertIn(f'href="/studio/#{anchor}"', overview)
            self.assertIn(f'id="{anchor}" tabindex="-1"', studio)
        self.assertIn('href="/privacy.html#studio"', studio)
        self.assertIn('href="/artist.html#echoel"', studio)
        self.assertIn('without a sensor', (docs / 'bodyvibe/index.html').read_text())

    def test_no_service_offers_or_unreachable_pages(self):
        docs = sf.HOME.parent
        pages = {p.relative_to(docs).as_posix():p.read_text() for p in docs.rglob('*.html')}
        self.assertNotIn('consulting.html', pages)
        targets = {(urlsplit(i.text).path.lstrip('/') + 'index.html' if urlsplit(i.text).path.endswith('/') else urlsplit(i.text).path.lstrip('/') or 'index.html')
                   for i in ET.parse(docs/'sitemap.xml').iterfind('.//{*}loc')}
        self.assertEqual(targets, set(pages) - {'404.html', 'og-image.html', 'privacy/index.html', 'terms/index.html', 'support/index.html'})
        self.assertNotIn('consulting.html', (docs/'sw.js').read_text())
        seen, queue = set(), ['index.html']
        while queue:
            page = queue.pop()
            if page in seen:
                continue
            seen.add(page)
            source = pages[page]
            self.assertNotRegex(source, r'(?i)consulting|consultant|request a first call|book a call')
            for raw in re.findall(r'(?:href|src)="([^"]+)"', source):
                url = urlsplit(raw)
                if url.scheme or url.netloc:
                    continue
                filename = (url.path.lstrip('/') + 'index.html' if url.path.endswith('/') else url.path.lstrip('/')) if url.path else page
                self.assertTrue((docs/filename).is_file(), (page, raw))
                if filename in pages:
                    if url.fragment:
                        self.assertIn('id="'+url.fragment+'"', pages[filename], (page, raw))
                    queue.append(filename)
        self.assertEqual(seen, targets)

if __name__ == '__main__':
    unittest.main()
