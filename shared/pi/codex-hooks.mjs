// Local review of Tally's hooks using the same app-server APIs as the Codex TUI.
// Only the desktop confirmation dialog supplies a reviewed inventory fingerprint.
import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, lstatSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';

const windows = process.platform === 'win32';
const home = homedir();
const events = ['SessionStart', 'UserPromptSubmit', 'PreToolUse', 'PermissionRequest', 'Stop', 'Interrupt'];

function codexExecutable() {
  const local = process.env.LOCALAPPDATA ?? join(home, 'AppData/Local');
  const candidates = windows ? [
    join(home, '.local/bin/codex.exe'), join(local, 'Microsoft/WindowsApps/codex.exe'),
    join(local, 'Programs/Codex/resources/codex.exe'),
    join(process.env.APPDATA ?? join(home, 'AppData/Roaming'), 'npm/node_modules/@openai/codex/node_modules/@openai/codex-win32-x64/vendor/x86_64-pc-windows-msvc/codex/codex.exe'),
  ] : [
    ...['/Applications', join(home, 'Applications')].flatMap(root => ['ChatGPT', 'Codex'].flatMap(name => [
      join(root, `${name}.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex`),
      join(root, `${name}.app/Contents/Resources/codex`),
    ])),
    join(home, '.local/bin/codex'), '/opt/homebrew/bin/codex', '/usr/local/bin/codex', join(home, '.npm-global/bin/codex'),
  ];
  return candidates.find(existsSync);
}

export function review(entry, hooksFile, binary) {
  if (!entry || entry.errors.length || entry.warnings.length || /["`$%\r\n]/.test(binary)) return { status: 'manual' };
  const pending = [];
  for (const name of events) {
    const matches = entry.hooks.filter(h => h.source === 'user' && h.sourcePath === hooksFile &&
      h.handlerType === 'command' && h.eventName === name[0].toLowerCase() + name.slice(1) &&
      h.command === `"${binary}" --agent codex --event ${name}`);
    if (matches.length !== 1) return { status: 'manual' };
    const h = matches[0];
    if (!h.enabled) return { status: 'disabled' };
    if (h.trustStatus === 'trusted') continue;
    if (h.trustStatus !== 'untrusted' || h.isManaged || h.matcher || h.async || h.pluginId || h.environmentId || !h.key || !h.currentHash)
      return { status: 'manual' };
    pending.push([h.key, { trusted_hash: h.currentHash }]);
  }
  if (!pending.length) return { status: 'trusted' };
  const fingerprint = createHash('sha256').update(JSON.stringify(pending)).digest('hex');
  return { status: `review:${fingerprint}`, updates: Object.fromEntries(pending) };
}

async function check(confirmed) {
  const executable = codexExecutable();
  const config = join(home, '.codex');
  const hooksFile = join(config, 'hooks.json');
  const binary = windows ? join(process.env.LOCALAPPDATA, 'DingPin/bin/tally-hook.exe') : join(home, 'Library/Application Support/Tally/bin/tally-hook');
  const original = join(dirname(process.execPath), windows ? '../tally-hook.exe' : 'tally-hook');
  if (!executable || (process.env.CODEX_HOME && resolve(process.env.CODEX_HOME) !== config) ||
      !lstatSync(hooksFile).isFile() || !lstatSync(binary).isFile() || !readFileSync(original).equals(readFileSync(binary))) return 'manual';
  const child = spawn(executable, ['app-server'], { cwd: home, windowsHide: true, stdio: ['pipe', 'pipe', 'ignore'] });
  const lines = createInterface({ input: child.stdout });
  child.on('error', () => lines.close());
  child.stdin.on('error', () => lines.close());
  const iterator = lines[Symbol.asyncIterator]();
  const timeout = setTimeout(() => child.kill('SIGKILL'), 8000);
  let id = 0;
  async function request(method, params) {
    child.stdin.write(JSON.stringify({ method, params, id: ++id }) + '\n');
    for (;;) {
      const { done, value } = await iterator.next();
      if (done) throw Error('Codex closed');
      const msg = JSON.parse(value);
      if (msg.id !== id) continue;
      if (msg.error) throw Error('Codex RPC unavailable');
      return msg.result;
    }
  }
  async function inventory() {
    const result = await request('hooks/list', { cwds: [home] });
    return review(result.data[0], hooksFile, binary);
  }
  try {
    await request('initialize', { clientInfo: { name: 'tally', version: '1' }, capabilities: { experimentalApi: true } });
    child.stdin.write('{"method":"initialized"}\n');
    const current = await inventory();
    if (!confirmed || !current.updates || confirmed !== current.status) return current.status;
    await request('config/batchWrite', {
      edits: [{ keyPath: 'hooks.state', value: current.updates, mergeStrategy: 'upsert' }], reloadUserConfig: true,
    });
    return (await inventory()).status;
  } finally {
    clearTimeout(timeout);
    lines.close();
    child.stdin.end();
    setTimeout(() => child.kill('SIGKILL'), 1000).unref();
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  console.log(await check(process.argv[2]).catch(() => 'manual'));
}
