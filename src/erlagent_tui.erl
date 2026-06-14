%%%-------------------------------------------------------------------
%% @doc Minimal chat REPL for {@link erlagent} with a colour palette
%% based on pi's `dark-nord' theme (the Nord colour scheme).
%%
%% A line-oriented interface (no full-screen TUI): read a prompt, stream
%% tool calls and results live, then print the assistant reply. The
%% terminal owns wrapping, scrolling, and resize — nothing here positions
%% a cursor or truncates text.
%%
%% == Palette ==
%%
%% Five Nord shades carry the `dark-nord' look while giving the eye a
%% visual hierarchy. Each role maps to the colour `dark-nord' uses for
%% the same concept, so the REPL reads consistently with a pi session:
%%
%% <table>
%%   <tr><th>Shade</th><th>Code</th><th>Hex</th><th>Nord var</th>
%%       <th>Used for</th></tr>
%%   <tr><td>frost</td><td>`38;2;136;192;208'</td><td>`#88c0d0'</td>
%%       <td>`nord8'</td><td>assistant reply (accent / leads)</td></tr>
%%   <tr><td>blue</td><td>`38;2;129;161;193'</td><td>`#81a1c1'</td>
%%       <td>`nord9'</td><td>prompt glyph, skill reads</td></tr>
%%   <tr><td>teal</td><td>`38;2;143;188;187'</td><td>`#8fbcbb'</td>
%%       <td>`nord7'</td><td>tool calls</td></tr>
%%   <tr><td>slate</td><td>`38;2;76;86;106'</td><td>`#4c566a'</td>
%%       <td>`nord3'</td><td>tool results (recede)</td></tr>
%%   <tr><td>red</td><td>`38;2;191;97;106'</td><td>`#bf616a'</td>
%%       <td>`nord11'</td><td>errors / diagnostics (notice)</td></tr>
%% </table>
%%
%% Colours are gated by {@link erlagent_trace:color_on/1}'s `auto' rule —
%% they appear only when stdout is a terminal, so pipes and captures stay
%% plain. Uses 24-bit truecolor so the Nord hex values are exact; requires
%% a truecolor-capable terminal (virtually all modern terminals).
%%
%% Launch on demand (it is not started by the application):
%% ```
%%   $ rebar3 shell
%%   > erlagent_tui:start().
%% '''
%%
%% Config (model, provider, api key, …) comes from `config/sys.config'
%% exactly as for the headless API.
%%
%% == Controls ==
%%
%% Type a message and press Enter to send. `q' (on its own line) or
%% Ctrl-D quits.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tui).

-export([start/0, maybe_trace/1, palette/0, print_result/1]).

-define(BANNER, "erlagent chat - type a message and press Enter. "
                 "q or Ctrl-D to quit.\n\n").

%% @doc The Nord palette as a map of role → SGR code (24-bit truecolor).
%% Each role uses the `dark-nord' colour for the same concept:
%% `reply' = accent (nord8), `prompt' = list-bullet blue (nord9),
%% `call' = code teal (nord7), `result' = toolOutput slate (nord3),
%% `notice' = error red (nord11).
%% Exposed so the codes are documented and testable.
-spec palette() -> #{atom() => string()}.
palette() ->
    #{
        prompt => "38;2;129;161;193",  %% nord9  #81a1c1
        reply  => "38;2;136;192;208",  %% nord8  #88c0d0  (accent)
        call   => "38;2;143;188;187",  %% nord7  #8fbcbb
        result => "38;2;76;86;106",    %% nord3  #4c566a  (toolOutput)
        notice => "38;2;191;97;106"    %% nord11 #bf616a  (error/diagnostic)
    }.

%% @doc Enter the chat loop. Reads prompts from `standard_io' until the
%% user quits or stdin hits EOF. The agent runs with a `trace' fun that
%% forwards only the tool events (so calls and results stream live); the
%% assistant reply is printed directly from the return value.
-spec start() -> ok.
start() ->
    io:put_chars(paint(prompt, ?BANNER)),
    loop().

loop() ->
    Glyph = erlagent_trace:wrap(maps:get(prompt, palette()), "> "),
    case io:get_line(standard_io, Glyph) of
        eof -> ok;
        {error, _} -> ok;
        Line ->
            case string:trim(Line) of
                [] -> loop();
                "q" -> ok;
                Prompt ->
                    print_result(
                        erlagent:chat(Prompt, #{trace => fun maybe_trace/1})),
                    loop()
            end
    end.

%% @doc Print the outcome of a {@link erlagent:chat/2} call. A non-empty
%% reply is shown in the `reply' shade; an error or an empty/null reply
%% is surfaced in the `notice' shade instead of being dropped silently.
%%
%% This is the fix for the "nothing happens after a prompt" symptom: the
%% REPL used to swallow every non-success result (max-iterations reached,
%% LLM HTTP/network errors, empty model output) with a bare `_ -> ok',
%% leaving the user staring at a blank prompt. Extracted from the loop so
%% it is unit-testable without touching stdin.
-spec print_result({ok, binary() | null} | {error, term()}) -> ok.
print_result({ok, Reply}) when is_binary(Reply), Reply =/= <<>> ->
    io:nl(),
    io:put_chars(paint(reply, Reply)),
    io:nl(), io:nl();
