"""Run the bundled Director, including the no-GPU path, without a network or account."""
import argparse
from pathlib import Path
import tempfile
from playwright.sync_api import sync_playwright

PAGE = Path(__file__).resolve().parents[1] / "DirectorVisuals.html"
EXERCISE = r"""
() => {
  const el=k=>document.getElementById('ec'+k+'D')
  const check=(v,why)=>{if(!v)throw Error(why+' '+el('FxMsg').textContent+' '+el('ShelfNote').textContent)}
  const press=k=>el(k).click()
  function set(k,v,kind='input'){
    el(k).value=String(v)
    el(k).dispatchEvent(new Event(kind,{bubbles:true}))
  }
  const pic=()=>el('Poster').toDataURL()
  const original=pic()
  window.echoelStart('Flight Home','',true,'elbe')
  check(!el('FromField').hidden&&el('Play').disabled&&pic()===original,'Field offer')
  window.echoelStart('Flight Home','',false,'unknown')
  check(el('FromField').hidden,'Unknown offer')
  set('Version','Original')
  press('Keep')
  check(el('Total').textContent==='1','Original snapshot')
  press('Keep');check(el('Total').textContent==='1','Duplicate snapshot')
  const supported=!!document.createElement('canvas').getContext('webgl2')
  press('Sequence')
  if(!supported){
    check(el('FxMsg').textContent.includes('WebGL')&&pic()===original,'Missing GPU must keep original')
    press('Flow')
    check(el('FxMsg').textContent.includes('WebGL')&&pic()===original,'No GPU for Elbe flow')
    press('Demo');check(pic()!==original,'Fallback')
    return 'WebGL 2 unavailable. Verified recovery and legacy drawing.'
  }
  const pictures=new Set()
  for(let i=0;i<4;i++){
    press('Shot'+i)
    check(el('W'+i).getAttribute('aria-pressed')==='true','Wrong world '+i)
    const before=pic()
    pictures.add(before)
    set('Fantasy',+el('Fantasy').value>50?0:100)
    check(pic()!==before,'Fantasy '+i)
    press('Undo')
    check(pic()===before,'Undo '+i)
  }
  check(pictures.size===4,'Repeated image')
  set('Scope','here','change')
  press('Shot1')
  const surface=pic()
  press('Flow')
  const underwater=pic()
  check(!pictures.has(underwater)&&el('Flow').getAttribute('aria-pressed')==='true','Flow variant')
  check(el('Poster').getAttribute('aria-label').includes('Tiefenstrom'),'Flow label')
  set('Fantasy',100);check(pic()!==underwater,'Flow fantasy')
  press('Undo');check(pic()===underwater,'Flow undo fantasy')
  press('Undo');check(pic()===surface,'Flow undo selection')
  press('Flow')
  press('Shot2');check(el('W2').getAttribute('aria-pressed')==='true','Flow changed other cuts')
  press('Shot1');check(pic()===underwater,'Flow deterministic seek')
  press('Shot3')
  set('Offset',83)
  press('Shot0');check(el('Offset').value==='0','Independent offsets')
  press('Shot3');check(el('Offset').value==='83','Seek')
  const last=pic()
  set('Clean','no','change');check(pic()!==last,'Titles')
  press('Undo');check(pic()===last,'Clean undo')
  set('Version','Four')
  set('Note','Private proof')
  press('Keep')
  check(el('Total').textContent==='2','World snapshot')
  set('Review','Ausgewählt','change');press('Update')
  set('Filter','genesis');check(el('Versions').options.length===2,'Search')
  press('Remove');check(el('Total').textContent==='1','Remove')
  press('Back');check(el('Total').textContent==='2','Restore')
  press('Port');press('Recall');press('Shot3')
  check(pic()===last,'Recall')
  check(!el('Site').disabled,'Scroll')
  el('Project').open=true
  el('Shelf').open=false
  return 'All four WebGL worlds and Elbe flow rendered. Seek, fantasy, undo, shelf and transfer checked.'
}
"""

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--browser", required=True, choices=["webkit", "firefox", "chromium"])
    parser.add_argument("--executable")
    args = parser.parse_args()
    with sync_playwright() as pw, tempfile.TemporaryDirectory() as work:
        browser = getattr(pw, args.browser).launch(executable_path=args.executable)
        page = browser.new_page(viewport={"width": 390, "height": 844}, has_touch=True)
        errors, outside = [], []
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.on("request", lambda r: outside.append(r.url) if r.url.startswith(("http:", "https:")) else None)
        page.route("https://**/*", lambda route: route.abort())
        page.route("http://**/*", lambda route: route.abort())
        page.goto(PAGE.as_uri())
        assert not errors, errors
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        result = page.evaluate(EXERCISE)
        print(args.browser, result, flush=True)
        if "All four" in result:
            with page.expect_download() as download:
                page.locator("#ecSiteD").click()
            exported = Path(work) / "sequence.html"
            download.value.save_as(exported)
            data = exported.read_bytes()
            assert len(data) <= 256 * 1024 and b"Private proof" not in data
            page.goto(exported.as_uri())
            page.locator("#manual").check()
            page.locator("#s1").click()
            assert "Tiefenstrom" in page.locator("#part").inner_text()
            page.locator("#s2").click()
            assert "Genesis" in page.locator("#part").inner_text()
        assert not errors and not outside, (errors, outside)
        browser.close()

if __name__ == "__main__":
    main()
