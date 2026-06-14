%%%-------------------------------------------------------------------
%% @doc Built-in verbose trace printer for the agent loop.
%%
%% Pass `trace => true' to {@link erlagent:chat/2} to enable it: it prints
%% the full conversation with the model, every tool invocation (name +
%% arguments + result), skill loads, and the final answer — all as they
%% happen.
%%
%% == Colour ==
%%
%% Each event type gets its own ANSI colour so the trace is easy to scan in
%% a terminal:
%%
%% <table>
%%   <tr><th>Element</th><th>Colour</th></tr>
%%   <tr><td>`=== Round N ==='</td><td>bold cyan</td></tr>
%%   <tr><td>`-> LLM' (outbound)</td><td>blue</td></tr>
%%   <tr><td>`<- LLM' (inbound)</td><td>green</td></tr>
%%   <tr><td>`[tool]' tag</td><td>yellow</td></tr>
%%   <tr><td>[stats] line</td><td>dim</td></tr>
%%   <tr><td>`[skill]' tag</td><td>magenta</td></tr>
%%   <tr><td>`[final]'</td><td>bold</td></tr>
%%   <tr><td>`system' role</td><td>dim</td></tr>
%% </table>
%%
%% Colour is controlled by the `trace_color' option:
%% <ul>
%%   <li>`auto' (default) — colour only when stdout is a real terminal
%%       (detected via `/dev/stdout'); pipes/redirects/captures stay plain,
%%       so escape codes never leak into captured output</li>
%%   <li>`true' — always colour</li>
%%   <li>`false' — never colour</li>
%% </ul>
%%
%% To format without writing (e.g. for a custom sink), use {@link format/1};
%% it always returns plain text. {@link format/2} accepts a `Colored'
%% boolean for the colourised form.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_trace).

-include_lib("kernel/include/file.hrl").

-export([print/1, print/2, format/1, format/2, color_on/1, wrap/2, wrap/3]).

%% The tool name that loads a skill's instructions.
-define(SKILL_TOOL, <<"read_skill">>).
-define(ESC, 27).

-type color_mode() :: auto | true | false.

%% @doc Print a trace event to the group leader, colourising when stdout is
%% a terminal. Called by the agent loop when `trace => true' and
%% `trace_color' is unset (defaults to `auto').
-spec print(term()) -> ok.
print(Event) ->
    print(Event, auto).

%% @doc Print a trace event, honouring the given colour mode.
-spec print(term(), color_mode()) -> ok.
print(Event, Mode) ->
    Colored = color_on(Mode),
    io:format("~s", [format(Event, Colored)]),
    ok.

%% @doc Resolve a colour mode to a boolean. Exposed for testing and for
%% callers that want to query the auto setting.
-spec color_on(color_mode()) -> boolean().
color_on(true) -> true;
color_on(false) -> false;
color_on(auto) -> stdout_is_tty().

%% @doc Wrap `Io' in an ANSI SGR pair for `Code' (e.g. `"1"' = bold,
%% `"36"' = cyan), gating colour on whether stdout is a terminal —
%% the same auto rule used by {@link print/1}. Reused by callers like
%% the chat REPL that want to colourise their own output consistently
%% with the trace printer.
-spec wrap(string(), iodata()) -> iodata().
wrap(Code, Io) ->
    tag(color_on(auto), Code, Io).

%% @doc Like {@link wrap/2} but with an explicit colour flag, for callers
%% that have already resolved the TTY status.
-spec wrap(string(), iodata(), boolean()) -> iodata().
wrap(Code, Io, Colored) ->
    tag(Colored, Code, Io).

%% @doc Format a trace event as plain iodata (no colour, no I/O). Pure, for
%% testing or for composing into a custom sink.
-spec format(term()) -> iodata().
format(Event) ->
    format(Event, false).

%% @doc Format a trace event; when `Colored' is true, ANSI escape codes are
%% wrapped around each event-type marker. Pure, for testing.
-spec format(term(), boolean()) -> iodata().
format({request, Iter}, C) ->
    tag(C, "1;36", io_lib:format("~n=== Round ~b ===", [Iter]));
format({to_llm, _Iter, Messages}, C) when is_list(Messages) ->
    Header = [tag(C, "34", io_lib:format("-> LLM (~b messages):", [length(Messages)])),
             <<"\n">>],
    [Header, [format_message(M, C) || M <- Messages]];
