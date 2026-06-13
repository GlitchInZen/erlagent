%%%-------------------------------------------------------------------
%% @doc Unit tests for {@link erlagent_ollama} resolution logic (no network).
%%
%% The HTTP path delegates to {@link erlagent_openai}, which is exercised
%% elsewhere; here we only verify that Ollama defaults and overrides resolve
%% correctly across options, app env and environment variables.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_ollama_tests).

-include_lib("eunit/include/eunit.hrl").

%%%===================================================================
%%% Suite: each test runs against a clean environment.
%%%===================================================================

all_test_() ->
    {setup,
     fun setup/0,
     fun teardown/1,
     [fun base_url_defaults/0,
      fun base_url_option_wins/0,
      fun base_url_app_env/0,
      fun base_url_ollama_host/0,
      fun model_defaults/0,
      fun model_option_wins/0,
      fun model_app_env/0,
      fun api_key_defaults_empty/0,
      fun api_key_option/0]}.

setup() ->
    Saved = [{env, os:getenv("OLLAMA_HOST")},
             {model_env, os:getenv("OLLAMA_MODEL")}],
    os:unsetenv("OLLAMA_HOST"),
    os:unsetenv("OLLAMA_MODEL"),
    application:unset_env(erlagent, ollama_base_url),
    application:unset_env(erlagent, ollama_model),
    application:unset_env(erlagent, ollama_api_key),
    Saved.

teardown(Saved) ->
    restore_env("OLLAMA_HOST", proplists:get_value(env, Saved)),
    restore_env("OLLAMA_MODEL", proplists:get_value(model_env, Saved)),
    application:unset_env(erlagent, ollama_base_url),
    application:unset_env(erlagent, ollama_model),
    application:unset_env(erlagent, ollama_api_key),
    ok.

restore_env(_Name, false) -> os:unsetenv(_Name);
restore_env(Name, Value) -> os:putenv(Name, Value).

%%%===================================================================
%%% base_url
%%%===================================================================

base_url_defaults() ->
    ?assertEqual(<<"http://localhost:11434/v1">>,
                 erlagent_ollama:resolve_base_url(#{})).

base_url_option_wins() ->
    ?assertEqual(<<"https://ollama.example.com/v1">>,
                 erlagent_ollama:resolve_base_url(
                     #{base_url => <<"https://ollama.example.com/v1">>})).

base_url_app_env() ->
    application:set_env(erlagent, ollama_base_url, <<"http://env-host:11434/v1">>),
    ?assertEqual(<<"http://env-host:11434/v1">>,
                 erlagent_ollama:resolve_base_url(#{})),
    application:unset_env(erlagent, ollama_base_url).

base_url_ollama_host() ->
    %% Plain host:port gets a scheme and a /v1 suffix.
    os:putenv("OLLAMA_HOST", "127.0.0.1:11434"),
    ?assertEqual(<<"http://127.0.0.1:11434/v1">>,
                 erlagent_ollama:resolve_base_url(#{})),
    %% Already has scheme + /v1 -> unchanged.
    os:putenv("OLLAMA_HOST", "https://ollama.example.com/v1"),
    ?assertEqual(<<"https://ollama.example.com/v1">>,
                 erlagent_ollama:resolve_base_url(#{})),
    os:putenv("OLLAMA_HOST", "http://localhost:11434"),
    ?assertEqual(<<"http://localhost:11434/v1">>,
                 erlagent_ollama:resolve_base_url(#{})).

%%%===================================================================
%%% model
%%%===================================================================

model_defaults() ->
    ?assertEqual(<<"llama3.1">>, erlagent_ollama:resolve_model(#{})).

model_option_wins() ->
    ?assertEqual(<<"qwen2.5">>,
                 erlagent_ollama:resolve_model(#{model => <<"qwen2.5">>})).

model_app_env() ->
    application:set_env(erlagent, ollama_model, <<"mistral">>),
    ?assertEqual(<<"mistral">>, erlagent_ollama:resolve_model(#{})),
    application:unset_env(erlagent, ollama_model).

%%%===================================================================
%%% api_key
%%%===================================================================

api_key_defaults_empty() ->
    ?assertEqual(<<>>, erlagent_ollama:resolve_api_key(#{})).

api_key_option() ->
    ?assertEqual(<<"secret">>,
                 erlagent_ollama:resolve_api_key(#{api_key => <<"secret">>})).
