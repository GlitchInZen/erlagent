%%%-------------------------------------------------------------------
%% @doc Built-in tool: load a skill's full instructions.
%%
%% Companion to {@link erlagent_skills}. The system prompt advertises a
%% compact catalogue of skills (name + description); this tool lets the
%% model pull the full instruction body for a skill on demand, then follow
%% it to handle the user's request.
%%
%% Registered automatically at application start alongside the other
%% built-in tools.
%%
%% On success returns a map shaped like
%%   `#{<<"skill">> => binary(), <<"dir">> => binary(),
%%      <<"instructions">> => binary()}',
%% and on an unknown name `#{<<"error">> => <<"unknown skill">>,
%% <<"available">> => [binary()]}' — the list of available names lets the
%% model self-correct in the next round.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tool_skill).
-behaviour(erlagent_tool).

-export([name/0, description/0, parameters/0, execute/1]).

name() -> <<"read_skill">>.

description() ->
    <<"Load the full instructions for a named skill. Call this when a "
      "task matches one of the skills listed in the system prompt, then "
      "follow the instructions it returns.">>.

parameters() ->
    #{<<"type">> => <<"object">>,
      <<"properties">> =>
          #{<<"skill">> =>
                #{<<"type">> => <<"string">>,
                  <<"description">> => <<"The skill name, as listed in the "
                                         "system prompt.">>}},
      <<"required">> => [<<"skill">>]}.

execute(#{<<"skill">> := Name}) when is_binary(Name), Name =/= <<>> ->
    case erlagent_skills:get(Name) of
        {ok, Skill} ->
            #{<<"skill">> => Name,
              <<"dir">> => maps:get(dir, Skill, <<>>),
              <<"instructions">> => maps:get(body, Skill, <<>>)};
        error ->
            #{<<"error">> => <<"unknown skill">>,
              <<"available">> => erlagent_skills:names()}
    end;
execute(_Args) ->
    #{<<"error">> => <<"'skill' (non-empty string) is a required argument">>}.
