%%%-------------------------------------------------------------------
%% @doc Built-in tool: current date and time.
%%
%% Returns the wall-clock time in the local timezone as an ISO-8601
%% binary (UTC).
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tool_time).
-behaviour(erlagent_tool).

-export([name/0, description/0, parameters/0, execute/1]).

name() -> <<"current_time">>.

description() ->
    <<"Get the current UTC date and time as an ISO-8601 string.">>.

parameters() ->
    #{<<"type">> => <<"object">>,
      <<"properties">> => #{}}.

execute(_Args) ->
    {{Year, Month, Day}, {Hour, Min, Sec}} = calendar:universal_time(),
    Fmt = fun(N) -> io_lib:format("~4..0B-~2..0B-~2..0BT~2..0B:~2..0B:~2..0BZ",
                                  [Year, Month, Day, Hour, Min, Sec]) end,
    iolist_to_binary(Fmt([])).
