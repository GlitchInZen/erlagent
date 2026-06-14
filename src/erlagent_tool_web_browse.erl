%%%-------------------------------------------------------------------
%% @doc Built-in tool: fetch & scrape a URL (`web_browse`).
%%
%% Connects to an HTTP(S) URL and returns its content, normalised by
%% content type:
%% <ul>
%%   <li><b>HTML</b> → `format = <<"html">>', with the `<title>' plus
%%       tag-stripped, entity-decoded, whitespace-collapsed readable
%%       <b>text</b>.</li>
%%   <li><b>JSON</b> → `format = <<"json">', with the decoded payload in
%%       <b>data</b>.</li>
%%   <li>anything else → `format = <<"text">', raw (capped) body in
%%       <b>text</b>.</li>
%% </ul>
%%
%% Only `url' is required. Optional `method' (`GET' / `POST'), `headers'
%% and `body' cover HTTP/JSON-API use.
%%
%% Safety: because the model picks the URL, loopback / private / link-local
%% hosts are blocked unless `{web_browse_allow_private, true}' is set. This
%% is a host-string guard, not DNS-rebinding hardened.
%%
%% HTML extraction is regex tag-stripping — not a real browser (no JS, no
%% DOM). It is dependency-free, like the rest of erlagent: only
%% {@link //inets/httpc}, TLS, {@link re} and the {@link json} module.
%%
%% Configuration (`erlagent' app env): `web_browse_timeout' (default 15000),
%% `web_browse_max_chars' (default 32000), `web_browse_user_agent' (default
%% `<<"erlagent/0.1">>'), `web_browse_allow_private' (default `false').
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tool_web_browse).
-behaviour(erlagent_tool).

-export([name/0, description/0, parameters/0, execute/1]).

-define(DEFAULT_TIMEOUT, 15_000).
-define(DEFAULT_MAX_CHARS, 32_000).
-define(DEFAULT_USER_AGENT, <<"erlagent/0.1">>).

name() -> <<"web_browse">>.

description() ->
    <<"Fetch a URL and return its content: readable text for HTML pages, "
      "decoded JSON for APIs, or raw text otherwise. Use this to read a "
      "web page or call an HTTP/JSON API given its absolute URL.">>.

parameters() ->
    #{<<"type">> => <<"object">>,
      <<"properties">> =>
          #{<<"url">> =>
                #{<<"type">> => <<"string">>,
                  <<"description">> => <<"Absolute http(s) URL to fetch.">>},
            <<"method">> =>
                #{<<"type">> => <<"string">>,
                  <<"enum">> => [<<"GET">>, <<"POST">>],
                  <<"description">> =>
                      <<"HTTP method (default GET). POST sends 'body'.">>},
            <<"headers">> =>
                #{<<"type">> => <<"object">>,
                  <<"description">> =>
                      <<"Extra request headers (e.g. Authorization, "
                        "Content-Type, Accept).">>},
            <<"body">> =>
                #{<<"type">> => <<"string">>,
                  <<"description">> =>
                      <<"Request body for POST (sent as-is).">>}},
      <<"required">> => [<<"url">>]}.

%%--------------------------------------------------------------------
%% Behaviour: execute
%%--------------------------------------------------------------------

