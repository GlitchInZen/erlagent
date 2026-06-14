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
%% Trace forwarding + amber palette
%%%===================================================================

maybe_trace_test_() ->
    [{"palette is amber 256-color codes",
      fun palette_is_amber_256_color_test/0},
     {"amber shades render as 256-color escapes when forced",
      fun amber_forced_emits_256color_test/0},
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
              erlagent_tui:maybe_trace({final, <<"done">>}) end))}].

%%%===================================================================
%% Palette assertions
%%%===================================================================

%% The palette is the canonical amber-phosphor 256-color codes. #ffaf00
%% (code 214) is within one bit of the canonical CRT amber #FFB000.
palette_is_amber_256_color_test() ->
    P = erlagent_tui:palette(),
    ?assertEqual("38;5;214", maps:get(prompt, P)),  %% amber  #ffaf00
    ?assertEqual("38;5;220", maps:get(reply, P)),   %% gold   #ffd700
    ?assertEqual("38;5;178", maps:get(call, P)),    %% dim    #d7af00
    ?assertEqual("38;5;136", maps:get(result, P)).  %% deep   #af8700

%% With colour forced on, a reply wraps in the gold amber shade. This
%% would catch a regression to the old bug where SGR sequences lacked
%% their `m' terminator (the code string is passed straight to wrap/3).
amber_forced_emits_256color_test() ->
    Out = iolist_to_binary(
        erlagent_trace:wrap(maps:get(reply, erlagent_tui:palette()),
                             <<"hello">>, true)),
    ?assertEqual(<<27, "[38;5;220m", "hello", 27, "[0m">>, Out).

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
