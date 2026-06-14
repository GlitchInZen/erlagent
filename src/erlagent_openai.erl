%%%-------------------------------------------------------------------
%% @doc OpenAI Chat Completions client.
%%
%% A thin, dependency-free client over the `/chat/completions' endpoint
%% using OTP's built-in {@link //inets/httpc} and the {@link json} module.
%%
%% Configuration (resolved per call, first value wins):
%% <ul>
%%   <li>Opts map</li>
%%   <li>application env (`erlagent' app)</li>
%%   <li>`OPENAI_API_KEY' environment variable</li>
%% </ul>
%%
%% Keys: `model', `api_key', `base_url', `temperature', `max_tokens'.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_openai).

-export([chat/3]).

-define(DEFAULT_MODEL, <<"gpt-4o-mini">>).
-define(DEFAULT_BASE_URL, <<"https://api.openai.com/v1">>).
-define(DEFAULT_TIMEOUT, 60_000).

-type body() :: binary().

%% @doc Send a chat completion request.
%%
%% `Messages' is a list of OpenAI-shaped message maps (binary keys),
%% `ToolSchemas' is the value of the `tools' field (list of maps), and
%% `Opts' carries request options.
%%
%% Returns `{ok, AssistantMessage, FinishReason, Usage}' on success, where
%% `AssistantMessage' is the decoded message map (it may contain
%% `<<"tool_calls">>'), and `Usage' is the `usage' object echoed by the
%% server (token counts) or `undefined' when the server omits it. On
%% failure returns `{error, term()}'.
-spec chat([map()], [map()] | undefined, map()) ->
    {ok, map(), binary(), map() | undefined} | {error, term()}.
chat(Messages, ToolSchemas, Opts) ->
    ok = ensure_inets(),
    Url = <<(resolve(base_url, Opts, ?DEFAULT_BASE_URL))/binary,
            "/chat/completions">>,
    Body = body(Messages, ToolSchemas, Opts),
    Headers = headers(Opts),
    HttpOpts = http_options(),
    Options = [{body_format, binary}],
    Request = {Url, Headers, "application/json", Body},
    case httpc:request(post, Request, HttpOpts, Options) of
        {ok, {{_, 200, _}, _, RespBody}} ->
            decode_choice(RespBody);
        {ok, {{_, Status, _}, _, RespBody}} ->
            {error, {http, Status, RespBody}};
        {error, Reason} ->
            {error, {request_failed, Reason}}
    end.

%%%===================================================================
%%% Internal
%%%===================================================================

body(Messages, ToolSchemas, Opts) ->
    Base = #{<<"model">> => resolve(model, Opts, ?DEFAULT_MODEL),
             <<"messages">> => Messages},
    WithTemp = maybe_put(temperature, Base, Opts),
    WithTokens = maybe_put(max_tokens, WithTemp, Opts),
    WithTools = case ToolSchemas of
                    undefined -> WithTokens;
                    [] -> WithTokens;
                    _ -> WithTokens#{<<"tools">> => ToolSchemas}
                end,
    json:encode(WithTools).

%% Request headers: always send JSON; only send Authorization when a key
%% is configured (e.g. local Ollama needs none). httpc requires header
%% names and values to be strings (binaries yield {headers_error,
%% invalid_field}), so values are converted to lists here.
headers(Opts) ->
    Base = [{"content-type", "application/json"}],
    case api_key(Opts) of
        <<>> -> Base;
        Key -> [{"authorization", binary_to_list(<<"Bearer ", Key/binary>>)} | Base]
    end.

%% Add a key from Opts into the body only if present.
maybe_put(Key, Map, Opts) ->
    case maps:find(Key, Opts) of
        {ok, Value} -> Map#{atom_to_binary(Key) => Value};
        error -> Map
    end.

%% Resolve a configuration key from Opts, then application env.
-spec resolve(atom(), map(), term()) -> term().
resolve(Key, Opts, Default) ->
    case maps:find(Key, Opts) of
        {ok, Value} -> Value;
        error -> application:get_env(erlagent, Key, Default)
    end.

api_key(Opts) ->
    case maps:find(api_key, Opts) of
        {ok, Key} when is_binary(Key) -> Key;
        {ok, Key} when is_list(Key) -> list_to_binary(Key);
        error ->
            case application:get_env(erlagent, api_key) of
                {ok, Key} when is_binary(Key) -> Key;
                {ok, Key} when is_list(Key) -> list_to_binary(Key);
                undefined ->
                    case os:getenv("OPENAI_API_KEY") of
                        false -> <<"">>;
                        Key -> list_to_binary(Key)
                    end
            end
    end.

decode_choice(RespBody) ->
    try
        Json = json:decode(RespBody),
        case Json of
            #{<<"error">> := Error} ->
                {error, {api_error, Error}};
            #{<<"choices">> := [Choice | _]} ->
                #{<<"message">> := Message} = Choice,
                FinishReason = maps:get(<<"finish_reason">>, Choice, null),
                %% Token counts when the server echoes them (OpenAI/vLLM do;
                %% some servers omit usage, so default to `undefined').
                Usage = maps:get(<<"usage">>, Json, undefined),
                {ok, Message, FinishReason, Usage};
            Other ->
                {error, {unexpected_response, Other}}
        end
    catch
        error:_ -> {error, {bad_json, RespBody}}
    end.

%% TLS options: verify peer using the OS trust store (no extra deps).
http_options() ->
    [{timeout, ?DEFAULT_TIMEOUT},
     {ssl, [{verify, verify_peer},
            {cacerts, public_key:cacerts_get()},
            {versions, ['tlsv1.2', 'tlsv1.3']}]}].

ensure_inets() ->
    case application:ensure_all_started(inets) of
        {ok, _} -> ok;
        {error, {already_started, inets}} -> ok;
        {error, _} = E -> E
    end.
