%%%-------------------------------------------------------------------
%% @doc erlagent public API.
%%
%% A small, dependency-free tool-using AI agent backed by the OpenAI
%% Chat Completions API.
%%
%% == Quick start ==
%%
%% Register one or more tools (see {@link erlagent_tools}) and chat:
%% ```
%% %% config/sys.config sets model + OPENAI_API_KEY
%% erlagent_tools:register(erlagent_tool_time),
%% erlagent_tools:register(erlagent_tool_calculator),
%% {ok, Reply} = erlagent:chat(<<"What time is it and what is 345 * 12?">>),
%% io:put_chars(Reply).
%% '''
%%
%% == Options ==
%%
%% `chat/2' accepts an options map. Common keys:
%% <ul>
%%   <li>`model' - model id (default from app env / `gpt-4o-mini')</li>
%%   <li>`system' - system prompt</li>
%%   <li>`tools' - list of tool names/modules/specs to expose</li>
%%   <li>`skills' - list of skill names to expose in the system prompt
%%       (default: all registered skills)</li>
%%   <li>`max_iterations' - cap on tool-call rounds (default 8)</li>
%%   <li>`api_key', `base_url', `temperature', `max_tokens' - forwarded
%%       to the OpenAI client</li>
%%   <li>`trace' - `true' for the built-in verbose printer, or
%%       `fun(Event) -> ok' to observe the loop</li>
%%   <li>`trace_color' - ANSI colour for the verbose printer:
%%       `auto' (terminal only, default) | `true' | `false'</li>
%% </ul>
%% @end
%%%-------------------------------------------------------------------
-module(erlagent).

-export([chat/1, chat/2]).
-export([register_tool/1, unregister_tool/1, tools/0]).

%% @equiv chat(Prompt, #{})
-spec chat(iodata()) -> {ok, binary()} | {error, term()}.
chat(Prompt) ->
    chat(Prompt, #{}).

%% @doc Run the agent loop on `Prompt' with the given options.
-spec chat(iodata(), map()) -> {ok, binary()} | {error, term()}.
chat(Prompt, Opts) when is_map(Opts) ->
    PromptBin = iolist_to_binary(Prompt),
    FinalOpts = default_skills(default_tools(Opts)),
    erlagent_agent:run(PromptBin, FinalOpts).

%% @doc Register a tool (module or ad-hoc spec). See {@link erlagent_tools}.
-spec register_tool(module() | map()) -> ok | {error, term()}.
register_tool(Spec) ->
    erlagent_tools:register(Spec).

%% @doc Remove a tool by name.
-spec unregister_tool(binary()) -> ok.
unregister_tool(Name) ->
    erlagent_tools:unregister(Name).

%% @doc Names of all registered tools.
-spec tools() -> [binary()].
tools() ->
    erlagent_tools:names().

%%%===================================================================
%%% Internal
%%%===================================================================

%% If no tools are requested explicitly, expose every registered tool.
default_tools(#{tools := _} = Opts) ->
    Opts;
default_tools(Opts) ->
    case erlagent_tools:names() of
        [] -> Opts;
        Names -> Opts#{tools => Names}
    end.

%% If no skills are requested explicitly, expose every registered skill.
default_skills(#{skills := _} = Opts) ->
    Opts;
default_skills(Opts) ->
    case erlagent_skills:names() of
        [] -> Opts;
        Names -> Opts#{skills => Names}
    end.
