import assert from 'node:assert/strict';
import { test } from 'node:test';
import { review } from './codex-hooks.mjs';

const file = '/home/test/.codex/hooks.json';
const helper = '/home/test/Library/Application Support/Tally/bin/tally-hook';
function inventory() {
  const names = ['SessionStart', 'UserPromptSubmit', 'PreToolUse', 'PermissionRequest', 'Stop', 'Interrupt'];
  const hooks = names.map(name => ({
    source: 'user', sourcePath: file, handlerType: 'command', enabled: true,
    eventName: name[0].toLowerCase() + name.slice(1), trustStatus: 'untrusted',
    command: `"${helper}" --agent codex --event ${name}`, key: name, currentHash: `hash-${name}`,
  }));
  hooks.push({ ...hooks[4], command: 'other-hook', key: 'other' });
  return { hooks, warnings: [], errors: [] };
}

test('one confirmation covers only the pending Tally commands and is bound to their current identities', () => {
  const entry = inventory();
  entry.hooks[4].trustStatus = 'trusted';
  const first = review(entry, file, helper);
  assert.match(first.status, /^review:/);
  assert.deepEqual(Object.keys(first.updates), ['SessionStart', 'UserPromptSubmit', 'PreToolUse', 'PermissionRequest', 'Interrupt']);
  entry.hooks[2].currentHash = 'changed';
  assert.notEqual(review(entry, file, helper).status, first.status);
  for (const item of entry.hooks.slice(0, 6)) item.trustStatus = 'trusted';
  assert.deepEqual(review(entry, file, helper), { status: 'trusted' });
});

test('leave disabled, modified, project, ambiguous and nonstandard hooks to Codex', () => {
  for (const change of [{ enabled: false }, { trustStatus: 'modified' }, { source: 'project' },
    { sourcePath: '/another/hooks.json' }, { isManaged: true }, { matcher: 'specific' },
    { command: `"${helper}" --agent codex --event Stop && other-hook` }]) {
    const entry = inventory();
    Object.assign(entry.hooks[4], change);
    assert.equal(review(entry, file, helper).updates, undefined);
  }
  const entry = inventory();
  entry.hooks.push({ ...entry.hooks[0] });
  assert.deepEqual(review(entry, file, helper), { status: 'manual' });
});
