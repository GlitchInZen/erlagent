%%%-------------------------------------------------------------------
%% @doc Unit tests for erlagent_agent (loop) + tools, no network needed.
%%
%% The LLM call is replaced with a scripted stub so the agent loop is
%% exercised deterministically.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_agent_tests).

-include_lib("eunit/include/eunit.hrl").

%%%===================================================================
%%% Setup: start the tools registry (the app isn't booted under eunit)
%%%===================================================================

all_test_() ->
    {setup,
     fun setup_tools/0,
     fun teardown_tools/1,
     [fun single_tool_call/0,
      fun parallel_tool_calls/0,
      fun no_tool_call/0,
      fun max_iterations/0,
      fun unknown_tool/0,
      fun calculator/0,
      fun registry_adhoc/0,
      fun registry_module_schema/0,
      fun provider_resolution/0,
      fun tool_content_reencodable/0,
      fun skill_in_system_prompt/0,
      fun read_skill_tool_call/0,
      fun verbose_trace_events/0,
      fun trace_true_prints/0,
      fun trace_color_forced/0,
      fun stats_map_with_usage/0,
      fun stats_map_without_usage/0,
      fun stats_map_zero_elapsed_no_division/0,
      fun stats_event_emitted/0]}.

setup_tools() ->
    {ok, ToolsPid} = erlagent_tools:start_link(),
    [erlagent_tools:register(M) || M <- [erlagent_tool_time,
                                         erlagent_tool_calculator,
                                         erlagent_tool_weather,
                                         erlagent_tool_skill]],
    {ok, SkillsPid} = erlagent_skills:start_link(),
    {ToolsPid, SkillsPid}.

teardown_tools({ToolsPid, SkillsPid}) ->
    gen_server:stop(SkillsPid),
    gen_server:stop(ToolsPid).

%%%===================================================================
%%% Agent loop: the model calls one tool, then answers.
%%%===================================================================

single_tool_call() ->
    Script = [
        {ok, assistant_with_tool_calls(
               [{<<"call_1">>, <<"current_time">>, <<"{}">>}]),
         <<"tool_calls">>},
        {ok, #{<<"role">> => <<"assistant">>, <<"content">> => <<"It is now.">>},
         <<"stop">>}
    ],
    {ok, Reply} = erlagent_agent:run(<<"what time is it?">>,
                                     #{chat_fun => scripted(Script),
                                       tools => [erlagent_tool_time]}),
    ?assertEqual(<<"It is now.">>, Reply).

%%%===================================================================
%%% Agent loop: parallel tool calls in one round.
%%%===================================================================

