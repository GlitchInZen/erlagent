%%%-------------------------------------------------------------------
%% @doc The agent loop.
%%
%% Implements the classic tool-using agent cycle:
%%
%% <ol>
%%   <li>Send the conversation (with available tools) to the model.</li>
%%   <li>If the model requests tool calls, execute them, append the
%%       results, and loop back to step 1.</li>
%%   <li>Otherwise return the model's final reply.</li>
%% </ol>
%%
%% The loop is bounded by `max_iterations' (default 8) to prevent runaway
%% tool-calling.
%%
%% The LLM call is dependency-injected through the `chat_fun' option, which
%% defaults to {@link erlagent_openai:chat/3}. This makes the loop testable
%% without any network access.
%%
%% == Trace events ==
%%
%% When `trace => true' (built-in verbose printer) or a custom fun, the loop
%% emits these events in order each round:
%% <ul>
%%   <li>`{request, Iter}' — start of a round</li>
%%   <li>`{to_llm, Iter, Messages}' — full conversation sent to the model</li>
%%   <li>`{from_llm, Iter, Message}' — the assistant message returned</li>
%%   <li>`{stats, Iter, StatsMap}' — per-round timing + token counts:
%%       `#{elapsed_ms => integer(),
%%          prompt_tokens => integer() | undefined,
%%          completion_tokens => integer() | undefined,
%%          tok_per_sec => float() | undefined}' (the token fields are
%%       omitted when the server does not echo `usage')</li>
%%   <li>`{tool_call, Name, Args}' — a tool is about to run (with args)</li>
%%   <li>`{tool_result, Name, Result}' — the tool's result</li>
%%   <li>`{final, Content}' — the loop's final answer</li>
%% </ul>
%% `{tool_calls, Names}' is also emitted (legacy summary) for compatibility.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_agent).

-export([run/2, resolve_chat_fun/1, stats_map/2]).

-define(DEFAULT_SYSTEM, <<"You are a helpful assistant. Use tools when they "
                           "are needed to answer accurately. When you have the "
                           "information you need, give a concise final answer.">>).
-define(DEFAULT_MAX_ITERATIONS, 8).

%% Options understood here:
%%   system, tools, skills, max_iterations, chat_fun, provider, trace
-type opts() :: #{
    system => binary(),
    tools => [binary() | module() | map()],
    skills => [binary()],
    max_iterations => pos_integer(),
    provider => openai | ollama,
    chat_fun := fun(([map()], [map()] | undefined, map()) ->
                         {ok, map(), binary(), map() | undefined} | {error, term()}),
    %% `true' = built-in verbose printer; otherwise a custom sink.
    trace => true | fun((term()) -> ok),
    %% ANSI colour for the built-in printer: `auto' (terminal only) |
    %% `true' | `false'. Ignored for a custom trace fun.
    trace_color => auto | true | false
}.

%% @doc Run the agent loop on a user prompt.
%%
%% Returns `{ok, Reply}' where `Reply' is the final assistant content
%% (binary), or `{error, term()}'.
-spec run(binary(), opts()) -> {ok, binary()} | {error, term()}.
run(Prompt, Opts) ->
    BaseSystem = maps:get(system, Opts, ?DEFAULT_SYSTEM),
    System = append_skills(BaseSystem, Opts),
    MaxIter = maps:get(max_iterations, Opts, ?DEFAULT_MAX_ITERATIONS),
    ChatFun = resolve_chat_fun(Opts),
    ToolRefs = maps:get(tools, Opts, []),
    ToolSchemas = case erlagent_tools:schemas(ToolRefs) of
                      [] -> undefined;
                      Schemas -> Schemas
                  end,
    Messages = [#{<<"role">> => <<"system">>, <<"content">> => System},
                #{<<"role">> => <<"user">>, <<"content">> => Prompt}],
    loop(Messages, ToolSchemas, Opts, ChatFun, 0, MaxIter).

%% @doc Resolve the chat function used by the loop from `Opts'. An explicit
%% `chat_fun' wins; otherwise the `provider' option (or app env
%% `{provider, ...}') selects a built-in backend (`ollama' or `openai',
%% the default). Exposed for introspection and testing.
-spec resolve_chat_fun(map()) -> fun(([map()], [map()] | undefined, map()) ->
    {ok, map(), binary(), map() | undefined} | {error, term()}).
