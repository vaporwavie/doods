# doods

A Pi extension that gets a second and third opinion **before** you act on an answer.

```text
Pi drafts an answer
  ├─ Reviewer A checks the evidence independently
  └─ Reviewer B checks the evidence independently
       ↓
  They challenge each other's findings
       ↓
  Pi gets one revision if findings remain
```

Use it for a diagnosis or migration plan where a wrong claim costs more than a few minutes of review. It can miss mistakes.

## Why doods doesn't vote

In [Talk Isn't Always Cheap: Understanding Failure Modes in Multi-Agent Debate](https://arxiv.org/abs/2509.05396), Wynn et al. (2025) found that agents sometimes switched from correct answers to incorrect ones during debate.

To guard against that, doods has two reviewers record their findings independently before either sees the other's work. They get one round to challenge each other's findings. Then Pi is instructed to check each remaining finding against files or command output, even if both reviewers agree, and report unresolved disputes under `Unsettled`.

## Install

Use Pi 1.10.0 (the tested version). Install globally so child Pi processes load the extension too, then restart Pi.

```sh
pi install git:github.com/vaporwavie/doods
```

From a clone, use `pi install "$PWD"` instead. Don't install twice or combine with a loose copy of the extension.

## Pick reviewers

Run `pi --list-models` and check `/doods status` in Pi. The bundled roster uses OpenAI Codex and Google AI Ultra. Astra gets Neon + Sol; Neon gets Astra + Carbon. Other primaries get Astra + Neon. The default gate tries Luna, then Helium. If reviewers show as unavailable, configure your own **before enabling review**. Put this example in `~/.pi/agent/doods.json`, replace the model IDs with authenticated ones and restart Pi:

```json
{
  "roster": [
    { "label": "A", "model": "provider-a/model-a", "providers": ["provider-a"], "effort": "high" },
    { "label": "B", "model": "provider-b/model-b", "providers": ["provider-b"], "effort": "high" },
    { "label": "C", "model": "provider-c/model-c", "providers": ["provider-c"], "effort": "high" }
  ],
  "gate": [],
  "timeoutSeconds": 900
}
```

- Pi skips the primary model, including the same model ID under a listed provider alias. It takes the first remaining seat and the next whose `providers` do not overlap, even if unavailable. List all provider aliases for each lab consistently. A different model from the primary’s lab can review.
- An empty `gate` reviews every eligible draft. To skip trivial replies, set it to a list of model IDs like `["provider-a/model-a"]`. The first available gate gets the request and draft excerpts. Gate errors default to review.
- Timeout is per reviewer invocation. Optional `fast: true` sets `PI_FAST_MODE_FORCE=1`; it only has an effect with separate support for that variable.

## Use

- `/doods` toggles the session. `/doods on` enables answer review and automatic coding delegation. Assistant text stops streaming while Pi holds the draft. Press **Esc** during answer review to skip it. Cancelling an implementation cannot grant approval.
- `/doods status` shows reviewers and shell availability. For questions, if both reviewers fail, you get the unreviewed draft. If only one responds, its findings can still trigger revision.
- `/doods off` disables review. Pi can suggest enabling it once per session via a confirmation prompt.

## Delegated implementation

With Doods on, questions follow the usual answer review. For ordinary coding tasks, Pi delegates a single contract. Only enable this in trusted projects.

```text
Primary inspects → submits contract + writable paths + check
  ├─ Either reviewer objects or fails → stop; primary resolves and resubmits
  └─ Both explicitly approve → DeepSeek proposes edits or asks a question
       └─ Pi validates and applies edits → runs check → primary inspects results
```

The primary has read-only tools and `doods_implement` while Doods is on. `/doods off` restores direct tools. Contract review always runs, independent of the final-answer gate. A different model can be configured with `"implementer": "provider/model-id"` in `doods.json`. The default is `fireworks/accounts/fireworks/routers/deepseek-v4p1-flash-1214-ultrafast` at low effort. Check Fireworks authentication before use.

The implementer gets the contract, check and **full contents of every named file** without the session or any tools. Keep secrets out. Each contract can name up to 32 writable relative paths to UTF-8 files of at most 512,000 bytes each. Edits and new files are supported. Doods rejects traversal, symlinks, hard links and ambiguous paths. Writes are sequential. A later error or failed check can leave changes to inspect.

### Shell sandbox

Reviewer shells and verification use the same filesystem policy. Check `/doods status` for shell availability. Doods probes the sandbox at runtime, not just whether its binary exists.

- **macOS:** `/usr/bin/sandbox-exec`.
- **Linux:** `/usr/bin/bwrap` (Bubblewrap) with user namespaces enabled and support for `--disable-userns`. Install the `bubblewrap` package if needed. Some container and distribution policies restrict user namespaces.

The project stays read-only to shell commands. Each verification gets disposable `TMPDIR`, `TMP`, `TEMP`, `XDG_CACHE_HOME` and `npm_config_cache` paths. Each reviewer invocation gets its own scratch space too. Use those paths rather than hardcoding `/tmp` or writing caches in the project. The network remains accessible.

If the probe fails, reviewers have no shell. Single contracts can still apply edits but report the check for manual execution. Handoffs stop before implementation. Doods never retries a failed sandbox command outside the sandbox.

### Resolved handoffs

Give Pi the handoff in the same session with Doods on. When the behavior and decisions are settled, the primary checks them against the repository and treats them as constraints. It submits one manifest through `doods_implement`. A concrete contradiction or missing decision goes back to you.

```diff
 A request arrives with Doods on
 ├─ Question → review the draft as usual
 ├─ Ordinary change → approve one contract → delegate → check → primary inspects
-└─ Multi-task handoff → repeat the single-contract path for each task
+└─ Resolved handoff → validate paths, task IDs and dependencies
+   ├─ Invalid manifest → report the blocker before edits
+   └─ Both reviewers independently inspect the whole plan once
+      ├─ Objection or missing approval → stop before edits
+      └─ Both approve → run ready tasks in dependency order
+         ├─ Up to two disjoint proposals → apply and check each in order
+         ├─ Question or failure → stop and report completed and blocked work
+         └─ All tasks pass → run the integrated check
+            ├─ Failure → report partial work
+            └─ Both reviewers inspect the combined patch and check results
+               ├─ Objection or missing approval → report the blocker
+               └─ Both approve → primary inspects and reports the result
```

The internal manifest has a shared `plan`, a `tasks` array and one integrated `check`. Each task carries a unique `id`, a self-contained `contract`, writable `files`, its own `check` and optional `dependsOn` IDs and `context` paths. The runner adds the current contents of direct dependencies’ files to the task's read-only context unless the task also owns them. Up to 32 extra context paths can be named per task. Two tasks may share read-only inputs. A writer runs separately from any other reader or writer of that path.

Handoffs require the check sandbox. Each task runs once at most. Failure stops further work, including dependents. Inspect any partial writes before continuing. The final pair reviews the actual changes since the handoff began, including new files, against the approved specification and verification results. Both approvals are mandatory even when the answer gate would skip review. The handoff result takes the place of another draft review that turn.

Run `npm test` with simulated models. To also exercise the real default implementer on a disposable file, use `DOODS_LIVE_FIREWORKS=1 npm test` with `FIREWORKS_API_KEY` set and Pi's model catalog populated. The live test incurs API charges.

## Privacy and cost

Only use this where you trust the repository, Pi extensions and selected providers. Review adds model calls and can take minutes. Reviewers receive the request, draft, recent tool arguments and session path. They can read files outside the repo, including the transcript. Hidden drafts can remain in session logs.

Reviewers run as child Pi processes with MCP and skills disabled. The filesystem restrictions apply to shell commands, not the entire Pi child. Children inherit the environment and can load other extensions. Neither sandbox prevents reading files or contacting the network.

## Test

Run `npm test` with Pi, Bash and jq. For full coverage use tmux and a working shell sandbox on macOS or Linux. Tests install the local package into a temporary Pi profile and use scripted models by default.

Run `npm test -- handoff` for just the handoff cases. `DOODS_TEST_STUB_CHECKS=1 npm test -- handoff` substitutes scripted check results after the sandbox probe. It does not test shell enforcement or bypass the probe.
