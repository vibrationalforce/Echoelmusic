"""Build the standalone lab or attach it to the reviewed portable EchoelAI.
Read local files only. Do not edit the native app or published website.
"""
import argparse
import base64
import hashlib
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent
# Public assets of 10103, 094fb258f24277516d09bb28bd543481e94f79bb.
# Refuse to transform changed assistant code or to import a private knowledge pack.
REVIEWED = {
    'template': ('EchoelStudio/Web/Assistant/EchoelAssistant.html', 'e7461bc1d41e2feb062fd7c8c13e88c738d1d3f38d2f67282c1b371935a3ae37'),
    'monitor': ('EchoelStudio/Web/StreamMonitor.html', '5f2ca72d8cade1e90bc967c3527762965efba02776a221e2f3098f7ff63c4b07'),
    'rehearsal': ('EchoelStudio/Web/CreatorRehearsal.html', '5bb48cc4cf690b797afc43c232504a177f88f0a4c1a2eed2350df5a99c6f1ee2'),
    'mixer': ('docs/echoelai/studio.html', '78b35287e73bbc27486f71a5d4a6fe9daaa867836d9d1abb78d2178b71c3229d'),
    'mapping': ('EchoelStudio/Core/Sources/EchoelCore/BodyVoice.swift', '262af33165bd68315fbccd248e70143a91e34bce14bf9ab3709478a3c88a3b5d')
}


def once(html, old, new):
    if html.count(old) != 1:
        raise ValueError(f'Expected one {old[:45]}')
    return html.replace(old, new)


def b64(data):
    return base64.b64encode(data).decode('ascii')


def csp(code):
    return "'sha256-" + b64(hashlib.sha256(code.encode()).digest()) + "'"


def bundle():
    html = (HERE / 'index.html').read_text(encoding='utf-8')
    css = (HERE / 'lab.css').read_text(encoding='utf-8')
    html = once(html, '<link rel="stylesheet" href="lab.css">', '<style>' + css + '</style>')
    hashes = []
    for file in ('sound.js', 'scene.js', 'wave.js', 'lab.js'):
        script = (HERE / file).read_text(encoding='utf-8')
        if '</script' in script.lower():
            raise ValueError('Unsafe inline terminator')
        hashes.append(csp(script))
        html = once(html, f'<script src="{file}"></script>', '<script>' + script + '</script>')
    html = once(html, "script-src 'self'", 'script-src ' + ' '.join(hashes))
    return once(html, "style-src 'self'", 'style-src ' + csp(css))


def assistant(root, lesson):
    assets = {}
    for key, (name, expected) in REVIEWED.items():
        path = (root / name).resolve()
        if not path.is_relative_to(root.resolve()):
            raise ValueError('Source outside checkout')
        data = path.read_bytes()
        if hashlib.sha256(data).hexdigest() != expected:
            raise ValueError('Review the changed file before integrating: ' + name)
        assets[key] = data
    template = assets.pop('template').decode('utf-8')
    assets.pop('mapping')
    assets['breathLab'] = lesson.encode()
    marker = '<script id="pack" type="application/json">{}</script>'
    encoded = json.dumps({key: b64(data) for key, data in assets.items()})
    html = once(template, marker, marker.replace('{}', encoded))
    html = once(html, 'const words={', """const words={
 breathLab:['Breath and filter lab (German)','Hörlabor · Atem und Filter'],""")
    html = once(html, 'const lookup={', """const lookup={
 breathLab:'atem atmen atmung atemzug breath breathing modulation moduliert filter tiefpass cutoff hörlabor hoerlabor übung',""")
    html = once(html, 'const routes={', "const routes={breathLab:'',")
    html = once(html, "if(id==='music'){openTool", """if(id==='breathLab'){openTool(id);return;}
 if(id==='music'){openTool""")
    # Keep all original top-level tasks visible in the preview.
    html = once(html, 'index<3?', 'index<4?')
    html = once(html, "let language=/^de/i.test(navigator.language)?'de':'en'", "let language='de'")
    html = once(html, '<title>EchoelAI · Echoelmusic</title>', '<title>EchoelAI · Hörlabor — Echoelmusic</title>')
    html = once(html, "panel(id);q('main').className='frame-main';",
                "panel(id);q('main').className=id==='breathLab'?'frame-main lab-open':'frame-main';")
    # Keep one scrolling work area. The accessible heading remains in the tab order.
    html = once(html, '</style>', """
.lab-open{height:100vh;height:100dvh;display:flex;flex-direction:column}
.lab-open header{display:none}.lab-open #panel{flex:1;min-height:0;display:flex;flex-direction:column}
.lab-open #back{align-self:flex-start;margin-bottom:8px}
.lab-open #body{flex:1;min-height:0}.lab-open iframe{display:block;height:100%}
.lab-open #heading{position:absolute;height:1px;width:1px;overflow:hidden;clip-path:inset(50%)}
#choices [data-task=breathLab]{background:#8ff2da;border-color:#8ff2da;color:#0c1117}
</style>""")
    # WebViews older than ES2022 lack Object.hasOwn.
    html = html.replace('Object.hasOwn(', 'Object.prototype.hasOwnProperty.call(')
    html = html.replace('.replaceChildren()', ".textContent=''")
    html = once(html, 'system-ui,sans-serif', 'system-ui,"DejaVu Sans",sans-serif')
    return html


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('destination', type=Path)
    parser.add_argument('--assistant-root', type=Path, help='Local 10103 source checkout')
    args = parser.parse_args()
    if args.destination.suffix.lower() != '.html':
        parser.error('Choose an .html destination')
    result = bundle()
    if args.assistant_root:
        result = assistant(args.assistant_root, result)
    with args.destination.open('x', encoding='utf-8', newline='\n') as output:
        output.write(result)