resolve_chat_fun(Opts) ->
    case maps:find(chat_fun, Opts) of
        {ok, Fun} when is_function(Fun, 3) ->
            Fun;
        error ->
            case provider(Opts) of
                ollama -> fun erlagent_ollama:chat/3;
                _ -> fun erlagent_openai:chat/3
            end
    end.

%%%===================================================================
%%% Internal
%%%===================================================================

%% The active provider: explicit option wins, otherwise app env, else openai.
provider(#{provider := Provider}) ->
    Provider;
provider(_) ->
    application:get_env(erlagent, provider, openai).

loop(Messages, ToolSchemas, Opts, ChatFun, Iter, MaxIter) ->
    trace(Opts, {request, Iter}),
    trace(Opts, {to_llm, Iter, Messages}),
    %% Time the round so we can report tokens/sec alongside the token
    %% counts the server echoes back in `usage'.
    {ElapsedUs, ChatResult} =
        timer:tc(fun() -> ChatFun(Messages, ToolSchemas, Opts) end),
    case ChatResult of
        {ok, Message, _FinishReason, Usage} ->
            trace(Opts, {from_llm, Iter, Message}),
            trace(Opts, {stats, Iter, stats_map(ElapsedUs, Usage)}),
            handle_response(Message, Messages, ToolSchemas, Opts, ChatFun,
                            Iter, MaxIter);
        {error, _} = Error ->
            Error
    end.

%% Build the `{stats, ...}' trace-event payload from a round's elapsed
%% time (microseconds, as returned by {@link timer:tc/1}) and the server's
%% `usage' map. `usage' may be `undefined' (server omitted it) or lack the
%% token fields — in those cases only `elapsed_ms' is reported, and
%% `tok_per_sec' is left out rather than dividing by zero. Pure, so it can
%% be unit-tested without timing.
-spec stats_map(ElapsedUs :: non_neg_integer(),
                Usage :: map() | undefined) -> map().
stats_map(ElapsedUs, Usage) ->
    ElapsedMs = ElapsedUs div 1000,
    case Usage of
        #{<<"completion_tokens">> := CompTok} when is_integer(CompTok) ->
            PromptTok = maps:get(<<"prompt_tokens">>, Usage, undefined),
            %% Rate uses full microsecond precision so a sub-millisecond
            %% round still yields a (large) figure; only a true zero
            %% elapsed is left undefined (avoids dividing by zero).
            Tps = case ElapsedUs > 0 of
                true  -> CompTok / (ElapsedUs / 1_000_000);
                false -> undefined
            end,
            #{elapsed_ms => ElapsedMs,
              prompt_tokens => PromptTok,
              completion_tokens => CompTok,
              tok_per_sec => Tps};
        _ ->
            #{elapsed_ms => ElapsedMs}
    end.

handle_response(Message, Messages, ToolSchemas, Opts, ChatFun, Iter, MaxIter) ->
    ToolCalls = maps:get(<<"tool_calls">>, Message, []),
    case ToolCalls of
        [] ->
            Content = maps:get(<<"content">>, Message, null),
            trace(Opts, {final, Content}),
            {ok, Content};
        _ when Iter >= MaxIter ->
            {error, {max_iterations_reached, MaxIter}};
        _ ->
            AssistantMsg = assistant_message(Message),
            trace(Opts, {tool_calls, [tc_name(TC) || TC <- ToolCalls]}),
            ToolMessages = lists:map(
                fun(TC) -> execute_tool_call(TC, Opts) end,
                ToolCalls),
            loop(Messages ++ [AssistantMsg] ++ ToolMessages,
                 ToolSchemas, Opts, ChatFun, Iter + 1, MaxIter)
    end.

