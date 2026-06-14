# Plan: Add a `web_browse` tool for fetching & scraping HTML and APIs

## Goal

Give erlagent a single tool that can **connect to a URL and scrape the data** —
both HTML web pages (return readable text) and JSON/HTTP APIs (return the
decoded payload). It complements the existing `web_search` tool (which queries a
SearxNG index for results) by actually *fetching* a chosen URL.

**Design principles:**

- **Dependency-free**, like the rest of erlagent — only OTP's `httpc` (inets),
  TLS, the `re` module and the built-in `json` module. No HTML parser lib.
- **One tool, one job:** GET (or POST) a URL, normalise the body by content type,
  cap the size, return a structured map. No browser emulation, no JS rendering.
- **Safe by default:** model-chosen URLs are an SSRF surface, so loopback /
  private / link-local hosts are blocked unless explicitly allowed (mirrors the
  `file_root` sandboxing philosophy of `write_file`/`read_file`).
- **Honest about limits:** HTML extraction is tag-stripping + entity decoding,
  not a DOM walk. That is documented, not hidden.

The common case stays trivial — `{<<"url">> => <<"...">>}` — while POST/headers
are available as optional args for API use.

---

## 1. Tool contract (spec we implement)

**Module:** `src/erlagent_tool_web_browse` · **Tool name:** `web_browse`

### Parameters (JSON Schema)

```erlang
#{<<"type">> => <<"object">>,
  <<"properties">> => #{
      <<"url">> => #{<<"type">> => <<"string">>,
                    <<"description">> => <<"Absolute http(s) URL to fetch.">>},
      <<"method">> => #{<<"type">> => <<"string">>,
                        <<"enum">> => [<<"GET">>, <<"POST">>],
                        <<"description">> => <<"HTTP method (default GET). "
                                               "POST sends 'body'.">>},
      <<"headers">> => #{<<"type">> => <<"object">>,
                         <<"description">> => <<"Extra request headers, e.g. "
                                                "Authorization or Content-Type.">>},
      <<"body">> => #{<<"type">> => <<"string">>,
                      <<"description">> => <<"Request body for POST (sent as-is).">>}},
  <<"required">> => [<<"url">>]}
```

Only `url` is required. `method`/`headers`/`body` exist for API use and default
to `GET` / none / empty.

### Result shapes

**HTML page** → `format = <<"html">>`:
```erlang
#{<<"url">> => Url, <<"status">> => 200,
  <<"content_type">> => <<"text/html; charset=utf-8">>,
  <<"format">> => <<"html">>,
  <<"title">> => <<"Erlang">>,            % <title> text, or <<>>
  <<"text">> => <<"...stripped readable text...">>,
  <<"truncated">> => false,
  <<"bytes">> => 12345}
```

**JSON API** → `format = <<"json">>`, decoded payload in `data`:
```erlang
#{<<"url">> => Url, <<"status">> => 200,
  <<"content_type">> => <<"application/json">>,
  <<"format">> => <<"json">>,
  <<"data">> => #{<<"ok">> => true, <<"items">> => [...]},
  <<"truncated">> => false,
  <<"bytes">> => 880}
```

**Other content** (plain text, XML, CSV, …) → `format = <<"text">>`, raw (capped)
body in `text`.

**Error** (bad URL, non-2xx, blocked host, timeout, network failure):
```erlang
#{<<"error">> => binary()}
```

---

## 2. New module: `src/erlagent_tool_web_browse.erl`

Implements `erlagent_tool`, mirroring the structure of
`erlagent_tool_web_search` (same `ensure_inets/0`, same `http_options/1` TLS
branch, same `reason_to_binary/1` rendering). The new bits are content-type
normalisation, HTML→text extraction, JSON handling, and the SSRF guard.

Skeleton (illustrative — real code follows this shape):

```erlang
-module(erlagent_tool_web_browse).
-behaviour(erlagent_tool).
-export([name/0, description/0, parameters/0, execute/1]).

-define(TIMEOUT, 15_000).
-define(MAX_CHARS, 32000).
-define(USER_AGENT, <<"erlagent/0.1">>).

name() -> <<"web_browse">>.
description() ->
    <<"Fetch a URL and return its content: readable text for HTML pages, "
      "decoded JSON for APIs, or raw text otherwise. Use this to read a "
      "web page or call an HTTP/JSON API given its URL.">>.

execute(#{<<"url">> := Url}) when is_binary(Url), Url =/= <<>> ->
    case validate_host(Url) of          % SSRF guard (see §2d)
        ok              -> fetch(Url, args(Args));
        {blocked, Why}  -> #{<<"error">> => Why}
    end;
execute(#{<<"url">> := _}) -> #{<<"error">> => <<"'url' must be a non-empty string">>};
execute(_)                 -> #{<<"error">> => <<"missing 'url' argument">>}.
```

### 2a. Request (`fetch/2`)

- Resolve `method` (`<<"GET">>` default, upper-cased), `headers` (map →
  `{Header, Value}` list of binaries; always inject a `User-Agent` unless the
  caller set one), and `body` (`undefined` for GET, binary for POST).
