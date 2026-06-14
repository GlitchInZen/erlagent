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
%% Four Nord shades carry the `dark-nord' look while giving the eye a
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
%%       <td>`nord3'</td><td>tool results, per-round stats (recede)</td></tr>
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

-export([start/0, maybe_trace/1, palette/0]).

-define(BANNER, "erlagent chat - type a message and press Enter. "
                 "q or Ctrl-D to quit.\n\n").

%% @doc The Nord palette as a map of role → SGR code (24-bit truecolor).
%% Each role uses the `dark-nord' colour for the same concept:
%% `reply' = accent (nord8), `prompt' = list-bullet blue (nord9),
%% `call' = code teal (nord7), `result' = toolOutput slate (nord3).
%% Exposed so the codes are documented and testable.
-spec palette() -> #{atom() => string()}.
palette() ->
    #{
        prompt => "38;2;129;161;193",  %% nord9  #81a1c1
        reply  => "38;2;136;192;208",  %% nord8  #88c0d0  (accent)
        call   => "38;2;143;188;187",  %% nord7  #8fbcbb
        result => "38;2;76;86;106",    %% nord3  #4c566a  (toolOutput)
        stats  => "38;2;76;86;106"     %% nord3  #4c566a  (recedes, like results)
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
                    case erlagent:chat(Prompt, #{trace => fun maybe_trace/1}) of
                        {ok, Reply} when is_binary(Reply), Reply =/= <<>> ->
                            io:nl(),
                            io:put_chars(paint(reply, Reply)),
                            io:nl(), io:nl();
                        _ ->
                            ok
                    end,
                    loop()
            end
    end.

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
maybe_trace({stats, _Iter, _Stats} = E)             -> print_painted(stats, E);
maybe_trace(_Other) -> ok.

%% Wrap `Io' in the `Role' Nord shade, auto-gated on TTY.
-spec paint(atom(), iodata()) -> iodata().
paint(Role, Io) ->
    erlagent_trace:wrap(maps:get(Role, palette()), Io).

%% Format `Event' plain, wrap it in the `Role' Nord shade, and print it.
-spec print_painted(atom(), term()) -> ok.
print_painted(Role, Event) ->
    io:put_chars(paint(Role, erlagent_trace:format(Event))).
