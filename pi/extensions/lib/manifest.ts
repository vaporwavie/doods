import { type Static, Type } from 'typebox';

const text = Type.String({ pattern: '\\S' });
const paths = Type.Array(text, { minItems: 1, maxItems: 32, uniqueItems: true });
const check = Type.String({ pattern: '\\S', description: 'Deterministic read-only local shell command. Zero exit means success.' });
const task = Type.Object({
  id: Type.String({ pattern: '^[a-zA-Z0-9_.-]+$' }),
  dependsOn: Type.Optional(Type.Array(text, { uniqueItems: true })),
  contract: text,
  files: paths,
  context: Type.Optional(Type.Array(text, { maxItems: 32, uniqueItems: true, description: 'Extra read-only paths. Direct dependencies’ files are included automatically.' })),
  check,
}, { additionalProperties: false });

export const parameters = Type.Object({
  contract: Type.Optional(text),
  files: Type.Optional(paths),
  plan: Type.Optional(Type.String({ pattern: '\\S', description: 'Resolved handoff, shared constraints and accepted decisions.' })),
  tasks: Type.Optional(Type.Array(task, { minItems: 1 })),
  check,
}, { additionalProperties: false });

export type Task = Static<typeof task> & { context: string[]; dependsOn: string[] };

export function schedule({ plan, tasks, contract, files, check }: Static<typeof parameters>): Task[][] {
  if (!tasks && !plan && contract && files) return [[{ id: 'contract', contract, files, check, context: [], dependsOn: [] }]];
  if (!plan || !tasks || contract || files) throw new Error('Supply either contract + files or plan + tasks, and a check.');

  const byId = new Map(tasks.map(task => [task.id, task]));
  if (byId.size !== tasks.length) throw new Error('Duplicate task ID.');
  const pending = new Map<string, Task>();
  for (const task of tasks) {
    const { dependsOn = [], context = [] } = task;
    if (context.some(path => task.files.includes(path))) throw new Error(`${task.id}: read-only context overlaps writable files.`);
    const inputs = new Set(context);
    for (const id of dependsOn) {
      const dependency = byId.get(id);
      if (!dependency) throw new Error(`Unknown dependency ${id} for ${task.id}.`);
      for (const path of dependency.files) inputs.add(path);
    }
    for (const path of task.files) inputs.delete(path);
    pending.set(task.id, { ...task, dependsOn, context: [...inputs] });
  }

  const batches: Task[][] = [];
  while (pending.size) {
    const batch: Task[] = [];
    const reads = new Set<string>();
    const writes = new Set<string>();
    for (const task of pending.values()) {
      if (task.dependsOn.some(id => pending.has(id))) continue;
      if (task.files.some(path => writes.has(path) || reads.has(path)) || task.context.some(path => writes.has(path))) continue;
      batch.push(task);
      for (const path of task.files) writes.add(path);
      for (const path of task.context) reads.add(path);
      if (batch.length === 2) break;
    }
    if (!batch.length) throw new Error(`Dependency cycle among: ${[...pending.keys()].join(', ')}.`);
    for (const task of batch) pending.delete(task.id);
    batches.push(batch);
  }
  return batches;
}
