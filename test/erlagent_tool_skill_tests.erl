%%%-------------------------------------------------------------------
%% @doc Unit tests for the read_skill tool (erlagent_tool_skill).
%%
%% Requires the erlagent_skills registry (started per suite).
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tool_skill_tests).

-include_lib("eunit/include/eunit.hrl").

all_test_() ->
    {setup,
     fun setup/0,
     fun teardown/1,
     [fun loads_known_skill/0,
      fun rejects_unknown_skill/0,
      fun rejects_missing_arg/0,
      fun schema_shape/0]}.

setup() ->
    {ok, Pid} = erlagent_skills:start_link(),
    ok = erlagent_skills:register(
        #{name => <<"demo">>, description => <<"demo skill">>, body => <<"do the thing">>}),
    Pid.

teardown(Pid) ->
    gen_server:stop(Pid).

loads_known_skill() ->
    #{<<"skill">> := Name, <<"instructions">> := Body, <<"dir">> := Dir}
        = erlagent_tool_skill:execute(#{<<"skill">> => <<"demo">>}),
    ?assertEqual(<<"demo">>, Name),
    ?assertEqual(<<"do the thing">>, Body),
    ?assert(is_binary(Dir)).

rejects_unknown_skill() ->
    R = erlagent_tool_skill:execute(#{<<"skill">> => <<"nope">>}),
    ?assertEqual(<<"unknown skill">>, maps:get(<<"error">>, R)),
    ?assert(lists:member(<<"demo">>, maps:get(<<"available">>, R))).

rejects_missing_arg() ->
    ?assertMatch(#{<<"error">> := _}, erlagent_tool_skill:execute(#{})),
    ?assertMatch(#{<<"error">> := _}, erlagent_tool_skill:execute(#{<<"skill">> => <<>>})).

schema_shape() ->
    S = erlagent_tool:schema(erlagent_tool_skill),
    Inner = maps:get(<<"function">>, S),
    ?assertEqual(<<"read_skill">>, maps:get(<<"name">>, Inner)),
    ?assertEqual(<<"function">>, maps:get(<<"type">>, S)).