print_result({ok, null}) ->
    print_notice("(no reply: the model returned no content)");
print_result({ok, Other}) ->
    print_notice(io_lib:format("(no reply: ~p)", [Other]));
print_result({error, Reason}) ->
    print_notice(format_error(Reason)).

%% @doc Render an agent error reason as a short, human-readable line.
%% Covers the structured reasons produced by {@link erlagent_agent}
%% (max iterations), {@link erlagent_openai}/{@link erlagent_ollama}
%% (HTTP/network/API/JSON), and anything else via its term.
-spec format_error(term()) -> iodata().
format_error({max_iterations_reached, N}) ->
    io_lib:format("(agent stopped after ~b tool-call rounds "
                   "without a final answer; a tool may be failing)", [N]);
format_error({http, Status, _Body}) ->
    io_lib:format("(LLM request failed: HTTP ~b)", [Status]);
format_error({request_failed, Reason}) ->
    io_lib:format("(LLM request failed: ~p)", [Reason]);
format_error({api_error, Error}) when is_map(Error) ->
    Msg = maps:get(<<"message">>, Error, <<"unknown API error">>),
    io_lib:format("(LLM API error: ~ts)", [Msg]);
format_error({bad_json, _Body}) ->
    "(LLM returned a response that was not valid JSON)";
format_error({unexpected_response, Other}) ->
    io_lib:format("(LLM returned an unexpected response: ~p)", [Other]);
format_error(Reason) ->
    io_lib:format("(error: ~p)", [Reason]).

%% Print a diagnostic line in the `notice' shade, on its own paragraph.
-spec print_notice(iodata()) -> ok.
print_notice(Io) ->
    io:put_chars([paint(notice, Io), "\n\n"]).

%% @doc Trace sink for {@link erlagent:chat/2}. Formats tool calls and
%% results in plain via {@link erlagent_trace:format/1} (the structure,
%% uncoloured) and wraps the line in a Nord shade; skill reads get the
%% `prompt' shade, ordinary tool calls `call', and results `result'.
%% Everything else is skipped — the chatty conversation events and the
%% `final' event (the reply is printed from the return value).
-spec maybe_trace(term()) -> ok.
maybe_trace({tool_call, <<"read_skill">>, _} = E)  -> print_painted(prompt, E);
maybe_trace({tool_call, _, _} = E)                  -> print_painted(call, E);
maybe_trace({tool_result, <<"read_skill">>, _} = E) -> print_painted(prompt, E);
maybe_trace({tool_result, _, _} = E)                -> print_painted(result, E);
maybe_trace(_Other) -> ok.

%% Wrap `Io' in the `Role' Nord shade, auto-gated on TTY.
-spec paint(atom(), iodata()) -> iodata().
paint(Role, Io) ->
    erlagent_trace:wrap(maps:get(Role, palette()), Io).

%% Format `Event' plain, wrap it in the `Role' Nord shade, and print it.
-spec print_painted(atom(), term()) -> ok.
print_painted(Role, Event) ->
    io:put_chars(paint(Role, erlagent_trace:format(Event))).
