%%%-------------------------------------------------------------------
%% @doc Tool behaviour.
%%
%% A tool is a capability the agent can invoke. Implement this behaviour
%% in a module and register it with {@link erlagent_tools}. Tools may also
%% be registered ad-hoc with an inline handler (see {@link erlagent_tools}).
%%
%% Callback result of {@link execute/1} is JSON-encoded before it is sent
%% back to the model, so returning any JSON-serialisable term (maps, lists,
%% binaries, numbers, booleans, `null') is fine.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tool).

-type args() :: #{binary() => term()}.

-export([schema/1]).

-callback name() -> binary().
-callback description() -> binary().
%% JSON Schema describing the tool's arguments. Example:
%% `#{<<"type">> => <<"object">>, <<"properties">> => #{...}, <<"required">> => [...]}'
-callback parameters() -> map().
%% Execute the tool with arguments decoded from the model's JSON string.
-callback execute(Args :: args()) -> term().

%% Returns the OpenAI-shaped tool schema for a module implementing this
%% behaviour. Useful for building the `tools' request field.
-spec schema(Module :: module()) -> map().
schema(Module) ->
    #{<<"type">> => <<"function">>,
      <<"function">> =>
          #{<<"name">> => Module:name(),
            <<"description">> => Module:description(),
            <<"parameters">> => Module:parameters()}}.
