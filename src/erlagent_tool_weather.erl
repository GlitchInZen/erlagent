%%%-------------------------------------------------------------------
%% @doc Built-in tool: mock weather (demonstration only).
%%
%% Returns deterministic, fake weather data. Useful as a self-contained
%% example of a tool that returns structured JSON. Replace its handler
%% or register your own tool to call a real weather API.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tool_weather).
-behaviour(erlagent_tool).

-export([name/0, description/0, parameters/0, execute/1]).

name() -> <<"get_weather">>.

description() ->
    <<"Get the current weather for a given city.">>.

parameters() ->
    #{<<"type">> => <<"object">>,
      <<"properties">> =>
          #{<<"city">> => #{<<"type">> => <<"string">>}},
      <<"required">> => [<<"city">>]}.

execute(#{<<"city">> := City}) ->
    #{<<"city">> => City,
      <<"temperature_c">> => deterministic(City, 35) + 5,
      <<"condition">> => condition(deterministic(City, 4)),
      <<"humidity_pct">> => deterministic(City, 60) + 30};
execute(_) ->
    #{<<"error">> => <<"missing 'city' argument">>}.

%% Map a city name deterministically into an integer in [0, Range).
deterministic(City, Range) ->
    Hash = erlang:phash2(City),
    Hash rem Range.

condition(N) ->
    lists:nth((N rem 4) + 1, [<<"sunny">>, <<"cloudy">>, <<"rainy">>, <<"snowy">>]).