execute(#{<<"url">> := Url} = Args) when is_binary(Url), Url =/= <<>> ->
    ok = ensure_inets(),
    Method = method(Args),
    Headers = maps:get(<<"headers">>, Args, #{}),
    Body = maps:get(<<"body">>, Args, undefined),
    case validate_host(Url) of
        ok ->
            do_fetch(Url, Method, Headers, Body);
        {blocked, Why} ->
            #{<<"error">> => Why}
    end;
execute(#{<<"url">> := _}) ->
    #{<<"error">> => <<"'url' must be a non-empty string">>};
execute(_) ->
    #{<<"error">> => <<"missing 'url' argument">>}.

%%%===================================================================
%%% Internal — HTTP fetch
%%%===================================================================

do_fetch(Url, Method, HeadersMap, Body) ->
    Headers = to_headers(HeadersMap),
    HttpOpts = http_options(Url) ++ [{autoredirect, true}],
    Options = [{body_format, binary}],
    Request = request_tuple(Method, Url, Headers, Body),
    case httpc:request(Method, Request, HttpOpts, Options) of
        {ok, {{_, Status, _}, RespHeaders, RespBody}}
            when Status >= 200, Status < 300 ->
            normalise(Url, Status, RespHeaders, RespBody);
        {ok, {{_, Status, _}, _RespHeaders, _RespBody}} ->
            #{<<"error">> =>
                  <<"request failed (HTTP ",
                    (integer_to_binary(Status))/binary, ")">>,
              <<"status">> => Status};
        {error, Reason} ->
            #{<<"error">> => reason_to_binary(Reason)}
    end.

%% GET takes the 2-tuple form; POST the 4-tuple form (with content type).
%% httpc wants header names/values as strings, and a string content type in
%% the POST tuple — both handled by to_headers / content_type_for_post.
request_tuple(get, Url, Headers, _Body) ->
    {Url, Headers};
request_tuple(post, Url, Headers, Body) ->
    CT = content_type_for_post(Headers),
    BodyBin = case Body of
                  undefined -> <<>>;
                  B -> to_bin(B)
              end,
    {Url, remove_header("content-type", Headers), CT, BodyBin}.

%% Normalise the response body by content type. JSON is only decoded when
%% the body fits under the cap; otherwise it falls through to capped text so
%% we never hand the model half a structure.
normalise(Url, Status, RespHeaders, Body) ->
    CT = content_type(RespHeaders),
    Bytes = byte_size(Body),
    WithinCap = Bytes =< max_chars(),
    case {classify(CT), WithinCap} of
        {html, _} ->
            {Title, Text0} = html_to_text(Body),
            {Text, Trunc} = cap(Text0),
            #{<<"url">> => Url, <<"status">> => Status,
              <<"content_type">> => CT, <<"format">> => <<"html">>,
              <<"title">> => Title, <<"text">> => Text,
              <<"truncated">> => Trunc, <<"bytes">> => Bytes};
        {json, true} ->
            case decode_json(Body) of
                {ok, Data} ->
                    #{<<"url">> => Url, <<"status">> => Status,
                      <<"content_type">> => CT, <<"format">> => <<"json">>,
                      <<"data">> => Data, <<"truncated">> => false,
                      <<"bytes">> => Bytes};
                {error, _} ->
                    {Text, Trunc} = cap(Body),
                    text_result(Url, Status, CT, Text, Trunc, Bytes)
            end;
        {Kind, _} when Kind =:= text orelse Kind =:= json ->
            {Text, Trunc} = cap(Body),
            text_result(Url, Status, CT, Text, Trunc, Bytes)
    end.

text_result(Url, Status, CT, Text, Trunc, Bytes) ->
    #{<<"url">> => Url, <<"status">> => Status,
      <<"content_type">> => CT, <<"format">> => <<"text">>,
      <<"text">> => Text, <<"truncated">> => Trunc, <<"bytes">> => Bytes}.

%% Classify a content type into html | json | text (case-insensitive).
classify(CT0) ->
    CT = string:lowercase(CT0),
    IsJson = binary:match(CT, <<"json">>) =/= nomatch,
    IsHtml = binary:match(CT, <<"html">>) =/= nomatch,
    case {IsJson, IsHtml} of
        {true, _} -> json;
        {_, true} -> html;
        _ -> text
    end.

%% Pull the content type out of the httpc response headers (lowercased keys).
content_type(Headers) ->
    case [V || {K, V} <- Headers,
               string:equal(string:to_lower(K), "content-type")] of
        [V | _] -> unicode:characters_to_binary(V);
        [] -> <<>>
    end.

%%%===================================================================
%%% Internal — HTML → text (regex tag-stripping, no deps)
%%%===================================================================

