"""Validate an explicit read-only TestFlight access request, before any Apple secret is used."""

import json
import os
import re
import sys
from pathlib import Path

REQUEST = Path('.github/requests/studio-testflight-access.json')


def checked(build, version):
    if not isinstance(build, str) or not re.fullmatch(r'[0-9]{1,12}', build):
        raise ValueError('invalid build')
    if not isinstance(version, str) or not re.fullmatch(r'[0-9]{1,6}(?:\.[0-9]{1,6}){0,2}', version):
        raise ValueError('invalid version')
    return build, version


def read_request(path):
    with path.open('rb') as stream:
        raw = stream.read(4097)
    if len(raw) > 4096:
        raise ValueError('request too large')
    data = json.loads(raw)
    if not isinstance(data, dict) or set(data) != {'build', 'version', 'request_id'}:
        raise ValueError('invalid request fields')
    rid = data['request_id']
    if not isinstance(rid, str) or not re.fullmatch(r'[A-Za-z0-9._-]{1,80}', rid):
        raise ValueError('invalid request ID')
    return checked(data['build'], data['version'])


def select(event, path, build, version):
    if event == 'push':
        return read_request(path)
    if event == 'workflow_dispatch':
        return checked(build, version)
    raise ValueError('unsupported event')


def main():
    try:
        if sys.argv[1:] == ['--validate-file']:
            read_request(REQUEST)
            print('Read-only access request is valid.')
            return 0
        if sys.argv[1:]:
            raise ValueError('unsupported command')
        build, version = select(os.environ['REQUEST_EVENT'], REQUEST,
                                os.environ.get('MANUAL_BUILD'), os.environ.get('MANUAL_VERSION'))
        with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as out:
            out.write(f'build={build}\nversion={version}\n')
        return 0
    except (OSError, KeyError, ValueError, UnicodeError):
        print('::error::Invalid or unavailable read-only TestFlight request.')
        return 3


if __name__ == '__main__':
    raise SystemExit(main())
