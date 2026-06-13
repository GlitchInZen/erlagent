%%%-------------------------------------------------------------------
%% @doc Tests for {@link erlagent_tool_write_file}.
%%
%% The path-resolution logic (the safety-critical part) is tested
%% directly against a synthetic root, and full {@link execute/1}
%% round-trips are exercised against a throwaway temp directory.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tool_write_file_tests).

-include_lib("eunit/include/eunit.hrl").

%%%===================================================================
%%% Pure resolution tests (no filesystem needed)
%%%===================================================================

resolve_test_() ->
    Root = <<"/tmp/erlagent_root">>,
    [fun() -> simple_relative(Root) end,
     fun() -> strips_leading_slash(Root) end,
     fun() -> drops_dot_segments(Root) end,
     fun() -> canonicalizes_safe_dotdot(Root) end,
     fun() -> rejects_escape_dotdot(Root) end,
     fun() -> rejects_root_only(Root) end].

simple_relative(Root) ->
    ?assertEqual({ok, <<"/tmp/erlagent_root/a/b.txt">>, <<"a/b.txt">>},
                 erlagent_tool_write_file:resolve(<<"a/b.txt">>, Root)).

strips_leading_slash(Root) ->
    %% An absolute-looking path is reinterpreted as relative to the root.
    ?assertEqual({ok, <<"/tmp/erlagent_root/x">>, <<"x">>},
                 erlagent_tool_write_file:resolve(<<"/x">>, Root)).

drops_dot_segments(Root) ->
    ?assertEqual({ok, <<"/tmp/erlagent_root/a/b">>, <<"a/b">>},
                 erlagent_tool_write_file:resolve(<<"./a/./b/">>, Root)).

canonicalizes_safe_dotdot(Root) ->
    %% `..' that stays inside the root is canonicalized, not rejected.
    ?assertEqual({ok, <<"/tmp/erlagent_root/a/c.txt">>, <<"a/c.txt">>},
                 erlagent_tool_write_file:resolve(<<"a/sub/../c.txt">>, Root)).

rejects_escape_dotdot(Root) ->
    ?assertEqual({error, <<"path escapes the file workspace">>},
                 erlagent_tool_write_file:resolve(<<"../../etc/passwd">>, Root)),
    ?assertEqual({error, <<"path escapes the file workspace">>},
                 erlagent_tool_write_file:resolve(<<"a/../../../x">>, Root)).

rejects_root_only(Root) ->
    ?assertEqual({error, <<"path is empty">>},
                 erlagent_tool_write_file:resolve(<<"/">>, Root)).

%%%===================================================================
%%% Full round-trip tests against a temp workspace
%%%===================================================================

roundtrip_test_() ->
    {setup,
     fun setup/0,
     fun teardown/1,
     [fun schema_is_function_tool/0,
      fun write_creates_file_and_dirs/0,
      fun write_overwrites_existing/0,
      fun write_confines_to_root/0,
      fun missing_arguments_errors/0]}.

setup() ->
    Base = "/tmp/erlagent_wf_" ++ integer_to_list(erlang:unique_integer([positive])),
    Root = Base ++ "/root",
    ok = file:make_dir(Base),
    ok = file:make_dir(Root),
    application:set_env(erlagent, file_root, Root),
    {Base, Root}.

teardown({Base, _Root}) ->
    application:unset_env(erlagent, file_root),
    os:cmd("rm -rf '" ++ Base ++ "'"),
    ok.

schema_is_function_tool() ->
    S = erlagent_tool:schema(erlagent_tool_write_file),
    ?assertEqual(<<"function">>, maps:get(<<"type">>, S)),
    Inner = maps:get(<<"function">>, S),
    ?assertEqual(<<"write_file">>, maps:get(<<"name">>, Inner)),
    Params = maps:get(<<"parameters">>, Inner),
    ?assertEqual([<<"path">>, <<"content">>], maps:get(<<"required">>, Params)).

write_creates_file_and_dirs() ->
    Result = erlagent_tool_write_file:execute(
        #{<<"path">> => <<"sub/dir/hello.txt">>,
          <<"content">> => <<"hello world">>}),
    ?assertEqual(#{<<"path">> => <<"sub/dir/hello.txt">>, <<"bytes">> => 11},
                 Result),
    ?assertEqual({ok, <<"hello world">>},
                 file:read_file(filename:join(root_env(), <<"sub/dir/hello.txt">>))),
    %% Parent directories were actually created.
    ?assertEqual(true, filelib:is_dir(filename:join(root_env(), <<"sub/dir">>))).

write_overwrites_existing() ->
    erlagent_tool_write_file:execute(
        #{<<"path">> => <<"f.txt">>, <<"content">> => <<"old">>}),
    erlagent_tool_write_file:execute(
        #{<<"path">> => <<"f.txt">>, <<"content">> => <<"new">>}),
    ?assertEqual({ok, <<"new">>}, file:read_file(filename:join(root_env(), <<"f.txt">>))).

write_confines_to_root() ->
    Result = erlagent_tool_write_file:execute(
        #{<<"path">> => <<"../../escaped.txt">>,
          <<"content">> => <<"pwned">>}),
    ?assertMatch(#{<<"error">> := _}, Result),
    %% Nothing written outside the root.
    ?assertEqual(false, filelib:is_regular(filename:join(root_parent_env(), <<"escaped.txt">>))).

missing_arguments_errors() ->
    ?assertMatch(#{<<"error">> := _},
                 erlagent_tool_write_file:execute(#{})),
    ?assertMatch(#{<<"error">> := _},
                 erlagent_tool_write_file:execute(#{<<"path">> => <<"/x">>})),
    ?assertMatch(#{<<"error">> := _},
                 erlagent_tool_write_file:execute(
                     #{<<"path">> => <<>>, <<"content">> => <<"y">>})).

%%%===================================================================
%%% Helpers
%%%===================================================================

root_env() ->
    {ok, Root} = application:get_env(erlagent, file_root),
    Root.

root_parent_env() ->
    filename:dirname(root_env()).
