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
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_agent).

-export([run/2]).

-define(DEFAULT_SYSTEM, <<"You are a helpful assistant. Use tools when they "
                           "are needed to answer accurately. When you have the "
                           "information you need, give a concise final answer.">>).
-define(DEFAULT_MAX_ITERATIONS, 8).

%% Options understood here:
%%   system, tools, max_iterations, chat_fun, trace
-type opts() :: #{
    system => binary(),
    tools => [binary() | module() | map()],
    max_iterations => pos_integer(),
    chat_fun := fun(([map()], [map()] | undefined, map()) ->
                         {ok, map(), binary()} | {error, term()}),
    trace => fun((term()) -> ok)
}.

%% @doc Run the agent loop on a user prompt.
%%
%% Returns `{ok, Reply}' where `Reply' is the final assistant content
%% (binary), or `{error, term()}'.
-spec run(binary(), opts()) -> {ok, binary()} | {error, term()}.
run(Prompt, Opts) ->
    System = maps:get(system, Opts, ?DEFAULT_SYSTEM),
    MaxIter = maps:get(max_iterations, Opts, ?DEFAULT_MAX_ITERATIONS),
    ChatFun = maps:get(chat_fun, Opts, fun erlagent_openai:chat/3),
    ToolRefs = maps:get(tools, Opts, []),
    ToolSchemas = case erlagent_tools:schemas(ToolRefs) of
                      [] -> undefined;
                      Schemas -> Schemas
                  end,
    Messages = [#{<<"role">> => <<"system">>, <<"content">> => System},
                #{<<"role">> => <<"user">>, <<"content">> => Prompt}],
    loop(Messages, ToolSchemas, Opts, ChatFun, 0, MaxIter).

%%%===================================================================
%%% Internal
%%%===================================================================

loop(Messages, ToolSchemas, Opts, ChatFun, Iter, MaxIter) ->
    trace(Opts, {request, Iter}),
    case ChatFun(Messages, ToolSchemas, Opts) of
        {ok, Message, _FinishReason} ->
            handle_response(Message, Messages, ToolSchemas, Opts, ChatFun,
                            Iter, MaxIter);
        {error, _} = Error ->
            Error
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
    Result = case erlagent_tools:dispatch(Name, Args) of
                 {ok, Value} -> Value;
                 {error, Reason} -> #{<<"error">> => encode_reason(Reason)}
             end,
    trace(Opts, {tool_result, Name, Result}),
    #{<<"role">> => <<"tool">>,
      <<"tool_call_id">> => Id,
      <<"name">> => Name,
      <<"content">> => json:encode(Result)}.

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

trace(#{trace := Fun}, Event) when is_function(Fun, 1) -> Fun(Event);
trace(_, _) -> ok.