parallel_tool_calls() ->
    Script = [
        {ok, assistant_with_tool_calls(
               [{<<"call_a">>, <<"calculator">>,
                 <<"{\"expression\":\"345*12\"}">>},
                {<<"call_b">>, <<"get_weather">>,
                 <<"{\"city\":\"Paris\"}">>}]),
         <<"tool_calls">>},
        {ok, #{<<"role">> => <<"assistant">>, <<"content">> => <<"done">>},
         <<"stop">>}
    ],
    put(events, []),
    {ok, _} = erlagent_agent:run(
        <<"compute things">>,
        #{chat_fun => scripted(Script),
          tools => [erlagent_tool_calculator, erlagent_tool_weather],
          trace => fun(E) -> put(events, [E | get(events)]) end}),
    Events = lists:reverse(get(events)),
    %% The calculator and weather tools should both have been dispatched.
    ?assert(lists:member({tool_result, <<"calculator">>,
                          #{<<"result">> => 4140}}, Events)),
    WeatherHit = lists:any(
        fun({tool_result, <<"get_weather">>, R}) ->
                maps:get(<<"city">>, R) =:= <<"Paris">>;
           (_) -> false
        end, Events),
    ?assert(WeatherHit).

%%%===================================================================
%%% Agent loop: stops after final answer (no tools).
%%%===================================================================

no_tool_call() ->
    Script = [{ok, #{<<"role">> => <<"assistant">>,
                     <<"content">> => <<"hello">>}, <<"stop">>}],
    {ok, Reply} = erlagent_agent:run(<<"hi">>, #{chat_fun => scripted(Script)}),
    ?assertEqual(<<"hello">>, Reply).

%%%===================================================================
%%% Agent loop: respects max_iterations.
%%%===================================================================

max_iterations() ->
    Loop = {ok, assistant_with_tool_calls(
                  [{<<"call_x">>, <<"current_time">>, <<"{}">>}]),
            <<"tool_calls">>, undefined},
    Result = erlagent_agent:run(
        <<"loop forever">>,
        #{chat_fun => fun(_, _, _) -> Loop end,
          tools => [erlagent_tool_time],
          max_iterations => 3}),
    ?assertMatch({error, {max_iterations_reached, 3}}, Result).

%%%===================================================================
%%% Unknown tool is surfaced to the model as an error, loop continues.
%%%===================================================================

unknown_tool() ->
    Script = [
        {ok, assistant_with_tool_calls(
               [{<<"call_1">>, <<"nope">>, <<"{}">>}]),
         <<"tool_calls">>},
        {ok, #{<<"role">> => <<"assistant">>, <<"content">> => <<"sorry">>},
         <<"stop">>}
    ],
    {ok, Reply} = erlagent_agent:run(<<"x">>, #{chat_fun => scripted(Script)}),
    ?assertEqual(<<"sorry">>, Reply).

%%%===================================================================
%%% Calculator tool correctness.
%%%===================================================================

calculator() ->
    Cases = [{<<"1 + 2">>, 3},
             {<<"(345 * 12) + 7.5">>, 4147.5},
             {<<"-5 + 3">>, -2},
             {<<"100 / 4 / 5">>, 5.0},
             {<<"2 * (3 + 4)">>, 14}],
    [?assertEqual(Expected, result_for(Expr))
     || {Expr, Expected} <- Cases],
    %% Division by zero is surfaced as an error.
    ?assertMatch(#{<<"error">> := _},
                 erlagent_tool_calculator:execute(#{<<"expression">> => <<"10 / 0">>})),
    ?assertMatch(#{<<"error">> := _},
                 erlagent_tool_calculator:execute(#{<<"expression">> => <<"1 +">>})),
    ?assertMatch(#{<<"error">> := _},
                 erlagent_tool_calculator:execute(#{<<"expression">> => <<"a b c">>})).

%%%===================================================================
%%% Tools registry.
%%%===================================================================

registry_adhoc() ->
    Spec = #{name => <<"reverse">>,
             description => <<"reverse a string">>,
             parameters => #{<<"type">> => <<"object">>},
             handler => fun(#{<<"text">> := T}) -> list_to_binary(lists:reverse(binary_to_list(T))) end},
    ok = erlagent_tools:register(Spec),
    ?assertEqual({ok, <<"dlroW">>},
                 erlagent_tools:dispatch(<<"reverse">>, #{<<"text">> => <<"World">>})),
    ?assertMatch([#{<<"function">> := #{<<"name">> := <<"reverse">>}} | _],
                 erlagent_tools:schemas([<<"reverse">>])),
    ok = erlagent_tools:unregister(<<"reverse">>).

registry_module_schema() ->
    S = erlagent_tool:schema(erlagent_tool_time),
    ?assertEqual(<<"function">>, maps:get(<<"type">>, S)),
    Inner = maps:get(<<"function">>, S),
    ?assertEqual(<<"current_time">>, maps:get(<<"name">>, Inner)).

%%%===================================================================
%%% Provider selection: explicit chat_fun wins; otherwise `provider'
%%% (option or app env) selects the backend.
%%%===================================================================

provider_resolution() ->
    Override = fun(_, _, _) -> {ok, #{}, <<"stop">>, undefined} end,
    application:unset_env(erlagent, provider),
    %% Default backend is OpenAI.
    ?assertEqual(fun erlagent_openai:chat/3,
                 erlagent_agent:resolve_chat_fun(#{})),
    %% Per-call provider option selects Ollama.
    ?assertEqual(fun erlagent_ollama:chat/3,
                 erlagent_agent:resolve_chat_fun(#{provider => ollama})),
    %% Explicit chat_fun always wins, even with a provider set.
    ?assertEqual(Override,
                 erlagent_agent:resolve_chat_fun(
                     #{provider => ollama, chat_fun => Override})),
    %% App-level provider is honoured when no option is given.
    application:set_env(erlagent, provider, ollama),
    ?assertEqual(fun erlagent_ollama:chat/3,
                 erlagent_agent:resolve_chat_fun(#{})),
    application:unset_env(erlagent, provider).

%%%===================================================================
%%% Regression: tool message content must be re-encodable on the next
%%% round. A tool returning a float used to crash json:encode/1 in round 2,
%%% because json:encode/1 returns iodata (a list) which was then iterated
%%% as a JSON array when the whole conversation was re-serialized. The
%%% chat_fun here mimics the real client (erlagent_openai) by encoding the
%%% full body before returning the scripted response.
%%%===================================================================

tool_content_reencodable() ->
    %% Ad-hoc tool whose result contains a float — the value that yields
    %% an improper iolist tail when JSON-encoded.
    ok = erlagent_tools:register(
        #{name => <<"floaty">>,
          description => <<"return a float">>,
          parameters => #{<<"type">> => <<"object">>},
          handler => fun(_) -> #{<<"result">> => 4147.5} end}),
    Script = [
        {ok, assistant_with_tool_calls(
               [{<<"c1">>, <<"floaty">>, <<"{}">>}]),
         <<"tool_calls">>},
        {ok, #{<<"role">> => <<"assistant">>, <<"content">> => <<"done">>},
         <<"stop">>}
    ],
    Inner = scripted(Script),
    %% Mimic erlagent_openai: serialize the whole request body before
    %% answering. Throws (and fails the test) if any message — notably the
    %% tool result — is not re-encodable.
    EncodingFun = fun(Messages, Tools, _Opts) ->
        _ = json:encode(#{<<"messages">> => Messages,
                          <<"tools">> => case Tools of
                                             undefined -> [];
                                             _ -> Tools
                                         end}),
        Inner(Messages, Tools, _Opts)
    end,
    {ok, Reply} = erlagent_agent:run(<<"use floaty">>,
                                     #{chat_fun => EncodingFun,
                                       tools => [<<"floaty">>]}),
    ?assertEqual(<<"done">>, Reply),
    ok = erlagent_tools:unregister(<<"floaty">>).

%%%%===================================================================
%%% Skills: the catalogue is injected into the system prompt, and the
%%% read_skill tool returns a skill's body within the loop.
%%%===================================================================

skill_in_system_prompt() ->
    ok = erlagent_skills:register(
        #{name => <<"code-review">>, description => <<"How to review a PR.">>,
          body => <<"be thorough">>}),
    Capture = fun(Messages, _Tools, _Opts) ->
        put(captured_messages, Messages),
        {ok, #{<<"role">> => <<"assistant">>, <<"content">> => <<"ok">>},
         <<"stop">>, undefined}
    end,
    {ok, _} = erlagent_agent:run(
        <<"review my code">>,
        #{chat_fun => Capture,
          tools => [erlagent_tool_skill],
          skills => [<<"code-review">>]}),
    [SysMsg | _] = get(captured_messages),
    ?assertEqual(<<"system">>, maps:get(<<"role">>, SysMsg)),
    System = maps:get(<<"content">>, SysMsg),
    ?assert(binary:match(System, <<"## Skills">>) =/= nomatch),
    ?assert(binary:match(System, <<"- code-review: How to review a PR.">>) =/= nomatch),
    ok = erlagent_skills:unregister(<<"code-review">>).

read_skill_tool_call() ->
    ok = erlagent_skills:register(
        #{name => <<"code-review">>, description => <<"How to review a PR.">>,
          body => <<"be thorough">>}),
    Script = [
        {ok, assistant_with_tool_calls(
               [{<<"call_1">>, <<"read_skill">>, <<"{\"skill\":\"code-review\"}">>}]),
         <<"tool_calls">>},
        {ok, #{<<"role">> => <<"assistant">>, <<"content">> => <<"followed the skill">>}, <<"stop">>}
    ],
    put(events, []),
    {ok, Reply} = erlagent_agent:run(
        <<"review my code">>,
        #{chat_fun => scripted(Script),
          tools => [erlagent_tool_skill],
          skills => [<<"code-review">>],
          trace => fun(E) -> put(events, [E | get(events)]) end}),
    ?assertEqual(<<"followed the skill">>, Reply),
    Events = lists:reverse(get(events)),
    Hit = lists:any(
        fun({tool_result, <<"read_skill">>, R}) ->
                maps:get(<<"instructions">>, R) =:= <<"be thorough">>;
           (_) -> false
        end, Events),
    ?assert(Hit),
    ok = erlagent_skills:unregister(<<"code-review">>).

%%%===================================================================
%%% Tracing: the loop emits rich events (conversation + tool args), and
%%% `trace => true' routes them to the built-in verbose printer.
%%%===================================================================

verbose_trace_events() ->
    Script = [
        {ok, assistant_with_tool_calls(
               [{<<"c1">>, <<"current_time">>, <<"{}">>}]),
         <<"tool_calls">>},
        {ok, #{<<"role">> => <<"assistant">>, <<"content">> => <<"done">>}, <<"stop">>}
    ],
    put(events, []),
    {ok, _} = erlagent_agent:run(
        <<"hi">>,
        #{chat_fun => scripted(Script),
          tools => [erlagent_tool_time],
          trace => fun(E) -> put(events, [E | get(events)]) end}),
    Events = lists:reverse(get(events)),
    %% New conversation events carry the actual messages.
    ?assert(lists:any(fun({to_llm, _, Msgs}) -> is_list(Msgs) andalso Msgs =/= [];
                         (_) -> false end, Events)),
    ?assert(lists:any(fun({from_llm, _, Msg}) -> is_map(Msg); (_) -> false end, Events)),
    %% Tool args are surfaced (not just names).
    ?assert(lists:any(fun({tool_call, N, A}) -> N =:= <<"current_time">>
                                              andalso is_map(A);
                         (_) -> false end, Events)),
    %% Legacy events still fire for backward compatibility.
    ?assert(lists:member({request, 0}, Events)),
    ?assert(lists:member({final, <<"done">>}, Events)).

trace_true_prints() ->
    Script = [
        {ok, assistant_with_tool_calls(
               [{<<"c1">>, <<"current_time">>, <<"{}">>}]),
         <<"tool_calls">>},
        {ok, #{<<"role">> => <<"assistant">>, <<"content">> => <<"The answer">>}, <<"stop">>}
    ],
    Output = capture(fun() ->
        erlagent_agent:run(
            <<"what time is it?">>,
            #{chat_fun => scripted(Script),
              tools => [erlagent_tool_time],
              trace => true})
    end),
    %% The built-in verbose printer emits the conversation and tool use.
    ?assert(binary:match(Output, <<"-> LLM">>) =/= nomatch),
    ?assert(binary:match(Output, <<"<- LLM">>) =/= nomatch),
    ?assert(binary:match(Output, <<"what time is it?">>) =/= nomatch),
    ?assert(binary:match(Output, <<"[tool] current_time">>) =/= nomatch),
    ?assert(binary:match(Output, <<"[final] The answer">>) =/= nomatch).

trace_color_forced() ->
    %% `trace_color => true' forces ANSI colour even though the test's
    %% stdout is captured (auto would see a pipe and stay plain).
    Script = [{ok, #{<<"role">> => <<"assistant">>,
                     <<"content">> => <<"colored">>}, <<"stop">>}],
    Output = capture(fun() ->
        erlagent_agent:run(<<"hi">>,
                           #{chat_fun => scripted(Script),
                             trace => true,
                             trace_color => true})
    end),
    ?assert(binary:match(Output, <<27>>) =/= nomatch),
    %% Plain text is still readable alongside the escapes (the colour
    %% tag and the content are wrapped separately).
    ?assert(binary:match(Output, <<"[final]">>) =/= nomatch),
    ?assert(binary:match(Output, <<"colored">>) =/= nomatch).

%%%===================================================================
%%% Stats: per-round token/second reporting.
%%%===================================================================

%% Pure: stats_map/2 derives tok/s from elapsed microseconds + usage.
stats_map_with_usage() ->
    Stats = erlagent_agent:stats_map(2_000_000,
        #{<<"completion_tokens">> => 100, <<"prompt_tokens">> => 50}),
    ?assertEqual(#{elapsed_ms => 2000,
                   prompt_tokens => 50,
                   completion_tokens => 100,
                   tok_per_sec => 50.0}, Stats).

%% Server omitted usage -> only elapsed_ms is reported.
stats_map_without_usage() ->
    ?assertEqual(#{elapsed_ms => 1500},
                 erlagent_agent:stats_map(1_500_123, undefined)).

%% ElapsedUs = 0 => tok_per_sec omitted (no division by zero). With
%% microsecond-rate precision, any non-zero elapsed yields a figure.
stats_map_zero_elapsed_no_division() ->
    Stats = erlagent_agent:stats_map(0,
        #{<<"completion_tokens">> => 5, <<"prompt_tokens">> => 1}),
    ?assertEqual(0, maps:get(elapsed_ms, Stats)),
    ?assertEqual(undefined, maps:get(tok_per_sec, Stats)).

%% A chat_fun that returns usage makes the loop emit {stats, _} after the
%% round, carrying the echoed token counts and a real tok_per_sec.
stats_event_emitted() ->
    Script = [{ok, #{<<"role">> => <<"assistant">>, <<"content">> => <<"hi">>},
               <<"stop">>,
               #{<<"prompt_tokens">> => 10, <<"completion_tokens">> => 20}}],
    put(events, []),
    {ok, _} = erlagent_agent:run(<<"x">>,
        #{chat_fun => scripted(Script),
          trace => fun(E) -> put(events, [E | get(events)]) end}),
    Events = lists:reverse(get(events)),
    StatsEvents = [S || {stats, _, S} <- Events],
    ?assertMatch([_], StatsEvents),
    [Stats] = StatsEvents,
    ?assertEqual(20, maps:get(completion_tokens, Stats)),
    ?assertEqual(10, maps:get(prompt_tokens, Stats)),
    %% tok_per_sec is a real, non-negative number (timing varies).
    ?assert(is_number(maps:get(tok_per_sec, Stats))),
    ?assert(maps:get(tok_per_sec, Stats) >= 0).

%%%===================================================================
%%% Helpers
%%%===================================================================

%% Returns a scripted chat function that yields the next response each call.
scripted(Responses) ->
    Holder = spawn(fun() -> holder(Responses) end),
    fun(_Messages, _Tools, _Opts) ->
        Holder ! {next, self()},
        receive {resp, R} -> R end
    end.

holder([R | Rest]) ->
    receive
        {next, From} -> From ! {resp, normalize(R)}, holder(Rest)
    after 5000 -> ok
    end;
holder([]) ->
    receive
        {next, From} -> From ! {resp, {error, script_exhausted}}, holder([])
    after 5000 -> ok
    end.

%% Accept both the old 3-tuple shape (-> undefined usage) and the new
%% 4-tuple shape, so existing scripts stay valid while new ones can carry
%% token counts for stats testing.
normalize({ok, Msg, Finish}) -> {ok, Msg, Finish, undefined};
normalize(Other) -> Other.

assistant_with_tool_calls(Calls) ->
    ToolCalls = [#{<<"id">> => Id,
                   <<"type">> => <<"function">>,
                   <<"function">> => #{<<"name">> => Name,
                                       <<"arguments">> => Args}}
                 || {Id, Name, Args} <- Calls],
    #{<<"role">> => <<"assistant">>,
      <<"content">> => null,
      <<"tool_calls">> => ToolCalls}.

result_for(Expr) ->
    #{<<"result">> := R} = erlagent_tool_calculator:execute(#{<<"expression">> => Expr}),
    R.

%% Run `Fun' with the test process's group leader swapped for a collecting
%% process, returning everything written via io:format as a single binary.
%% Used to assert on the `trace => true' built-in printer's real output.
capture(Fun) ->
    OldGL = group_leader(),
    Collector = spawn(fun() -> collector([]) end),
    true = group_leader(Collector, self()),
    _ = Fun(),
    true = group_leader(OldGL, self()),
    Collector ! {stop, self()},
    receive
        {collected, Chunks} -> iolist_to_binary(Chunks)
    after 5000 ->
            <<>>
    end.

collector(Acc) ->
    receive
        {io_request, From, ReplyAs, Req} ->
            From ! {io_reply, ReplyAs, ok},
            collector([extract_chars(Req) | Acc]);
        {stop, From} ->
            From ! {collected, lists:reverse(Acc)}
    after 5000 ->
            exit(collector_timeout)
    end.

extract_chars({put_chars, _Enc, Mod, Fun, Args}) ->
    apply(Mod, Fun, Args);
extract_chars({put_chars, _Enc, Chars}) -> Chars;
extract_chars({put_chars, Chars}) -> Chars;
extract_chars(_Other) -> <<>>.
