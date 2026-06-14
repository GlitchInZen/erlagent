erlagent
========

A small, **dependency-free** tool-using AI agent for Erlang/OTP 27, backed by
the [OpenAI](https://platform.openai.com/) Chat Completions API. It also
ships a built-in provider for [Ollama](https://ollama.com) (local or remote),
selected with a single option.

It uses only what ships with OTP — the built-in `json` module for
encoding/decoding and `httpc` (inets) + TLS for HTTP — so there are **no
external dependencies**.

```
┌──────────┐   messages + tools   ┌─────────────┐   assistant message
│  agent   │ ───────────────────► │ OpenAI LLM  │ ◄──────────────────┐
│  loop    │ ◄─────────────────── │ chat/compl. │                    │
└────┬─────┘   tool_calls?        └─────────────┘                    │
     │                                                                │
     │ dispatch tool_calls                                            │
     ▼                                                                │
┌──────────────┐   results as role:"tool" messages ──────────────────┘
│ tool registry│
└──────────────┘
```

Build
-----

```
$ rebar3 compile
```

Test
----

```
$ rebar3 eunit
```

Quick start
-----------

Set your API key and run the example from a shell:

```
$ export OPENAI_API_KEY="sk-..."
$ rebar3 shell
> erlagent_example:run().
```

The built-in tools (current time, calculator, mock weather) are registered
automatically at application start, so a one-liner also works:

```erlang
{ok, Reply} = erlagent:chat(<<"What time is it in UTC, and what is (345 * 12) + 7.5?">>).
```

Writing your own tool
---------------------

Implement the `erlagent_tool` behaviour:

```erlang
-module(my_db_tool).
-behaviour(erlagent_tool).

-export([name/0, description/0, parameters/0, execute/1]).

name() -> <<"lookup_user">>.
description() -> <<"Look up a user by id.">>.
parameters() ->
    #{<<"type">> => <<"object">>,
      <<"properties">> => #{<<"id">> => #{<<"type">> => <<"integer">>}},
      <<"required">> => [<<"id">>]}.

execute(#{<<"id">> := Id}) ->
    %% ... do the real work ...
    #{<<"id">> => Id, <<"name">> => <<"Ada">>}.
```

Register and use it:

```erlang
erlagent:register_tool(my_db_tool),
{ok, Reply} = erlagent:chat(<<"Who is user 42?">>).
```

You can also register an ad-hoc tool with an inline handler:

```erlang
erlagent:register_tool(#{
    name => <<"echo">>,
    description => <<"Echo back the given text.">>,
    parameters => #{<<"type">> => <<"object">>,
                    <<"properties">> => #{<<"text">> => #{<<"type">> => <<"string">>}},
                    <<"required">> => [<<"text">>]},
    handler => fun(#{<<"text">> := T}) -> T end}).
```

API
---

### `erlagent`

| Function | Description |
| --- | --- |
| `chat(Prompt)` | Run the agent on a prompt, exposing all registered tools. |
| `chat(Prompt, Opts)` | Run with options (see below). |
| `register_tool(Module \| Spec)` | Register a tool (behaviour module or ad-hoc map). |
| `unregister_tool(Name)` | Remove a tool by name. |
| `tools()` | List registered tool names. |

`chat/2` options:

| Key | Meaning |
| --- | --- |
| `model` | Model id (default `gpt-4o-mini`; `llama3.1` for Ollama). |
| `provider` | Backend: `openai` (default) or `ollama`. |
| `system` | System prompt. |
| `tools` | List of tool names/modules/specs to expose (default: all). |
| `max_iterations` | Cap on tool-call rounds (default 8). |
| `api_key`, `base_url`, `temperature`, `max_tokens` | Forwarded to OpenAI. |
| `trace` | `true` for the built-in verbose printer, or `fun(Event) -> ok` to observe the loop. |
| `trace_color` | `auto` \| `true` \| `false` — ANSI colour for the built-in printer (`auto` = terminal only). |
| `chat_fun` | Override the LLM call (used by tests). |

### Architecture

| Module | Role |
| --- | --- |
| `erlagent` | Public API facade. |
| `erlagent_agent` | The agent loop (LLM ↔ tools), bounded by `max_iterations`. |
| `erlagent_openai` | OpenAI `/chat/completions` client (httpc + json). |
| `erlagent_ollama` | Ollama client (local/remote); specializes the OpenAI-compatible defaults. |
| `erlagent_tools` | Tool registry (gen_server + ETS). |
| `erlagent_tool` | Tool behaviour. |
| `erlagent_tool_time`, `erlagent_tool_calculator`, `erlagent_tool_weather`, `erlagent_tool_web_search`, `erlagent_tool_web_browse`, `erlagent_tool_write_file`, `erlagent_tool_read_file`, `erlagent_tool_skill` | Built-in tools. |
| `erlagent_skills` | Skill registry (gen_server + ETS): discovers `SKILL.md` files and renders the system-prompt catalogue. |

Configuration
-------------

`config/sys.config` — defaults read from the `OPENAI_API_KEY` environment
variable. Override any key there (e.g. `model`, `base_url`) to point at an
OpenAI-compatible endpoint.

```erlang
{erlagent, [
    {provider, openai},
    {model, <<"gpt-4o-mini">>},
    {base_url, <<"https://api.openai.com/v1">>},
    {temperature, 0.7},
    {max_iterations, 8},
    {api_key, os:getenv("OPENAI_API_KEY")}
]}.
```

Using Ollama
------------

[Ollama](https://ollama.com) exposes an OpenAI-compatible
`/v1/chat/completions` endpoint, so the agent loop works with it unchanged.
Pull a model and run the server, then select the `ollama` provider:

```
$ ollama pull llama3.1
$ rebar3 shell
> erlagent:chat(<<"What time is it and what is 345 * 12?">>,
                #{provider => ollama}).
```

Per-call overrides (`base_url`, `model`, `temperature`, `max_tokens`, …)
work exactly as for OpenAI. For a remote server, pass its URL (and a key if
it is behind an authenticated proxy):

```erlang
Opts = #{provider => ollama,
         base_url => <<"https://ollama.example.com/v1">>,
         model => <<"qwen2.5">>},
erlagent:chat(<<"hello">>, Opts).
```

Ollama defaults resolve in this order (first wins): the option, the matching
app env key, an environment variable, then a built-in default.

| Setting | Option | App env | Env var | Default |
| --- | --- | --- | --- | --- |
| base URL | `base_url` | `ollama_base_url` | `OLLAMA_HOST` | `http://localhost:11434/v1` |
| model | `model` | `ollama_model` | `OLLAMA_MODEL` | `llama3.1` |
| API key | `api_key` | `ollama_api_key` | — | *(none — local needs no key)* |

`OLLAMA_HOST` may be given with or without a scheme and `/v1` suffix; both
`127.0.0.1:11434` and `http://localhost:11434` are accepted. To make Ollama
the default backend for every call, set `{provider, ollama}` in
`config/sys.config`.

Web search
----------

The `web_search` tool lets the agent look things up on the web through a
[SearxNG](https://docs.searxng.org) instance. It is registered automatically
at application start, so it works out of the box:

```
> {ok, Reply} = erlagent:chat(<<"What is the latest version of Erlang/OTP?">>).
```

Point it at your instance with `{searx_base_url, ...}` in `config/sys.config`
(default `http://searx`). The instance must have JSON output enabled — i.e.
`json` appears in `search.formats` in SearxNG's `settings.yml`. The tool
returns the top 5 results (title, url, snippet) per query.

Web browsing
------------

The `web_browse` tool fetches a URL and scrapes its content — usable for
both HTML web pages and HTTP/JSON APIs. It is registered automatically at
application start:

```
> erlagent:chat(<<"Read the headlines on https://news.ycombinator.com and summarize them.">>).
> erlagent:chat(<<"GET https://api.github.com/repos/erlang/otp and tell me its star count.">>).
```

Only `url` is required. Optional arguments let you call APIs:

| Argument | Meaning |
| --- | --- |
| `url` | Absolute `http(s)` URL to fetch (required). |
| `method` | `GET` (default) or `POST`. |
| `headers` | Map of extra request headers (e.g. `Authorization`, `Content-Type`). |
| `body` | Request body for `POST`, sent as-is. |

The result is normalised by content type:

- **HTML pages** → `format = "html"`, with the `<title>` and tag-stripped,
  entity-decoded, whitespace-collapsed readable **`text`**.
- **JSON** → `format = "json"`, with the decoded payload in **`data`**.
- anything else → `format = "text"`, raw body in **`text`**.

All results include `status`, `content_type`, `bytes`, and a `truncated`
flag (the returned text is capped at `web_browse_max_chars` graphemes).

```erlang
> erlagent_tool_web_browse:execute(#{<<"url">> => <<"https://example.org">>}).
#{<<"url">> => <<"https://example.org">>,<<"status">> => 200,
  <<"content_type">> => <<"text/html; charset=utf-8">>,
  <<"format">> => <<"html">>,
  <<"title">> => <<"Example Domain">>,
  <<"text">> => <<"Example Domain This domain ...">>,
  <<"truncated">> => false,<<"bytes">> => 1256}
```

| Setting | App env | Default |
| --- | --- | --- |
| request timeout (ms) | `web_browse_timeout` | `15000` |
| max returned chars | `web_browse_max_chars` | `32000` |
| `User-Agent` header | `web_browse_user_agent` | `erlagent/0.1` |
| allow private/loopback hosts | `web_browse_allow_private` | `false` |

Because the model chooses the URL, **loopback, private, and link-local
hosts are blocked by default** (an SSRF guard). Set
`{web_browse_allow_private, true}` in `config/sys.config` to allow fetching
`127.0.0.1`, `10.x`, `192.168.x`, etc. — e.g. to reach services on the same
machine.

> **Note:** HTML extraction is regex tag-stripping, **not** a real browser —
> there is no JavaScript execution and no DOM. It is enough to read a page's
> text; heavily JS-rendered sites will return little.

File access
-----------

The `write_file` and `read_file` tools let the agent create/overwrite and
read files on the local filesystem. They are registered automatically, so
they work out of the box:

```
> erlagent:chat(<<"Write a short haiku to notes/haiku.txt, then read it back">>).
```

Both are **sandboxed** to a shared workspace root so the model can't
reach arbitrary system files. Configure it with `{file_root, ...}` in
`config/sys.config`; the default is the current working directory. Paths
are interpreted as relative to the root (a leading `/` is ignored), and
`..` segments that would climb above the root are rejected. `write_file`
creates parent directories automatically.

```
> erlagent_tool_write_file:execute(
    #{<<"path">> => <<"notes/haiku.txt">>,
      <<"content">> => <<"atoms fold softly\n">>}).
#{<<"path">> => <<"notes/haiku.txt">>,<<"bytes">> => 18}

> erlagent_tool_read_file:execute(#{<<"path">> => <<"notes/haiku.txt">>}).
#{<<"path">> => <<"notes/haiku.txt">>,
  <<"content">> => <<"atoms fold softly\n">>,
  <<"bytes">> => 18,
  <<"truncated">> => false}
```

`read_file` caps how much it returns in one call (the `{read_max_bytes, ...}`
app env, default 256000 bytes); when a file is longer, the first
`MaxBytes` bytes come back with `<<"truncated">> => true`. Only as many
bytes as the cap are read from disk, so a large file can't exhaust memory.
Missing files return `<<"enoent">>` and directories `<<"eisdir">>`.

> **Note:** these tools do whatever the model asks, including overwriting
> existing files. Point `file_root` at a dedicated directory and keep an
> eye on the agent's requests when running unattended.

Skills
------

A **skill** is a reusable set of instructions the agent follows for a
class of tasks. Each skill is a `SKILL.md` Markdown file with a small
YAML-like frontmatter:

```
skills/
  code-review/
    SKILL.md
```

```markdown
---
name: code-review
description: How to review source code or a pull request. Use when the
             user asks to review code, a diff, or a PR.
---

# Code Review

Detailed instructions the model follows once the skill is loaded...
```

At application start, `erlagent` scans the configured `skills_dir` for
`<name>/SKILL.md` files (a bare `SKILL.md` at the directory root is also
accepted) and registers each one. Only `name` and `description` are used;
other frontmatter keys are kept verbatim. A missing `skills_dir` is a
no-op, so existing setups are unaffected. The bundled
`skills/code-review/SKILL.md` ships as a working example.

The system prompt carries only a compact **catalogue** (one line per
skill); the model calls the `read_skill` tool to pull a skill's full
instructions on demand, then follows them:

```
## Skills
- code-review: How to review source code or a pull request. ...
```

| Setting | Option | App env | Default |
| --- | --- | --- | --- |
| skills directory | — | `skills_dir` | `skills` |
| skills to expose | `skills => [binary()]` | — | all registered |

Tracing
-------

Pass `trace => true` to print everything the agent does as it happens —
the full conversation sent to the model, every tool call (arguments +
result), skill loads, and the final answer:

```
> erlagent:chat(<<"What time is it?">>, #{trace => true}).
```

```
=== Round 0 ===
-> LLM (2 messages):
  system: You are a helpful assistant. ...
  user: What time is it?
<- LLM:
  assistant: (none) [tool_calls: current_time]
[tool] current_time({})
[tool] current_time => "2026-06-13T18:00:00Z"
=== Round 1 ===
...
<- LLM:
  assistant: It is now 2026-06-13T18:00:00Z.
[final] It is now 2026-06-13T18:00:00Z.
```

Skill reads (the `read_skill` tool) are tagged `[skill]` so they stand
out. In a terminal each event type is also colourised — round headers
(bold cyan), `-> LLM` (blue), `<- LLM` (green), `[tool]` (yellow),
`[skill]` (magenta), `[final]` (bold). Colour is automatic and safe:
`auto` (the default) colours only when stdout is a real terminal, so
escape codes never leak into pipes, redirects, or captured output.
Override with `trace_color => true | false`.

For a custom sink, pass `trace => fun(Event) -> ok end`; the loop
emits these events, in order each round:

| Event | Meaning |
| --- | --- |
| `{request, Iter}` | start of a round |
| `{to_llm, Iter, Messages}` | full conversation sent to the model |
| `{from_llm, Iter, Message}` | the assistant message returned |
| `{tool_call, Name, Args}` | a tool is about to run (with arguments) |
| `{tool_result, Name, Result}` | the tool's result |
| `{final, Content}` | the loop's final answer |
