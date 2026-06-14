%%%-------------------------------------------------------------------
%% @doc erlagent public API
%% @end
%%%-------------------------------------------------------------------

-module(erlagent_app).

-behaviour(application).

-export([start/2, stop/1]).

start(_StartType, _StartArgs) ->
    {ok, Sup} = erlagent_sup:start_link(),
    %% Register the built-in demo tools so they are available out of the box.
    lists:foreach(fun erlagent_tools:register/1,
                  [erlagent_tool_time,
                   erlagent_tool_calculator,
                   erlagent_tool_weather,
                   erlagent_tool_web_search,
                   erlagent_tool_web_browse,
                   erlagent_tool_write_file,
                   erlagent_tool_read_file]),
    %% The read_skill tool lets the model pull a skill's full instructions.
    ok = erlagent_tools:register(erlagent_tool_skill),
    %% Discover skills from the configured directory (default ./skills).
    SkillsDir = application:get_env(erlagent, skills_dir, filename:absname("skills")),
    erlagent_skills:load_dir(SkillsDir),
    {ok, Sup}.

stop(_State) ->
    ok.


%% internal functions
