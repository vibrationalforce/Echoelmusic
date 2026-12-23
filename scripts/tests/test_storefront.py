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

HOME = sf.HOME.read_text()
BASE = {'state': 'approved', 'kind': 'desktop', 'checkout': 'https://buy.stripe.com/LocalFixture123',
        'release_evidence': 'a' * 40, 'approval_evidence': 'b' * 40, 'fulfilment_evidence': 'c' * 40,
        'product': 'Test <Instrument>', 'price_label': 'USD 10', 'licence': 'Windows & Mac'}


class StorefrontTests(unittest.TestCase):
    def test_exact_published_route(self):
        config = json.loads(sf.CONFIG.read_text())
        self.assertEqual(sf.render(HOME, config), HOME)
        self.assertEqual(HOME.count('class="button"'), 1)
        if config['state'] == 'invitation':
            self.assertIn('Request free access', HOME)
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

    def test_no_service_offers_or_unreachable_pages(self):
        docs = sf.HOME.parent
        pages = {p.name:p.read_text() for p in docs.glob('*.html')}
        self.assertNotIn('consulting.html', pages)
        targets = {urlsplit(i.text).path.strip('/') or 'index.html'
                   for i in ET.parse(docs/'sitemap.xml').iterfind('.//{*}loc')}
        self.assertEqual(targets, set(pages) - {'404.html','og-image.html'})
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
                filename = (url.path.lstrip('/') or 'index.html') if url.path else page
                self.assertTrue((docs/filename).is_file(), (page, raw))
                if filename in pages:
                    if url.fragment:
                        self.assertIn('id="'+url.fragment+'"', pages[filename], (page, raw))
                    queue.append(filename)
        self.assertEqual(seen, targets)

if __name__ == '__main__':
    unittest.main()
