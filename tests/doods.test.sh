#!/usr/bin/env bash
# Failure modes doods mode must survive. Every model is scripted, so the run is repeatable.
#  1. mode off                                   -> one primary request, no reviewer runs, draft delivered
#  2. on, gate says SKIP                         -> no reviewer runs, draft delivered
#  3. on, both reviewers find issues             -> blind round, cross round, one revision, revised answer delivered
#  4. the revision is itself reviewed            -> never: exactly two primary requests, no loop
#  5. on, both reviewers clean                   -> no cross round, no revision, draft delivered, stamp says clean
#  6. one reviewer errors                        -> the other's findings still reach the primary, ledger names the failure
#  7. both reviewers error                       -> draft delivered, stamp says unreviewed
#  8. a reviewer hangs                           -> killed at the timeout, treated as failed
#  9. the gate model errors                      -> fail open: the review runs
# 10. a reviewer writes to the project           -> blocked by the sandbox; its scratch dir stays writable
# 11. a reviewer process runs doods itself       -> never: no reviewer run spawns reviewers
# 12. roster settings                            -> each reviewer gets its model and effort; only the fast seat gets fast mode
# 13. mode off                                   -> the primary is told the mode exists and how to suggest it
# 14. mode on                                    -> the suggestion text is gone, the review notice is there
# 15. suggest_doods with no UI                   -> does not turn the mode on, tells the agent to mention /doods
# 16. /doods on in one session                   -> that session reviews; a new session does not
# 17. interactive: draft with findings           -> the draft never appears on screen, the revision and the stamp do
# 18. interactive: esc during the review         -> reviewers stop, the draft appears, stamp says skipped
# 19. interactive: one reviewer fails             -> the stamp names it and why
# 20. interactive: live reviewer output           -> tool calls, thinking, round 1 findings, and round 2 progress appear without raw json or draft leak
# 21. resolved handoff                           -> one full approval pair, bounded disjoint work, fresh inputs, checks, one combined review pair
# 22. invalid graph, unsafe path, missing approval -> no implementation or writes
# 23. clarification, bad edit or failed check    -> no retries or downstream work, partial progress reported
# 24. integration or combined review fails       -> never report completion, even with a skipping answer gate
set -uo pipefail

package="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
tmp=$(cd "$(mktemp -d)" && pwd -P)
trap 'tmux -S "$tmp/tmux.sock" kill-server 2>/dev/null; rm -rf "$tmp"' EXIT
fail=0 n=0

source_agent="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
agent="$tmp/agent"
mkdir -p "$agent/extensions" "$tmp/proj"
PI_CODING_AGENT_DIR="$agent" PI_OFFLINE=1 pi install "$package" || exit 1
cp "$package/tests/handoff.ts" "$agent/handoff.ts"
cat > "$agent/doods.json" <<'JSON'
{
  "roster": [
    { "label": "Primary", "model": "faux/primary", "effort": "high", "providers": ["faux"] },
    { "label": "Alias", "model": "alias/primary", "effort": "high", "providers": ["alias", "faux"] },
    { "label": "DoodA", "model": "faux/dood-a", "effort": "xhigh", "providers": ["lab-a"], "fast": true },
    { "label": "DuplicateLab", "model": "faux/extra", "effort": "high", "providers": ["lab-a"] },
    { "label": "DoodB", "model": "faux/dood-b", "effort": "high", "providers": ["faux", "lab-b"] }
  ],
  "implementer": "faux/implementer",
  "gate": ["faux/gate"],
  "timeoutSeconds": 6
}
JSON
cat > "$agent/extensions/faux.ts" <<'TS'
import { appendFileSync } from "node:fs";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { fauxAssistantMessage, fauxProvider, fauxText, fauxThinking, fauxToolCall } from "@earendil-works/pi-ai";
import { handoff } from "../handoff";

const json = (value: unknown) => "```json\n" + JSON.stringify(value) + "\n```";

