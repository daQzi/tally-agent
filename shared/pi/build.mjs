import { build } from 'esbuild';
import { copyFileSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { execFileSync } from 'node:child_process';

process.chdir(fileURLToPath(new URL('.', import.meta.url)));
const host = `${process.platform}-${process.arch}`;
const target = process.argv.slice(2).find(a => !a.startsWith('-')) ?? host;
const out = `dist/${target}`;
const platforms = {
  'darwin-arm64': 'node-bin-darwin-arm64',
  'darwin-x64': 'node-darwin-x64',
  'win32-x64': 'node-win-x64',
};
const universal = target === 'darwin-universal';
const jsOnly = process.argv.includes('--js-only');
if (!(target in platforms) && !universal && !(jsOnly && target === host)) throw Error(`Unknown target ${target}`);
mkdirSync(out, { recursive: true });
copyFileSync('codex-hooks.mjs', `${out}/codex-hooks.mjs`);
const bundle = await build({
  absWorkingDir: process.cwd(),
  entryPoints: ['agent.mjs'], bundle: true, format: 'esm', platform: 'node', target: 'node24',
  legalComments: 'eof', outfile: `${out}/agent.mjs`, metafile: true, minify: true,
});
const packages = new Set(Object.keys(bundle.metafile.inputs).map(path => path.match(/^(.*node_modules\/(?:@[^/]+\/)?[^/]+)\//)?.[1]).filter(Boolean));
const notices = [`Pi (Earendil)\n${readFileSync('PI-LICENSE.txt', 'utf8')}`];
for (const dir of packages) {
  const file = ['LICENSE', 'LICENSE.md', 'LICENSE.txt', 'LICENSE-MIT', 'LICENSE-MIT.txt'].find(name => existsSync(`${dir}/${name}`));
  if (file) notices.push(`${dir}\n${readFileSync(`${dir}/${file}`, 'utf8')}`);
}
writeFileSync(`${out}/NOTICE.txt`, notices.join('\n\n'));
if (jsOnly) process.exit(0);

// npm installs optional binaries only for the build machine. For cross-builds
// install the requested architecture from the same pinned lock in a separate tree.
function runtime(platform) {
  const pkg = platforms[platform];
  const [os, cpu] = platform.split('-');
  let prefix = '.';
  const version = JSON.parse(readFileSync('package.json')).optionalDependencies[pkg];
  if (platform !== host) {
    prefix = `dist/.cross-${platform}`;
    const manifest = `${prefix}/node_modules/${pkg}/package.json`;
    if (!existsSync(manifest) || JSON.parse(readFileSync(manifest)).version !== version) {
      mkdirSync(prefix, { recursive: true });
      for (const file of ['package.json', 'package-lock.json']) copyFileSync(file, `${prefix}/${file}`);
      execFileSync('npm', ['ci', '--ignore-scripts', '--prefer-offline', '--omit=dev', '--no-audit', '--no-fund', '--fetch-timeout=600000', `--cpu=${cpu}`, `--os=${os}`], { cwd: prefix, stdio: 'inherit' });
    }
  }
  const base = `${prefix}/node_modules/${pkg}`;
  if (!existsSync(`${base}/package.json`) || JSON.parse(readFileSync(`${base}/package.json`)).version !== version) {
    throw Error(`Missing ${pkg}@${version}; run npm ci --ignore-scripts with optional dependencies.`);
  }
  // The Windows npm binary omits the upstream license. The checked-in file
  // is the license shipped with the pinned Node release on macOS.
  copyFileSync(existsSync(`${base}/LICENSE`) ? `${base}/LICENSE` : 'NODE-LICENSE.txt', `${out}/NODE-LICENSE.txt`);
  return `${base}/bin/${os === 'win32' ? 'node.exe' : 'node'}`;
}
if (universal) {
  execFileSync('lipo', ['-create', runtime('darwin-arm64'), runtime('darwin-x64'), '-output', `${out}/node`]);
} else {
  copyFileSync(runtime(target), `${out}/${target === 'win32-x64' ? 'node.exe' : 'node'}`);
}
