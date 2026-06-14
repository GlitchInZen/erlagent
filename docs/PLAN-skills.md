# Plan: Add `SKILLS.md` agent files to erlagent

## Goal

Give erlagent the ability to **load and use "skills"** — Markdown instruction
files (`SKILL.md`) with YAML frontmatter — so the agent can follow specialized,
task-specific instructions the same way pi / Claude Code style agents do.

**Design principle:** a skill is a catalogue entry (name + description) shown to
the model in the system prompt; the model pulls the *full instructions on demand*
via a `read_skill` tool. This keeps context small and maps cleanly onto
erlagent's existing tool-centric architecture. It is also **dependency-free**
(no new deps, no external YAML library).

---

## 1. Skill file format (spec we implement)

A skill is a directory containing a `SKILL.md` file:

```
skills/
  code-review/
    SKILL.md          <- frontmatter + markdown instructions
    templates/        <- optional relative assets the skill references
```

`SKILL.md` frontmatter uses simple `key: value` lines between two `---` fences:

```markdown
---
name: code-review
description: How to review a pull request. Use when the user asks to review code or a diff.
license: MIT
---

# Code Review Skill

Detailed instructions the model follows when this skill is loaded...
```

**Parsing rules (minimal, honest, dependency-free):**

- Only `---`-delimited frontmatter at the top of the file is parsed.
- Each frontmatter line is `key: value` (single colon split, trimmed). No
  nesting, no flow collections, no quoting magic — this covers `name` and
  `description` (the only fields we use). Unknown keys are ignored but kept.
- `name` is required; `description` defaults to `<<>>` if absent (but a skill
  with no description is useless to the catalogue, so we warn/skip).
- Everything after the closing `---` fence is the `body` (verbatim Markdown).
- Files lacking frontmatter are skipped with a trace event (not a hard error).

---

## 2. New modules

### 2a. `src/erlagent_skills.erl` — discovery + registry (gen_server + ETS)

Mirrors the `erlagent_tools` pattern exactly (same supervisor child shape, same
ETS-with-read-concurrency approach) so it is immediately familiar.

A parsed skill is a **map** (not a record — maps are the house style throughout
this codebase, e.g. tool specs):

```erlang
#{name        => binary(),   % from frontmatter
  description => binary(),   % from frontmatter
  body        => binary(),   % markdown after the frontmatter
  path        => binary(),   % absolute path to SKILL.md
  dir         => binary()}   % absolute skill dir (for relative assets)
```

Public API:

| Function | Purpose |
| --- | --- |
| `start_link/0` | supervised start (added to `erlagent_sup`) |
| `load_dir/1` | scan a directory for `<name>/SKILL.md`, parse + store all |
| `register/1` | add/replace one parsed skill map (for ad-hoc / tests) |
| `unregister/1` | remove by name |
| `list/0` | `[{Name, Description}]` of all registered skills |
| `names/0` | `[Name]` |
| `get/1` | `{ok, SkillMap} \| error` by name |
| `catalogue/0`, `catalogue/1` | render the system-prompt text block (optionally filtered to a name list) |
| `parse_file/1` | pure parser of a single `SKILL.md` (exposed for unit tests) |

Internals:
- ETS set table `erlagent_skills`, keyed by `name`.
- `load_dir/1` lists immediate subdirectories, reads `<sub>/SKILL.md` if present
  (also accepts a bare `SKILLS.md`/`SKILL.md` at the dir root for single-file use).
- File read + parse wrapped in try/catch; bad files are skipped, not fatal.

### 2b. `src/erlagent_tool_skill.erl` — the `read_skill` tool

Implements `erlagent_tool`. Registered at app start like the other built-ins.

```
name        -> <<"read_skill">>
description -> <<"Load the full instructions for a named skill. Call this when
                  a task matches a skill listed in the system prompt.">>
parameters  -> #{type => object,
                 properties => #{skill => #{type => string,
                     description => <<"The skill name from the catalogue.">>}},
                 required => [skill]}
execute(#{<<"skill">> := Name}) ->
    case erlagent_skills:get(Name) of
        {ok, #{body := Body, dir := Dir}} ->
            #{skill => Name, dir => Dir, instructions => Body};
        error ->
            Available = erlagent_skills:names(),
            #{error => <<"unknown skill">>, available => Available}
    end
```

Returning `available` on a miss lets the model self-correct in one round.

---

## 3. Integration into existing modules

### 3a. `src/erlagent_agent.erl` (modify) — system-prompt catalogue

In `run/2`, after resolving `System`, if skills are present, append the
catalogue block (delegating formatting to `erlagent_skills:catalogue/1`):

```
<existing system prompt>

## Skills
The following skills give specialised instructions for specific tasks. When the
user's request matches one, call the `read_skill` tool with that name to load
its full instructions, then follow them:
- code-review: How to review a pull request...
- commit-guide: How to write good commit messages...
```

- New opt: `skills => [binary()]` — expose a subset. If the key is **absent**,
  behave like tools: include all registered skills. If present and empty (`[]`),
  include none (explicit opt-out).
- The catalogue is only appended when `read_skill` is among the exposed tools,
  so a caller who disables tools isn't lied to about a tool they can't call.

