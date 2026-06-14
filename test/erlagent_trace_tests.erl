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

%%%===================================================================
%%% Helpers
%%%===================================================================

b(IoData) -> iolist_to_binary(IoData).
