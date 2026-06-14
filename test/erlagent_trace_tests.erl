%%%-------------------------------------------------------------------
%% @doc Unit tests for the built-in trace formatter (erlagent_trace).
%%
%% `format/1' is pure (returns iodata, no I/O), so tests check the rendered
%% text for each event shape. The `print/1' path is exercised end-to-end in
%% the agent tests via group-leader capture.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_trace_tests).

-include_lib("eunit/include/eunit.hrl").

-define(ESC, 27).

request_test() ->
    Out = b(erlagent_trace:format({request, 2})),
    ?assert(binary:match(Out, <<"=== Round 2 ===">>) =/= nomatch).

to_llm_test() ->
    Msgs = [#{<<"role">> => <<"user">>, <<"content">> => <<"hi">>}],
    Out = b(erlagent_trace:format({to_llm, 0, Msgs})),
    ?assert(binary:match(Out, <<"-> LLM (1 messages)">>) =/= nomatch),
    ?assert(binary:match(Out, <<"user: hi">>) =/= nomatch).

from_llm_text_test() ->
    Msg = #{<<"role">> => <<"assistant">>, <<"content">> => <<"hello">>},
    Out = b(erlagent_trace:format({from_llm, 0, Msg})),
    ?assert(binary:match(Out, <<"<- LLM">>) =/= nomatch),
    ?assert(binary:match(Out, <<"assistant: hello">>) =/= nomatch).

from_llm_tool_calls_test() ->
    Msg = #{<<"role">> => <<"assistant">>, <<"content">> => null,
            <<"tool_calls">> =>
                [#{<<"function">> => #{<<"name">> => <<"current_time">>}}]},
    Out = b(erlagent_trace:format({from_llm, 0, Msg})),
    ?assert(binary:match(Out, <<"[tool_calls: current_time]">>) =/= nomatch).

tool_call_test() ->
    Out = b(erlagent_trace:format({tool_call, <<"current_time">>, #{}})),
    ?assert(binary:match(Out, <<"[tool] current_time({})">>) =/= nomatch).

tool_call_skill_tagged_test() ->
    Out = b(erlagent_trace:format({tool_call, <<"read_skill">>,
                                   #{<<"skill">> => <<"code-review">>}})),
    ?assert(binary:match(Out, <<"[skill] read_skill(">>) =/= nomatch),
    ?assert(binary:match(Out, <<"code-review">>) =/= nomatch).

tool_result_test() ->
    Out = b(erlagent_trace:format({tool_result, <<"calculator">>,
                                   #{<<"result">> => 4140}})),
    ?assert(binary:match(Out, <<"[tool] calculator =>">>) =/= nomatch),
    ?assert(binary:match(Out, <<"4140">>) =/= nomatch).

final_test() ->
    Out = b(erlagent_trace:format({final, <<"done">>})),
    ?assert(binary:match(Out, <<"[final] done">>) =/= nomatch).

legacy_tool_calls_is_empty_test() ->
    ?assertEqual(<<>>, b(erlagent_trace:format({tool_calls, [<<"x">>]}))).

stats_with_usage_test() ->
    Stats = #{elapsed_ms => 1234, completion_tokens => 87,
              prompt_tokens => 120, tok_per_sec => 70.5},
    Out = b(erlagent_trace:format({stats, 0, Stats})),
    ?assert(binary:match(Out, <<"[stats]">>) =/= nomatch),
    ?assert(binary:match(Out, <<"87 tok">>) =/= nomatch),
    ?assert(binary:match(Out, <<"1234 ms">>) =/= nomatch),
    ?assert(binary:match(Out, <<"70.5 tok/s">>) =/= nomatch).

stats_without_usage_test() ->
    Out = b(erlagent_trace:format({stats, 0, #{elapsed_ms => 500}})),
    ?assert(binary:match(Out, <<"[stats] 500 ms">>) =/= nomatch),
    %% No tok/s line when usage is absent.
    ?assertEqual(nomatch, binary:match(Out, <<"tok/s">>)).

stats_colored_is_dim_test() ->
    Stats = #{elapsed_ms => 100, completion_tokens => 5, tok_per_sec => 9.0},
    Out = b(erlagent_trace:format({stats, 0, Stats}, true)),
    %% The stats line is wrapped in the dim SGR code ("2").
    ?assert(binary:match(Out, <<27, "[2m">>) =/= nomatch),
    ?assert(binary:match(Out, <<"5 tok">>) =/= nomatch).

stats_plain_has_no_escapes_test() ->
    Out = b(erlagent_trace:format(
        {stats, 0, #{elapsed_ms => 10, completion_tokens => 2, tok_per_sec => 1.0}})),
    ?assertEqual(nomatch, binary:match(Out, <<?ESC>>)).

%%%===================================================================
%%% Colour: format/1 is always plain; format/2 with true inserts ANSI.
%%%===================================================================

plain_has_no_escapes_test() ->
    %% The public format/1 never emits ANSI bytes, even for tool/skill.
    Out = b(erlagent_trace:format({tool_call, <<"read_skill">>,
                                   #{<<"skill">> => <<"x">>}})),
    ?assertEqual(nomatch, binary:match(Out, <<?ESC>>)),
    ?assertEqual(nomatch, binary:match(
        b(erlagent_trace:format({request, 0})), <<?ESC>>)).

colored_tool_call_test() ->
    Out = b(erlagent_trace:format(
        {tool_call, <<"current_time">>, #{}}, true)),
    %% An ANSI escape is present, the plain text is still readable, and
    %% the tool tag uses yellow (33).
    ?assert(binary:match(Out, <<?ESC>>) =/= nomatch),
    ?assert(binary:match(Out, <<"current_time">>) =/= nomatch),
    ?assert(binary:match(Out, <<"33">>) =/= nomatch).

colored_skill_call_test() ->
    Out = b(erlagent_trace:format(
        {tool_call, <<"read_skill">>, #{<<"skill">> => <<"x">>}}, true)),
    %% read_skill is tagged with the skill colour (magenta = 35).
    ?assert(binary:match(Out, <<"35">>) =/= nomatch),
    ?assert(binary:match(Out, <<"read_skill">>) =/= nomatch).

colored_round_header_test() ->
    Out = b(erlagent_trace:format({request, 2}, true)),
    %% Bold cyan is SGR "1;36".
    ?assert(binary:match(Out, <<"1;36">>) =/= nomatch),
    ?assert(binary:match(Out, <<"=== Round 2 ===">>) =/= nomatch).

color_on_modes_test() ->
    ?assertEqual(true, erlagent_trace:color_on(true)),
    ?assertEqual(false, erlagent_trace:color_on(false)),
    %% auto resolves to a boolean (value depends on the test runner's
    %% stdout; we only assert the type, not the value).
    ?assert(is_boolean(erlagent_trace:color_on(auto))).

%%%===================================================================
%%% wrap/2,3 — public SGR helper for callers like the chat REPL
%%%===================================================================

wrap_explicit_off_is_plain_test() ->
    Out = b(erlagent_trace:wrap("32", <<"hi">>, false)),
    ?assertEqual(<<"hi">>, Out).

wrap_explicit_on_wraps_with_reset_test() ->
    Out = b(erlagent_trace:wrap("32", <<"hi">>, true)),
    %% SGR open + content + SGR reset, properly terminated with `m'.
    ?assertEqual(<<27, "[32m", "hi", 27, "[0m">>, Out).

wrap_auto_resolves_tty_test() ->
    %% wrap/2 delegates to color_on(auto); under eunit (captured stdout)
    %% it resolves to false, so output is plain.
    Out = b(erlagent_trace:wrap("36", "> ")),
    ?assertEqual(<<"> ">>, Out).

wrap_preserves_iodata_test() ->
    %% Multi-part iodata round-trips intact through the colour wrapper.
    Out = b(erlagent_trace:wrap("1", [<<"a">>, $b, ["c"]], true)),
    ?assert(binary:match(Out, <<"abc">>) =/= nomatch).

%%%===================================================================
%%% Helpers
%%%===================================================================

b(IoData) -> iolist_to_binary(IoData).
