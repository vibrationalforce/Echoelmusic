"""Build the portable offline preview of the same fragment program loaded by an ISF host."""
from pathlib import Path

def build(folder):
    template = (folder / 'preview.template.html').read_text(encoding="utf-8")
    if template.count('__SHADER__') != 1:
        raise ValueError("Expected one shader location in preview.template.html")
    shader = (folder / 'Echoel-Resonanzfeld.fs').read_text(encoding="utf-8")
    (folder / 'Resonanzfeld.html').write_text(template.replace('__SHADER__', shader), encoding="utf-8")

if __name__ == '__main__':
    build(Path(__file__).resolve().parent)
