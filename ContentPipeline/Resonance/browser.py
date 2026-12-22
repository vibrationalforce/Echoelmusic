"""Exercise the local tool or complete portable EchoelAI file with Playwright."""
from pathlib import Path
import argparse
from playwright.sync_api import sync_playwright

HERE = Path(__file__).resolve().parent


def test(path, engine, executable):
    with sync_playwright() as pw:
        browser = getattr(pw, engine).launch(executable_path=executable)
        errors = []
        ctx = browser.new_context(offline=True, service_workers='block', accept_downloads=False,
                                  reduced_motion='reduce')
        ctx.on("request", lambda r: None if r.url.startswith(('file:', 'data:', 'about:', 'blob:'))
               else errors.append('non-local request'))
        for width, height in ((320, 680), (390, 844), (852, 393), (1280, 960)):
            page = ctx.new_page()
            page.set_viewport_size(dict(width=width, height=height))
            page.on('pageerror', lambda e: errors.append(str(e)))
            page.goto(path.resolve().as_uri())
            body = (HERE / 'check_ui.js').read_text(encoding='utf-8')
            result = page.evaluate('async () => { ' + body + '\\nreturn await checkLesson(); }')
            if result != 'OK' or errors:
                raise ValueError((result, errors))
            page.close()
            print(engine, width, height, result)
        browser.close()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('path', type=Path, default=HERE / 'index.html', nargs='?')
    parser.add_argument('--engine', choices=('chromium', 'firefox', 'webkit'), default='chromium')
    parser.add_argument('--executable')
    args = parser.parse_args()
    test(args.path, args.engine, args.executable)
