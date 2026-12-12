"""Public links must represent an approved, deliverable product on the right store."""
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import sales_offer as sales

docs = sales.ROOT / 'docs'
page = (docs/'shop.html').read_text()
closed = {key: {'state':'closed'} for key in sales.PLATFORMS}
offers = {key: {'state':'closed'} for key in sales.PRODUCTS}
proof = dict(state='approved',release_evidence='a'*40,fulfilment_evidence='b'*40,approval_evidence='c'*40)

class PlatformTests(unittest.TestCase):
    def test_exact_live_configuration(self):
        data = json.loads((docs/'sales-offer.json').read_text())
        self.assertEqual(sales.render_shop(page,data['offers'],data['platforms']),page)
        manifest = json.loads((docs/'manifest.json').read_text())
        self.assertTrue((docs/manifest['start_url'].strip('/')/'index.html').is_file())
        self.assertIn('echoelmusic-v' + json.loads((docs/'version.json').read_text())['version'] + "'", (docs/'sw.js').read_text())

    def test_exact_store_hosts_and_reversible_publication(self):
        links = {
            'android':('org.example.audio','https://play.google.com/store/apps/details?id=org.example.audio'),
            'windows':('9ABC01234567','https://apps.microsoft.com/detail/9ABC01234567'),
            'linux':('org.example.Audio','https://flathub.org/apps/org.example.Audio'),
            'macos':('123456789','https://apps.apple.com/app/id123456789'),
        }
        baseline = sales.render_shop(page,offers,closed)
        for key,(identifier,url) in links.items():
            config = {**closed,key:dict(proof,listing_id=identifier)}
            approved = sales.render_shop(baseline,offers,config)
            self.assertEqual(approved.count(url),1)
            self.assertNotIn('Purchases are currently unavailable.',approved)
            self.assertEqual(sales.render_shop(approved,offers,closed),baseline)

    def test_unreviewed_or_untrusted_links_fail(self):
        for key in closed:
            for value in ('','https://example.com','../test','net.app?next=1','data:','net.test#end','123456789\n'):
                with self.subTest(key=key,value=value),self.assertRaises(ValueError):
                    sales.platform_links({**closed,key:dict(proof,listing_id=value)})
        for key in ('release_evidence','fulfilment_evidence','approval_evidence'):
            with self.assertRaises(ValueError):
                sales.platform_links({**closed,'windows':dict(proof,listing_id='9ABC01234567',**{key:''})})
        with self.assertRaises(ValueError):
            sales.platform_links({**closed,'unknown':{'state':'closed'}})

if __name__=='__main__':
    unittest.main()
