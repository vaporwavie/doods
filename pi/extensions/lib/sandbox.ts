import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, realpathSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

function invocation(scratch: string) {
  if (process.platform === 'darwin') {
    const profile = '(version 1)(allow default)(deny file-write*)(allow file-write* (subpath "/dev") (subpath (param "DOODS_DIR")))';
    return { binary: '/usr/bin/sandbox-exec', args: ['-p', profile, '-D', `DOODS_DIR=${scratch}`] };
  }
  if (process.platform === 'linux') {
    const args = [
      '--die-with-parent', '--new-session', '--unshare-user', '--disable-userns', '--unshare-pid',
      '--ro-bind', '/', '/', '--dev', '/dev', '--proc', '/proc', '--bind', scratch, scratch, '--',
    ];
    return { binary: '/usr/bin/bwrap', args };
  }
  return undefined;
}

export function createScratch(parent: string) {
  const root = mkdtempSync(join(parent, 'scratch-'));
  mkdirSync(join(root, 'tmp'));
  mkdirSync(join(root, 'cache'));
  return root;
}

let available: boolean | undefined;

export function canSandbox(): boolean {
  if (available !== undefined) return available;
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'doods-probe-')));
  try {
    const sandbox = invocation(root);
    if (!sandbox) return false;
    const { binary, args } = sandbox;
    const probe = spawnSync(binary, [...args, '/usr/bin/true'], { stdio: 'ignore', timeout: 3000 });
    available = probe.status === 0;
    return available;
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

function quote(value: string) {
  return `'${value.replaceAll("'", "'\\''")}'`;
}

export function sandboxCommand(command: string, scratch: string) {
  const sandbox = invocation(scratch);
  if (!sandbox || !scratch) throw new Error('No sandbox for shell execution.');
  const temp = join(scratch, 'tmp');
  const cache = join(scratch, 'cache');
  const args = [
    ...sandbox.args, '/usr/bin/env', 'GIT_OPTIONAL_LOCKS=0',
    `TMPDIR=${temp}`, `TMP=${temp}`, `TEMP=${temp}`, `XDG_CACHE_HOME=${cache}`, `npm_config_cache=${cache}/npm`,
    '/bin/bash', '-c', command,
  ];
  return `exec ${sandbox.binary} ${args.map(quote).join(' ')}`;
}

export async function withCheckSandbox<T>(check: string, run: (command: string) => Promise<T>) {
  if (!canSandbox()) throw new Error('No sandbox for verification.');
  const scratch = createScratch(realpathSync(tmpdir()));
  try {
    return await run(sandboxCommand(check, scratch));
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
}
