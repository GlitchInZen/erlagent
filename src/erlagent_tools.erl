%%%-------------------------------------------------------------------
%% @doc Tool registry.
%%
%% A process-based registry mapping tool names to either a module
%% implementing the {@link erlagent_tool} behaviour, or an ad-hoc
%% specification with an inline handler function.
%%
%% == Tool specs ==
%%
%% A module tool is registered by passing the module name:
%% ```
%% erlagent_tools:register(erlagent_tool_time).
%% '''
%%
%% An ad-hoc tool is registered with a map:
%% ```
%% erlagent_tools:register(#{
%%     name => <<"reverse">>,
%%     description => <<"Reverse a string">>,
%%     parameters => #{<<"type">> => <<"object">>,
%%                     <<"properties">> => #{<<"text">> => #{<<"type">> => <<"string">>}},
%%                     <<"required">> => [<<"text">>]},
%%     handler => fun(#{<<"text">> := T}) -> lists:reverse(binary_to_list(T)) end
%% }).
%% '''
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tools).

-behaviour(gen_server).

%% API
-export([start_link/0,
         register/1, unregister/1, lookup/1, names/0,
         schemas/1, dispatch/2]).

%% gen_server callbacks
-export([init/1, handle_call/3, handle_cast/2, handle_info/2,
         terminate/2, code_change/3]).

-define(TABLE, ?MODULE).
-define(SERVER, ?MODULE).

-type name() :: binary().
-type spec() :: module() | adhoc_spec().
-type adhoc_spec() :: #{name := name(),
                        description := binary(),
                        parameters := map(),
                        handler := fun((map()) -> term())}.

%%%===================================================================
%%% API
%%%===================================================================

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% Register a tool (module or ad-hoc spec). Replaces any existing tool
%% with the same name. Idempotent.
-spec register(spec()) -> ok | {error, term()}.
register(Spec) ->
    case normalize(Spec) of
        {ok, Name, Stored} ->
            gen_server:call(?SERVER, {register, Name, Stored});
        {error, _} = E ->
            E
    end.

%% Remove a tool by name.
-spec unregister(name()) -> ok.
unregister(Name) ->
    gen_server:call(?SERVER, {unregister, Name}).

%% Look up the stored entry for a tool name.
-spec lookup(name()) -> {ok, map()} | error.
lookup(Name) ->
    case ets:lookup(?TABLE, Name) of
        [{_, Entry}] -> {ok, Entry};
        [] -> error
    end.

%% Names of all registered tools.
-spec names() -> [name()].
names() ->
    ets:select(?TABLE, [{{'$1', '_'}, [], ['$1']}]).

%% Build the OpenAI-shaped `tools' request field for a list of tool
%% references. Each reference may be a registered name, a module, or an
%% ad-hoc spec.
-spec schemas([name() | module() | adhoc_spec()]) -> [map()].
schemas(Refs) ->
    lists:filtermap(fun schema_for/1, Refs).

%% Execute a tool by name with decoded arguments. Returns the raw result
%% term (not yet JSON-encoded).
-spec dispatch(name(), map()) -> {ok, term()} | {error, term()}.
dispatch(Name, Args) when is_map(Args) ->
    case lookup(Name) of
        {ok, #{handler := Handler, module := Mod}} ->
            try {ok, do_execute(Mod, Handler, Args)}
            catch Class:Reason:St -> {error, {tool_crash, Class, Reason, St}}
            end;
        error ->
            {error, {unknown_tool, Name}}
    end.

%%%===================================================================
%%% gen_server callbacks
%%%===================================================================

init([]) ->
    Table = ets:new(?TABLE, [named_table, set, public, {read_concurrency, true}]),
    {ok, #{table => Table}}.

handle_call({register, Name, Stored}, _From, State) ->
    ets:insert(?TABLE, {Name, Stored}),
    {reply, ok, State};
handle_call({unregister, Name}, _From, State) ->
    ets:delete(?TABLE, Name),
    {reply, ok, State};
handle_call(_Request, _From, State) ->
    {reply, {error, unknown_request}, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    case ets:info(?TABLE, name) of
        undefined -> ok;
        _ -> ets:delete(?TABLE)
    end,
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

%%%===================================================================
%%% Internal
%%%===================================================================

%% Normalize a module() or adhoc spec into a stored entry.
-spec normalize(spec()) -> {ok, name(), map()} | {error, term()}.
normalize(Module) when is_atom(Module) ->
    try
        Stored = #{name => Module:name(),
                   description => Module:description(),
                   parameters => Module:parameters(),
                   handler => fun(Args) -> Module:execute(Args) end,
                   module => Module},
        {ok, Module:name(), Stored}
    catch error:_ -> {error, {bad_tool_module, Module}}
    end;
normalize(Spec) when is_map(Spec) ->
    Required = [name, description, parameters, handler],
    case lists:all(fun(K) -> maps:is_key(K, Spec) end, Required) of
        false ->
            {error, {bad_tool_spec, missing_keys}};
        true ->
            Name = maps:get(name, Spec),
            Stored = Spec#{module => undefined},
            {ok, Name, Stored}
    end.

do_execute(_Mod, Handler, Args) ->
    Handler(Args).

%% Resolve a single reference into an OpenAI tool schema, or skip it.
-spec schema_for(name() | module() | adhoc_spec()) -> false | {true, map()}.
schema_for(Module) when is_atom(Module) ->
    try {true, erlagent_tool:schema(Module)}
    catch error:_ -> false
    end;
schema_for(Spec) when is_map(Spec) ->
    case maps:is_key(name, Spec) of
        true -> {true, spec_schema(Spec)};
        false -> false
    end;
schema_for(Name) when is_binary(Name) ->
    case lookup(Name) of
        {ok, #{name := N, description := D, parameters := P}} ->
            {true, adhoc_schema(N, D, P)};
        error ->
            false
    end.

spec_schema(#{name := N, description := D, parameters := P}) ->
    adhoc_schema(N, D, P).

adhoc_schema(Name, Description, Parameters) ->
    #{<<"type">> => <<"function">>,
      <<"function">> =>
          #{<<"name">> => Name,
            <<"description">> => Description,
            <<"parameters">> => Parameters}}.
