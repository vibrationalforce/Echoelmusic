"""No network or real orders. Run python3 scripts/tests/test_storefront.py."""
import json
from pathlib import Path
import re
import sys
import unittest
from urllib.parse import urlsplit
from xml.etree import ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import storefront as sf
from site_redirects import ALIASES, redirects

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

    def test_no_null_review_or_audio_as_app(self):
        for key in ('approval_evidence', 'fulfilment_evidence', 'release_evidence'):
            for ref in ('0' * 40, None, 123):
                with self.subTest(key=key, ref=ref), self.assertRaises(ValueError):
                    sf.render(HOME, dict(BASE, **{key: ref}))
        with self.assertRaises(ValueError):
            sf.render(HOME, dict(BASE, kind='audio'))

    def test_missing_evidence_and_unreviewed_routes(self):
        for key in ('approval_evidence','fulfilment_evidence','release_evidence','price_label','licence','product'):
            with self.subTest(key), self.assertRaises(ValueError):
                sf.render(HOME, dict(BASE, **{key: ''}))
        for invalid in [dict(state='open'), dict(kind='ios'), dict(checkout='https://buy.stripe.com.test/a'),
                        dict(checkout='https://buy.stripe.com/test_sandbox'),dict(checkout='https://apps.apple.com/app/not-us/id123456789'),
                        dict(checkout='https://apps.apple.com/app/id123456789#test'), dict(checkout='javascript:test')]:
            with self.subTest(invalid), self.assertRaises(ValueError):
                sf.render(HOME, dict(BASE, **invalid))

    def test_sitemap_canonicals(self):
        docs = sf.HOME.parent
        urls = [node.text for node in ET.parse(docs/'sitemap.xml').iterfind('.//{*}loc')]
        self.assertEqual(len(urls), len(set(urls)))
        for url in urls:
            with self.subTest(url=url):
                self.assertTrue(url.startswith('https://echoelmusic.com/'))
                path = urlsplit(url).path
                source = (docs / (path.lstrip('/') + ('index.html' if path.endswith('/') else ''))).read_text()
                canonical = re.findall(r'<link\s+rel="canonical"\s+href="([^"]+)"', source, re.I)
                # The root URL serializes with or without the trailing slash.
                self.assertEqual([u + '/' if u == 'https://echoelmusic.com' else u for u in canonical], [url])
                self.assertNotRegex(source, r'(?i)<meta[^>]+(?:http-equiv="refresh"|name="(?:robots|googlebot)"[^>]+noindex)')

    def test_no_service_offers_or_unreachable_pages(self):
        docs = sf.HOME.parent
        pages = {p.relative_to(docs).as_posix():p.read_text() for p in docs.rglob('*.html')}
        # A redirect is exempt only if its entire content equals the closed template.
        # This includes the retired service URL. No service copy, scripts or offers.
        routes = dict(redirects())
        for name, expected in routes.items():
            self.assertEqual(pages.pop(name), expected, name)
        self.assertNotRegex(routes['consulting.html'], r'(?i)consulting|consultant|request a first call|book a call|<script')
        rules = {s: (t, code) for line in (docs/'_redirects').read_text().splitlines()
                 if line.startswith('/') for s, t, code in [line.split()] if t != '/404.html'}
        self.assertEqual(rules, ALIASES)
        targets = {(urlsplit(i.text).path.lstrip('/') + 'index.html' if urlsplit(i.text).path.endswith('/') else urlsplit(i.text).path.lstrip('/') or 'index.html')
                   for i in ET.parse(docs/'sitemap.xml').iterfind('.//{*}loc')}
        self.assertEqual(targets, set(pages) - {'404.html', 'og-image.html', 'privacy/index.html', 'terms/index.html', 'support/index.html'})
        for name, source in routes.items():
            target = re.search(r'content="[01]; url=([^"]+)"', source)[1]
            self.assertIn(target.lstrip('/') or 'index.html', targets, name)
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