%% Keep only the fields the model needs to see in history.
assistant_message(Message) ->
    Base = #{<<"role">> => <<"assistant">>,
             <<"content">> => maps:get(<<"content">>, Message, null)},
    case maps:find(<<"tool_calls">>, Message) of
        {ok, TCs} -> Base#{<<"tool_calls">> => TCs};
        error -> Base
    end.

execute_tool_call(ToolCall, Opts) ->
    #{<<"id">> := Id,
      <<"function">> := #{<<"name">> := Name,
                          <<"arguments">> := ArgsJson}} = ToolCall,
    Args = decode_args(ArgsJson),
    trace(Opts, {tool_call, Name, Args}),
    Result = case erlagent_tools:dispatch(Name, Args) of
                 {ok, Value} -> Value;
                 {error, Reason} -> #{<<"error">> => encode_reason(Reason)}
             end,
    trace(Opts, {tool_result, Name, Result}),
    #{<<"role">> => <<"tool">>,
      <<"tool_call_id">> => Id,
      <<"name">> => Name,
      %% json:encode/1 returns iodata, not a binary. Flatten it so the
      %% content is re-encoded as a JSON string (not iterated as an array)
      %% when the whole conversation is serialized in the next round.
      <<"content">> => iolist_to_binary(json:encode(Result))}.

decode_args(ArgsJson) when is_binary(ArgsJson) ->
    try json:decode(ArgsJson)
    catch error:_ -> #{}
    end;
decode_args(undefined) -> #{};
decode_args(Args) when is_map(Args) -> Args.

%% Make sure an error reason is JSON-serialisable.
encode_reason(Reason) when is_binary(Reason); is_atom(Reason); is_list(Reason) ->
    Reason;
encode_reason({tool_crash, Class, Reason, _Stack}) ->
    io_lib:format("tool crashed: ~p:~p", [Class, Reason]);
encode_reason(Other) ->
    io_lib:format("~p", [Other]).

tc_name(#{<<"function">> := #{<<"name">> := Name}}) -> Name.

%% Append the skill catalogue to the system prompt when skills are
%% requested and the read_skill tool is reachable. A no-op otherwise, so
%% callers that don't use skills (and the existing tests) never touch the
%% skills registry.
append_skills(System, Opts) ->
    Names = maps:get(skills, Opts, []),
    case Names =:= [] orelse not skill_tool_available(Opts) of
        true ->
            System;
        false ->
            case erlagent_skills:catalogue(Names) of
                <<>> -> System;
                Block -> <<System/binary, "\n\n", Block/binary>>
            end
    end.

%% The read_skill tool is reachable when tools default to all registered
%% (no explicit `tools' opt) or when the caller lists it explicitly.
skill_tool_available(Opts) ->
    case maps:find(tools, Opts) of
        error -> true;
        {ok, Refs} -> lists:any(fun is_read_skill_ref/1, Refs)
    end.

is_read_skill_ref(<<"read_skill">>) -> true;
is_read_skill_ref(erlagent_tool_skill) -> true;
is_read_skill_ref(#{name := <<"read_skill">>}) -> true;
is_read_skill_ref(_) -> false.

%% `trace => true' selects the built-in verbose printer ({@link erlagent_trace});
%% `trace => fun(E) -> ok end' uses a custom sink; otherwise tracing is off.
%% `trace_color' (auto | true | false) gates ANSI colour for the built-in
%% printer; `auto' colours only when stdout is a terminal.
trace(#{trace := true} = Opts, Event) ->
    Mode = maps:get(trace_color, Opts, auto),
    erlagent_trace:print(Event, Mode);
trace(#{trace := Fun}, Event) when is_function(Fun, 1) -> Fun(Event);
trace(_, _) -> ok.
