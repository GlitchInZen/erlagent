erlagent
========

A small, **dependency-free** tool-using AI agent for Erlang/OTP 27, backed by
the [OpenAI](https://platform.openai.com/) Chat Completions API.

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
| `model` | OpenAI model id (default `gpt-4o-mini`). |
| `system` | System prompt. |
| `tools` | List of tool names/modules/specs to expose (default: all). |
| `max_iterations` | Cap on tool-call rounds (default 8). |
| `api_key`, `base_url`, `temperature`, `max_tokens` | Forwarded to OpenAI. |
| `trace` | `fun(Event) -> ok` to observe the loop. |
| `chat_fun` | Override the LLM call (used by tests). |

### Architecture

| Module | Role |
| --- | --- |
| `erlagent` | Public API facade. |
| `erlagent_agent` | The agent loop (LLM ↔ tools), bounded by `max_iterations`. |
| `erlagent_openai` | OpenAI `/chat/completions` client (httpc + json). |
| `erlagent_tools` | Tool registry (gen_server + ETS). |
| `erlagent_tool` | Tool behaviour. |
| `erlagent_tool_time`, `erlagent_tool_calculator`, `erlagent_tool_weather` | Built-in demo tools. |

Configuration
-------------

`config/sys.config` — defaults read from the `OPENAI_API_KEY` environment
variable. Override any key there (e.g. `model`, `base_url`) to point at an
OpenAI-compatible endpoint.

```erlang
{erlagent, [
    {model, <<"gpt-4o-mini">>},
    {base_url, <<"https://api.openai.com/v1">>},
    {temperature, 0.7},
    {max_iterations, 8},
    {api_key, os:getenv("OPENAI_API_KEY")}
]}.
```
