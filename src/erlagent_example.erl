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
%%
%% `trace => true' turns on the built-in verbose printer, which shows the
%% full conversation with the model, every tool call (args + result), and
%% the final answer as they happen.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_example).

-export([run/0]).

-spec run() -> {ok, binary()} | {error, term()}.
run() ->
    %% Built-in tools are registered automatically at app start, so we just
    %% chat. `trace => true' prints each step of the loop as it happens.
    Prompt = <<"What time is it in UTC, and what is (345 * 12) + 7.5? "
               "Then tell me the weather in San Francisco.">>,
    Opts = #{trace => true},
    erlagent:chat(Prompt, Opts).
