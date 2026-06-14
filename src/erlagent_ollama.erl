%%%-------------------------------------------------------------------
%% @doc Ollama LLM client (local or remote).
%%
%% A thin specialization of {@link erlagent_openai} for
%% [Ollama](https://ollama.com). Ollama ships an OpenAI-compatible
%% `/v1/chat/completions' endpoint, so this module only customises the
%% defaults and then delegates the request to the OpenAI client — the agent
%% loop therefore works unchanged with either backend.
%%
%% Select it with the `provider' option (see {@link erlagent_agent}) or the
%% `{provider, ollama}' application env. It exposes the same `chat/3'
%% contract as {@link erlagent_openai:chat/3}.
%%
%% Ollama needs no API key for a local server; the `Authorization' header is
%% only sent when a key is explicitly configured for Ollama.
%%
%% == Resolution order (first value wins) ==
%%
%% `base_url':
%% <ol>
%%   <li>`base_url' option</li>
%%   <li>`{ollama_base_url, ...}' app env</li>
%%   <li>`OLLAMA_HOST' env var (a missing scheme and `/v1' suffix are added)</li>
%%   <li>`http://localhost:11434/v1' (default)</li>
%% </ol>
%%
%% `model':
%% <ol>
%%   <li>`model' option</li>
%%   <li>`{ollama_model, ...}' app env</li>
%%   <li>`OLLAMA_MODEL' env var</li>
%%   <li>`llama3.1' (default — make sure it is `ollama pull'ed)</li>
%% </ol>
%%
%% `api_key' (optional, for authenticated remote servers):
%% <ol>
%%   <li>`api_key' option</li>
%%   <li>`{ollama_api_key, ...}' app env</li>
%%   <li>none (no `Authorization' header)</li>
%% </ol>
%%
%% == Examples ==
%%
%% ```
%% %% Local Ollama with the default model:
%% erlagent:chat(<<"hello">>, #{provider => ollama}).
%%
%% %% Remote Ollama with a specific model:
%% erlagent:chat(<<"hello">>,
%%               #{provider => ollama,
%%                 base_url => <<"https://ollama.example.com/v1">>,
%%                 model => <<"qwen2.5">>}).
%% '''
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_ollama).

-export([chat/3]).
%% Exposed for testing / introspection.
-export([resolve_base_url/1, resolve_model/1, resolve_api_key/1]).

-define(DEFAULT_BASE_URL, <<"http://localhost:11434/v1">>).
-define(DEFAULT_MODEL, <<"llama3.1">>).

%% @doc Send a chat completion request to an Ollama server.
%%
%% Same contract as {@link erlagent_openai:chat/3}: returns
%% `{ok, AssistantMessage, FinishReason, Usage}' on success, where
%% `AssistantMessage' may contain `<<"tool_calls">'. Ollama defaults for
%% `base_url', `model' and `api_key' are applied, then the request is
%% delegated to the OpenAI-compatible client.
-spec chat([map()], [map()] | undefined, map()) ->
    {ok, map(), binary(), map() | undefined} | {error, term()}.
chat(Messages, ToolSchemas, Opts) ->
    Opts1 = Opts#{base_url => resolve_base_url(Opts),
                  model => resolve_model(Opts),
                  api_key => resolve_api_key(Opts)},
    erlagent_openai:chat(Messages, ToolSchemas, Opts1).

%% @doc Resolve the Ollama base URL from options, app env, `OLLAMA_HOST' or
%% the default. Exposed for testing.
-spec resolve_base_url(map()) -> binary().
resolve_base_url(Opts) ->
    case maps:find(base_url, Opts) of
        {ok, Url} ->
            Url;
        error ->
            case application:get_env(erlagent, ollama_base_url) of
                {ok, Url} ->
                    Url;
                undefined ->
                    case os:getenv("OLLAMA_HOST") of
                        false -> ?DEFAULT_BASE_URL;
                        Host -> normalize_host(list_to_binary(Host))
                    end
            end
    end.

%% @doc Resolve the Ollama model id from options, app env, `OLLAMA_MODEL' or
%% the default. Exposed for testing.
-spec resolve_model(map()) -> binary().
resolve_model(Opts) ->
    case maps:find(model, Opts) of
        {ok, Model} ->
            Model;
        error ->
            case application:get_env(erlagent, ollama_model) of
                {ok, Model} ->
                    Model;
                undefined ->
                    case os:getenv("OLLAMA_MODEL") of
                        false -> ?DEFAULT_MODEL;
                        Model -> list_to_binary(Model)
                    end
            end
    end.

%% @doc Resolve the Ollama API key from options or app env. Returns the empty
%% binary when none is configured, which causes the client to omit the
%% `Authorization' header. Exposed for testing.
-spec resolve_api_key(map()) -> binary().
resolve_api_key(Opts) ->
    case maps:find(api_key, Opts) of
        {ok, Key} when is_binary(Key) ->
            Key;
        {ok, Key} when is_list(Key) ->
            list_to_binary(Key);
        error ->
            case application:get_env(erlagent, ollama_api_key) of
                {ok, Key} when is_binary(Key) -> Key;
                {ok, Key} when is_list(Key) -> list_to_binary(Key);
                undefined -> <<>>
            end
    end.

%%%===================================================================
%%% Internal
%%%===================================================================

%% Build a usable base URL from an OLLAMA_HOST value: ensure it has a
%% scheme and a trailing "/v1".
-spec normalize_host(binary()) -> binary().
normalize_host(Host) ->
    ensure_v1(ensure_scheme(Host)).

ensure_scheme(Host) ->
    case has_scheme(Host) of
        true -> Host;
        false -> <<"http://", Host/binary>>
    end.

has_scheme(Host) ->
    binary:match(Host, <<"://">>) =/= nomatch.

%% Append "/v1" unless the URL already ends with it.
ensure_v1(Url) ->
    case binary:longest_common_suffix([Url, <<"/v1">>]) =:= byte_size(<<"/v1">>) of
        true -> Url;
        false -> <<Url/binary, "/v1">>
    end.