### 3b. `src/erlagent.erl` (modify) — default-tools + skills wiring

`default_tools/1` already adds all registered tools when none are requested.
No change needed there. Add documentation for the new `skills` / `skills_dir`
opts to the module `@doc`.

### 3c. `src/erlagent_app.erl` (modify) — boot-time discovery

After the existing `lists:foreach(... register built-in tools ...)`:

```erlang
%% Register the read_skill tool so the model can pull skill instructions.
ok = erlagent_tools:register(erlagent_tool_skill),
%% Discover skills from the configured directory (default ./skills).
SkillsDir = application:get_env(erlagent, skills_dir, filename:absname("skills")),
erlagent_skills:load_dir(SkillsDir),
```

### 3d. `src/erlagent_sup.erl` (modify) — supervise the registry

Add a second child spec for `erlagent_skills` (permanent worker) alongside
`erlagent_tools`.

---

## 4. Configuration (`config/sys.config`)

Add two documented keys:

```erlang
{erlagent, [
    ...
    %% Directory scanned at startup for <name>/SKILL.md skill files.
    {skills_dir, "./skills"}
]}
```

`skills_dir` resolution mirrors `file_root`: app env, default `./skills`. The
default intentionally does **not** exist in the repo — discovery of a missing
dir is a no-op (not an error), so existing setups keep working unchanged.

---

## 5. Sample skill + README

- Add `skills/code-review/SKILL.md` as a working example so `rebar3 shell`
  exposes it out of the box (and so the feature has a built-in demo).
- Add a **"Skills"** section to `README.md`: format, discovery, the
  `read_skill` tool, the `skills` / `skills_dir` options, and an example
  `chat/2` call.

---

## 6. Tests (all network-free, EUnit)

Add three new test modules following the existing scripted-`chat_fun` style:

1. **`test/erlagent_skills_tests.erl`**
   - `parse_file/1` parses frontmatter `name`/`description` + body correctly.
   - Frontmatter with no `name` is rejected/skipped.
   - File with no frontmatter is skipped gracefully.
   - `load_dir/1` discovers nested `<name>/SKILL.md` from a temp dir.
   - `list/0` / `get/1` / `catalogue/0` return expected shapes.

2. **`test/erlagent_tool_skill_tests.erl`**
   - `execute/1` returns `{instructions, Body}` for a known skill.
   - `execute/1` returns `{error, available}` for an unknown skill.

3. **`test/erlagent_agent_tests.erl` (extend)**
   - New case `skill_in_system_prompt`: register a skill, run with a scripted
     `chat_fun` that *captures* the messages it receives; assert the system
     message contains the skill name + description.
   - New case `read_skill_tool_call`: script the model to call `read_skill`,
     assert the tool result carries the skill body, then a final answer.

   (The existing "capture messages" capability already exists in spirit via the
   scripted stub; we extend it slightly to record the inbound messages.)

---

## 7. File change summary

| File | Action | Notes |
| --- | --- | --- |
| `src/erlagent_skills.erl` | **new** | gen_server registry + parser |
| `src/erlagent_tool_skill.erl` | **new** | `read_skill` tool |
| `src/erlagent_agent.erl` | edit | append skill catalogue to system prompt; `skills` opt |
| `src/erlagent_app.erl` | edit | register `read_skill` + `load_dir` at boot |
| `src/erlagent_sup.erl` | edit | add `erlagent_skills` child |
| `config/sys.config` | edit | document `{skills_dir, ...}` |
| `skills/code-review/SKILL.md` | **new** | sample skill |
| `test/erlagent_skills_tests.erl` | **new** | parser + discovery tests |
| `test/erlagent_tool_skill_tests.erl` | **new** | tool tests |
| `test/erlagent_agent_tests.erl` | edit | system-prompt + read_skill cases |
| `README.md` | edit | "Skills" section |

No dependencies added. No change to the OpenAI/Ollama clients, the calculator,
weather, web_search, write_file, or time tools.

---

## 8. Verification (definition of done)

- [ ] `rebar3 compile` is clean (no warnings from new code).
- [ ] `rebar3 eunit` passes: existing **35** + all new tests, 0 failures.
- [ ] `erlagent_skills:parse_file/1` on a hand-written `SKILL.md` returns the
      expected `name`/`description`/`body` map.
- [ ] `erlagent_skills:load_dir/1` on a temp dir of two skill folders returns
      both skills via `list/0`.
- [ ] A scripted agent run shows the skill name + description inside the
      system message sent to the model.
- [ ] Scripted `read_skill` tool call returns the skill body and the loop
      completes with a final answer.
- [ ] README documents the format, options, and includes a runnable example.

---

## 9. Out of scope / future (explicitly NOT in this change)

- Hierarchical / nested skill namespaces.
- Full YAML (lists, maps, quoting) — frontmatter stays `key: value`.
- Skill-relative asset loading helpers (the `dir` field is exposed so a future
  `read_file`-style tool can resolve relative paths; not wired here).
- Hot-reloading skills from disk on file change (re-run `load_dir/1` manually).
- Skill versioning / dependency declarations between skills.