%% Returns {Title, Text}. Both are already entity-decoded and
%% whitespace-collapsed; title is <<>> when absent.
html_to_text(Html) ->
    Title = extract_title(Html),
    NoScript = re_sub(Html, <<"(?is)<script[^>]*>.*?</script>">>),
    NoStyle = re_sub(NoScript, <<"(?is)<style[^>]*>.*?</style>">>),
    NoNoScript = re_sub(NoStyle, <<"(?is)<noscript[^>]*>.*?</noscript>">>),
    NoHead = re_sub(NoNoScript, <<"(?is)<head[^>]*>.*?</head>">>),
    NoComments = re_sub(NoHead, <<"(?s)<!--.*?-->">>),
    Text = collapse_ws(decode_entities(strip_tags(NoComments))),
    {Title, Text}.

extract_title(Html) ->
    case re:run(Html, <<"(?is)<title[^>]*>(.*?)</title>">>,
                [{capture, all_but_first, binary}]) of
        {match, [Raw]} ->
            collapse_ws(decode_entities(strip_tags(Raw)));
        nomatch ->
            <<>>
    end.

strip_tags(Bin) ->
    re:replace(Bin, <<"(?s)<[^>]+>">>, <<>>, [global, {return, binary}]).

re_sub(Bin, Pattern) ->
    re:replace(Bin, Pattern, <<>>, [global, {return, binary}]).

%% Collapse any run of whitespace to a single space, then trim the ends.
collapse_ws(Bin) ->
    B = re:replace(Bin, <<"\\s+">>, <<" ">>, [global, {return, binary}]),
    string:trim(B).

%%%===================================================================
%%% Internal — entity decoding (named + numeric + hex)
%%%===================================================================

decode_entities(Bin) -> decode_entities(Bin, <<>>).

decode_entities(<<"&", Rest/binary>>, Acc) ->
    case parse_entity(Rest) of
        {ok, Ch, After} ->
            decode_entities(After, <<Acc/binary, Ch/binary>>);
        error ->
            %% Not a recognised entity: emit the '&' verbatim and continue.
            decode_entities(Rest, <<Acc/binary, "&">>)
    end;
decode_entities(<<C, Rest/binary>>, Acc) ->
    decode_entities(Rest, <<Acc/binary, C>>);
decode_entities(<<>>, Acc) ->
    Acc.

