#!/usr/bin/env python3
"""Generate native and browser probes from the ordered, shared provider list."""
import argparse
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def sync(path, start, rows, check):
    target = ROOT / path
    text = target.read_text()
    begin = text.index(start) + len(start)
    updated = text[:begin] + '\n' + '\n'.join(rows) + text[text.index('\n];', begin):]
    if check and text != updated:
        raise SystemExit(f'{path}: run python3 scripts/sync_stun.py')
    if not check:
        target.write_text(updated)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true')
    check = parser.parse_args().check
    servers = json.loads((ROOT / 'shared/protocol/stun-servers.json').read_text())
    sync('third_party/openuu/crates/openuu-core/src/wan.rs', 'const STUN_SERVERS: &[&str] = &[',
         [f'    "{s["address"]}",' for s in servers], check)
    sync('apps/web/stun.js', 'const STUN_SERVERS = [',
         [f'  {{ provider: "{s["provider"]}", url: "stun:{s["address"]}" }},' for s in servers], check)
