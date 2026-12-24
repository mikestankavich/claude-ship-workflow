#!/usr/bin/env bash
# Every skill must have parseable frontmatter, a description, and must not
# leak project-specific values or contradict the plan's hard rules.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/test-helpers.sh"

SKILLS="$REPO_ROOT/skills"

frontmatter() { sed -n '/^---$/,/^---$/p' "$1" | sed -e '1d' -e '$d'; }
fm_field() { frontmatter "$1" | sed -n "s/^$2: *//p" | head -1; }

# A test file that asserts nothing must never report success: fail loudly if
# skills/ is missing, and fail if it exists but contains zero skill
# directories, rather than letting the loop below iterate zero times and
# report a silent green.
if [ ! -d "$SKILLS" ]; then
  FAILURES=$((FAILURES + 1))
  printf 'FAIL skills/ directory does not exist\n' >&2
fi

skill_count=0
for dir in "$SKILLS"/*/; do
  [ -d "$dir" ] || continue
  skill_count=$((skill_count + 1))
  name=$(basename "$dir")
  file="$dir/SKILL.md"

  if [ -f "$file" ]; then
    PASSES=$((PASSES + 1))
  else
    FAILURES=$((FAILURES + 1))
    printf 'FAIL %s has no SKILL.md\n' "$name" >&2
    continue
  fi

  first_line=$(head -1 "$file")
  delim_count=$(grep -c '^---$' "$file" || true)

  assert_eq "$first_line" "---" "$name: starts with frontmatter"

  # Guard the shape before trusting frontmatter()/fm_field(): with only one
  # "---" line, the sed range runs to EOF and body text reads as frontmatter
  # fields. Require an opening "---" on line 1 and a second "---" to close
  # the block; otherwise record the failure and skip parsing this file's
  # fields rather than reading its body as frontmatter.
  if [ "$first_line" != "---" ] || [ "$delim_count" -lt 2 ]; then
    FAILURES=$((FAILURES + 1))
    printf 'FAIL %s: malformed frontmatter block (no closing ---)\n' "$name" >&2
    continue
  fi

  # fm_field() is a sed match and accepts lines a YAML parser rejects. Claude Code
  # drops a skill with invalid frontmatter from the model's list without an error.
  if yaml_error=$(python3 -c '
import sys, yaml
text = open(sys.argv[1], encoding="utf-8").read()
if not isinstance(yaml.safe_load(text.split("\n---\n", 1)[0]), dict):
    sys.exit("frontmatter is not a mapping")
' "$file" 2>&1); then
    PASSES=$((PASSES + 1))
  else
    FAILURES=$((FAILURES + 1))
    printf 'FAIL %s: frontmatter is not valid YAML (needs python3 with PyYAML):\n%s\n' "$name" "$yaml_error" >&2
  fi

  assert_eq "$(fm_field "$file" name)" "$name" "$name: frontmatter name matches its directory"

  desc=$(fm_field "$file" description)
  if [ -n "$desc" ]; then
    PASSES=$((PASSES + 1))
  else
    FAILURES=$((FAILURES + 1))
    printf 'FAIL %s: empty description\n' "$name" >&2
  fi

  # No Trakrf values may leak out of examples/ and docs/ into the skills.
  # Patterns are narrowed to the actual Trakrf values, not generic English:
  # bare "TRA-" false-positives on words like "extra-careful", and bare
  # "just validate" false-positives on ordinary prose about the config key
  # named "validate" that skills legitimately reference by name. "just
  # backend migrate-checksums" is the real gate command that must never leak.
  for leak in "TRA-[0-9]" "just backend migrate-checksums" "trakrf"; do
    if grep -qiE -- "$leak" "$file"; then
      FAILURES=$((FAILURES + 1))
      printf 'FAIL %s: leaks project-specific value: %s\n' "$name" "$leak" >&2
    else
      PASSES=$((PASSES + 1))
    fi
  done
done

if [ "$skill_count" -eq 0 ]; then
  FAILURES=$((FAILURES + 1))
  printf 'FAIL no skill directories found under skills/\n' >&2
fi

# --- assert_contains vs assert_guards, throughout this file ---
#
# Every assertion here guards a behaviour some skill documents, and its job is to
# go red when that behaviour is removed. A whole-file `assert_contains` only does
# that while its needle occurs *nowhere else in the file*: the moment it also
# appears somewhere the behaviour does not live, a revert leaves the needle
# behind and the assertion stays green while guarding nothing. That is #69.
#
# So the rule in this file is mechanical rather than stylistic: **if the needle
# is not unique to the behaviour's own region, the assertion uses
# `assert_guards`** and names the region it protects. A needle that occurs once
# already has the property — it vanishes with the region — and stays on
# `assert_contains`.
#
# A deliberate consequence: a region is *not* required to be the only place the
# needle appears in the file. Every skill restates its load-bearing rules in
# `## Red flags`, and this file separately asserts those restatements. Requiring
# the needle to be absent outside its region would fail on that convention
# working as intended, and would only be the uniqueness rule under another name.
# Present-inside-the-region is what makes a revert bite; that is the whole
# contract.
#
# **A needle must not straddle a line wrap.** Both `assert_contains` and
# `assert_guards` match against the file's text as written, so a phrase the skill
# happens to break across two lines is not found — the assertion goes red against
# prose that says exactly the right thing. The failure looks like a missing rule
# and is actually a wrap, which is an expensive minute every time. Keep needles
# short enough to survive reflowing, and where a long phrase is the thing worth
# guarding, put it on its own line in the skill.

# --- work: the hard stop and the tools it must reach for ---
work="$SKILLS/work/SKILL.md"
assert_contains "$(cat "$work")" "csw-ticket normalize" "work: normalises the ticket reference"
assert_contains "$(cat "$work")" "csw-ticket branch" "work: derives the branch name"
assert_guards "$work" '^## Step 6: Validate' '^## Step 7: Commit and open the PR' \
  "csw-gates" "work: runs diff-triggered gates"
assert_guards "$work" '^## Step 4: Open an isolated workspace' '^## Step 5: Do the work' \
  "EnterWorktree" "work: prefers the native worktree tool"
# EnterWorktree derives its own branch name — sanitising "/" and prefixing the result — so the
# branch lands as worktree-<type>+<ticket>-<slug> rather than what csw-ticket branch printed.
# Trackers scan branch names for ticket ids and csw:cleanup deletes branches by name, so the
# generated name has to be restored rather than accepted.
assert_guards "$work" '^## Step 4: Open an isolated workspace' '^## Step 5: Do the work' \
  "git branch -m" "work: restores the generated branch name when the native tool renames it"
assert_contains "$(cat "$work")" "--draft" "work: knows the draft-PR rule"
assert_contains "$(cat "$work")" "Hold for review is a hard stop" "work: states the hard stop"
assert_contains "$(cat "$work")" "No PR means Step 9, not Step 8" "work: Step 7 failures route to Step 9"
assert_contains "$(cat "$work")" 'csw-gates --worktree "<baseBranch>"' \
  "work: Step 6 gates the working tree, not a bare baseBranch diff"
# The old Step 6 hand-rolled the union out of `git status --porcelain | cut | sed`, which git's
# own quoting, rename format, and untracked-directory collapsing all broke. Deriving the list
# in the shell is the bug; --worktree exists so the skill does not have to.
if grep -q 'git status --porcelain' "$work"; then
  FAILURES=$((FAILURES + 1))
  printf 'FAIL work: Step 6 must not hand-roll the file list out of git status\n' >&2
else
  PASSES=$((PASSES + 1))
fi
assert_contains "$(cat "$work")" "returning control to the" \
  "work: Step 8's hard stop acknowledges being dispatched from csw:batch"
if grep -q "gh pr merge" "$work"; then
  FAILURES=$((FAILURES + 1))
  printf 'FAIL work: must never merge\n' >&2
else
  PASSES=$((PASSES + 1))
fi

# --- work: Step 1.5, the baseline ---
#
# The gate runs once, at Step 6, after the work exists. So a machine that was already broken
# before the dispatch started presents as a failure of the change, twenty minutes in, with a
# diff on top of it. Step 1.5 is the only place the run can observe its own before state.
baseline_start='^## Step 1\.5: Establish that the environment was already sane'
baseline_end='^## Step 2: Read the ticket and claim it'
# Empty is the default, and a repo that declared no baseline must see none of this — the same
# opt-in shape adrDir has. Without the gate, every existing repo grows a step it never chose.
assert_guards "$work" "$baseline_start" "$baseline_end" \
  "csw-config get baseline" "work: Step 1.5 is gated on baseline, so repos without one never see it"
# Red here means somebody else broke the machine. Absorbing it into the diff is how it gets
# rediscovered at Step 6 with a day's work stacked on top.
assert_guards "$work" "$baseline_start" "$baseline_end" \
  "not yours to fix" "work: a red baseline is reported, not absorbed"
# Without this, the next reader treats a green baseline as partial gate coverage — a claim it
# never made. The subject is the environment; the gate's subject is the change.
assert_guards "$work" "$baseline_start" "$baseline_end" \
  "not a pre-run of the gate" "work: a green baseline is not evidence about the work"
# Step 9's draft path carries work that exists. At Step 1.5 nothing has been built, so a draft
# PR would be an empty branch asking for review.
assert_guards "$work" "$baseline_start" "$baseline_end" \
  "nothing has been built yet" "work: a failing baseline stops and asks instead of drafting a PR"
# Ordering is the whole design: a fresh worktree has no installed dependencies, so a baseline
# run inside one fails for reasons that say nothing about the environment. Placing it before
# Step 2 also means a failing baseline leaves no half-claimed ticket behind.
baseline_line=$(grep -n "$baseline_start" "$work" | head -1 | cut -d: -f1)
work_step2_line=$(grep -n "$baseline_end" "$work" | head -1 | cut -d: -f1)
if [ -n "$baseline_line" ] && [ -n "$work_step2_line" ] && [ "$baseline_line" -lt "$work_step2_line" ]; then
  PASSES=$((PASSES + 1))
else
  FAILURES=$((FAILURES + 1))
  printf 'FAIL work: Step 1.5 must come before Step 2, so a red baseline leaves the ticket unclaimed\n' >&2
fi
# A batch subagent has nobody to ask, and batch's own Step 6 answers "cannot proceed" with a
# draft PR — the one thing Step 1.5 forbids, because at Step 1.5 there is no work to draft.
# Without this, an unattended run opens an empty draft against a machine fault.
assert_guards "$work" "$baseline_start" "$baseline_end" \
  "nobody to ask" "work: Step 1.5 says what a batch subagent does with a red baseline"
# Red flags are where an agent looks when it is about to rationalise its way past a step.
assert_contains "$(sed -n '/^## Red flags/,$p' "$work")" "baseline" \
  "work: red flags catch a red baseline being worked around"

# --- work: reading what csw:prep left behind ---
#
# Prep writes its spec and its open questions to a ticket comment. If Step 2 does not go and
# read that comment, prep is a command that produces nothing anyone consumes.
work_step2=$(sed -n '/^## Step 2/,/^## Step 3/p' "$work")
assert_contains "$work_step2" '**CSW prep**' \
  "work: Step 2 looks for the marker csw:prep writes"
assert_contains "$work_step2" "comments" \
  "work: Step 2 reads the ticket's comments, not only its description"
# A question prep asked and a human answered is a settled decision. Re-opening it burns the
# dispatch on a conversation that already happened.
assert_contains "$work_step2" "is a decision" \
  "work: an answered prep question is treated as settled, not re-litigated"
# Unanswered questions are the signal prep exists to produce. Guessing past them is exactly
# the wasted dispatch prep was added to avoid.
assert_contains "$work_step2" "rather than guessing" \
  "work: unanswered prep questions are not guessed past"
assert_contains "$work_step2" "Step 9" \
  "work: unanswered prep questions route to the draft path"
work_red_flags=$(sed -n '/^## Red flags/,$p' "$work")
assert_contains "$work_red_flags" "prep" \
  "work: red flags catch a dispatch that ignores the prep comment"

# --- work: the scope ledger ---
#
# The acceptance list is a coverage contract, and it has to exist on the ticket before the
# worktree opens: a list written after the work is a list shaped by what got built, which is
# the one thing it cannot be and still gate anything.
assert_contains "$work_step2" '**CSW scope**' \
  "work: Step 2 reads the scope ledger"
assert_contains "$work_step2" "before Step 4 opens the worktree" \
  "work: a derived acceptance list is posted before the worktree exists"
# Brief and state are different artifacts. Prep supersedes its own comment and relies on being
# its only author; a dispatch editing it breaks that and interleaves state with the brief.
assert_contains "$work_step2" "never edits" \
  "work: work does not write into prep's comment"
# Scope legitimately changes mid-flight, and the amendment is the review point. A ledger that
# can shrink silently is a hole wide enough to drop the original problem through.
assert_contains "$work_step2" "only with a reason from the same four" \
  "work: the ledger cannot shrink silently"

# --- work: mid-build discovery, collected at Step 5 and disposed at Step 6 ---
#
# Absorption is free only while the worktree is alive: context loaded, branch open, validate
# and csw-gates already wired. A finding that travels to Step 8 instead arrives after the PR
# is open, at the moment the reader's next move is merge — which is how one ticket becomes
# three dispatch/review/merge/cleanup cycles.
disposal_start='^## Step 6: Validate'
disposal_end='^## Step 7: Commit and open the PR'
assert_guards "$work" '^## Step 5: Do the work, autonomously' '^## Step 6: Validate' \
  "note it and keep going" "work: Step 5 collects discoveries instead of acting on them"
# Fold is the default and needs no justification; spinning out is what needs one. Stated the
# other way round, the surrounding scope discipline wins and every finding becomes a ticket.
assert_guards "$work" "$disposal_start" "$disposal_end" \
  "If you cannot name one, you fold it in" "work: fold is the default disposition"
assert_guards "$work" "$disposal_start" "$disposal_end" \
  "is not on the list" "work: the spin-out reasons are a closed list"
# Reason 4 is the softest of the four and the one protecting review quality, so it carries a
# mechanical test rather than a judgement call.
assert_guards "$work" "$disposal_start" "$disposal_end" \
  "would the pull request have to be retitled" "work: reason 4 has a mechanical test"
# A dropped finding nobody wrote down is rediscovered, re-triaged and re-filed on every future
# run over the same code.
assert_guards "$work" "$disposal_start" "$disposal_end" \
  "Dropping is written down" "work: drop is a first-class, recorded disposition"
# Unbounded absorption in an unattended run is the hazard the default trades into. The loop
# has to end on a number somebody can point at, not on a judgement about novelty.
assert_guards "$work" "$disposal_start" "$disposal_end" \
  "three passes" "work: absorption is capped"
# Same argument as the ADR pass: its own commit means rejecting it is one revert rather than
# surgery on a diff somebody wants to keep, which is what makes absorbing safe unattended.
assert_guards "$work" "$disposal_start" "$disposal_end" \
  "its own commit" "work: absorbed work is separately revertible"

# --- work: the interactive modifier, and everything it does not change ---

# The word has to be discoverable from the hint, or the only people who type it are the
# ones who already read the skill — and they are not who the ambiguity bit.
assert_contains "$(fm_field "$work" 'argument-hint')" "interactive" \
  "work: the interactive modifier is discoverable from the argument hint"
assert_contains "$(cat "$work")" "superpowers:brainstorming" \
  "work: interactive brainstorms the ticket before planning it"
assert_contains "$(cat "$work")" "wait for the answers" \
  "work: an interactive run waits for answers instead of proceeding unattended"

# Step 5 skips brainstorming because nobody is there to brainstorm with. On an interactive
# run somebody is, so the skip has to be conditional rather than absolute — an unconditional
# "skip brainstorming" in Step 5 silently undoes what Step 1 was asked to do.
assert_contains "$(cat "$work")" "unless this run is interactive" \
  "work: Step 5's skip-brainstorming rule yields to an interactive run"

# Silently discarding a word someone deliberately typed is how a dispatch does something
# other than what was asked. All three of these have to be present: what was passed, that
# it is not recognised, and the question.
assert_contains "$(cat "$work")" "An unrecognised modifier is not ignored" \
  "work: an unrecognised modifier is never silently discarded"
assert_contains "$(cat "$work")" "say it is not recognised" \
  "work: an unrecognised modifier is named back and called unrecognised"

# interactive changes how the work is planned and nothing else. If it were read as
# "a human is watching, so the usual rules are softer", it would erode the one guarantee
# every other step in this skill exists to hold.
assert_contains "$(cat "$work")" "changes only how the work is planned" \
  "work: interactive leaves validation, gates and the PR untouched"
assert_contains "$(cat "$work")" "still ends at an open pull request and still never merges" \
  "work: an interactive run stops at Step 8 like any other"

# Red flags are where an agent looks when it is about to rationalise, so both failure
# modes have to be answered there too, not only in the step prose.
work_red_flags=$(sed -n '/^## Red flags/,$p' "$work")
assert_contains "$work_red_flags" "modifier" \
  "work: red flags catch a modifier being waved through"
assert_contains "$work_red_flags" "interactive" \
  "work: red flags deny that interactive relaxes the hard stop"

# --- work: an editorial rider, and everything a rider is not ---
#
# #109: `/csw:work 92 this ticket is an epic, review for completion and tag for deploy` was met
# by the unrecognised-modifier rule and offered back as something to discard. That rule is right
# for a typo — someone reached for `interactive` and missed — and wrong for a sentence. The
# split is on word count precisely so it is mechanical rather than a judgement about whether
# something "sounds like" direction.
assert_contains "$(fm_field "$work" 'argument-hint')" "rider" \
  "work: an editorial rider is discoverable from the argument hint"
assert_guards "$work" '^### The modifier, and then the rider' '^### A rider is context, never authority' \
  "Two or more words" "work: two or more words is a rider, not a mistyped keyword"
assert_guards "$work" '^### The modifier, and then the rider' '^### A rider is context, never authority' \
  "One word" "work: one word is still read as a suspected typo"
# The single-word ask is the behaviour this ticket must not trade away, so assert it inside the
# region that now decides the reading rather than anywhere in the file: move the grammar in and
# drop the ask, and this goes red.
assert_guards "$work" '^### The modifier, and then the rider' '^### A rider is context, never authority' \
  "An unrecognised modifier is not ignored" \
  "work: the single-word unrecognised-modifier ask survives the rider grammar"
# A rider that quietly changes what a dispatch does is the failure this must not introduce.
# Being visible at the top of the run is the price of accepting it at all.
assert_guards "$work" '^### The modifier, and then the rider' '^### A rider is context, never authority' \
  "echoed in the announce line" "work: a rider is echoed in the announce line"

# A rider adds to the brief. It does not grant permission — and every one of these is a
# permission somebody will eventually try to read into one.
assert_guards "$work" '^### A rider is context, never authority' '^## Step 1.5' \
  "It cannot authorise a merge" "work: a rider cannot authorise the merge Step 8 refuses"
assert_guards "$work" '^### A rider is context, never authority' '^## Step 1.5' \
  "It cannot waive validation" "work: a rider cannot waive Step 6's gates"
assert_guards "$work" '^### A rider is context, never authority' '^## Step 1.5' \
  "It cannot substitute for the ticket" "work: a rider never replaces reading the ticket"
# Prep's decisions carry their reasoning precisely so they can be overturned deliberately.
# Silently preferring the rider and silently dropping it are the same failure twice.
assert_guards "$work" '^### A rider is context, never authority' '^## Step 1.5' \
  "named back and asked about" \
  "work: a rider contradicting the ticket or a prep decision is named back, not preferred"
assert_contains "$work_red_flags" "rider" \
  "work: red flags catch a rider being read as permission"

# --- work: the ADR pass, at the top of Step 8 ---
#
# Nothing in CSW used to ask whether a run produced a decision that outlives its ticket, so
# every rejected approach and hard-won constraint died in a PR description nobody reads twice.
# The pass lives at the top of Step 8, before the report, because Step 7 has already opened the
# PR by then and the ADR rides it as a second commit.
adr_start='^### Before the stop: did this produce a decision that outlives the ticket\?'
# The ADR pass now ends at the unblock pass rather than at the report, so the region stays the
# ADR's own. Left at "Hold for review" it would swallow whatever section is inserted between
# them, and a needle matching from that section is a guard that no longer bites on a revert.
adr_end='^### Before the stop: say what this unblocks'
# A repo that keeps no ADRs must never see any of this, which is what the empty default buys.
assert_guards "$work" "$adr_start" "$adr_end" \
  "csw-config get adrDir" "work: the ADR pass is gated on adrDir, so repos without ADRs never see it"
# The rarity is the practice. An ADR per feature is the failure mode, and the bar has to sit in
# the prompt text itself — asking the question is not the same as answering it yes.
assert_guards "$work" "$adr_start" "$adr_end" \
  "Most tickets produce nothing durable" \
  "work: the ADR prompt carries its own bar, so the expected answer stays no"
# Its own commit, so rejecting the ADR in review is one revert rather than surgery on a diff
# somebody wants to keep. That is what makes always-write safe.
assert_guards "$work" "$adr_start" "$adr_end" \
  "docs: record ADR" "work: the ADR lands as its own commit, never folded into the implementation"
# Gates are file-triggered, so a repo with a docs gate still gets it on the ADR path. Re-running
# the whole validate would double every ADR's cost against code that did not change.
assert_guards "$work" "$adr_start" "$adr_end" \
  "csw-gates --files" "work: the ADR commit re-runs the gates for its path, not the full validate"
# Two dispatches in one night both number from a directory neither can see the other writing.
# Without this line a dispatch reads its own collision as a mistake and starts inventing
# sequencing machinery for a problem review resolves in one rename.
assert_guards "$work" "$adr_start" "$adr_end" \
  "renumber" "work: an NNNN collision between concurrent dispatches is tolerated, not engineered around"
# An ADR that merges unnoticed is the only way always-write goes wrong, so it has to be
# announced where the human is already looking.
assert_guards "$work" "$adr_start" "$adr_end" \
  "proposed and revertible" "work: an ADR is announced as proposed, not as a decision already taken"
assert_guards "$work" '^\*\*Hold for review is a hard stop' '^Then stop\.' \
  "ADR" "work: Step 8's report names any ADR the run proposed"
assert_contains "$work_red_flags" "ADR" \
  "work: red flags catch an ADR written for a ticket that produced nothing durable"

# --- work: Step 8 reports what was disposed, and what an ADR does not discharge ---
#
# The report is what a human reads before merging, so it has to answer "is it all there" and
# not only "what changed". Without the coverage line a five-of-six ticket reads as finished.
assert_guards "$work" '^\*\*Hold for review is a hard stop' '^Then stop\.' \
  "Coverage against the ledger" "work: Step 8 reports coverage"
# A finding narrated here has already cost the cycle the Step 6 pass exists to save.
assert_guards "$work" '^## Step 8: Stop' '^## Step 9: When it does not reach merge-ready' \
  "is a bug in Step 6" "work: nothing may reach Step 8 undisposed"
# Writing the decision down is not making it so. An ADR is an attractive way to discharge an
# item that actually demanded a behaviour change, and then the change is silently not owed.
assert_guards "$work" "$adr_start" "$adr_end" \
  "never satisfies an acceptance item" "work: an ADR is not a substitute for the change"
# The ADR already says what remains. Filing a ticket to restate it is bookkeeping about
# bookkeeping, and it is the exact move that produced the mole-whacking this design removes.
assert_guards "$work" "$adr_start" "$adr_end" \
  "follow-through is not a ticket" "work: an ADR's follow-through is not new bookkeeping"
# Revertibility assumes somebody notices. An ADR asserting a mechanism that does not exist
# costs the branch that inherits it, not the commit that carried it.
assert_guards "$work" "$adr_start" "$adr_end" \
  "verify that mechanism before asserting it" "work: an ADR checks the mechanism it claims"
assert_contains "$work_red_flags" "Say the word" \
  "work: red flags name the deferral phrase that is a disposal that did not happen"
assert_contains "$work_red_flags" "its own ancestor" \
  "work: red flags catch an absorption loop that will not terminate"

# --- work: Step 8 says what the dispatch unblocked ---
#
# A dispatch takes a ticket to a PR; that ticket was the last thing blocking another one; and
# nothing anywhere says so. The relation is already in the tracker, so the win is real and
# invisible — the operator finishes the night without learning that the thing they actually
# came for is now runnable. This is a read and a few lines of report, not new bookkeeping.
unblock_start='^### Before the stop: say what this unblocks'
unblock_end='^\*\*Hold for review is a hard stop'
# The relation has to come from the tracker. Reading it out of the description is how a
# dispatch invents a dependency nobody recorded and reports it as fact.
assert_guards "$work" "$unblock_start" "$unblock_end" \
  "--json blocking" "work: the unblock report reads the relation from the tracker"
assert_guards "$work" "$unblock_start" "$unblock_end" \
  "never from prose" "work: relations are never synthesised out of the ticket text"
# A tracker with no relations must produce no section, not an apology for having none. Same
# opt-in shape as adrDir and baseline: a repo that never adopted the concept never sees it.
assert_guards "$work" "$unblock_start" "$unblock_end" \
  "skip the section silently" "work: a tracker without relations is skipped silently"
# Blocking nothing is the common case. A "this unblocks nothing" line every dispatch is noise
# that trains the reader to skip the section on the night it matters.
assert_guards "$work" "$unblock_start" "$unblock_end" \
  "print nothing at all" "work: blocking nothing produces no output"
# The whole point. A partial unblock is worth a line; a full one is what changes somebody's
# afternoon, and it has to be findable without counting.
assert_guards "$work" "$unblock_start" "$unblock_end" \
  "no blockers left" "work: a fully unblocked ticket is called out distinctly"
# The blocking connection carries closed issues as well, and a ticket that is already finished
# is not waiting on anything. Reporting it as unblocked is a line about work nobody is doing.
assert_guards "$work" "$unblock_start" "$unblock_end" \
  "already closed" "work: a blocked ticket that has itself closed is not reported"
# blockedBy carries closed blockers too, so a raw totalCount reports a ticket as blocked by
# work that finished last month — the exact false negative that keeps the win invisible.
assert_guards "$work" "$unblock_start" "$unblock_end" \
  "still open" "work: remaining blockers count only the open ones"
# Reaching into a ticket this dispatch was not sent for is a far larger and more surprising
# change than the report. The section reads; it must never write.
assert_guards "$work" "$unblock_start" "$unblock_end" \
  "Report only" "work: the unblock pass reads the tracker and changes nothing"
assert_guards "$work" "$unblock_start" "$unblock_end" \
  "never modifies" "work: no ticket but the dispatched one is touched"
# csw:work never merges, so at Step 8 nothing is closed and nothing is unblocked yet. Reporting
# it as done would be a claim the dispatch is in no position to make.
assert_guards "$work" "$unblock_start" "$unblock_end" \
  "Merging this PR" "work: the unblock report is conditional on the merge that has not happened"
# The report is the deliverable, so the bullet list has to name it or the section feeds nothing.
assert_guards "$work" '^\*\*Hold for review is a hard stop' '^Then stop\.' \
  "unblocks" "work: Step 8's report names what the ticket unblocks"
# On the draft path it is the context that decides whether somebody pushes the draft over the
# line, which makes it worth more there than on the happy path, not less.
assert_guards "$work" '^## Step 9: When it does not reach merge-ready' '^## Red flags' \
  "would be unblocked" "work: the draft path reports what finishing the ticket would unblock"
assert_contains "$work_red_flags" "unblock" \
  "work: red flags catch the unblock report being skipped or acted on"

# --- prep: specs a ticket, touches nothing ---
prep="$SKILLS/prep/SKILL.md"
assert_contains "$(cat "$prep")" "csw-ticket normalize" "prep: normalises the ticket reference"
assert_contains "$(cat "$prep")" "superpowers:brainstorming" "prep: brainstorms the ticket"
# Brainstorming's default mode designs the implementation. Prep wants the questions instead —
# the design belongs to the dispatch that has a worktree to try it in.
assert_guards "$prep" '^## Step 3: Brainstorm it' '^## Step 4: Triage' \
  "surface-the-questions" \
  "prep: brainstorms for the questions rather than for a design"

# The marker is the whole interface between prep and the dispatch that reads it back. If it
# drifts, prep still writes a comment and csw:work still finds nothing. Scoped to Step 6,
# which is the step that writes it — Step 2's mention is prep *reading back* an earlier
# comment, and would keep this green with the writing side gone.
assert_guards "$prep" '^## Step 6: Write one comment' '^## Step 7: Stop' \
  '**CSW prep**' "prep: writes the stable marker"
assert_guards "$prep" '^## Step 6: Write one comment' '^## Step 7: Stop' \
  "One comment" "prep: leaves exactly one comment, not a thread"

# The three things the comment has to carry. A comment with only a spec is a summary of the
# ticket, which the ticket already is. Scoped to Step 6 for the same reason: Step 3 tells prep
# to *find* contradictions, Step 6 is what puts them in the comment.
assert_contains "$(cat "$prep")" "open questions" "prep: the comment carries the open questions"
assert_guards "$prep" '^## Step 6: Write one comment' '^## Step 7: Stop' \
  "the codebase contradicts" \
  "prep: the comment carries what the ticket asserts and the code denies"

# A ticket's declared scope has to become an enumerated, checkable list before the work starts,
# or nothing downstream can tell a ticket that shipped from a ticket that shipped most of
# itself. Prep already reads the whole description, so enumerating it is nearly free — and the
# readers are a dispatch that has never seen the ticket and a cleanup deciding whether to close
# it, neither of which can re-derive the list from prose.
assert_guards "$prep" '^## Step 6: Write one comment' '^## Step 7: Stop' \
  "## Acceptance" "prep: the comment carries an enumerated acceptance list"
assert_guards "$prep" '^## Step 6: Write one comment' '^## Step 7: Stop' \
  "one line per item" "prep: the acceptance list is one line per item"
assert_guards "$prep" '^## Step 6: Write one comment' '^## Step 7: Stop' \
  "checkable without reading the description again" \
  "prep: acceptance items stand on their own"

# Zero side effects is the property that makes prep free to run before anything is decided,
# and it is enumerated rather than implied for the same reason batch's dry run enumerates it.
assert_contains "$(cat "$prep")" \
  "No worktree, no branch, no pull request, no validation run" \
  "prep: its no-side-effects property is enumerated, not implied"
# Todo is self-selecting for the batch loop. Claiming the ticket the way csw:work does would
# quietly remove every prepped ticket from the column prep exists to improve.
assert_contains "$(cat "$prep")" "stays in Todo" \
  "prep: leaves the ticket in Todo so the batch loop still picks it up"
assert_contains "$(cat "$prep")" "Do not claim it" \
  "prep: says not to claim the ticket, since reading it is where csw:work claims it"

# Prose has to be able to *name* the things prep must not do, so these match runnable
# invocations at the start of a line rather than any mention of the word.
prep_writes=$(grep -nE '^[[:space:]]*(gh pr create|gh pr merge|git worktree|git commit|git push|git checkout|git switch|git branch)' "$prep" || true)
assert_eq "$prep_writes" "" "prep: contains no runnable command that touches the repo"
prep_flags=$(fm_field "$prep" 'argument-hint')
assert_contains "$prep_flags" "ticket" "prep: takes a ticket reference"
prep_red_flags=$(sed -n '/^## Red flags/,$p' "$prep")
assert_contains "$prep_red_flags" "worktree" \
  "prep: red flags catch a prep run that starts doing the work"

# --- merge: never squash, always check CI, always chain into cleanup ---
merge="$SKILLS/merge/SKILL.md"
assert_guards "$merge" '^## Step 3: Check CI' '^## Step 4: Merge' \
  "gh pr checks" "merge: checks CI"
assert_guards "$merge" '^## Step 4: Merge' '^## Step 5: Chain into cleanup' \
  "gh pr merge" "merge: merges the PR"
assert_contains "$(cat "$merge")" "--merge --delete-branch" "merge: merge commit, delete the branch (local and remote)"
assert_contains "$(cat "$merge")" "csw:cleanup" "merge: chains into cleanup"
assert_contains "$(cat "$merge")" "gh pr view <number> --json state,mergedAt" \
  "merge: re-establishes ground truth on a non-zero gh pr merge exit instead of assuming it failed"
assert_contains "$(cat "$merge")" "git for-each-ref --merged" \
  "merge: cites the mechanism cleanup actually uses to find stale branches"
# The skill may *mention* --squash to forbid it; it must never *use* it.
bad_flags=$(grep "gh pr merge" "$merge" | grep -E -- "--squash|--rebase" || true)
assert_eq "$bad_flags" "" "merge: no gh pr merge line uses --squash or --rebase"
assert_eq "$(fm_field "$merge" 'disable-model-invocation')" "" "merge: stays model-invocable"
assert_contains "$(cat "$merge")" "only ever entered after a confirmed merge" "merge: cleanup gated on a confirmed merge"
assert_contains "$(cat "$merge")" "BLOCKED" "merge: covers mergeStateStatus BLOCKED"

# --- merge: a stated reference is resolved, not decorative ---
#
# #118: `/csw:merge #117` was dispatched and Step 1 resolved the PR from the current branch,
# so the stated number never reached anything. It happened to match. These assertions are
# scoped to Step 1 because that is the region that resolves the reference — revert the
# resolution and the region goes with it.
assert_contains "$(fm_field "$merge" 'argument-hint')" "ref" "merge: takes a reference"
assert_guards "$merge" '^## Step 1: Resolve the PR' '^## Step 2: Check that they actually' \
  "Could not resolve to a PullRequest" \
  "merge: discriminates a PR number from an issue number by asking gh about the PR"
# `gh issue view` on a PR number succeeds and hands back the PR, so it cannot be the
# discriminator. A reader who does not know that will reach for it first.
assert_guards "$merge" '^## Step 1: Resolve the PR' '^## Step 2: Check that they actually' \
  "gh issue view" \
  "merge: names the gh issue view trap rather than leaving it to be discovered"
assert_guards "$merge" '^## Step 1: Resolve the PR' '^## Step 2: Check that they actually' \
  "closedByPullRequestsReferences" "merge: resolves a ticket to its PR"
assert_guards "$merge" '^## Step 1: Resolve the PR' '^## Step 2: Check that they actually' \
  "Never pick" "merge: more than one candidate is a stop, not a choice"
# The reading has to be *said*, because a merge is one-way: naming the object is what lets
# someone stop the run while stopping is still free.
assert_contains "$(cat "$merge")" "say which reading" \
  "merge: states which reading of the reference was used before merging"
merge_red_flags=$(sed -n '/^## Red flags/,$p' "$merge")
assert_contains "$merge_red_flags" "decorative" \
  "merge: red flags catch a stated reference that was never read"

# --- merge: BLOCKED is two states, and the skill can tell them apart ---
#
# #118: the table glossed BLOCKED as "typically a missing review" and Step 4 then offered one
# command that fails. Merging #86 the block was a repository ruleset whose only bypass actor
# was the admin running the merge — nothing about a review, and no waiting that would fix it.
# All of this is scoped to Step 3, which is where mergeability is decided.
assert_guards "$merge" '^## Step 3: Check CI' '^## Step 4: Merge' \
  "rules/branches" "merge: asks the API which rule is blocking rather than guessing"
assert_guards "$merge" '^## Step 3: Check CI' '^## Step 4: Merge' \
  "bypass_actors" "merge: checks whether an admin bypass actually exists before offering --admin"
assert_guards "$merge" '^## Step 3: Check CI' '^## Step 4: Merge' \
  "--auto" "merge: offers --auto for a requirement that is merely pending"
assert_guards "$merge" '^## Step 3: Check CI' '^## Step 4: Merge' \
  "--admin" "merge: offers --admin for a requirement that will never be met"
# --admin overrides a protection someone configured deliberately. The skill may name it; it
# must never take it on its own authority.
assert_contains "$(cat "$merge")" "never yours to take" \
  "merge: --admin is the human's call, not the skill's"
# The diagnosis must not be a speculative `gh pr merge`: Step 4's stacked-PR and ADR gates have
# not run yet, so a probe that can succeed would land the merge ahead of them.
assert_guards "$merge" '^## Step 3: Check CI' '^## Step 4: Merge' \
  "read-only" "merge: diagnoses BLOCKED without attempting the merge"

# --- merge: --delete-branch must not close a PR stacked on this one ---
#
# #118: merging a PR that had another stacked on its head branch closed the dependent rather
# than retargeting it — GitHub does not move a PR whose base is deleted. The dependent went to
# CLOSED, still pointing at a branch that no longer existed, reporting a conflict it did not
# have. Scoped to Step 4, which owns everything that happens around the merge command.
assert_guards "$merge" '^## Step 4: Merge' '^## Step 5: Chain into cleanup' \
  "gh pr list --state open --base" "merge: looks for PRs stacked on this PR's head branch"
assert_guards "$merge" '^## Step 4: Merge' '^## Step 5: Chain into cleanup' \
  "gh pr edit" "merge: retargets a stacked PR rather than letting the delete close it"
# Recovery is the reason this is a pre-merge check and not a post-merge repair: both obvious
# repairs refuse while the base branch is missing.
assert_guards "$merge" '^## Step 4: Merge' '^## Step 5: Chain into cleanup' \
  "Cannot change the base branch of a closed pull request" \
  "merge: shows that the after-the-fact repair does not work"
assert_contains "$merge_red_flags" "stacked" \
  "merge: red flags catch merging without looking for dependents"

# --- merge: an ADR riding in the PR gets named before it lands ---
#
# #118: csw:work Step 8 writes ADRs unattended on the argument that review is the filter rather
# than the prompt. Nothing at merge time ever looked, so "review is the filter" quietly meant
# "someone was supposed to notice". This is the gate that makes the argument true.
assert_guards "$merge" '^## Step 4: Merge' '^## Step 5: Chain into cleanup' \
  "csw-config get adrDir" "merge: gates the ADR check on the repo opting into ADRs"
assert_guards "$merge" '^## Step 4: Merge' '^## Step 5: Chain into cleanup' \
  "gh pr diff" "merge: reads the PR's own file list to find an ADR"
# The gate must be silent for the default. A repo that keeps no ADRs must see no new prompt,
# exactly as in csw:work Step 8.
assert_guards "$merge" '^### Before the merge: an ADR' '^### The merge' \
  "none of the rest" "merge: an empty adrDir runs none of the ADR gate"

# --- merge: everything downstream of Step 1 uses the PR Step 1 resolved ---
#
# Once Step 1 can resolve a PR other than the current branch's, every later command that
# defaults to the current branch is aimed at the wrong object. `gh pr checks` with no argument
# would gate on a different PR's CI, and csw:cleanup acts on the current worktree, so chaining
# into it after merging someone else's PR tears down the wrong one.
assert_guards "$merge" '^## Step 3: Check CI' '^## Step 4: Merge' \
  "gh pr checks <number>" "merge: checks CI for the resolved PR, not for the current branch"
assert_guards "$merge" '^## Step 5: Chain into cleanup' '^## Red flags' \
  "current branch" "merge: cleanup only chains when the merged PR is this worktree's"
assert_contains "$merge_red_flags" "someone else's PR" \
  "merge: red flags catch cleaning up a worktree the merge did not belong to"

# --- merge: an editorial rider is review testimony, and only that ---
#
# #109: `go for merge — reviewed the ADR, all good` is a person saying, at the moment of
# merging, that they read the thing Step 4's ADR gate is about to ask them about. The merge
# phase had nowhere to put it. One grammar with csw:work: known tokens first, then the
# remainder read by word count.
assert_contains "$(fm_field "$merge" 'argument-hint')" "rider" \
  "merge: an editorial rider is discoverable from the argument hint"
assert_guards "$merge" '^### Then read what is left over: the rider' \
  '^#### A rider is context, never authority' \
  "Two or more words" "merge: two or more words is a rider, not a mistyped keyword"
assert_guards "$merge" '^### Then read what is left over: the rider' \
  '^#### A rider is context, never authority' \
  "One word" "merge: one word is a suspected typo, named back and asked about"
assert_guards "$merge" '^### Then read what is left over: the rider' \
  '^#### A rider is context, never authority' \
  "echoed in the announce line" "merge: a rider is echoed in the announce line"

# A merge is one-way, so the limits matter more here than anywhere. Step 3 is the gate a rider
# will most often be pointed at, and it is exactly the one a rider cannot move.
assert_guards "$merge" '^#### A rider is context, never authority' \
  '^#### What a rider can do: review testimony' \
  "It cannot green-light red CI" "merge: a rider cannot green-light red CI"
assert_guards "$merge" '^#### A rider is context, never authority' \
  '^#### What a rider can do: review testimony' \
  "Step 3 is untouched" "merge: the rider grammar leaves Step 3's CI gate exactly as it was"
assert_guards "$merge" '^#### A rider is context, never authority' \
  '^#### What a rider can do: review testimony' \
  "It cannot substitute for the" "merge: a rider never replaces reading the ticket or the diff"
assert_guards "$merge" '^#### A rider is context, never authority' \
  '^#### What a rider can do: review testimony' \
  "named back and asked about" \
  "merge: a rider contradicting the ticket or a prep decision is named back, not preferred"

# The one thing a rider *can* do, stated as narrowly as it is meant: testimony from somebody
# who has just read the diff is precisely what the ADR acknowledgment is asking for, and it
# buys nothing else in this skill.
assert_guards "$merge" '^#### What a rider can do: review testimony' \
  '^## Step 2: Check that they actually' \
  "review testimony" "merge: a rider is review testimony"
assert_guards "$merge" '^#### What a rider can do: review testimony' \
  '^## Step 2: Check that they actually' \
  "its only authority" "merge: the ADR acknowledgment is the rider's only authority"
# And the shortcut has to be readable from the gate itself, not only from Step 1 — the gate is
# where somebody stands when they are deciding whether a human looked.
assert_guards "$merge" '^### Before the merge: an ADR' '^### The merge' \
  "rider" "merge: the ADR acknowledgment names the rider that can satisfy it"
assert_contains "$merge_red_flags" "rider" \
  "merge: red flags catch a rider being read as permission"

# --- cleanup: sweeps unprompted, asks only about the tracker ---
cleanup="$SKILLS/cleanup/SKILL.md"
# The model can start cleanup from a question, and Steps 1a-3 tear down without asking.
assert_guards "$cleanup" '^## A question gets a report' '^## Step 1: Confirm the merge' \
  "run only Step 4's \`csw-sweep\`" "cleanup: a question about leftovers only gets the sweep report"
assert_guards "$cleanup" '^## Step 4: Sweep for everything else' \
  '^### The branch you are standing on' \
  "csw-sweep" "cleanup: runs the sweep"
assert_guards "$cleanup" '^## Step 2: Leave the worktree' '^### When ExitWorktree warns' \
  "ExitWorktree" "cleanup: prefers the native worktree exit"
# The removal itself belongs to Step 3's manual bullet: on the ExitWorktree path the tool has
# already done it, and every other occurrence in this file is prose *about* the command.
assert_guards "$cleanup" '^- \*\*Step 2 fell back to the manual' \
  '^If `git branch -d` refuses' \
  "git worktree remove" "cleanup: removes the worktree"
assert_guards "$cleanup" '^## Step 3: Remove this worktree and branch' \
  '^## Step 4: Sweep for everything else' \
  "git worktree prune" "cleanup: prunes stale registrations"
# The pull must bind both paths, not just the manual fallback — an ExitWorktree cleanup
# that skips it leaves the local base branch behind the merge it just landed.
assert_contains "$(cat "$cleanup")" "on either path" "cleanup: pulls the base branch on both paths"
assert_contains "$(cat "$cleanup")" "not only for the manual path" "cleanup: says the pull is not optional"
assert_contains "$(cat "$cleanup")" "Always ask before closing" "cleanup: never closes a ticket unasked"

# --- cleanup: closure is gated on coverage, not on the sweep being clean ---
#
# A merged PR and a clean sweep answer "did this work land"; neither answers "is it all there".
# Proposing closure on that evidence is how a six-item ticket closes claiming six of six with
# an item half-built — and the human is asked to confirm with nothing to check it against.
assert_guards "$cleanup" '^## Step 5: The tracker, last' '^## Red flags' \
  '**CSW scope**' "cleanup: reads the scope ledger before proposing closure"
assert_guards "$cleanup" '^## Step 5: The tracker, last' '^## Red flags' \
  "do not propose closure" "cleanup: an uncovered item blocks the closure proposal"
# An uncovered item is unfinished work on this ticket. Spinning it out converts one incomplete
# ticket into two tickets and a closure that was not earned.
assert_guards "$cleanup" '^## Step 5: The tracker, last' '^## Red flags' \
  "never becomes a new ticket" "cleanup: an uncovered item is not spun out"
cleanup_red_flags=$(sed -n '/^## Red flags/,$p' "$cleanup")
assert_contains "$cleanup_red_flags" "ledger" \
  "cleanup: red flags catch closure proposed on a merge rather than on coverage"

# --- cleanup: whatever is running from the worktree is stopped with it ---
#
# Removing a worktree does not stop what was running in it, so cleanup is what
# *manufactures* orphans: the directory goes, and the dev server, the watcher
# and the database container survive with nothing left to identify them by.
# A healthy orphan does not get ignored — it gets adopted by the next stack
# that finds it on the expected port, and the test run goes green against a
# database belonging to a branch that shipped ten hours ago.
assert_guards "$cleanup" '^## Step 1a: Stop what is running from this worktree' \
  '^## Step 2: Leave the worktree' \
  "csw-services stop" "cleanup: stops what is running from the worktree"
assert_guards "$cleanup" '^## Step 1a: Stop what is running from this worktree' \
  '^## Step 2: Leave the worktree' \
  "never asks" "cleanup: the teardown is mandatory housekeeping, not an offer"
assert_guards "$cleanup" '^## Step 1a: Stop what is running from this worktree' \
  '^## Step 2: Leave the worktree' \
  "empty case" "cleanup: reports the empty teardown too"
# The scope boundary is what makes an unprompted destructive step safe: what it
# might touch has to be answerable in one sentence, and it is — things that came
# from this worktree.
assert_guards "$cleanup" '^## Step 1a: Stop what is running from this worktree' \
  '^## Step 2: Leave the worktree' \
  "not a zombie reaper" "cleanup: the teardown is scoped to this worktree, not the machine"
# Ordering is load-bearing three times over: a graceful teardown often has to run
# from inside the directory, the compose file goes with the directory, and a
# container that bind-mounts the worktree can leave root-owned files behind that
# a later non-root removal cannot delete. ExitWorktree removes the directory in
# Step 2, so a teardown written after it runs too late — assert the position in
# the file, not merely the presence of the step.
step1a_line=$(grep -n '^## Step 1a:' "$cleanup" | head -1 | cut -d: -f1)
step2_line=$(grep -n '^## Step 2: Leave the worktree' "$cleanup" | head -1 | cut -d: -f1)
if [ -n "$step1a_line" ] && [ -n "$step2_line" ] && [ "$step1a_line" -lt "$step2_line" ]; then
  PASSES=$((PASSES + 1))
else
  FAILURES=$((FAILURES + 1))
  printf 'FAIL cleanup: Step 1a must come before Step 2, which is where removal happens\n' >&2
fi
assert_contains "$cleanup_red_flags" "still running" \
  "cleanup: red flags catch leaving a service up after its worktree is gone"
# csw-sweep's `[gone]` arm reads `%(upstream:track)`, which only says `[gone]` once the
# remote-tracking ref is missing locally — and a plain `git pull` does not prune, so a branch
# deleted on the forge stays invisible to it. The sweep cannot fix this itself (it must never
# fetch), so the prune has to happen here, before Step 4 runs.
bare_pull=$(grep -nE '^[[:space:]]*git pull([[:space:]]|$)' "$cleanup" | grep -v -- '--prune' || true)
assert_eq "$bare_pull" "" \
  "cleanup: every runnable git pull prunes, so the sweep's [gone] arm reads fresh state"
assert_contains "$(cat "$cleanup")" "only a prune" \
  "cleanup: says why the prune is load-bearing, not cosmetic"
assert_guards "$cleanup" '^## Step 5: The tracker, last' '^## Red flags' \
  "sibling" "cleanup: checks for sibling PRs in other repos"
# The sibling search must be scoped to this repo's owner. Unscoped, `gh search prs` runs
# across all of GitHub, and with `tracker: github` the ticket is a bare number — searching
# for 81 returned 30 strangers' PRs and not one sibling.
assert_contains "$(cat "$cleanup")" "gh repo view --json owner" \
  "cleanup: derives the owner to scope the sibling search to"
# Matched at the start of a line so the skill can still *name* the unscoped form in prose to
# warn against it; what must not exist is a runnable invocation missing --owner.
unscoped=$(grep -E '^[[:space:]]*gh search prs' "$cleanup" | grep -v -- '--owner' || true)
assert_eq "$unscoped" "" "cleanup: no sibling search runs unscoped across all of GitHub"
# A numeric ticket is a weak query even when scoped, and a long result set means the query
# was too broad — not that there are many siblings.
assert_contains "$(cat "$cleanup")" "--match title,body" \
  "cleanup: offers a more precise query than a bare number for github tickets"
assert_contains "$(cat "$cleanup")" "A long result list is a symptom" \
  "cleanup: says a long result set means a bad query, not many siblings"
assert_contains "$(cat "$cleanup")" "never require a separate instruction" "cleanup: branch cleanup is unconditional"
assert_contains "$(cat "$cleanup")" "gh pr view --json state,mergedAt" "cleanup: verifies the PR is merged before removing anything"
assert_contains "$(cat "$cleanup")" "unknown, not absent" "cleanup: a failed sweep is reported distinctly from an empty one"
assert_contains "$(cat "$cleanup")" "the command failing for any reason" "cleanup: any gh pr view failure is a stop, not just a non-merged state"
# Scoped to the ExitWorktree bullet itself, not to the whole file and not to Step 3. The
# needle this replaces was `already gone` against the whole file, which also matched Step 3's
# unrelated "The remote branch is already gone…" sentence — so the assertion passed with the
# fix reverted and guarded nothing (#69). Section granularity does not fix it either: that
# sentence is inside Step 3's own section. The region has to be the bullet.
assert_guards "$cleanup" \
  '^- \*\*Step 2 used the native ExitWorktree tool\.\*\*' \
  '^- \*\*Step 2 fell back to the manual' \
  'that is "already gone," which is success' \
  "cleanup: Step 3 treats a worktree ExitWorktree already removed as success, not failure"
# The sweep now reports a merged branch even when it is checked out, which
# `git branch -d` refuses. Cleanup has to know to land on the base first.
assert_contains "$(cat "$cleanup")" "The branch you are standing on" \
  "cleanup: handles a swept branch that is the current branch"
assert_contains "$(cat "$cleanup")" "refuses the checked-out branch" \
  "cleanup: names why the current branch needs landing first, not -D"
# Cleanup exists to leave a clean checkout behind for the next session.
assert_contains "$(cat "$cleanup")" "End on the base branch" \
  "cleanup: states its end state explicitly"
assert_contains "$(cat "$cleanup")" "git branch --show-current      # must be" \
  "cleanup: verifies where it landed rather than assuming"
# ExitWorktree's "will discard N commits" warning fires on essentially every cleanup,
# because cleanup always runs right after a forge-side merge. It must be proven false
# against the remote, never waved through and never stalled on.
assert_guards "$cleanup" '^### When ExitWorktree warns it will discard commits' \
  '^### Land on the base branch' \
  "git merge-base --is-ancestor" \
  "cleanup: proves the discard warning false against the remote instead of trusting it"
assert_contains "$(cat "$cleanup")" "Non-zero means the warning is real" \
  "cleanup: a non-zero merge-base check stops the cleanup"
assert_guards "$cleanup" '^### When ExitWorktree warns it will discard commits' \
  '^### Land on the base branch' \
  "discard_changes: true" \
  "cleanup: names the flag that must never be passed unverified"
# Narrower than the subsection: this is the "not the branch rename" bullet specifically, which
# is the claim being guarded. The Red-flags row restating it is asserted separately below.
assert_guards "$cleanup" '^- \*\*Not the branch rename\.\*\*' \
  '^- \*\*Not a reason to skip Step 1\.\*\*' \
  "display only" \
  "cleanup: says the stale branch name in the warning is cosmetic, not a reason to dismiss the count"
# Red flags are where an agent looks when it is about to rationalise. The verification
# rule has to appear there too, not only in the step prose.
red_flags=$(sed -n '/^## Red flags/,$p' "$cleanup")
assert_contains "$red_flags" "merge-base" \
  "cleanup: red flags forbid waving the discard warning through"
assert_contains "$red_flags" "--owner" \
  "cleanup: red flags catch the unscoped sibling search"
# Measured in the cleanup for #82: local base was moved *ahead* of the branch head before the
# exit and the warning still fired, so the comparison is against the worktree's creation point.
# Saying so is what stops the next reader re-running the same disproved experiment.
assert_contains "$(cat "$cleanup")" "creation point" \
  "cleanup: names what the discard warning actually compares against"
assert_contains "$(cat "$cleanup")" "cannot be suppressed" \
  "cleanup: says the warning is unavoidable, so verification is the only defence"

# --- batch: never auto-invoked, always explains its skips ---
batch="$SKILLS/batch/SKILL.md"
assert_eq "$(fm_field "$batch" 'disable-model-invocation')" "true" "batch: never model-invoked"
assert_guards "$batch" '^## Step 2: Select' '^## Step 3: If this is a dry run' \
  "csw-batch-filter" "batch: delegates selection"
assert_guards "$batch" '^## Step 5: Dispatch each to a fresh subagent' \
  '^## Step 6: When a ticket blocks or fails' \
  "csw:work" "batch: dispatches through the work skill"
assert_contains "$(cat "$batch")" "--draft" "batch: blocked work becomes a draft PR"
assert_contains "$(cat "$batch")" "Morning summary" "batch: reports a morning summary"
# Case-insensitive: the prerequisite reads naturally as a sentence-initial "Backfill", and a
# case-sensitive check here is exactly the kind of assertion that breaks the day someone
# "corrects" the capitalisation back to what reads naturally in prose.
if grep -qi "backfill" "$batch"; then
  PASSES=$((PASSES + 1))
else
  FAILURES=$((FAILURES + 1))
  printf 'FAIL batch: warns about the blocking-relation prerequisite\n' >&2
fi
# csw:work now takes an `interactive` modifier, which brainstorms and waits for answers.
# A batch runs overnight with nobody to answer, so the dispatch has to say the reference
# goes over on its own.
assert_contains "$(cat "$batch")" "the ticket reference and nothing else" \
  "batch: dispatches csw:work with no modifier, so no ticket can stop for answers"
# Prep improves a dispatch but must not become a gate on one: a loop that skipped unprepped
# tickets would turn an optional command into a required step for every ticket in the column.
assert_contains "$(cat "$batch")" "Prepped tickets dispatch better" \
  "batch: names prep as the thing that makes a dispatch land better"
assert_contains "$(cat "$batch")" "does not skip unprepped" \
  "batch: prep is a recommendation, never a filter"
assert_contains "$(cat "$batch")" "A failed selection is never an empty selection" \
  "batch: a filter failure is reported distinctly from an empty batch"

# --- batch: one fresh subagent per ticket ---
#
# The loop used to run every csw:work dispatch in the controlling session, so ticket two
# inherited ticket one's plan, its diff and its dead ends. Worktrees were isolated; the mind
# driving them was not. Each ticket now gets a subagent, which is the programmatic equivalent
# of clearing context between dispatches.
assert_guards "$batch" '^## Step 5: Dispatch each to a fresh subagent' \
  '^## Step 6: When a ticket blocks or fails' \
  "fresh subagent" \
  "batch: each ticket is dispatched to a subagent of its own"
assert_contains "$(cat "$batch")" "Never run \`csw:work\` in this session" \
  "batch: the controlling session never does a ticket's work itself"
# A fork inherits the whole parent conversation, which is precisely the flaw being fixed —
# it would look like a subagent and contaminate exactly as badly.
assert_contains "$(cat "$batch")" "Not a fork" \
  "batch: says why a fork is not the isolation being asked for"
# csw:work Step 4 creates the worktree on a branch csw-ticket derives from the ticket. A
# subagent handed worktree isolation is already in one and cannot create that branch.
assert_contains "$(cat "$batch")" "no worktree isolation" \
  "batch: the dispatch leaves the worktree to csw:work rather than pre-isolating the subagent"
assert_contains "$(cat "$batch")" "creates the worktree itself" \
  "batch: names which step owns the worktree, so the dispatch does not duplicate it"
# The controller assembles the morning summary out of returned rows. If a subagent hands back
# prose, the summary is reconstructed from a transcript again — the thing this change removes.
assert_contains "$(cat "$batch")" "report contract" \
  "batch: each subagent returns a structured result, not a narrative"
assert_contains "$(cat "$batch")" "one row in the summary, not the end of the night" \
  "batch: one failed ticket does not stop the loop"
# Skill reachability is the one thing that makes this dispatch shape work at all: csw:work
# sets no disable-model-invocation, so a subagent can invoke it through the Skill tool.
# Matched on the sentence rather than the bare field name, which batch's own frontmatter
# already carries and which would therefore pass without the explanation being written.
assert_contains "$(cat "$batch")" "sets no \`disable-model-invocation\`" \
  "batch: records why csw:work is reachable from inside a subagent"
# The summary is now assembled from the rows Step 5 collected, not recovered from the night's
# transcript. Saying so in Step 7 is what stops the controller reaching for a transcript it
# deliberately no longer has.
batch_summary=$(sed -n '/^## Step 7/,/^## Red flags/p' "$batch")
assert_contains "$batch_summary" "rows Step 5 collected" \
  "batch: the morning summary is assembled from returned rows, not from a transcript"
batch_red_flags=$(sed -n '/^## Red flags/,$p' "$batch")
assert_contains "$batch_red_flags" "subagent" \
  "batch: red flags catch a dispatch run in the controlling session"
assert_contains "$(cat "$batch")" "can only lower tonight's cap, never raise it" \
  "batch: the cap override is documented as lower-only"
assert_guards "$batch" '^## Step 2: Select' '^## Step 3: If this is a dry run' \
  "csw-config get batch.maxTickets" \
  "batch: reads the configured cap before evaluating an override"

# --- batch: the filter's three-key output, and the dry run that reads it ---

# The skill has to name belowCap, because it is the group whose whole reason for existing
# is that a reader can tell it apart from skipped. Prose that only mentions two groups
# teaches the old shape back.
assert_guards "$batch" '^## Step 2: Select' '^## Step 3: If this is a dry run' \
  "belowCap" "batch: names the filter's belowCap group"
assert_contains "$(cat "$batch")" "never blames the cap" \
  "batch: says skipped carries no cap reason"

assert_contains "$(fm_field "$batch" 'argument-hint')" "--dry-run" \
  "batch: the dry-run modifier is discoverable from the argument hint"
assert_contains "$(cat "$batch")" '`dry-run` or `dry run`' \
  "batch: documents the spellings a human will actually type"
assert_contains "$(cat "$batch")" \
  "no dispatch, no worktree, no branch, no pull request, no change to any ticket's state" \
  "batch: a dry run is enumerated as having no side effects"
assert_contains "$(cat "$batch")" "effective cap and where it came from" \
  "batch: a dry run says which cap won, not just its value"
assert_contains "$(cat "$batch")" "A filter failure in a dry run is a failure, not an empty plan" \
  "batch: a dry run cannot launder a failed selection into a quiet night"

# --- batch: trackerCommand, the escape hatch from tracker MCP ---
#
# Step 1 is where the candidates come from, so it is the only step that changes: a non-empty
# trackerCommand replaces the fetch, and its stdout becomes the same variable Step 2 already
# pipes into the filter. Asserted on Step 1's own slice so a stray mention elsewhere in the
# skill cannot pass for the branch actually being written.
batch_step1=$(sed -n '/^## Step 1/,/^## Step 2/p' "$batch")
assert_contains "$batch_step1" "csw-config get trackerCommand" \
  "batch: Step 1 reads trackerCommand rather than assuming the tracker"
assert_contains "$batch_step1" "bash -c" \
  "batch: says how the command string is executed, matching validate and gates[].run"
assert_contains "$batch_step1" "read-only" \
  "batch: trackerCommand runs in a dry run too, so it must not have side effects"
# The whole point of the key is skipping in-context reshaping across ~20 tickets, which is
# where an agent introduces errors. Prose that merely runs the command and then reshapes its
# output has kept the failure mode it was added to remove.
assert_contains "$batch_step1" "is the filter's input" \
  "batch: the command's stdout is used as-is, not reshaped in context"
# `cmd | csw-batch-filter` reports the filter's status, not the command's, so a failing
# command that printed a partial array would read as a selection rather than a failure.
assert_contains "$batch_step1" "exit status before piping" \
  "batch: a non-zero trackerCommand is caught rather than masked by the pipe"
assert_contains "$batch_step1" "does not pre-check the shape" \
  "batch: shape validation stays in csw-batch-filter, which already names the bad field"
assert_contains "$batch_red_flags" "trackerCommand" \
  "batch: a red flag catches empty trackerCommand output read as a quiet night"

# --- batch: carrying an ADR back from a night's dispatch ---
#
# A subagent writes the ADR itself — solo and batch behave identically — but Step 7 states the
# returned rows plus Step 2's groups are the whole input to the summary, so an ADR that is not
# in the contract cannot reach the morning at all.
assert_guards "$batch" '^### The report contract' '^## Step 6: When a ticket blocks or fails' \
  '`adr`' "batch: the report contract carries the ADR a dispatch proposed"
# Its own section rather than a note folded into `summary`: the failure mode being defended
# against is an ADR merging unnoticed, and a section is what survives a skim.
assert_contains "$batch_summary" "ADRs proposed" \
  "batch: the morning summary surfaces the night's ADRs in a section of their own"
assert_contains "$batch_red_flags" "ADR" \
  "batch: red flags catch an ADR left buried in a summary line"

# --- batch: route the ticket that is going to need a conversation ---
#
# csw:prep already ends by declaring a ticket dispatchable or not, and nothing consumed that
# verdict. An unattended dispatch handed a decision to make will make one, and nobody agreed
# to it — so a decide-shaped ticket with no answer on it is a candidate to flag, not to run.
assert_guards "$batch" '^## Step 2: Select' '^## Step 3: If this is a dry run' \
  "decide-shaped" "batch: a decide-shaped ticket is not dispatched unattended"
assert_guards "$batch" '^## Step 2: Select' '^## Step 3: If this is a dry run' \
  "computed and thrown away" "batch: says why the routing exclusion exists at all"

# --- batch: coverage and absorbed work have to reach the morning ---
#
# Same argument as `adr`: Step 7 states the rows plus Step 2's groups are the whole input, so
# anything not in the contract cannot reach the summary. A dispatch that folded three adjacent
# fixes in has a larger diff than its ticket implies, and a morning that cannot see that
# reviews it as though it were the ticket.
assert_guards "$batch" '^### The report contract' '^## Step 6: When a ticket blocks or fails' \
  '`coverage`' "batch: the report contract carries coverage against the ledger"
assert_guards "$batch" '^### The report contract' '^## Step 6: When a ticket blocks or fails' \
  '`absorbed`' "batch: the report contract carries what the dispatch folded in"
assert_contains "$batch_summary" "Absorbed work" \
  "batch: the morning summary surfaces absorbed work in a section of its own"

# --- prep: recommends by default, asks only what a recommendation cannot settle ---
# Measured over four tickets: prep asked 4-6 questions on each, and every question carrying a
# recommendation was answered by taking the recommendation. Those questions carried no
# information — they were a confirmation step billed to a human on every ticket. So the test
# for asking is mechanical and prep can apply it to itself: can a recommendation be formed?
assert_contains "$(cat "$prep")" '(Recommended)' \
  "prep: forming a recommendation at all is the test for not asking"
assert_contains "$(cat "$prep")" "Question count is a quality signal" \
  "prep: says explicitly that asking fewer is better, against the natural surface-them-all pull"

# The two branches that survive. Branch two is about blast radius rather than confidence, and
# has to name a class of consequence — left vague it reabsorbs everything branch one excluded
# and prep is back to six questions a ticket.
assert_contains "$(cat "$prep")" "No recommendation can be formed" \
  "prep: names the first branch that legitimately asks"
assert_guards "$prep" '^## Step 4: Triage' '^## Step 5: Ask, once' \
  "cannot be walked back by editing a file" \
  "prep: bounds the second branch to a class of consequence, not a feeling of importance"

# The answers have to land in the same comment they were asked in. A decision recorded
# without its reasoning is indistinguishable from a guess, which is the thing prep forbids.
assert_contains "$(cat "$prep")" "## Decisions" \
  "prep: the comment carries the decisions, not only what prep could not settle"
assert_contains "$(cat "$prep")" "the reasoning that made it a decision" \
  "prep: a recorded decision carries the reasoning a human would need to overturn it"
# An absent section is not a signal. "Nothing left open" is, and a dispatch reads it back.
assert_guards "$prep" '^## Step 6: Write one comment' '^## Step 7: Stop' \
  "_None._" \
  "prep: an empty open-questions section says so rather than disappearing"

# Prep is run with the person who can answer sitting there — that is the design centre, not a
# variant of it. Framed the other way round the skill defers every surviving question to a
# comment someone reads tomorrow, which is the day of latency prep exists to remove.
assert_contains "$(cat "$prep")" "Prep is an interactive command" \
  "prep: the run with a human present is the norm, not the exception"
# The two-end-states contract is stated in the preamble, which is also where the assertion
# above it looks. Elsewhere in the file "dispatchable" is prose leaning on that contract.
assert_guards "$prep" '^\*\*Prep is an interactive command\*\*' '^## Step 0' \
  "dispatchable" \
  "prep: names the state a run has to leave the ticket in"

# Recommending to a human who can reject it needs a human. Without one — a subagent, a column
# of tickets prepped in one pass — the questions that survive triage stay open.
assert_contains "$(cat "$prep")" "AskUserQuestion" \
  "prep: puts the surviving questions to the human who is actually sitting there"
assert_contains "$(cat "$prep")" "nobody is there to answer" \
  "prep: falls back to leaving questions open when there is no human in the room"
# Several prep sessions at once is the interactive path, not the fallback — the human is in
# every one of them. The only thing that actually collides is two sessions on one ticket,
# which races two markers into a thread whose supersede rule assumes one writer.
assert_contains "$(cat "$prep")" "One ticket per session" \
  "prep: parallel sessions are safe per ticket, and the collision is naming the same ticket twice"

# Both directions have to be answered where an agent looks when it is about to rationalise.
assert_contains "$prep_red_flags" "nobody watching" \
  "prep: red flags keep the ban on guessing, bounded to the unattended case"
assert_contains "$prep_red_flags" "so I'll ask" \
  "prep: red flags catch the reverse failure, asking rather than recommending"

report
