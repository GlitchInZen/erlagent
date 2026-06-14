%%%-------------------------------------------------------------------
%% @doc Minimal chat REPL for {@link erlagent} with an amber-phosphor
%% colour palette inspired by old amber-monochrome CRT terminals.
%%
%% A line-oriented interface (no full-screen TUI): read a prompt, stream
%% tool calls and results live, then print the assistant reply. The
%% terminal owns wrapping, scrolling, and resize — nothing here positions
%% a cursor or truncates text.
%%
%% == Palette ==
%%
%% Four shades of amber (xterm 256-color cube) carry the CRT look while
%% giving the eye a visual hierarchy. All values are warm amber; brighter
%% shades lead, dimmer ones recede.
%%
%% <table>
%%   <tr><th>Shade</th><th>Code</th><th>Hex</th><th>Used for</th></tr>
%%   <tr><td>gold</td><td>`38;5;220'</td><td>`#ffd700'</td>
%%       <td>assistant reply (brightest)</td></tr>
%%   <tr><td>amber</td><td>`38;5;214'</td><td>`#ffaf00'</td>
%%       <td>prompt glyph, skill reads</td></tr>
%%   <tr><td>dim</td><td>`38;5;178'</td><td>`#d7af00'</td>
%%       <td>tool calls</td></tr>
%%   <tr><td>deep</td><td>`38;5;136'</td><td>`#af8700'</td>
%%       <td>tool results (recede)</td></tr>
%% </table>
%%
%% Colours are gated by {@link erlagent_trace:color_on/1}'s `auto' rule —
%% they appear only when stdout is a terminal, so pipes and captures stay
%% plain. Requires a terminal with 256-colour support (virtually all
%% modern terminals); on a basic 16-colour console the shades fall back to
%% the terminal's nearest match.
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

-export([start/0, maybe_trace/1, palette/0]).

-define(BANNER, "erlagent chat - type a message and press Enter. "
                 "q or Ctrl-D to quit.\n\n").

%% @doc The amber-phosphor palette as a map of role → SGR code. Exposed so
%% the codes are documented and testable.
-spec palette() -> #{atom() => string()}.
palette() ->
    #{
        prompt => "38;5;214",   %% amber  #ffaf00 — prompt glyph, skill reads
        reply  => "38;5;220",   %% gold   #ffd700 — assistant reply (brightest)
        call   => "38;5;178",   %% dim    #d7af00 — tool calls
        result => "38;5;136"    %% deep   #af8700 — tool results (recede)
    }.

%% @doc Enter the chat loop. Reads prompts from `standard_io' until the
%% user quits or stdin hits EOF. The agent runs with a `trace' fun that
%% forwards only the tool events (so calls and results stream live); the
%% assistant reply is printed directly from the return value.
-spec start() -> ok.
start() ->
    io:put_chars(amber(prompt, ?BANNER)),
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
                    case erlagent:chat(Prompt, #{trace => fun maybe_trace/1}) of
                        {ok, Reply} when is_binary(Reply), Reply =/= <<>> ->
                            io:nl(),
                            io:put_chars(amber(reply, Reply)),
                            io:nl(), io:nl();
                        _ ->
                            ok
                    end,
                    loop()
            end
    end.

%% @doc Trace sink for {@link erlagent:chat/2}. Formats tool calls and
%% results in plain via {@link erlagent_trace:format/1} (the structure,
%% uncoloured) and wraps the line in an amber shade; skill reads get the
%% `prompt' shade, ordinary tool calls `call', and results `result'.
%% Everything else is skipped — the chatty conversation events and the
%% `final' event (the reply is printed from the return value).
-spec maybe_trace(term()) -> ok.
maybe_trace({tool_call, <<"read_skill">>, _} = E) -> print_amber(prompt, E);
maybe_trace({tool_call, _, _} = E)                 -> print_amber(call, E);
maybe_trace({tool_result, <<"read_skill">>, _} = E) -> print_amber(prompt, E);
maybe_trace({tool_result, _, _} = E)               -> print_amber(result, E);
maybe_trace(_Other) -> ok.

%% Wrap `Io' in the `Role' amber shade, auto-gated on TTY.
-spec amber(atom(), iodata()) -> iodata().
amber(Role, Io) ->
    erlagent_trace:wrap(maps:get(Role, palette()), Io).

%% Format `Event' plain, wrap it in the `Role' amber shade, and print it.
-spec print_amber(atom(), term()) -> ok.
print_amber(Role, Event) ->
    io:put_chars(amber(Role, erlagent_trace:format(Event))).