- `httpc:request(Method, {Url, Headers, ContentType, Body}, HttpOpts, Opts)`
  with `{autoredirect, true}` (so a normal browse follows redirects), a
  `timeout`, and `{body_format, binary}`. `HttpOpts` reuses the TLS branch from
  `web_search` for `https`.
- Map results: `2xx` → hand the body + content-type to `normalise/3`;
  non-2xx → `#{<<"error">> => <<...(HTTP N)...">>}` (optionally include the body
  snippet for JSON error envelopes); `{error, R}` → `reason_to_binary(R)`.

### 2b. Content-type normalisation (`normalise/3`)

Inspect the response `Content-Type` header (lower-cased, params stripped):

| Content-Type hint | `format` | Handling |
| --- | --- | --- |
| `application/json` / `…+json` | `json` | `json:decode(Body)`; on success return `data`. If `byte_size(Body) > max` first, fall through to text truncation (don't return half a structure). |
| `text/html`, `application/xhtml+xml` | `html` | extract title + run `html_to_text/1` |
| anything else | `text` | raw body, then cap |

Always set `bytes` (original body size) and `truncated` (whether we cut it).

### 2c. HTML → text (`html_to_text/1`, dependency-free)

A small pipeline over the raw HTML using `re` (PCRE). Order matters:

1. Strip non-content blocks: `(?is)<script[^>]*>.*?</script>`,
   `(?is)<style[^>]*>.*?</style>`, `(?is)<head[^>]*>.*?</head>` (after pulling
   `<title>` out first), and `(?s)<!--.*?-->`.
2. Extract `<title>` with `re:run(Html, "(?is)<title>(.*?)</title>", …)` → binary
   or `<<>>`.
3. Drop all remaining tags: `re:replace(Text, "(?s)<[^>]+>", "", [global])`.
4. Decode entities: a fixed map for the common named ones
   (`&amp; &lt; &gt; &quot; &apos; &#39; &nbsp;`), plus numeric
   `&#(\\d+);` and `&#x([0-9a-f]+);` via `re:replace` callbacks. Anything
   unknown is left as-is (no crash).
5. Collapse whitespace: `re:replace(Text, "\\s+", " ", [global])` then `string:trim`.
6. Truncate to `max_chars` graphemes (reuse `web_search`'s ellipsis style).

This is deliberately lossy (no tag semantics, single-line text). It is enough
for the model to read a page; full DOM parsing stays out of scope (see §9).

### 2d. SSRF guard (`validate_host/1`)

The model can request any URL, so we block obvious internal targets by default:

- Parse the host from the URL (`uri_string:parse/1` → `{host,...}`).
- If the host is a loopback (`127.0.0.0/8`, `::1`), link-local
  (`169.254.0.0/16`), private (`10/8`, `172.16/12`, `192.168/16`), or
  `localhost`, **reject** with `<<"blocked: non-public host">>` *unless*
  `{web_browse_allow_private, true}` is set.
- Invalid URL / missing host → `<<"invalid url">>`.
- DNS-based rebinding (a public name resolving to a private IP) is **not**
  checked — noted as a residual risk in §9; the simple host-string check is the
  "not overly complex" floor.

Keep the helper small and side-effect-free so it is unit-testable directly.

### 2e. Configuration resolution

Read from app env with the same fallback style as `web_search`:

| Env key | Default | Purpose |
| --- | --- | --- |
| `web_browse_timeout` | `15000` | per-request timeout (ms) |
| `web_browse_max_chars` | `32000` | cap on returned text (graphemes) |
| `web_browse_user_agent` | `<<"erlagent/0.1">>` | `User-Agent` header |
| `web_browse_allow_private` | `false` | SSRF toggle (loopback/private hosts) |

`max_chars` is intentionally smaller than `read_file`'s 256 KB: scraped text goes
straight into the model's context.

---

## 3. Integration into existing modules

### 3a. `src/erlagent_app.erl` (edit) — register at boot

Add the module to the existing `lists:foreach` built-in tools list:

```erlang
lists:foreach(fun erlagent_tools:register/1,
              [erlagent_tool_time,
               erlagent_tool_calculator,
               erlagent_tool_weather,
               erlagent_tool_web_search,
               erlagent_tool_web_browse,      % <<< new
               erlagent_tool_write_file,
               erlagent_tool_read_file]),
```

No other module changes are required — the registry, agent loop, and tool
schema plumbing already handle any `erlagent_tool` module generically.

### 3b. `config/sys.config` (edit) — document keys

Add a documented block next to the existing `searx_base_url` block:

```erlang
%% ---------------------------------------------------------------
%% URL fetch/scrape tool (erlagent_tool_web_browse). Fetches an
%% arbitrary URL and returns readable text (HTML) or decoded JSON.
%% `web_browse_allow_private' gates loopback/private hosts (SSRF).
%% ---------------------------------------------------------------
%% {web_browse_timeout, 15000},
%% {web_browse_max_chars, 32000},
%% {web_browse_user_agent, <<"erlagent/0.1">>},
%% {web_browse_allow_private, false},
```

Left commented out so the built-in defaults apply unless overridden.

---

## 4. Tests (all network-free, EUnit)

New file `test/erlagent_tool_web_browse_tests.erl`, following the loopback
HTTP-server pattern from `erlagent_tool_web_search_tests.erl` (raw `gen_tcp`
server on a high port, canned responses, `application:set_env` to point the tool
at it). The loopback server *is* a private host, so `setup/0` sets
`{web_browse_allow_private, true}` — which also exercises the toggle.

Cases:

1. **`html_extracts_text/0`** — serve a page with `<head>`/`<script>`/`<style>`,
   tags, entities (`&amp;`, `&#39;`) and nested whitespace; assert `format=html`,
   the `<title>` is captured, the script/style text is gone, tags are stripped,
   entities decode, and whitespace collapses to single spaces.
2. **`json_returns_data/0`** — serve `application/json`; assert `format=json` and
   `data` is the decoded map.
3. **`text_passthrough/0`** — serve `text/plain`; assert `format=text` and `text`
   is the raw body.
4. **`truncation_flag/0`** — serve an HTML body whose extracted text exceeds
   `max_chars`; assert `truncated=true` and `string:length(Text) == max+1`
   (ellipsis, matching `web_search`'s convention).
5. **`follows_content_type_not_status/0`** — a JSON body served with a non-JSON
   content type falls through to text (sanity check of the branching).
6. **`http_error_status/0`** — serve `404`; assert `#{<<"error">> := _}`.
7. **`private_host_blocked_by_default/0`** — with `allow_private` unset, calling
   `execute` on `http://127.0.0.1:...` returns the blocked error; then set the
   env true and assert it succeeds. (Drives `validate_host/1` directly too.)
8. **`empty_or_missing_url_errors/0`** — `<<>>` and `#{}` both yield errors.
9. **`schema_is_function_tool/0`** — `erlagent_tool:schema/1` returns the
   expected `function`/`web_browse`/`required:[url]` shape.

`validate_host/1`, `html_to_text/1`, and the entity decoder are pure functions
exported (or tested via `execute/1`), so most logic is covered without sockets.

---

## 5. README

Add a **"Web browsing (fetch a URL)"** section after the "Web search" section,
covering: what the tool returns for HTML vs JSON vs other, the optional
`method`/`headers`/`body` args, the four config keys, the SSRF default and how to
disable it, and a runnable example:

```
> erlagent:chat(<<"Read the headlines from https://example.org and summarize.">>).
> erlagent:chat(<<"GET https://api.github.com/repos/erlang/otp and tell me its star count.">>).
```

Plus a short **> Note:** that extraction is tag-stripping, not a real browser
(no JS execution), consistent with the `write_file` cautionary note style.

---

## 6. File change summary

| File | Action | Notes |
| --- | --- | --- |
| `src/erlagent_tool_web_browse.erl` | **new** | the `web_browse` tool (fetch + normalise + SSRF guard) |
| `src/erlagent_app.erl` | edit | register the tool at boot |
| `config/sys.config` | edit | document the four `web_browse_*` keys |
| `test/erlagent_tool_web_browse_tests.erl` | **new** | loopback-server tests |
| `README.md` | edit | "Web browsing" section + example |

No dependencies added. No changes to the OpenAI/Ollama clients, the agent loop,
the tool registry, or any existing tool.

---

## 7. Verification (definition of done)

- [x] `rebar3 compile` is clean (no warnings from the new module).
- [x] `rebar3 eunit` passes — 98 existing + 11 new = **109 tests, 0 failures**.
- [x] `execute(#{<<"url">> => <loopback html>})` returns `format=html`, a
      `title`, stripped `text`, and `truncated=false`.
- [x] `execute(#{<<"url">> => <loopback json>})` returns `format=json` and the
      decoded `data` map.
- [x] A long HTML body returns `truncated=true` with text capped at `max_chars`.
- [x] `http://127.0.0.1:…` is blocked when `allow_private` is unset/default and
      allowed when set to `true`.
- [x] A non-2xx response and a missing/empty `url` each return an error map.
- [x] `erlagent_tool:schema(erlagent_tool_web_browse)` renders the OpenAI
      function-tool shape with `required:[url]`.
- [x] README documents params, config, the SSRF default, and a runnable example.
- [x] Live end-to-end smoke (example.org HTML, httpbin.org JSON + POST, SSRF
      block) all behave as specified.

---

## 8. Open questions (decide before implementing)

**Resolved (on implementation):** tool name `web_browse`; POST/auth included
now; `max_chars` default `32000`; redirects followed (`autoredirect`).

---

## 9. Out of scope / future (explicitly NOT in this change)

- JavaScript rendering / headless browser (no DOM, no JS). HTML is tag-stripped.
- CSS-selector extraction (`extract <table>` / `#main`) — would need a real
   parser; tracked as a later enhancement once a dep is acceptable.
- Streaming / truly bounded download of very large files — body is read whole,
   then capped. (Acceptable for browse-style pages; huge downloads are a
   different tool.)
- DNS-rebinding SSRF hardening — only the host string is checked.
- Cookie jars / sessions across calls.
- Rate limiting / per-host caching.
