import { appendFileSync, readFileSync, writeFileSync } from 'node:fs';
import { fauxAssistantMessage, fauxToolCall } from '@earendil-works/pi-ai';
import { createBashToolDefinition, type ExtensionAPI } from '@earendil-works/pi-coding-agent';

const log = (data: unknown) => appendFileSync(process.env.FAUX_LOG!, JSON.stringify(data) + '\n');
const plan = 'Keep the signed-off wire format v17.';
const steps: Record<string, string[]> = {
  left: ['left.txt', 'seed', 'alpha'],
  update: ['left.txt', 'alpha', 'omega'],
  right: ['right.txt', '', 'bravo'],
  other: ['other.txt', '', 'charlie'],
  report: ['report.txt', '', 'done'],
};

export function handoff(pi: ExtensionAPI, scenario: string) {
  const full = scenario === 'plan-ok';
  const large = scenario === 'plan-large';
  if (large) {
    for (let n = 0; n < 32; n++) steps['item' + n] = ['item' + n + '.txt', '', 'value' + n];
  }
  const tasks = Object.entries(steps).map(([id, [path, , value]]) => ({
    id, contract: 'Set ' + id, files: [path], context: ['shared.txt'],
    dependsOn: id === 'report' ? (full ? ['update', 'right'] : ['left']) : [],
    check: 'grep -qx ' + value + ' ' + path + ' && echo verified-' + id,
  }));
  const [left, , right, , report] = tasks;
  const check = scenario === 'plan-integration' ? 'exit 8' : 'grep -qx done report.txt && echo verified-all';
  const manifest = { plan, tasks: full ? tasks : [report, left], check };
  if (large) manifest.tasks = [left, ...tasks.slice(5), report];
  if (scenario === 'plan-peer' || scenario === 'plan-changed') manifest.tasks = [left, right, report];
  if (scenario === 'plan-reader') {
    manifest.tasks = [left, report];
    report.dependsOn = [];
    report.context.push('left.txt');
  }
  if (scenario === 'plan-duplicate') report.id = 'left';
  if (scenario === 'plan-missing') report.dependsOn = ['unknown'];
  if (scenario === 'plan-cycle') left.dependsOn = ['report'];
  if (scenario === 'plan-path') report.files = ['../outside.txt'];
  if (scenario === 'plan-link') report.context = ['alias.txt'];
  if (scenario === 'plan-overlap') report.context = ['report.txt'];
  if (scenario === 'plan-noinput') report.context = ['missing.txt'];
  if (scenario === 'plan-alias') report.files = ['LEFT.txt'];
  if (scenario === 'plan-fail') left.check = 'exit 7';

  if (!process.env.DOODS_CHILD && process.env.DOODS_TEST_STUB_CHECKS === '1') {
    pi.registerTool(createBashToolDefinition(process.cwd(), { operations: {
      async exec(command, _cwd, { onData }) {
        const mac = command.startsWith('exec /usr/bin/sandbox-exec ') && command.includes('(deny file-write*)');
        const linux = command.startsWith('exec /usr/bin/bwrap ') && command.includes("'--ro-bind' '/' '/'");
        if (!mac && !linux) throw Error('Unsandboxed check');
        const match = /grep -qx (\w+) (\w+\.txt) && echo (verified-\w+)'$/.exec(command);
        if (!match) return { exitCode: 7 };
        const [, expected, path, output] = match;
        if (!readFileSync(path, 'utf8').split('\n').includes(expected)) return { exitCode: 1 };
        onData(Buffer.from(output + '\n'));
        return { exitCode: 0 };
      },
    }}));
  }
  pi.on('tool_result', event => {
    if (event.toolName !== 'bash' || !event.parentToolCallId || event.isError) return;
    const verified = /verified-(\w+)/.exec(JSON.stringify(event.content))?.[1];
    log({ verified });
    if (scenario === 'plan-changed' && verified === 'left') writeFileSync('shared.txt', 'new input\n');
  });

  let inFlight = 0;
  return async (context: any, model: string, results: any[]) => {
    const all = JSON.stringify(context.messages);
    if (model === 'gate') return fauxAssistantMessage(full ? 'REVIEW' : 'SKIP');
    if (model === 'primary') {
      if (results.length && !(scenario === 'plan-ask' && results.length === 1)) {
        return fauxAssistantMessage(results.map(result => result.content[0].text).join('\n'));
      }
      log({ guided: /resolved handoff/i.test(all) && /dependsOn/.test(all) && /preserve/i.test(all) });
      return fauxAssistantMessage([fauxToolCall('doods_implement', manifest)], { stopReason: 'toolUse' });
    }
    if (model === 'implementer') {
      const input = JSON.parse(context.messages.at(-1).content);
      const task = manifest.tasks.find(task => task.contract === input.contract)!;
      const { id } = task;
      const [path, oldText, newText] = steps[id];
      const validInput = !context.tools?.length && input.plan === plan && input.check === task.check
        && input.id === id && JSON.stringify(input.dependsOn) === JSON.stringify(task.dependsOn)
        && input.files[path] === (oldText ? oldText + '\n' : null) && Object.keys(input.files).length === 1
        && input.context['shared.txt'] === 'fixed\n'
        && (id !== 'report' || (input.context['left.txt'] === (full ? 'omega\n' : 'alpha\n')
          && (!full || input.context['right.txt'] === 'bravo\n')));
      log({ start: id, inFlight: ++inFlight, validInput });
      await new Promise(resolve => setTimeout(resolve, 40));
      inFlight--;
      if (scenario === 'plan-ask' || (scenario === 'plan-peer' && id === 'right')) return fauxAssistantMessage(JSON.stringify({ question: 'Which encoding?' }));
      if (scenario === 'plan-stale') writeFileSync('left.txt', 'concurrent edit\n');
      const edits = [{ path, oldText, newText: newText + (oldText ? '' : '\n') }];
      if (large && id.startsWith('item')) edits[0].newText += 'x'.repeat(1400);
      if (scenario === 'plan-scope') edits.push({ path: 'shared.txt', oldText: 'fixed', newText: 'changed' });
      return fauxAssistantMessage(JSON.stringify({ edits }));
    }

    const file = /Read the full check results and combined patch at (.+?\.diff) before/.exec(all);
    const evidence = file ? readFileSync(file[1], 'utf8') : all;
    const after = evidence.includes('Integration check passed') && evidence.includes('-seed')
      && evidence.includes(full ? '+omega' : '+alpha') && evidence.includes('+done')
      && (!large || (evidence.includes('+value31') && evidence.includes('item31 check passed')));
    const before = readFileSync('left.txt', 'utf8') === 'seed\n';
    const complete = all.includes(plan) && all.includes(check) && manifest.tasks.every(task => all.includes(task.contract) && all.includes(task.check));
    log({ review: complete && before ? 'before' : complete && after ? 'after' : 'incomplete' });
    if (model === 'dood-b') {
      if (scenario === 'plan-truncated') return fauxAssistantMessage('{"verdict":"clean","findings":[]}', { stopReason: 'length' });
      if (scenario === 'plan-ambiguous') return fauxAssistantMessage('I object.\n{"verdict":"clean","findings":[]}');
      if (scenario === 'plan-offline') return fauxAssistantMessage('', { stopReason: 'error', errorMessage: 'seat unavailable' });
      if (scenario === 'plan-malformed' || (after && scenario === 'plan-unapproved')) return fauxAssistantMessage('No verdict.');
      if (scenario === 'plan-veto' || (after && scenario === 'plan-objection')) {
        return fauxAssistantMessage(JSON.stringify({ verdict: 'issues', findings: [{ problem: 'Wire mismatch', evidence: 'left.txt:1' }] }));
      }
    }
    return fauxAssistantMessage(JSON.stringify({ verdict: 'clean', findings: [] }));
  };
}
