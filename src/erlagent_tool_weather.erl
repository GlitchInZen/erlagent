%%%-------------------------------------------------------------------
%% @doc Built-in tool: live weather.
%%
%% Fetches real, current weather for a given city using the free
%% Open-Meteo APIs (no API key required). The city name is first
%% geocoded to a latitude/longitude via the geocoding API, then the
%% forecast API supplies the current temperature, relative humidity and
%% WMO weather code, which is mapped to a human-readable condition.
%%
%% Uses OTP's built-in {@link //inets/httpc} and the {@link json}
%% module, the same HTTP pattern as {@link erlagent_openai}.
%%
%% On success returns a map shaped like
%%   `#{<<"city">> => binary(), <<"temperature_c">> => integer(),
%%      <<"condition">> => binary(), <<"humidity_pct">> => integer()}',
%% and on failure `#{<<"error">> => binary()}'.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tool_weather).
-behaviour(erlagent_tool).

-export([name/0, description/0, parameters/0, execute/1]).

-define(GEOCODING_URL, <<"https://geocoding-api.open-meteo.com/v1/search">>).
-define(FORECAST_URL, <<"https://api.open-meteo.com/v1/forecast">>).
-define(TIMEOUT, 15_000).

name() -> <<"get_weather">>.

description() ->
    <<"Get the current weather for a given city.">>.

parameters() ->
    #{<<"type">> => <<"object">>,
      <<"properties">> =>
          #{<<"city">> => #{<<"type">> => <<"string">>}},
      <<"required">> => [<<"city">>]}.

execute(#{<<"city">> := City}) when is_binary(City), City =/= <<>> ->
    ok = ensure_inets(),
    case geocode(City) of
        {ok, #{<<"latitude">> := Lat, <<"longitude">> := Lon}} ->
            case forecast(Lat, Lon) of
                {ok, #{<<"temperature_2m">> := Temp,
                       <<"relative_humidity_2m">> := Humidity,
                       <<"weather_code">> := Code}} ->
                    #{<<"city">> => City,
                      <<"temperature_c">> => round(Temp),
                      <<"condition">> => wmo_condition(Code),
                      <<"humidity_pct">> => Humidity};
                {error, Reason} ->
                    #{<<"error">> => reason_to_binary(Reason)}
            end;
        {error, Reason} ->
            #{<<"error">> => reason_to_binary(Reason)}
    end;
execute(#{<<"city">> := _City}) ->
    #{<<"error">> => <<"'city' must be a non-empty string">>};
execute(_) ->
    #{<<"error">> => <<"missing 'city' argument">>}.

%%%===================================================================
%%% Internal
%%%===================================================================

%% @doc Resolve a city name to a latitude/longitude via Open-Meteo geocoding.
%% The city is URL-encoded and `count=1' keeps the first (best) match.
%% When no location is found the API omits the `results' field.
geocode(City) ->
    Encoded = uri_string:quote(City),
    Url = <<?GEOCODING_URL/binary, "?name=", Encoded/binary, "&count=1">>,
    case http_get(Url) of
        {ok, #{<<"results">> := [#{<<"latitude">> := Lat,
                                   <<"longitude">> := Lon} | _]}} ->
            {ok, #{<<"latitude">> => Lat, <<"longitude">> => Lon}};
        {ok, _NoResults} ->
            {error, <<"city not found">>};
        {error, _} = E ->
            E
    end.

%% @doc Fetch the current weather for a coordinate via Open-Meteo forecast.
forecast(Lat, Lon) ->
    Query = uri_string:compose_query(
              [{<<"latitude">>, num_to_binary(Lat)},
               {<<"longitude">>, num_to_binary(Lon)},
               {<<"current">>,
                <<"temperature_2m,relative_humidity_2m,weather_code">>}]),
    Url = <<?FORECAST_URL/binary, "?", Query/binary>>,
    case http_get(Url) of
        {ok, #{<<"current">> := Current}} ->
            {ok, Current};
        {ok, _Other} ->
            {error, <<"unexpected forecast response">>};
        {error, _} = E ->
            E
    end.

%% Encode a number (int or float) as a compact binary for a URL query.
num_to_binary(N) when is_float(N) -> float_to_binary(N, [short]);
num_to_binary(N) when is_integer(N) -> integer_to_binary(N).

%% Map a WMO weather interpretation code to a human-readable condition.
wmo_condition(0) -> <<"clear">>;
wmo_condition(N) when N >= 1, N =< 3 -> <<"partly_cloudy">>;
wmo_condition(N) when N =:= 45; N =:= 48 -> <<"foggy">>;
wmo_condition(N) when N >= 51, N =< 67 -> <<"rainy">>;
wmo_condition(N) when N >= 71, N =< 77 -> <<"snowy">>;
wmo_condition(N) when N >= 80, N =< 82 -> <<"rainy">>;
wmo_condition(N) when N >= 95, N =< 99 -> <<"stormy">>;
wmo_condition(_N) -> <<"unknown">>.

%% GET helper: request JSON and decode it, following the erlagent_openai
%% pattern (verify_peer TLS, binary body).
http_get(Url) ->
    Request = {Url, []},
    HttpOpts = http_options(),
    Options = [{body_format, binary}],
    case httpc:request(get, Request, HttpOpts, Options) of
        {ok, {{_, 200, _}, _, RespBody}} ->
            decode_json(RespBody);
        {ok, {{_, Status, _}, _, RespBody}} ->
            {error, {http, Status, RespBody}};
        {error, Reason} ->
            {error, {request_failed, Reason}}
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
    <<"weather request failed (HTTP ", (integer_to_binary(Status))/binary, ")">>;
reason_to_binary(Reason) ->
    iolist_to_binary(io_lib:format("~w", [Reason])).

%% TLS + timeout options, mirroring erlagent_openai. Open-Meteo serves a
%% wildcard certificate (`*.open-meteo.com'), so we supply the RFC 6125
%% hostname match fun via `customize_hostname_check'; without it OTP's
%% default check rejects the wildcard SAN. Peer verification against the
%% OS trust store is unchanged.
http_options() ->
    [{timeout, ?TIMEOUT},
     {ssl, [{verify, verify_peer},
            {cacerts, public_key:cacerts_get()},
            {customize_hostname_check,
                [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]},
            {versions, ['tlsv1.2', 'tlsv1.3']}]}].

%% The Open-Meteo endpoints are HTTPS, so both inets (for httpc) and ssl
%% are required. When this application runs they are started as app
%% dependencies; ensure them here too so the tool also works standalone.
ensure_inets() ->
    ok = ensure_started(inets),
    ok = ensure_started(ssl).

ensure_started(App) ->
    case application:ensure_all_started(App) of
        {ok, _} -> ok;
        {error, {already_started, App}} -> ok;
        {error, _} = E -> E
    end.
