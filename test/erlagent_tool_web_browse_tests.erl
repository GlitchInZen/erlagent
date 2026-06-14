%%%-------------------------------------------------------------------
%% @doc Tests for {@link erlagent_tool_web_browse}.
%%
%% Spins up a throwaway loopback HTTP server (raw gen_tcp, no real network)
%% that routes by path to serve HTML / JSON / text / error responses, then
%% asserts the tool normalises each content type, truncates long text,
%% decodes entities, strips tags, and applies the SSRF guard. The loopback
%% host is private, so `web_browse_allow_private' is enabled in setup (which
%% also exercises the toggle).
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tool_web_browse_tests).

-include_lib("eunit/include/eunit.hrl").

-define(PORT, 18303).
-define(TABLE, web_browse_test).

all_test_() ->
    {setup,
     fun setup/0,
     fun teardown/1,
     [fun html_extracts_text/0,
      fun json_returns_data/0,
      fun text_passthrough/0,
      fun truncation_flag/0,
      fun json_decoded_even_with_extra_ct_params/0,
      fun html_falls_through_to_text_on_garbage/0,
      fun http_error_status/0,
      fun private_host_blocked_by_default/0,
      fun post_sends_body_and_content_type/0,
      fun empty_or_missing_url_errors/0,
      fun schema_is_function_tool/0]}.

%%%===================================================================
%%% Tests
%%%===================================================================

html_extracts_text() ->
    Result = browse(<<"/html">>),
    ?assertEqual(200, maps:get(<<"status">>, Result)),
    ?assertEqual(<<"html">>, maps:get(<<"format">>, Result)),
    ?assertEqual(<<"Test Page">>, maps:get(<<"title">>, Result)),
    Text = maps:get(<<"text">>, Result),
    %% Title/head/script/style text must be gone from the body text.
    ?assertEqual(nomatch, binary:match(Text, <<"ignored head meta">>)),
    ?assertEqual(nomatch, binary:match(Text, <<"alert">>)),
    ?assertEqual(nomatch, binary:match(Text, <<"color:">>)),
    %% Tags stripped, entities decoded, whitespace collapsed.
    ?assertEqual(nomatch, binary:match(Text, <<"<">>)),
    ?assertEqual(nomatch, binary:match(Text, <<"&amp;">>)),
    ?assertEqual(nomatch, binary:match(Text, <<"  ">>)),
    ?assertNotEqual(nomatch, binary:match(Text, <<"Tom & Jerry's">>)),
    ?assertNotEqual(nomatch, binary:match(Text, <<"café"/utf8>>)),
    ?assertEqual(false, maps:get(<<"truncated">>, Result)).

json_returns_data() ->
    Result = browse(<<"/json">>),
    ?assertEqual(<<"json">>, maps:get(<<"format">>, Result)),
    ?assertEqual(#{<<"ok">> => true, <<"count">> => 3},
                 maps:get(<<"data">>, Result)),
    ?assertEqual(false, maps:get(<<"truncated">>, Result)).

text_passthrough() ->
    Result = browse(<<"/text">>),
    ?assertEqual(<<"text">>, maps:get(<<"format">>, Result)),
    ?assertEqual(<<"just plain text\nline two">>,
                 maps:get(<<"text">>, Result)),
    ?assertEqual(false, maps:get(<<"truncated">>, Result)).

truncation_flag() ->
    %% Shrink the cap for this case so we don't need a giant body.
    application:set_env(erlagent, web_browse_max_chars, 8),
    try
        Result = browse(<<"/long">>),
        ?assertEqual(true, maps:get(<<"truncated">>, Result)),
        %% Capped to 8 graphemes + 1 ellipsis grapheme.
        ?assertEqual(9, string:length(maps:get(<<"text">>, Result))),
        %% The ellipsis is the final grapheme.
        Text = maps:get(<<"text">>, Result),
        ?assertEqual(<<"…"/utf8>>,
                     string:slice(Text, string:length(Text) - 1, 1))
    after
        application:unset_env(erlagent, web_browse_max_chars)
    end.

json_decoded_even_with_extra_ct_params() ->
    Result = browse(<<"/json-params">>),
    ?assertEqual(<<"json">>, maps:get(<<"format">>, Result)),
    ?assertEqual(#{<<"ok">> => true},
                 maps:get(<<"data">>, Result)).

%% A JSON content type but a non-JSON body should not crash: it falls
%% through to the text format with the raw body capped.
html_falls_through_to_text_on_garbage() ->
    Result = browse(<<"/badjson">>),
    ?assertEqual(<<"text">>, maps:get(<<"format">>, Result)),
    ?assertEqual(<<"{not really json">>,
                 maps:get(<<"text">>, Result)).

http_error_status() ->
    Result = browse(<<"/status">>),
    ?assertMatch(#{<<"error">> := _}, Result),
    ?assertEqual(404, maps:get(<<"status">>, Result)).

private_host_blocked_by_default() ->
    %% With the toggle off (the safe default), loopback is rejected before
    %% any request is issued — independent of the running server.
    application:set_env(erlagent, web_browse_allow_private, false),
    try
        Result = erlagent_tool_web_browse:execute(
                   #{<<"url">> => base(<<"/html">>)}),
        ?assertMatch(#{<<"error">> := _}, Result),
        %% The host is in the message so the model can self-correct.
        Err = maps:get(<<"error">>, Result),
        ?assertNotEqual(nomatch, binary:match(Err, <<"host">>))
    after
        %% Restore the setup default so later cases can reach the server.
        application:set_env(erlagent, web_browse_allow_private, true)
    end.

post_sends_body_and_content_type() ->
    Result = erlagent_tool_web_browse:execute(
               #{<<"url">> => base(<<"/echo">>),
                 <<"method">> => <<"POST">>,
                 <<"headers">> => #{<<"Content-Type">> => <<"application/json">>,
                                    <<"X-Test">> => <<"yes">>},
                 <<"body">> => <<"{\"hello\":1}">>}),
    ?assertEqual(200, maps:get(<<"status">>, Result)),
    %% The echo server captured what it received.
    [{request, Method}] = ets:lookup(?TABLE, request),
    [{body, Body}] = ets:lookup(?TABLE, body),
    [{headers, Hdrs}] = ets:lookup(?TABLE, headers),
    ?assertEqual(<<"POST">>, Method),
    ?assertEqual(<<"{\"hello\":1}">>, Body),
    ?assertEqual(true, is_binary_match(Hdrs, <<"content-type: application/json">>)),
    ?assertEqual(true, is_binary_match(Hdrs, <<"x-test: yes">>)),
    ?assertEqual(true, is_binary_match(Hdrs, <<"user-agent: erlagent/0.1">>)).

empty_or_missing_url_errors() ->
    ?assertMatch(#{<<"error">> := _},
                 erlagent_tool_web_browse:execute(#{<<"url">> => <<>>})),
    ?assertMatch(#{<<"error">> := _},
                 erlagent_tool_web_browse:execute(#{})).

schema_is_function_tool() ->
    S = erlagent_tool:schema(erlagent_tool_web_browse),
    ?assertEqual(<<"function">>, maps:get(<<"type">>, S)),
    Inner = maps:get(<<"function">>, S),
    ?assertEqual(<<"web_browse">>, maps:get(<<"name">>, Inner)),
    Params = maps:get(<<"parameters">>, Inner),
    ?assertEqual([<<"url">>], maps:get(<<"required">>, Params)),
    Props = maps:get(<<"properties">>, Params),
    ?assertNotEqual(undefined, maps:get(<<"method">>, Props, undefined)),
    ?assertNotEqual(undefined, maps:get(<<"headers">>, Props, undefined)),
    ?assertNotEqual(undefined, maps:get(<<"body">>, Props, undefined)).

%%%===================================================================
%%% Helpers
%%%===================================================================

browse(Path) ->
    erlagent_tool_web_browse:execute(#{<<"url">> => base(Path)}).

base(Path) ->
    Base = base_url(),
    <<Base/binary, Path/binary>>.

is_binary_match(Haystack, Needle) ->
    binary:match(string:lowercase(Haystack), string:lowercase(Needle)) =/= nomatch.

%%%===================================================================
%%% Loopback HTTP server (raw gen_tcp), routing by path
%%%===================================================================

setup() ->
    ets:new(?TABLE, [named_table, public, set]),
    {ok, Pid} = start_server(),
    %% The server is on 127.0.0.1, a private host; enable the toggle so the
    %% tool can reach it (and to exercise that path).
    application:set_env(erlagent, web_browse_allow_private, true),
    Pid.

teardown(Pid) ->
    application:unset_env(erlagent, web_browse_allow_private),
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
    {ReqLine, Headers, Body} = split_request(Req),
    case parse_path(ReqLine) of
        {<<"POST">>, <<"/echo">>} ->
            %% Capture what the POST carried, for the assertions.
            ets:insert(?TABLE, [{request, <<"POST">>}, {body, Body},
                                {headers, iolist_to_binary(Headers)}]),
            respond(Sock, 200, "application/json", <<"{\"ok\":true}">>);
        {_Method, Path} ->
            respond(Sock, status_for(Path), content_type_for(Path), body_for(Path))
    end,
    gen_tcp:close(Sock).

%% Split a raw request into request line, header block (one binary) and body.
split_request(Req) ->
    [Head, Body] = case binary:split(Req, <<"\r\n\r\n">>) of
                       [H, B] -> [H, B];
                       [H] -> [H, <<>>]
                   end,
    [ReqLine | HeaderLines] = binary:split(Head, <<"\r\n">>, [global]),
    {ReqLine, HeaderLines, Body}.

%% "{METHOD} {PATH} HTTP/1.1" -> {Method, Path}.
parse_request_line(ReqLine) ->
    case binary:split(ReqLine, <<" ">>, [global]) of
        [Method, Path, _Ver] ->
            %% Strip any query string from the path.
            {Path1, _Qs} = case binary:split(Path, <<"?">>) of
                               [P, Q] -> {P, Q};
                               [P] -> {P, <<>>}
                           end,
            {Method, Path1};
        _ ->
            {<<"GET">>, <<"/">>}
    end.

parse_path(ReqLine) ->
    {Method, Path} = parse_request_line(ReqLine),
    {string:uppercase(Method), Path}.

status_for(<<"/status">>) -> 404;
status_for(_Path) -> 200.

content_type_for(<<"/html">>)         -> "text/html; charset=utf-8";
content_type_for(<<"/json">>)         -> "application/json";
content_type_for(<<"/json-params">>)  -> "application/json; charset=utf-8";
content_type_for(<<"/badjson">>)      -> "application/json";
content_type_for(<<"/long">>)         -> "text/html";
content_type_for(_Path)               -> "text/plain".

body_for(<<"/html">>) ->
    <<"<!DOCTYPE html><html><head>"
      "<title>Test Page</title>"
      "<meta name=\"x\" content=\"ignored head meta\">"
      "<style>body { color: red; }</style>"
      "<script>alert('boom');</script>"
      "</head><body><h1>Tom &amp; Jerry&#39;s caf&#233;</h1>"
      "<p>One   two\tthree</p>"
      "<!-- a comment here --></body></html>">>;
body_for(<<"/json">>) ->
    json:encode(#{<<"ok">> => true, <<"count">> => 3});
body_for(<<"/json-params">>) ->
    json:encode(#{<<"ok">> => true});
body_for(<<"/badjson">>) ->
    <<"{not really json">>;
body_for(<<"/text">>) ->
    <<"just plain text\nline two">>;
body_for(<<"/long">>) ->
    Inner = iolist_to_binary(lists:duplicate(40, <<"word ">>)),
    <<"<html><head><title>big</title></head><body>", Inner/binary, "</body></html>">>;
body_for(_Path) ->
    <<"default">>.

respond(Sock, Status, ContentType, BodyBin) ->
    Body = iolist_to_binary(BodyBin),
    Reason = case Status of 200 -> "OK"; 404 -> "Not Found"; _ -> "OK" end,
    Len = integer_to_binary(byte_size(Body)),
    Reply = [<<"HTTP/1.1 ">>, integer_to_binary(Status), <<" ">>, Reason,
             <<"\r\nContent-Type: ">>, ContentType,
             <<"\r\nContent-Length: ">>, Len, <<"\r\n\r\n">>, Body],
    gen_tcp:send(Sock, Reply).

stop_server(Pid) ->
    exit(Pid, shutdown),
    ok.
