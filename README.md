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

- `/doods on` enables review for this session. Assistant text stops streaming while Pi holds the draft. Press **Esc** during review to skip it.
- `/doods status` shows reviewers and shell availability. Check the review result: if both reviewers fail, you get the unreviewed draft. If only one responds, its findings can still trigger revision.
- `/doods off` disables review. Pi can suggest enabling it once per session via a confirmation prompt.

## Privacy and cost

Only use this where you trust the repository, Pi extensions and selected providers. Review adds model calls and can take minutes. Reviewers receive the request, draft, recent tool arguments and session path. They can read files outside the repo, including the transcript. Hidden drafts can remain in session logs.

Reviewers run as child Pi processes with MCP and skills disabled. On macOS with `sandbox-exec`, the bash wrapper restricts file writes to scratch space and /dev, **not network access**. Otherwise the requested tools are read, grep, find and ls. This is not process isolation: children inherit the environment and can load other extensions.

## Test

Run `npm test` with Pi, Bash and jq. For full coverage use macOS with sandbox-exec and tmux; the write-blocking check requires that sandbox and terminal checks skip without tmux. Tests install the local package into a temporary Pi profile and use scripted models, not paid API calls.
