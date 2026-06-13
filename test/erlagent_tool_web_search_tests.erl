%%%-------------------------------------------------------------------
%% @doc Tests for {@link erlagent_tool_web_search}.
%%
%% Spins up a throwaway loopback HTTP server that mimics a SearxNG
%% `/search?format=json' response (no real network), then asserts the tool
%% parses results into the documented shape, truncates long snippets, sends
%% `format=json', and rejects a bad/missing query.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tool_web_search_tests).

-include_lib("eunit/include/eunit.hrl").

-define(PORT, 18302).
-define(TABLE, searx_test).

all_test_() ->
    {setup,
     fun setup/0,
     fun teardown/1,
     [fun search_returns_shaped_results/0,
      fun search_sends_json_format/0,
      fun schema_is_function_tool/0,
      fun empty_query_errors/0]}.

%%%===================================================================
%%% Test
%%%===================================================================

search_returns_shaped_results() ->
    Result = erlagent_tool_web_search:execute(#{<<"query">> => <<"erlang">>}),
    ?assertEqual(<<"erlang">>, maps:get(<<"query">>, Result)),
    ?assertEqual(2, maps:get(<<"count">>, Result)),
    [R1, R2] = maps:get(<<"results">>, Result),
    ?assertEqual(<<"Erlang">>, maps:get(<<"title">>, R1)),
    ?assertEqual(<<"https://erlang.org">>, maps:get(<<"url">>, R1)),
    ?assertEqual(<<"Erlang is a programming language.">>,
                 maps:get(<<"snippet">>, R1)),
    %% Truncation: the canned long snippet is 400 chars; capped to 300 + 1
    %% ellipsis grapheme.
    Snip2 = maps:get(<<"snippet">>, R2),
    ?assertEqual(301, string:length(Snip2)),
    ?assertEqual(true, is_binary_suffix(Snip2, <<"…"/utf8>>)).

search_sends_json_format() ->
    _ = erlagent_tool_web_search:execute(#{<<"query">> => <<"erlang otp">>}),
    [{request, Line}] = ets:lookup(?TABLE, request),
    ?assert(binary:match(Line, <<"/search?">>) =/= nomatch),
    ?assert(binary:match(Line, <<"format=json">>) =/= nomatch),
    %% The query value is present in some percent-encoded form.
    ?assert(binary:match(Line, <<"q=">>) =/= nomatch).

schema_is_function_tool() ->
    S = erlagent_tool:schema(erlagent_tool_web_search),
    ?assertEqual(<<"function">>, maps:get(<<"type">>, S)),
    Inner = maps:get(<<"function">>, S),
    ?assertEqual(<<"web_search">>, maps:get(<<"name">>, Inner)),
    Params = maps:get(<<"parameters">>, Inner),
    ?assertEqual([<<"query">>], maps:get(<<"required">>, Params)).

empty_query_errors() ->
    ?assertMatch(#{<<"error">> := _},
                 erlagent_tool_web_search:execute(#{<<"query">> => <<>>})),
    ?assertMatch(#{<<"error">> := _},
                 erlagent_tool_web_search:execute(#{})).

%%%===================================================================
%% Loopback HTTP server (raw gen_tcp)
%%%===================================================================

setup() ->
    ets:new(?TABLE, [named_table, public, set]),
    {ok, Pid} = start_server(),
    application:set_env(erlagent, searx_base_url, base_url()),
    Pid.

teardown(Pid) ->
    application:unset_env(erlagent, searx_base_url),
    stop_server(Pid),
    ets:delete(?TABLE),
    ok.

base_url() ->
    iolist_to_binary(io_lib:format("http://127.0.0.1:~b", [?PORT])).

start_server() ->
    {ok, LSock} = gen_tcp:listen(?PORT, [binary, {packet, raw},
                                         {active, false}, {reuseaddr, true}]),
    {ok, spawn(fun() -> accept(LSock) end)}.

accept(LSock) ->
    case gen_tcp:accept(LSock, 1000) of
        {ok, Sock} ->
            spawn(fun() -> handle(Sock) end),
            accept(LSock);
        {error, timeout} ->
            accept(LSock);
        {error, closed} ->
            ok
    end.

handle(Sock) ->
    {ok, Req} = gen_tcp:recv(Sock, 0),
    %% Capture the request line for the format=json assertion.
    FirstLine = hd(binary:split(Req, <<"\r\n">>)),
    ets:insert(?TABLE, {request, FirstLine}),
    Body = iolist_to_binary(searx_response()),
    Len = integer_to_binary(byte_size(Body)),
    Reply = [<<"HTTP/1.1 200 OK\r\n"
               "Content-Type: application/json\r\nContent-Length: ">>,
             Len, <<"\r\n\r\n">>, Body],
    gen_tcp:send(Sock, Reply),
    gen_tcp:close(Sock).

%% Canned SearxNG JSON: two results, the second with a 400-char snippet.
searx_response() ->
    json:encode(#{
        <<"query">> => <<"erlang">>,
        <<"number_of_results">> => 2,
        <<"results">> => [
            #{<<"url">> => <<"https://erlang.org">>,
              <<"title">> => <<"Erlang">>,
              <<"content">> => <<"Erlang is a programming language.">>,
              <<"engine">> => <<"duckduckgo">>},
            #{<<"url">> => <<"https://example.com/long">>,
              <<"title">> => <<"Long snippet">>,
              <<"content">> => long_binary(400)}
        ]
    }).

long_binary(N) ->
    iolist_to_binary(lists:duplicate(N, $x)).

stop_server(Pid) ->
    exit(Pid, shutdown),
    ok.

%% True if Binary ends with Suffix.
is_binary_suffix(Binary, Suffix) ->
    SufLen = byte_size(Suffix),
    byte_size(Binary) >= SufLen andalso
        binary:part(Binary, byte_size(Binary) - SufLen, SufLen) =:= Suffix.
