"""Open a direct checkout in one click on an isolated site; the provider response is simulated."""
import argparse
from pathlib import Path
import sys
from playwright.sync_api import sync_playwright, expect
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from sales_offer import render

root=Path(__file__).resolve().parents[2]
home=(root/'docs/index.html').read_text()
base='https://echoelmusic.test'
checkout='https://buy.stripe.com/LocalFixture123'
evidence='ab'*20
offer=dict(state='approved',kind='desktop',product='Echoelmusic Instruments',price_label='test price',licence='Studio instrument licence (test)',checkout=checkout,release_evidence=evidence,fulfilment_evidence=evidence,approval_evidence=evidence)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--browser',required=True)
    parser.add_argument('--executable')
    args=parser.parse_args()
    assert not any(domain in render(home,{'state':'closed'}) for domain in ('buy.stripe.com','gumroad.com','apps.apple.com'))
    for changes in [{'state':'unknown'},{'checkout':'https://buy.stripe.com.evil.example/a'},{'checkout':'https://buy.stripe.com/test_abc'},{'approval_evidence':''},{'fulfilment_evidence':''},{'price_label':''}]:
        try: render(home,{**offer,**changes})
        except ValueError: pass
        else: raise AssertionError(changes)
    with sync_playwright() as pw:
        browser=getattr(pw,args.browser).launch(executable_path=args.executable)
        page=browser.new_page(java_script_enabled=False)
        calls=[]
        def local(route):
            if route.request.url==base+'/':route.fulfill(content_type='text/html',body=render(home,offer))
            elif route.request.url==checkout:
                calls.append(checkout);route.fulfill(content_type='text/html',body='<h1>Simulated checkout</h1>')
            else:route.abort()
        page.route('**/*',local)
        page.goto(base)
        assert not calls
        page.get_by_role('link',name='Buy Echoelmusic Instruments · test price').click()
        expect(page.get_by_role('heading',name='Simulated checkout')).to_be_visible()
        assert calls==[checkout]
        browser.close()
        print(args.browser,'closed sale, six invalid offers and one click to a simulated checkout passed')


if __name__=='__main__':main()