parse_entity(<<$#, Rest/binary>>) ->
    parse_numeric_entity(Rest);
parse_entity(Rest) ->
    parse_named_entity(Rest, <<>>).

parse_numeric_entity(<<C, Rest/binary>>) when C =:= $x orelse C =:= $X ->
    parse_hex_entity(Rest, <<>>);
parse_numeric_entity(Rest) ->
    parse_dec_entity(Rest, <<>>).

parse_dec_entity(<<C, Rest/binary>>, Acc) when C >= $0, C =< $9 ->
    parse_dec_entity(Rest, <<Acc/binary, C>>);
parse_dec_entity(<<$;, Rest/binary>>, Acc) when Acc =/= <<>> ->
    {ok, unicode:characters_to_binary([binary_to_integer(Acc)]), Rest};
parse_dec_entity(_, _Acc) ->
    error.

parse_hex_entity(<<C, Rest/binary>>, Acc)
    when (C >= $0 andalso C =< $9)
         orelse (C >= $a andalso C =< $f)
         orelse (C >= $A andalso C =< $F) ->
    parse_hex_entity(Rest, <<Acc/binary, C>>);
parse_hex_entity(<<$;, Rest/binary>>, Acc) when Acc =/= <<>> ->
    {ok, unicode:characters_to_binary([binary_to_integer(Acc, 16)]), Rest};
parse_hex_entity(_, _Acc) ->
    error.

%% Scan up to the ';' (bounded) and look the name up in the fixed table.
parse_named_entity(<<$;, Rest/binary>>, Acc) ->
    case named_entity(Acc) of
        {ok, Ch} -> {ok, Ch, Rest};
        error -> error
    end;
parse_named_entity(<<C, Rest/binary>>, Acc)
    when C =/= $&, C =/= $;, byte_size(Acc) < 12 ->
    parse_named_entity(Rest, <<Acc/binary, C>>);
parse_named_entity(_, _) ->
    error.

named_entity(<<"amp">>)  -> {ok, <<"&">>};
named_entity(<<"lt">>)   -> {ok, <<"<">>};
named_entity(<<"gt">>)   -> {ok, <<">">>};
named_entity(<<"quot">>) -> {ok, <<"\"">>};
named_entity(<<"apos">>) -> {ok, <<"'">>};
named_entity(<<"nbsp">>) -> {ok, <<" ">>};
named_entity(<<"copy">>) -> {ok, <<"©"/utf8>>};
named_entity(<<"reg">>)  -> {ok, <<"®"/utf8>>};
named_entity(<<"hellip">>) -> {ok, <<"…"/utf8>>};
named_entity(_) -> error.

%%%===================================================================
%%% Internal — SSRF guard
%%%===================================================================

%% Only http(s) is allowed, and loopback / private / link-local hosts are
%% blocked unless {web_browse_allow_private, true} is set.
validate_host(Url) ->
    try uri_string:parse(Url) of
        Parsed when is_map(Parsed) ->
            Scheme = to_bin(maps:get(scheme, Parsed, <<>>)),
            Host0 = to_bin(maps:get(host, Parsed, <<>>)),
            case {Scheme, Host0} of
                {S, _} when S =/= <<"http">>, S =/= <<"https">> ->
                    {blocked, <<"scheme must be http or https">>};
                {_, <<>>} ->
                    {blocked, <<"url has no host">>};
                {_, Host} ->
                    check_host(strip_brackets(Host))
            end;
        _ ->
            {blocked, <<"invalid url">>}
    catch
        _:_ -> {blocked, <<"invalid url">>}
    end.

check_host(Host) ->
    case {is_internal_host(Host), allow_private()} of
        {true, true} ->
            ok;
        {true, _} ->
            {blocked, <<"non-public host blocked "
                        "(set web_browse_allow_private to allow)">>};
        {false, _} ->
            ok
    end.

strip_brackets(<<"[", Rest/binary>>) ->
    Size = byte_size(Rest) - 1,
    case binary:part(Rest, Size, 1) of
        <<"]">> -> binary:part(Rest, 0, Size);
        _ -> Rest
    end;
strip_brackets(Host) ->
    Host.

is_internal_host(<<"localhost">>) -> true;
is_internal_host(Host) ->
    case ends_with(Host, <<".localhost">>) of
        true ->
            true;
        false ->
            case inet:parse_address(binary_to_list(Host)) of
                {ok, IP} -> is_internal_ip(IP);
                _ -> false
            end
    end.

is_internal_ip({A, B, _C, _D}) ->
    A =:= 0                                          % 0.0.0.0/8 "this network"
        orelse A =:= 10                              % 10/8 private
        orelse A =:= 127                             % 127/8 loopback
        orelse (A =:= 169 andalso B =:= 254)         % 169.254/16 link-local
        orelse (A =:= 172 andalso B >= 16 andalso B =< 31)  % 172.16/12 private
        orelse (A =:= 192 andalso B =:= 168)         % 192.168/16 private
        orelse (A =:= 100 andalso B >= 64 andalso B =< 127); % 100.64/10 CGNAT
is_internal_ip({0, 0, 0, 0, 0, 0, 0, 1}) ->          % ::1 loopback
    true;
is_internal_ip({0, 0, 0, 0, 0, 0, 0, 0}) ->          % :: unspecified
    true;
is_internal_ip({0, 0, 0, 0, 0, 16#ffff, W5, W6}) ->  % IPv4-mapped ::ffff:x.x.x.x
    is_internal_ip({(W5 bsr 8) band 255, W5 band 255,
                    (W6 bsr 8) band 255, W6 band 255});
is_internal_ip({W1, _W2, _W3, _W4, _W5, _W6, _W7, _W8}) ->
    (W1 band 16#FFC0) =:= 16#FE80                    % fe80::/10 link-local
        orelse (W1 band 16#FE00) =:= 16#FC00;        % fc00::/7 ULA
is_internal_ip(_) ->
    false.

ends_with(Bin, Suffix) ->
    Sz = byte_size(Suffix),
    byte_size(Bin) >= Sz andalso
        binary:part(Bin, byte_size(Bin) - Sz, Sz) =:= Suffix.

%%%===================================================================
%%% Internal — headers, truncation, config, HTTP options
%%%===================================================================

method(#{<<"method">> := M}) when is_binary(M) ->
    case string:uppercase(M) of
        <<"POST">> -> post;
        _ -> get
    end;
method(_Args) ->
    get.

%% Build the httpc header list (lowercased string pairs) and ensure a
%% User-Agent is present. httpc rejects binary header names/values, so
%% everything is converted to lists here.
to_headers(HeadersMap) when is_map(HeadersMap) ->
    Pairs = [{lower_str(K), to_str(V)} || {K, V} <- maps:to_list(HeadersMap)],
    ensure_header("user-agent", to_str(user_agent()), Pairs);
to_headers(_) ->
    to_headers(#{}).

content_type_for_post(Headers) ->
    case lists:keyfind("content-type", 1, Headers) of
        {_, V} -> V;
        false -> "application/octet-stream"
    end.

remove_header(Name, Headers) ->
    [P || P = {K, _} <- Headers, K =/= Name].

ensure_header(Name, Value, Pairs) ->
    case lists:keymember(Name, 1, Pairs) of
        true -> Pairs;
        false -> [{Name, Value} | Pairs]
    end.

%% Cap to `max_chars' graphemes, appending an ellipsis when cut (matches
%% the web_search truncation convention).
cap(Bin) ->
    Max = max_chars(),
    case string:length(Bin) of
        L when L > Max -> {truncate(Bin, Max), true};
        _ -> {Bin, false}
    end.

truncate(Bin, Max) ->
    <<(string:slice(Bin, 0, Max))/binary, "…"/utf8>>.

decode_json(Body) ->
    try
        {ok, json:decode(Body)}
    catch
        error:_ -> {error, bad_json}
    end.

reason_to_binary({http, Status, _Body}) ->
    iolist_to_binary(["request failed (HTTP ", integer_to_list(Status), ")"]);
reason_to_binary({request_failed, Reason}) ->
    iolist_to_binary(io_lib:format("request failed: ~w", [Reason]));
reason_to_binary(Reason) ->
    iolist_to_binary(io_lib:format("~w", [Reason])).

http_options(Url) ->
    Base = [{timeout, timeout_ms()}],
    case scheme(Url) of
        https -> [{ssl, [{verify, verify_peer},
                         {cacerts, public_key:cacerts_get()},
                         {versions, ['tlsv1.2', 'tlsv1.3']}]} | Base];
        http -> Base
    end.

scheme(Url) ->
    case binary:match(Url, <<"://">>) of
        nomatch -> http;
        {Pos, _} ->
            case string:lowercase(binary:part(Url, 0, Pos)) of
                <<"https">> -> https;
                _ -> http
            end
    end.

%%%===================================================================
%%% Internal — small term helpers + config
%%%===================================================================

to_bin(B) when is_binary(B) -> B;
to_bin(L) when is_list(L) -> list_to_binary(L);
to_bin(A) when is_atom(A) -> atom_to_binary(A, utf8);
to_bin(I) when is_integer(I) -> integer_to_binary(I).

to_str(B) when is_binary(B) -> binary_to_list(B);
to_str(L) when is_list(L) -> L;
to_str(true) -> "true";
to_str(false) -> "false";
to_str(A) when is_atom(A) -> atom_to_list(A);
to_str(I) when is_integer(I) -> integer_to_list(I).

lower_str(K) -> string:to_lower(to_str(K)).

timeout_ms() -> application:get_env(erlagent, web_browse_timeout, ?DEFAULT_TIMEOUT).
max_chars() -> application:get_env(erlagent, web_browse_max_chars, ?DEFAULT_MAX_CHARS).
user_agent() -> application:get_env(erlagent, web_browse_user_agent, ?DEFAULT_USER_AGENT).
allow_private() -> application:get_env(erlagent, web_browse_allow_private, false).

ensure_inets() ->
    ok = ensure_started(inets),
    ok = ensure_started(ssl).

ensure_started(App) ->
    case application:ensure_all_started(App) of
        {ok, _} -> ok;
        {error, {already_started, App}} -> ok;
        {error, _} = E -> E
    end.
