%%%-------------------------------------------------------------------
%% @doc erlagent top level supervisor.
%% @end
%%%-------------------------------------------------------------------

-module(erlagent_sup).

-behaviour(supervisor).

-export([start_link/0]).

-export([init/1]).

-define(SERVER, ?MODULE).

start_link() ->
    supervisor:start_link({local, ?SERVER}, ?MODULE, []).

init([]) ->
    SupFlags = #{
        strategy => one_for_one,
        intensity => 5,
        period => 10
    },
    ChildSpecs = [
        #{id => erlagent_tools,
          start => {erlagent_tools, start_link, []},
          restart => permanent,
          shutdown => 5000,
          type => worker,
          modules => [erlagent_tools]},
        #{id => erlagent_skills,
          start => {erlagent_skills, start_link, []},
          restart => permanent,
          shutdown => 5000,
          type => worker,
          modules => [erlagent_skills]}
    ],
    {ok, {SupFlags, ChildSpecs}}.

%% internal functions
