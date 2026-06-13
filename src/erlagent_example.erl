%%%-------------------------------------------------------------------
%% @doc Example: a self-contained tool-using agent.
%%
%% Register the built-in tools and ask a question that requires the model
%% to call them. Set OPENAI_API_KEY before running.
%%
%% Run from a shell:
%% ```
%%   rebar3 shell
%%   > erlagent_example:run().
%% '''
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_example).

-export([run/0, trace/1]).

-spec run() -> {ok, binary()} | {error, term()}.
run() ->
    %% Built-in tools are registered automatically at app start, so we just
    %% chat. A trace function prints each step of the loop.
    Prompt = <<"What time is it in UTC, and what is (345 * 12) + 7.5? "
               "Then tell me the weather in San Francisco.">>,
    Opts = #{trace => fun trace/1},
    erlagent:chat(Prompt, Opts).

%% @private pretty-print agent loop events.
trace({request, Iter}) ->
    io:format("[agent] -> LLM (round ~b)~n", [Iter]);
trace({tool_calls, Names}) ->
    io:format("[agent] <- tool calls: ~s~n", [string:join([binary_to_list(N) || N <- Names], ", ")]);
trace({tool_result, Name, Result}) ->
    io:format("[agent] tool ~s => ~s~n", [Name, json:encode(Result)]);
trace({final, _Content}) ->
    io:format("[agent] <- final answer~n").
