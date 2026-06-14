%%%-------------------------------------------------------------------
%% @doc Tests for the minimal chat REPL ({@link erlagent_tui}).
%%
%% The only non-trivial logic is {@link erlagent_tui:maybe_trace/1}, the
%% event filter that forwards tool calls/results to {@link erlagent_trace}
%% and skips everything else. It is exercised via group-leader capture
%% (the same pattern used by {@link erlagent_agent_tests}); no real
%% terminal or network is involved.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tui_tests).

-include_lib("eunit/include/eunit.hrl").

%%%===================================================================
%% Trace forwarding + Nord palette
%%%===================================================================

maybe_trace_test_() ->
    [{"palette mirrors pi's dark-nord theme",
      fun palette_is_nord_truecolor_test/0},
     {"Nord shades render as truecolor escapes when forced",
      fun nord_forced_emits_truecolor_test/0},
     {"tool_call is forwarded",
      ?_assert(capture(fun() ->
              erlagent_tui:maybe_trace({tool_call, <<"calc">>, #{}})
          end) =/= <<>>)},
     {"tool_call text is rendered by erlagent_trace",
      fun() ->
          Out = capture(fun() ->
              erlagent_tui:maybe_trace({tool_call, <<"calc">>, #{<<"x">> => 1}})
          end),
          ?assert(binary:match(Out, <<"[tool]">>) =/= nomatch),
          ?assert(binary:match(Out, <<"calc">>) =/= nomatch)
      end},
     {"tool_result is forwarded",
      fun() ->
          Out = capture(fun() ->
              erlagent_tui:maybe_trace({tool_result, <<"calc">>, 4140})
          end),
          ?assert(binary:match(Out, <<"4140">>) =/= nomatch)
      end},
     {"read_skill calls are tagged [skill]",
      fun() ->
          Out = capture(fun() ->
              erlagent_tui:maybe_trace({tool_call, <<"read_skill">>,
                                        #{<<"skill">> => <<"x">>}})
          end),
          ?assert(binary:match(Out, <<"[skill]">>) =/= nomatch)
      end},
     {"chatty events are skipped",
      fun() ->
          ?assertEqual(<<>>, capture(fun() ->
              erlagent_tui:maybe_trace({request, 0}) end)),
          ?assertEqual(<<>>, capture(fun() ->
              erlagent_tui:maybe_trace({to_llm, 0, []}) end)),
          ?assertEqual(<<>>, capture(fun() ->
              erlagent_tui:maybe_trace({from_llm, 0, #{}}) end))
      end},
     {"final is skipped (reply prints from the return value)",
      ?_assertEqual(<<>>, capture(fun() ->
              erlagent_tui:maybe_trace({final, <<"done">>}) end))},
     {"stats is forwarded and rendered",
      fun() ->
          Out = capture(fun() ->
              erlagent_tui:maybe_trace(
                  {stats, 0, #{elapsed_ms => 1234, completion_tokens => 87,
                               prompt_tokens => 120, tok_per_sec => 70.5}})
          end),
          ?assert(binary:match(Out, <<"[stats]">>) =/= nomatch),
          ?assert(binary:match(Out, <<"87 tok">>) =/= nomatch),
          ?assert(binary:match(Out, <<"70.5 tok/s">>) =/= nomatch)
      end}].

%%%===================================================================
%% Palette assertions
%%%===================================================================

%% The palette mirrors pi's dark-nord theme: each role uses the Nord
%% colour the theme assigns to the same concept (accent / list-bullet /
%% code / toolOutput). 24-bit truecolor so the hex values are exact.
palette_is_nord_truecolor_test() ->
    P = erlagent_tui:palette(),
    ?assertEqual("38;2;129;161;193", maps:get(prompt, P)),  %% nord9 #81a1c1
    ?assertEqual("38;2;136;192;208", maps:get(reply, P)),   %% nord8 #88c0d0
    ?assertEqual("38;2;143;188;187", maps:get(call, P)),    %% nord7 #8fbcbb
    ?assertEqual("38;2;76;86;106", maps:get(result, P)),    %% nord3 #4c566a
    ?assertEqual("38;2;76;86;106", maps:get(stats, P)).     %% nord3 #4c566a

%% With colour forced on, a reply wraps in the frost accent shade. This
%% would catch a regression to the old bug where SGR sequences lacked
%% their `m' terminator (the code string is passed straight to wrap/3).
nord_forced_emits_truecolor_test() ->
    Out = iolist_to_binary(
        erlagent_trace:wrap(maps:get(reply, erlagent_tui:palette()),
                             <<"hello">>, true)),
    ?assertEqual(<<27, "[38;2;136;192;208m", "hello", 27, "[0m">>, Out).

%%%===================================================================
%% Group-leader capture (same pattern as erlagent_agent_tests)
%%%===================================================================

%% Run `Fun' with a collecting process as group leader, returning every
%% chunk written via io:format/io:put_chars as a single binary.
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

extract_chars({put_chars, _Enc, Mod, Fun, Args}) -> apply(Mod, Fun, Args);
extract_chars({put_chars, _Enc, Chars}) -> Chars;
extract_chars({put_chars, Chars}) -> Chars;
extract_chars(_Other) -> <<>>.