format({from_llm, _Iter, Message}, C) when is_map(Message) ->
    [tag(C, "32", <<"<- LLM:">>), <<"\n">>, format_message(Message, C)];
%% Legacy summary event; subsumed by {from_llm}/{tool_call}, so emit nothing.
format({tool_calls, _Names}, _C) ->
    <<>>;
format({stats, _Iter, Stats}, C) ->
    ElapsedMs = maps:get(elapsed_ms, Stats),
    case maps:find(tok_per_sec, Stats) of
        {ok, Tps} ->
            CompTok = maps:get(completion_tokens, Stats),
            [tag(C, "2", io_lib:format("[stats] ~b tok in ~b ms (~.1f tok/s)",
                                       [CompTok, ElapsedMs, Tps])), <<"\n">>];
        error ->
            [tag(C, "2", io_lib:format("[stats] ~b ms", [ElapsedMs])), <<"\n">>]
    end;
format({tool_call, Name, Args}, C) ->
    [tool_tag(Name, C), <<" ">>, Name, <<"(">>, json:encode(Args), <<")\n">>];
format({tool_result, Name, Result}, C) ->
    [tool_tag(Name, C), <<" ">>, Name, <<" => ">>, json:encode(Result), <<"\n">>];
format({final, Content}, C) ->
    [tag(C, "1", <<"[final] ">>), format_content(Content), <<"\n">>];
format(Other, _C) ->
    io_lib:format("[trace] ~p~n", [Other]).

%%%===================================================================
%%% Internal
%%%===================================================================

%% Skills are loaded via the read_skill tool; tag them so they stand out.
-spec tool_tag(binary(), boolean()) -> iodata().
tool_tag(?SKILL_TOOL, C) -> tag(C, "35", <<"[skill]">>);
tool_tag(_, C) -> tag(C, "33", <<"[tool]">>).

%% One line per message: `  role: content', with a tool_calls annotation
%% when the assistant is requesting tools.
-spec format_message(map(), boolean()) -> iodata().
format_message(#{<<"role">> := Role} = M, C) ->
    Content = maps:get(<<"content">>, M, null),
    Base = [<<"  ">>, color_role(Role, C), <<": ">>, format_content(Content)],
    case maps:find(<<"tool_calls">>, M) of
        {ok, TCs} ->
            Names = [tc_name(TC) || TC <- TCs],
            [Base, <<" [tool_calls: ">>, join(Names, <<", ">>), <<"]\n">>];
        error ->
            [Base, <<"\n">>]
    end;
format_message(M, _C) ->
    io_lib:format("  ~p~n", [M]).

%% Role label, dimmed for the long system prompt to keep focus on the
%% user/assistant turns. Other roles stay the default colour.
color_role(<<"system">>, C) -> tag(C, "2", <<"system">>);
color_role(Role, _C) -> role_label(Role).

tc_name(#{<<"function">> := #{<<"name">> := N}}) -> N.

role_label(<<"system">>) -> <<"system">>;
role_label(<<"user">>) -> <<"user">>;
role_label(<<"assistant">>) -> <<"assistant">>;
role_label(<<"tool">>) -> <<"tool">>;
role_label(Other) -> Other.

join([], _Sep) -> <<>>;
join([X], _Sep) -> [X];
join([X | Rest], Sep) -> [X, Sep | join(Rest, Sep)].

format_content(null) -> <<"(none)">>;
format_content(C) when is_binary(C) -> C;
format_content(C) -> iolist_to_binary(io_lib:format("~w", [C])).

%%%===================================================================
%%% Colour helpers
%%%===================================================================

%% Wrap `Data' in an ANSI SGR pair when colour is on; pass through plain.
-spec tag(boolean(), string(), iodata()) -> iodata().
tag(false, _Code, Data) ->
    Data;
tag(true, Code, Data) ->
    [esc(Code), Data, esc("0")].

%% A single SGR sequence: ESC [ <code> m.
-spec esc(string()) -> iodata().
esc(Code) ->
    [?ESC, $[, Code, $m].

%% Is stdout a real terminal? Uses the OS file-info of /dev/stdout: a TTY
%% reports `type = device'; a pipe/file reports something else. Falling
%% back to "not a TTY" on any error keeps escape codes out of captured
%% output (tests, redirects) on platforms without /dev/stdout.
-spec stdout_is_tty() -> boolean().
stdout_is_tty() ->
    case file:read_file_info("/dev/stdout") of
        {ok, #file_info{type = device}} -> true;
        _ -> false
    end.
