%%%-------------------------------------------------------------------
%% @doc Built-in verbose trace printer for the agent loop.
%%
%% Pass `trace => true' to {@link erlagent:chat/2} to enable it: it prints
%% the full conversation with the model, every tool invocation (name +
%% arguments + result), skill loads, and the final answer — all as they
%% happen.
%%
%% Example output (two rounds, one tool call):
%% ```
%% === Round 0 ===
%% -> LLM (2 messages):
%%   system: You are a helpful assistant...
%%   user: What time is it?
%% <- LLM:
%%   assistant: (none) [tool_calls: current_time]
%% [tool] current_time({})
%% [tool] current_time => "2026-06-13T18:00:00Z"
%% === Round 1 ===
%% ...
%% [final] It is now 2026-06-13T18:00:00Z.
%% '''
%%
%% Skill reads (the `read_skill' tool) are tagged `[skill]' so they stand
%% out from ordinary tool calls.
%%
%% To format without writing (e.g. for a custom sink), use {@link format/1};
%% to route the formatted events elsewhere, pass `trace => fun(E) -> ok end'
%% with your own handler.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_trace).

-export([print/1, format/1]).

%% The tool name that loads a skill's instructions.
-define(SKILL_TOOL, <<"read_skill">>).

%% @doc Format and write a trace event to the group leader. Called by the
%% agent loop when `trace => true'.
-spec print(term()) -> ok.
print(Event) ->
    io:format("~s", [format(Event)]),
    ok.

%% @doc Format a trace event as iodata (no I/O). Pure, for testing or for
%% composing into a custom sink.
-spec format(term()) -> iodata().
format({request, Iter}) ->
    io_lib:format("~n=== Round ~b ===~n", [Iter]);
format({to_llm, _Iter, Messages}) when is_list(Messages) ->
    Header = io_lib:format("-> LLM (~b messages):~n", [length(Messages)]),
    [Header, [format_message(M) || M <- Messages]];
format({from_llm, _Iter, Message}) when is_map(Message) ->
    [<<"<- LLM:\n">>, format_message(Message)];
%% Legacy summary event; subsumed by {from_llm}/{tool_call}, so emit nothing.
format({tool_calls, _Names}) ->
    <<>>;
format({tool_call, Name, Args}) ->
    [tool_tag(Name), <<" ">>, Name, <<"(">>, json:encode(Args), <<")\n">>];
format({tool_result, Name, Result}) ->
    [tool_tag(Name), <<" ">>, Name, <<" => ">>, json:encode(Result), <<"\n">>];
format({final, Content}) ->
    [<<"[final] ">>, format_content(Content), <<"\n">>];
format(Other) ->
    io_lib:format("[trace] ~p~n", [Other]).

%%%===================================================================
%%% Internal
%%%===================================================================

%% Skills are loaded via the read_skill tool; tag them so they stand out.
-spec tool_tag(binary()) -> binary().
tool_tag(?SKILL_TOOL) -> <<"[skill]">>;
tool_tag(_) -> <<"[tool]">>.

%% One line per message: `  role: content', with a tool_calls annotation
%% when the assistant is requesting tools.
-spec format_message(map()) -> iodata().
format_message(#{<<"role">> := Role} = M) ->
    Content = maps:get(<<"content">>, M, null),
    Base = [<<"  ">>, role_label(Role), <<": ">>, format_content(Content)],
    case maps:find(<<"tool_calls">>, M) of
        {ok, TCs} ->
            Names = [tc_name(TC) || TC <- TCs],
            [Base, <<" [tool_calls: ">>, join(Names, <<", ">>), <<"]\n">>];
        error ->
            [Base, <<"\n">>]
    end;
format_message(M) ->
    io_lib:format("  ~p~n", [M]).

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
