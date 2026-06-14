%%%-------------------------------------------------------------------
%% @doc Regression test for {@link erlagent_openai} against a live HTTP
%% server.
%%
%% httpc rejects non-string header names/values and a non-string
%% content-type field in the request tuple
%% (`{error, invalid_request}` / `{error, {headers_error, invalid_field}}`).
%% This spins up a throwaway loopback HTTP server and asserts that a normal
%% `chat/3' call returns a decoded assistant message — i.e. that the client
%% keeps headers and content-type as strings.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_openai_tests).

-include_lib("eunit/include/eunit.hrl").

-define(PORT, 18301).

all_test_() ->
    {setup,
     fun() -> {ok, Port} = start_server(), Port end,
     fun stop_server/1,
     [fun chat_round_trip/0]}.

%%%===================================================================
%%% Test
%%%===================================================================

%% A full chat() over a real (loopback) HTTP server must decode an
%% assistant message. This fails fast (invalid_request / headers_error)
%% if headers or the content-type are ever passed as binaries again.
chat_round_trip() ->
    %% Point the client at the loopback server via Opts (no api_key ->
    %% no Authorization header, exercising the no-auth path).
    Opts = #{base_url => base_url(),
             model => <<"test-model">>},
    Messages = [#{<<"role">> => <<"user">>, <<"content">> => <<"ping">>}],
    {ok, Message, FinishReason, Usage} = erlagent_openai:chat(Messages, undefined, Opts),
    ?assertEqual(<<"assistant">>, maps:get(<<"role">>, Message)),
    ?assertEqual(<<"pong">>, maps:get(<<"content">>, Message)),
    ?assertEqual(<<"stop">>, FinishReason),
    %% The server-echoed usage object is now surfaced (was discarded before).
    ?assertEqual(#{<<"prompt_tokens">> => 4, <<"completion_tokens">> => 1,
                   <<"total_tokens">> => 5}, Usage).

%%%===================================================================
%% Loopback HTTP server (raw gen_tcp)
%%%===================================================================

base_url() ->
    iolist_to_binary(io_lib:format("http://127.0.0.1:~b", [?PORT])).

start_server() ->
    {ok, LSock} = gen_tcp:listen(?PORT, [binary, {packet, raw},
                                         {active, false}, {reuseaddr, true}]),
    Pid = spawn(fun() -> accept(LSock) end),
    {ok, Pid}.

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
    %% Read the request (best-effort: one recv).
    {ok, _Req} = gen_tcp:recv(Sock, 0),
    RespBody = <<"{\"choices\":[{\"index\":0,"
                 "\"message\":{\"role\":\"assistant\",\"content\":\"pong\"},"
                 "\"finish_reason\":\"stop\"}],"
                 "\"usage\":{\"prompt_tokens\":4,\"completion_tokens\":1,\"total_tokens\":5}}">>,
    Len = integer_to_binary(byte_size(RespBody)),
    Reply = [<<"HTTP/1.1 200 OK\r\n"
               "Content-Type: application/json\r\nContent-Length: ">>,
             Len, <<"\r\n\r\n">>, RespBody],
    gen_tcp:send(Sock, Reply),
    gen_tcp:close(Sock).

stop_server(Pid) ->
    exit(Pid, shutdown),
    ok.
