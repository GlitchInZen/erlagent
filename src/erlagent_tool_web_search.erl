%%%-------------------------------------------------------------------
%% @doc Built-in tool: web search via SearxNG.
%%
%% Searches the web through a (typically self-hosted) SearxNG instance and
%% returns the top results (title, url and a short snippet). The instance
%% URL is read from the `{searx_base_url, ...}' application env, defaulting
%% to `http://searx'. JSON output must be enabled on the instance (the
%% default `search.formats' includes `json').
%%
%% Uses OTP's built-in {@link //inets/httpc} and the {@link json} module,
%% the same HTTP pattern as {@link erlagent_tool_weather}.
%%
%% On success returns a map shaped like
%%   `#{<<"query">> => binary(), <<"count">> => integer(),
%%      <<"results">> => [#{<<"title">> => binary(),
%%                          <<"url">> => binary(),
%%                          <<"snippet">> => binary()}]}',
%% and on failure `#{<<"error">> => binary()}'.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tool_web_search).
-behaviour(erlagent_tool).

-export([name/0, description/0, parameters/0, execute/1]).

-define(DEFAULT_BASE_URL, <<"http://searx">>).
-define(MAX_RESULTS, 5).
-define(SNIPPET_MAX, 300).
-define(TIMEOUT, 15_000).

name() -> <<"web_search">>.

description() ->
    <<"Search the web for a query and return the top results "
      "(title, url and a short snippet).">>.

parameters() ->
    #{<<"type">> => <<"object">>,
      <<"properties">> =>
          #{<<"query">> => #{<<"type">> => <<"string">>,
                             <<"description">> => <<"The web search query.">>}},
      <<"required">> => [<<"query">>]}.

execute(#{<<"query">> := Query}) when is_binary(Query), Query =/= <<>> ->
    ok = ensure_inets(),
    case search(Query) of
        {ok, Results} ->
            Picked = lists:sublist(Results, ?MAX_RESULTS),
            #{<<"query">> => Query,
              <<"count">> => length(Picked),
              <<"results">> => [format_result(R) || R <- Picked]};
        {error, Reason} ->
            #{<<"error">> => reason_to_binary(Reason)}
    end;
execute(#{<<"query">> := _Query}) ->
    #{<<"error">> => <<"'query' must be a non-empty string">>};
execute(_) ->
    #{<<"error">> => <<"missing 'query' argument">>}.

%%%===================================================================
%%% Internal
%%%===================================================================

%% Issue a search request against the configured SearxNG instance. The
%% `format=json' parameter is what makes SearxNG return JSON instead of
%% HTML; if it is disabled the response lacks a `results' field and we
%% surface a clear error.
search(Query) ->
    Qs = uri_string:compose_query([{<<"q">>, Query}, {<<"format">>, <<"json">>}]),
    Url = <<(base_url())/binary, "/search?", Qs/binary>>,
    case http_get(Url) of
        {ok, #{<<"results">> := Results}} when is_list(Results) ->
            {ok, Results};
        {ok, _Other} ->
            {error, <<"no results in SearxNG response "
                      "(is the 'json' output format enabled?)">>};
        {error, _} = E ->
            E
    end.

%% Keep only the fields the model needs; cap the snippet length so the
%% conversation context stays bounded.
format_result(R) ->
    #{<<"title">> => maps:get(<<"title">>, R, <<>>),
      <<"url">> => maps:get(<<"url">>, R, <<>>),
      <<"snippet">> => truncate(maps:get(<<"content">>, R, <<>>), ?SNIPPET_MAX)}.

%% Truncate to `Max' grapheme clusters and append an ellipsis when cut.
%% string:slice/3 never splits a codepoint, so the result stays valid UTF-8.
truncate(Bin, Max) ->
    case string:length(Bin) of
        L when L > Max -> <<(string:slice(Bin, 0, Max))/binary, "…"/utf8>>;
        _ -> Bin
    end.

%% Resolve the configured SearxNG base URL with no trailing slash.
base_url() ->
    Url = application:get_env(erlagent, searx_base_url, ?DEFAULT_BASE_URL),
    trim_trailing_slash(Url).

trim_trailing_slash(Url) when byte_size(Url) > 0 ->
    case binary:last(Url) of
        $/ -> binary:part(Url, 0, byte_size(Url) - 1);
        _ -> Url
    end;
trim_trailing_slash(<<>>) ->
    <<>>.

%% GET helper: request JSON and decode it, following the erlagent_openai /
%% erlagent_tool_weather pattern (binary body). Empty headers avoid the
%% httpc string-header requirement.
http_get(Url) ->
    Request = {Url, []},
    HttpOpts = http_options(Url),
    Options = [{body_format, binary}],
    case httpc:request(get, Request, HttpOpts, Options) of
        {ok, {{_, 200, _}, _, RespBody}} ->
            decode_json(RespBody);
        {ok, {{_, Status, _}, _, RespBody}} ->
            {error, {http, Status, RespBody}};
        {error, Reason} ->
            {error, {request_failed, Reason}}
    end.

%% TLS options only apply to https; the default SearxNG URL is plain http,
%% and passing `{ssl, ...}' there is pointless (though harmless). Branching
%% keeps the intent clear.
http_options(Url) ->
    Base = [{timeout, ?TIMEOUT}],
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

decode_json(Body) ->
    try
        {ok, json:decode(Body)}
    catch
        error:_ -> {error, {bad_json, Body}}
    end.

%% Render an error reason as a compact binary for the error map.
reason_to_binary(Reason) when is_binary(Reason) -> Reason;
reason_to_binary({http, Status, _Body}) ->
    <<"search request failed (HTTP ", (integer_to_binary(Status))/binary, ")">>;
reason_to_binary(Reason) ->
    iolist_to_binary(io_lib:format("~w", [Reason])).

%% Both inets (for httpc) and ssl are application dependencies, but ensure
%% them here too so the tool also works standalone.
ensure_inets() ->
    ok = ensure_started(inets),
    ok = ensure_started(ssl).

ensure_started(App) ->
    case application:ensure_all_started(App) of
        {ok, _} -> ok;
        {error, {already_started, App}} -> ok;
        {error, _} = E -> E
    end.