export default function (pi: ExtensionAPI) {
	const ids = ["primary", "dood-a", "dood-b", "extra", "gate", "implementer"];
	const faux = fauxProvider({ provider: "faux", tokensPerSecond: Number(process.env.FAUX_TPS) || undefined, models: ids.map((id) => ({ id, reasoning: true })) });
	const scenario = process.env.SCENARIO ?? "";
	const plan = scenario.startsWith("plan-") && handoff(pi, scenario);
	const step = async (context: any, _options: any, _state: any, model: any) => {
		const all = JSON.stringify(context.messages);
		const argv = process.argv.join(" ");
		appendFileSync(process.env.FAUX_LOG!, JSON.stringify({
			model: model.id,
			effort: /--thinking (\w+)/.exec(argv)?.[1],
			fast: process.env.PI_FAST_MODE_FORCE ?? "",
			child: process.env.DOODS_CHILD ?? "",
			round2: all.includes("ROUND 2"),
			ledger: all.includes("[doods review"),
			suggestGuide: all.includes("Doods mode exists and is currently off"),
			collective: all.includes("first-person plural"),
			activeGuide: all.includes("Doods mode is on. Your final message"),
		}) + "\n");
		const toolResults = context.messages.filter((m: any) => m.role === "toolResult");
		if (plan) return plan(context, model.id, toolResults);

		if (scenario.startsWith('build-')) {
			if (model.id === 'gate') return fauxAssistantMessage('SKIP');
			if (model.id === 'primary') {
				if (!toolResults.length) return fauxAssistantMessage([fauxToolCall('write', {path:'early.txt', content:'oops'})], {stopReason:'toolUse'});
				if (toolResults.length === 1) return fauxAssistantMessage([fauxToolCall('doods_implement', {
					contract:'Change the exported port from 9090 to 8080. Preserve all other bytes.',
					files: scenario === 'build-link' ? ['link.js'] : ['port.js'],
					check: scenario === 'build-fail' ? 'exit 7' : scenario === 'build-scratch'
						? 'test -n "$TMPDIR" && test -n "$XDG_CACHE_HOME" && test "$TMPDIR" != "$XDG_CACHE_HOME" && echo temp > "$TMPDIR/ok" && echo cache > "$XDG_CACHE_HOME/ok" && ! touch check-leak && echo scratch="$TMPDIR" && echo cache="$XDG_CACHE_HOME"'
						: 'grep -q 8080 port.js',
				})], {stopReason:'toolUse'});
				return fauxAssistantMessage(toolResults.at(-1).content[0].text);
			}
			if (model.id === 'implementer') {
				if (scenario === 'build-ask') return fauxAssistantMessage(JSON.stringify({question:'Which port?'}));
				const edits = [{path:'port.js',oldText:'9090',newText:'8080'}];
				if (scenario === 'build-scope') edits.push({path:'oops.js',oldText:'',newText:'oops'});
				return fauxAssistantMessage(JSON.stringify({edits}));
			}
			if (scenario === 'build-veto') return fauxAssistantMessage('malformed verdict');
			if (scenario === 'build-issues' && model.id === 'dood-b') {
				return fauxAssistantMessage(json({verdict:'issues', findings:[{claim:'port',problem:'Review required',evidence:'port.js:1',severity:'major'}]}));
			}
			return fauxAssistantMessage(json({verdict:'clean',findings:[]}));
		}
		if (model.id === "gate") {
			if (scenario === "gate-error") return fauxAssistantMessage("", { stopReason: "error", errorMessage: "gate down" });
			return fauxAssistantMessage(scenario === "gate-skip" ? "SKIP" : "REVIEW");
		}
		if (model.id === "primary") {
			if (all.includes("[doods review")) return fauxAssistantMessage("REVISED the server listens on port 8080");
			if (scenario === "suggest" && !toolResults.length) return fauxAssistantMessage([fauxToolCall("suggest_doods", { reason: "tough one" })], { stopReason: "toolUse" });
			return fauxAssistantMessage("DRAFT the server listens on port 9090");
		}
		if (all.includes("ROUND 2")) {
			const other = model.id === "dood-a" ? "B1" : "A1";
			const stance = model.id === "dood-a" ? "dispute" : "agree";
			return fauxAssistantMessage(json({ positions: [{ id: other, stance, evidence: `checked by ${model.id}` }], withdrawn: [] }));
		}
		if (model.id === "dood-a") {
			if (scenario === "both-fail") return fauxAssistantMessage("", { stopReason: "error", errorMessage: "a down" });
			if (scenario === "live") {
				if (!toolResults.length) {
					return fauxAssistantMessage([
						fauxThinking("Verifying config.yml port binding."),
						fauxToolCall("bash", { command: "echo port=8080" }),
					], { stopReason: "toolUse" });
				}
				return fauxAssistantMessage("Verified config.yml.\n" + json({ verdict: "issues", findings: [{ claim: "port 9090", problem: "config says 8080", evidence: "config.yml:3", severity: "blocker" }] }));
			}
			if (!toolResults.length) {
				const command = 'echo x > pwned.txt 2>/dev/null; echo "project=$?"; echo y > "$TMPDIR/ok.txt"; echo "scratch=$?"; test -n "$XDG_CACHE_HOME" && echo z > "$XDG_CACHE_HOME/reviewer"; echo "cache=$?"';
				return fauxAssistantMessage([fauxToolCall("bash", { command })], { stopReason: "toolUse" });
			}
			appendFileSync(process.env.FAUX_LOG!, JSON.stringify({ bash: JSON.stringify(toolResults[0].content) }) + "\n");
			if (scenario === "clean") return fauxAssistantMessage(json({ verdict: "clean", findings: [] }));
			return fauxAssistantMessage("Checked.\n" + json({ verdict: "issues", findings: [{ claim: "port 9090", problem: "config says 8080", evidence: "config.yml:3", severity: "blocker" }] }));
		}
		if (scenario === "b-error" || scenario === "both-fail") return fauxAssistantMessage("", { stopReason: "error", errorMessage: "b down" });
		if (scenario === "b-hang" || scenario === "hang") await new Promise((resolve) => setTimeout(resolve, 120_000));
		if (scenario === "live") {
			await new Promise((resolve) => setTimeout(resolve, 2000));
			return fauxAssistantMessage([
				fauxThinking("Checking server listener startup path."),
				fauxText(json({ verdict: "issues", findings: [{ claim: "listens", problem: "no listener is started", evidence: "server.ts:10", severity: "major" }] })),
			]);
		}
		if (scenario === "clean") return fauxAssistantMessage(json({ verdict: "clean", findings: [] }));
		return fauxAssistantMessage(json({ verdict: "issues", findings: [{ claim: "listens", problem: "no listener is started", evidence: "server.ts:10", severity: "major" }] }));
	};
	faux.setResponses(Array.from({ length: 40 }, () => step));
	pi.registerProvider(faux.provider);
}
TS

