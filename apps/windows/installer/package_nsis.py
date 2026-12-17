"""Package a self-contained win-x64 publish directory using makensis."""
import argparse
from pathlib import Path
import subprocess
import tempfile
import xml.etree.ElementTree as ET

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('source', type=Path)
parser.add_argument('dest', type=Path)
args = parser.parse_args()
installer = Path(__file__).resolve().parent
version = ET.parse(installer.parent / 'DingPin.csproj').findtext('PropertyGroup/Version')
source = args.source.resolve()
for name in ['Tally.exe', 'Tally.dll', 'dingpin_transport.dll', 'dingpin_win_media.dll', 'coreclr.dll',
             'Pi/node.exe', 'Pi/agent.mjs', 'Pi/NODE-LICENSE.txt', 'Pi/NOTICE.txt']:
    if not (source / name).is_file():
        raise SystemExit(f'Missing {name}')
args.dest.mkdir(parents=True, exist_ok=True)
output = args.dest.resolve() / f'Tally-v{version}-Windows-Setup-x64.exe'
# List only our own files, even if the user chose a non-empty installation folder.
with tempfile.TemporaryDirectory() as tmp:
    remove = Path(tmp) / 'remove.nsh'
    with remove.open('w', encoding='utf-8') as stream:
        for path in sorted(source.rglob('*'), reverse=True):
            entry = str(path.relative_to(source)).replace('/', '\\').replace('$', '$$')
            command = 'RMDir' if path.is_dir() else 'Delete'
            print(f'{command} "$INSTDIR\\{entry}"', file=stream)
    subprocess.run(['makensis', f'-DVERSION={version}', f'-DSOURCE={source}', f'-DOUTPUT={output}',
                    f'-DREMOVE_FILES={remove}', 'Tally.nsi'], cwd=installer, check=True)