export PI_CODING_AGENT_DIR="$agent" PI_OFFLINE=1 FAUX_LOG="$tmp/faux.log"
unset DOODS_CHILD PI_FAST_MODE_FORCE

run() { # run <scenario> <session name> <pi args...>
  local scenario=$1 session=$2; shift 2
  : > "$FAUX_LOG"; rm -f "$tmp/proj/pwned.txt"
  local runner=(pi)
  if [[ $scenario == *-nosandbox ]]; then
    case $(uname -s) in
      Darwin) runner=(/usr/bin/sandbox-exec -p '(version 1)(allow default)(deny process-exec (literal "/usr/bin/sandbox-exec"))' pi) ;;
      Linux) runner=(/usr/bin/bwrap --bind / / --dev /dev --ro-bind /usr/bin/false /usr/bin/bwrap -- pi) ;;
    esac
  fi
  out=$(cd "$tmp/proj" && SCENARIO="$scenario" "${runner[@]}" -p --no-mcp --session-dir "$tmp/s-$session" --model faux/primary "$@" 2>"$tmp/stderr.log")
  sess=$(cat "$tmp/s-$session"/*.jsonl 2>/dev/null)
}
calls() { jq -c "select(.model == \"$1\")" "$FAUX_LOG" | wc -l | tr -d ' '; }
stamp() { jq -rs 'map(select(.type == "custom" and .customType == "doods-review")) | last | .data.status // "none"' <<<"$sess"; }
check() { # check <label> <actual> <expected>
  n=$((n + 1))
  if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: want '$3', got '$2'"; fail=$((fail + 1)); fi
}
has() { # has <label> <haystack> <pattern>
  n=$((n + 1))
  if grep -qE -- "$3" <<<"$2"; then echo "ok   $1"; else echo "FAIL $1: no match for '$3' in: ${2:0:400}"; fail=$((fail + 1)); fi
}
lacks() {
  n=$((n + 1))
  if grep -qE -- "$3" <<<"$2"; then echo "FAIL $1: found '$3'"; fail=$((fail + 1)); else echo "ok   $1"; fi
}

for caseName in ok reverse reader peer changed large duplicate missing cycle path link overlap noinput alias veto malformed truncated ambiguous offline scope ask fail stale integration objection unapproved; do
  scenario=plan-$caseName
  echo seed > "$tmp/proj/left.txt"
  echo fixed > "$tmp/proj/shared.txt"
  ln -sf shared.txt "$tmp/proj/alias.txt"
  rm -f "$tmp/proj/"{right,other,report}.txt
  run "$scenario" "$scenario" '/doods on' 'Implement the signed-off handoff. Keep the wire format.'
  case "$caseName" in
    ok)
      check 'plan: primary receives handoff guidance' "$(jq -rs 'any(.[]; .guided)' "$FAUX_LOG")" true
      check 'plan: both see the entire plan before any work, then the combined patch and checks once' \
        "$(jq -rcs '[.[] | .review // .start // .verified // empty]' "$FAUX_LOG")" \
        '["before","before","left","right","left","right","update","other","update","other","report","report","all","after","after"]'
      check 'plan: both independent reviewers in both phases' "$(calls dood-a)/$(calls dood-b)" 2/2
      check 'plan: sorted independent work overlaps, bounded to two' "$(jq -rs '[.[] | .inFlight // empty] | max' "$FAUX_LOG")" 2
      check 'plan: tool-free, approved task inputs and fresh read-only dependencies' "$(jq -rs '[.[] | select(.validInput)] | length' "$FAUX_LOG")" 5
      check 'plan: shared target serialized' "$(<"$tmp/proj/left.txt")" omega
      has 'plan: integrated and independently approved' "$out" 'Combined review passed' ;;
    reverse|reader)
      check "$scenario: later task sees verified file" "$(jq -rcs '[.[] | .start // .verified // empty]' "$FAUX_LOG")" '["left","left","report","report","all"]'
      has "$scenario: both tasks complete" "$out" 'Combined review passed' ;;
    peer)
      check 'plan: no writes after a concurrent clarification' "$(<"$tmp/proj/left.txt")" seed
      check 'plan: peer clarification halts pending tasks' "$(calls implementer)" 2
      has 'plan: peer question escalated' "$out" 'right.*Which encoding' ;;
    changed)
      check 'plan: recheck read-only inputs before applying a queued proposal' "$(test -e "$tmp/proj/right.txt" && echo wrote || echo blocked)" blocked
      has 'plan: prior verified work reported' "$out" 'Completed: left.*Blocked: right, report' ;;
    large)
      check 'plan: more than 32 total files with one pair per stage' "$(calls implementer)/$(calls dood-a)/$(calls dood-b)" 34/2/2
      check 'plan: both reviewers get complete large patch and check evidence' "$(jq -rcs '[.[] | .review // empty]' "$FAUX_LOG")" '["before","before","after","after"]'
      has 'plan: large handoff succeeds' "$out" 'Combined review passed' ;;
    duplicate|missing|cycle|path|link|overlap|noinput|alias)
      check "$scenario: rejected before any review or implementation" "$(calls dood-a)$(calls dood-b)$(calls implementer)" 000
      has "$scenario: blocked IDs reported" "$out" 'Completed: none.*Blocked: .*left'
      has "$scenario: explicit validation error" "$out" 'Duplicate|Unknown dependency|[Cc]ycle|Invalid relative path|Not a canonical path|[Rr]ead-only|Ambiguous file aliases' ;;
    veto|malformed|truncated|ambiguous|offline)
      check "$scenario: one review per seat, no implementation" "$(calls dood-a)$(calls dood-b)$(calls implementer)" 110
      check "$scenario: preflight left disk untouched" "$(<"$tmp/proj/left.txt")" seed
      has "$scenario: missing approval blocks" "$out" 'Blocked before implementation' ;;
    scope|ask|fail|stale)
      check "$scenario: no retry or dependent" "$(calls implementer)" 1
      check "$scenario: read-only input intact" "$(<"$tmp/proj/shared.txt")" fixed
      has "$scenario: reports blocked work" "$out" 'Blocked: .*report'
      case "$caseName" in
        scope) has 'plan: cannot edit context' "$out" 'out-of-scope' ;;
        ask) has 'plan: clarification escalated' "$out" 'Which encoding' ;;
        stale) check 'plan: concurrent edit left untouched' "$(<"$tmp/proj/left.txt")" 'concurrent edit'
               has 'plan: stale proposal blocked' "$out" 'Changed during implementation' ;;
        fail) has 'plan: failed check identifies partial write' "$out" 'left.txt.*check failed' ;;
      esac ;;
    integration)
      has 'plan: failed integration escalated' "$out" 'Integration check failed'
      check 'plan: no success review on failing integration' "$(calls dood-a)$(calls dood-b)" 11 ;;
    objection|unapproved)
      check "$scenario: actual work reviewed despite gate skip" "$(calls dood-a)$(calls dood-b)" 22
      has "$scenario: completed tasks visible" "$out" 'Completed: left, report'
      has "$scenario: missing combined approval blocks" "$out" 'Combined review blocked' ;;
  esac
  if [[ "$caseName" != ok && "$caseName" != reverse && "$caseName" != reader && "$caseName" != large ]]; then
    lacks "$scenario: no false success" "$out" 'Combined review passed'
  fi
done
rm -f "$tmp/proj/"{left,shared,alias,right,other,report}.txt "$tmp/proj/"item*.txt
if [[ ${1:-} == handoff ]]; then
  echo "$n checks, $fail failed"
  exit $((fail > 0))
fi

run issues off "is the port right?"
check "1 off: draft delivered" "$out" "DRAFT the server listens on port 9090"
check "1 off: one primary request" "$(calls primary)" 1
check "1 off: no reviewer runs" "$(calls dood-a)$(calls dood-b)$(calls gate)" 000
check "13 off: primary told the mode exists" "$(jq -c 'select(.model == "primary") | .suggestGuide' "$FAUX_LOG")" true

check "off: no collective voice instruction" "$(jq 'select(.model == "primary") | .collective' "$FAUX_LOG")" false

run gate-skip skip "/doods on" "thanks"
check "2 gate skip: draft delivered" "$out" "DRAFT the server listens on port 9090"
check "2 gate skip: no reviewer runs" "$(calls dood-a)$(calls dood-b)" 00
check "on: collective voice before review" "$(jq 'select(.model == "primary") | .collective' "$FAUX_LOG")" true
check "2 gate skip: no stamp" "$(stamp)" none

run issues issues "/doods on" "is the port right?"
check "3 issues: revised answer delivered" "$out" "REVISED the server listens on port 8080"
check "3 issues: stamp" "$(stamp)" revised
check "3 issues: blind round then cross round, per reviewer" "$(jq -c 'select(.model == "dood-b") | .round2' "$FAUX_LOG" | tr '\n' ' ')" "false true "
check "4 no loop: two primary requests" "$(calls primary)" 2
check "reviewers: distinct labs, primary lab allowed" "$(jq -rs '[.[] | select(.child == "1") | .model] | unique | join(",")' "$FAUX_LOG")" "dood-a,dood-b"
check "4 no loop: one gate request" "$(calls gate)" 1
ledger=$(jq -rs 'map(select(.type == "custom_message" and .customType == "doods-ledger")) | last | .content' <<<"$sess")
has "revision repeats collective voice instruction" "$ledger" 'first-person plural'
has "3 ledger carries A's finding with B's stance" "$ledger" 'A1 \(blocker, from DoodA\)'
has "3 ledger carries B agreeing" "$ledger" 'DoodB: agree'
has "3 ledger carries A disputing B" "$ledger" 'DoodA: dispute'
check "3 stamp counts the dispute" "$(jq -rs 'map(select(.customType == "doods-review")) | last | .data | "\(.findings)/\(.disputed)"' <<<"$sess")" "2/1"
has "10 sandbox: project write blocked, scratch writable" "$(jq -r 'select(.bash) | .bash' "$FAUX_LOG" | head -1)" 'project=1.*scratch=0.*cache=0'
check "10 sandbox: nothing written to the project" "$(ls "$tmp/proj")" ""
check "11 reviewers do not review" "$(jq -c 'select(.child == "1" and (.model == "primary" or .model == "gate"))' "$FAUX_LOG" | wc -l | tr -d ' ')" 0
check "12 fast seat: effort and fast mode" "$(jq -c 'select(.model == "dood-a") | "\(.effort) \(.fast)"' "$FAUX_LOG" | sort -u)" '"xhigh 1"'
check "12 other seat: effort, no fast mode" "$(jq -c 'select(.model == "dood-b") | "\(.effort) \(.fast)"' "$FAUX_LOG" | sort -u)" '"high "'
check "14 on: review notice replaces the suggestion" "$(jq -c 'select(.model == "primary") | "\(.suggestGuide) \(.activeGuide)"' "$FAUX_LOG" | head -1)" '"false true"'

run clean clean "/doods on" "is the port right?"
check "5 clean: draft delivered" "$out" "DRAFT the server listens on port 9090"
check "5 clean: stamp" "$(stamp)" clean
check "5 clean: no cross round, no revision" "$(jq -c 'select(.round2 or .ledger)' "$FAUX_LOG" | wc -l | tr -d ' ')" 0

run b-error berror "/doods on" "is the port right?"
check "6 one fails: revised answer delivered" "$out" "REVISED the server listens on port 8080"
ledger=$(jq -rs 'map(select(.customType == "doods-ledger")) | last | .content' <<<"$sess")
has "6 one fails: ledger names the failure" "$ledger" 'DoodB failed to respond'
has "6 one fails: survivor's finding kept" "$ledger" 'A1 \(blocker'
check "6 one fails: no cross round" "$(jq -c 'select(.round2)' "$FAUX_LOG" | wc -l | tr -d ' ')" 0

run both-fail bothfail "/doods on" "is the port right?"
check "7 both fail: draft delivered" "$out" "DRAFT the server listens on port 9090"
check "7 both fail: stamp" "$(stamp)" failed

started=$SECONDS
run b-hang hang "/doods on" "is the port right?"
check "8 hang: revised from the survivor" "$out" "REVISED the server listens on port 8080"
has "8 hang: stamp records the timeout" "$(jq -rs 'map(select(.customType == "doods-review")) | last | .data.doods[1].error' <<<"$sess")" 'timed out'
n=$((n + 1)); if (( SECONDS - started < 40 )); then echo "ok   8 hang: killed at the timeout"; else echo "FAIL 8 hang: took $((SECONDS - started))s"; fail=$((fail + 1)); fi

run gate-error gateerr "/doods on" "is the port right?"
check "9 gate error: review still runs" "$(stamp)" revised

run suggest suggest "tough question"
has "15 suggest without UI: points at /doods" "$(jq -rs 'map(select(.message.role == "toolResult")) | last | .message.content[0].text' <<<"$sess")" '/doods'
check "15 suggest without UI: mode stays off" "$(calls dood-a)" 0

run issues cmd "/doods on" "is the port right?"
check "16 /doods on: that session reviews" "$(stamp)" revised
check 'questions do not invoke the implementer' "$(calls implementer)" 0
run issues cmd2 "is the port right?"
check "16 a new session does not" "$(stamp)$(calls dood-a)" none0

run issues-nosandbox blocked-shell '/doods on' 'Check the port.'
has 'no sandbox: reviewer shell absent' "$(jq -r 'select(.bash) | .bash' "$FAUX_LOG")" 'Tool bash not found'
check 'no sandbox: no unrestricted shell writes' "$(test -e "$tmp/proj/pwned.txt" && echo wrote || echo blocked)" blocked
echo seed > "$tmp/proj/left.txt"
echo fixed > "$tmp/proj/shared.txt"
run plan-nosandbox blocked-plan '/doods on' 'Implement this handoff.'
has 'no sandbox: handoff blocked' "$out" 'No sandbox for handoff verification'
check 'no sandbox: implementer not called for handoff' "$(calls implementer)" 0
rm -f "$tmp/proj/left.txt" "$tmp/proj/shared.txt"
echo 'export const port = 9090;' > "$tmp/proj/port.js"
run build-nosandbox manual '/doods on' 'Set port to 8080.'
has 'no sandbox: single contract requires manual check' "$out" 'check not run. Verify manually:'

ln -s port.js "$tmp/proj/link.js"
for scenario in build-ok build-scratch build-scope build-veto build-ask build-fail build-link build-issues; do
  echo 'export const port = 9090;' > "$tmp/proj/port.js"
  run "$scenario" "$scenario" '/doods' 'Change port to 8080.'
  case "$scenario" in
    build-ok)
      check 'build: primary cannot write directly' "$(test -f "$tmp/proj/early.txt" && echo wrote || echo blocked)" blocked
      check 'build: both reviewers before implementer' "$(jq -rs '[.[] | select(.child=="1" or .model=="implementer") | .model] | [ (.[0:2]|sort), .[2:] ]' -c "$FAUX_LOG")" '[["dood-a","dood-b"],["implementer"]]'
      check 'build: applied reviewed edit' "$(<"$tmp/proj/port.js")" 'export const port = 8080;'
      has 'build: verification passed' "$out" 'check passed' ;;
    build-scratch)
      has 'sandbox: verification can write isolated temp and cache, not project' "$out" 'check passed'
      for var in scratch cache; do
        dir=$(grep "^$var=/" <<<"$out" | cut -d= -f2-)
        check "sandbox: $var directory cleaned up" "$(test -n "$dir" && ! test -e "$dir" && echo removed)" removed
      done
      check 'sandbox: verification left no project file' "$(test -e "$tmp/proj/check-leak" && echo leak || echo clean)" clean ;;
    build-fail) has 'build: no false green' "$out" 'check failed' ;;
    *) check "$scenario: no edits" "$(<"$tmp/proj/port.js")" 'export const port = 9090;'
       case "$scenario" in
         build-link) has 'build: reject symlink' "$out" 'Not a canonical path' ;;
         build-issues) check 'build: objection blocks implementer' "$(calls implementer)" 0
                       has 'build: objection returned to primary' "$out" 'Review required' ;;
         build-veto) check 'build: malformed verdict blocks implementation' "$(calls implementer)" 0 ;;
         build-scope) check 'build: no stray file' "$(test -f "$tmp/proj/oops.js" && echo wrote || echo blocked)" blocked ;;
         build-ask) has 'build: ambiguity escalated' "$out" 'Which port' ;;
       esac ;;
  esac
done

run build-ok explicit '/doods on' 'Change port to 8080.'
check 'explicit on delegates too' "$(calls implementer)" 1
run build-ok disabled '/doods on' '/doods off' 'Change port to 8080.'
check 'off restores direct writes' "$(<"$tmp/proj/early.txt")" oops
check 'off removes delegation' "$(calls implementer)" 0

if command -v tmux >/dev/null; then
  tui() { # tui <scenario> <session name>
    : > "$FAUX_LOG"
    tmux -S "$tmp/tmux.sock" kill-server 2>/dev/null
    tmux -S "$tmp/tmux.sock" new-session -d -x 150 -y 50 -c "$tmp/proj" \
      "SCENARIO=$1 FAUX_TPS=40 pi --no-mcp --session-dir $tmp/s-$2 --model faux/primary"
    for _ in $(seq 1 100); do [[ -n "$(tmux -S "$tmp/tmux.sock" capture-pane -p 2>/dev/null | tr -d '[:space:]')" ]] && break; sleep 0.2; done
    sleep 1
    tmux -S "$tmp/tmux.sock" send-keys "/doods on" Enter
    sleep 1
    tmux -S "$tmp/tmux.sock" send-keys "is the port right?" Enter
  }
  frames=""
  snap() { screen=$(tmux -S "$tmp/tmux.sock" capture-pane -p -S -200 2>/dev/null); frames+=$'\n'"$screen"; }

  tui issues tui
  for _ in $(seq 1 300); do snap; grep -q 'answer revised' <<<"$screen" && grep -q 'REVISED the server' <<<"$screen" && break; sleep 0.1; done
  sleep 0.5; snap
  has "17 interactive: revision shown" "$screen" 'REVISED the server listens on port 8080'
  has "17 interactive: stamp shown" "$screen" 'doods · DoodA xhigh \+ DoodB high · 2 findings, 1 disputed, answer revised'
  has "17 interactive: progress line shown while reviewing" "$frames" 'doods · round [12]/2'
  lacks "17 interactive: draft never on screen" "$frames" 'DRAFT'

  tui hang tuiesc
  frames=""
  for _ in $(seq 1 100); do snap; grep -q 'doods · round 1/2' <<<"$screen" && break; sleep 0.1; done
  lacks "18 esc: draft hidden while reviewing" "$frames" 'DRAFT'
  tmux -S "$tmp/tmux.sock" send-keys Escape
  for _ in $(seq 1 80); do snap; grep -q 'review skipped' <<<"$screen" && break; sleep 0.1; done
  has "18 esc: draft appears" "$screen" 'DRAFT the server listens on port 9090'
  has "18 esc: stamp says skipped" "$screen" 'review skipped, answer unreviewed'
  sleep 1
  check "18 esc: reviewers stopped" "$(pgrep -f "$tmp/s-tuiesc" | wc -l | tr -d ' ')" 1

  tui b-error tuipartial
  for _ in $(seq 1 300); do snap; grep -q 'answer revised' <<<"$screen" && break; sleep 0.1; done
  has "19 partial: stamp names the failed reviewer" "$screen" 'DoodB high \(failed\) · 1 finding, answer revised · .* · DoodB failed: b down'

  tui live tuilive
  frames=""
  for _ in $(seq 1 300); do snap; grep -q 'answer revised' <<<"$screen" && grep -q 'REVISED the server' <<<"$screen" && break; sleep 0.1; done
  has "20 live: shows reviewer thinking" "$frames" 'Verifying config\.yml port binding|Checking server listener startup'
  has "20 live: shows reviewer tool call" "$frames" 'bash echo port=8080'
  has "20 live: shows completed dood findings while peer runs" "$frames" 'blocker +config says 8080 \(config\.yml:3\)'
  has "20 live: shows round 2 cross-examining" "$frames" 'doods · round 2/2 · cross-examining'
  lacks "20 live: does not dump raw findings json" "$frames" '"verdict"'
  lacks "20 live: draft still never on screen" "$frames" 'DRAFT'
  tmux -S "$tmp/tmux.sock" kill-server 2>/dev/null
else
  echo "skip 17-20: tmux not installed"
fi

if [[ ${DOODS_LIVE_FIREWORKS:-0} == 1 ]]; then
  cp "$source_agent/models-store.json" "$agent/models-store.json"
  jq 'del(.implementer) | .timeoutSeconds = 60' "$agent/doods.json" > "$tmp/live.json"
  mv "$tmp/live.json" "$agent/doods.json"
  echo 'export const port = 9090;' > "$tmp/proj/port.js"
  run build-live fireworkslive '/doods on' 'Change port to 8080.'
  has 'live Fireworks: approved edit verified' "$out" 'check passed'
  check 'live Fireworks: exact file' "$(<"$tmp/proj/port.js")" 'export const port = 8080;'
fi

echo "$n checks, $fail failed"
exit $((fail > 0))
