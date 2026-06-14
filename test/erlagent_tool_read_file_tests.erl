%%%-------------------------------------------------------------------
%% @doc Tests for {@link erlagent_tool_read_file}.
%%
%% Mirrors the {@link erlagent_tool_write_file} test layout: full
%% {@link execute/1} round-trips against a throwaway temp workspace. The
%% path-resolution rules (the safety-critical part) are shared with
%% {@link erlagent_file_paths} and already covered by the write_file
%% tests, so they are not duplicated here.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tool_read_file_tests).

-include_lib("eunit/include/eunit.hrl").

%%%===================================================================
%%% Full round-trip tests against a temp workspace
%%%===================================================================

roundtrip_test_() ->
    {setup,
     fun setup/0,
     fun teardown/1,
     [fun schema_is_function_tool/0,
      fun read_returns_content/0,
      fun read_empty_file/0,
      fun read_creates_dirs_then_reads/0,
      fun read_missing_file_errors/0,
      fun read_directory_errors/0,
      fun read_confines_to_root/0,
      fun read_truncates_large_file/0,
      fun missing_arguments_errors/0]}.

setup() ->
    Base = "/tmp/erlagent_rf_" ++ integer_to_list(erlang:unique_integer([positive])),
    Root = Base ++ "/root",
    ok = file:make_dir(Base),
    ok = file:make_dir(Root),
    application:set_env(erlagent, file_root, Root),
    application:unset_env(erlagent, read_max_bytes),
    {Base, Root}.

teardown({Base, _Root}) ->
    application:unset_env(erlagent, file_root),
    application:unset_env(erlagent, read_max_bytes),
    os:cmd("rm -rf '" ++ Base ++ "'"),
    ok.

schema_is_function_tool() ->
    S = erlagent_tool:schema(erlagent_tool_read_file),
    ?assertEqual(<<"function">>, maps:get(<<"type">>, S)),
    Inner = maps:get(<<"function">>, S),
    ?assertEqual(<<"read_file">>, maps:get(<<"name">>, Inner)),
    Params = maps:get(<<"parameters">>, Inner),
    ?assertEqual([<<"path">>], maps:get(<<"required">>, Params)).

read_returns_content() ->
    ok = file:write_file(filename:join(root_env(), <<"hello.txt">>), <<"hello world">>),
    Result = erlagent_tool_read_file:execute(#{<<"path">> => <<"hello.txt">>}),
    ?assertEqual(#{<<"path">> => <<"hello.txt">>,
                   <<"content">> => <<"hello world">>,
                   <<"bytes">> => 11,
                   <<"truncated">> => false},
                 Result).

read_empty_file() ->
    ok = file:write_file(filename:join(root_env(), <<"empty.txt">>), <<>>),
    Result = erlagent_tool_read_file:execute(#{<<"path">> => <<"empty.txt">>}),
    ?assertEqual(#{<<"path">> => <<"empty.txt">>,
                   <<"content">> => <<>>,
                   <<"bytes">> => 0,
                   <<"truncated">> => false},
                 Result).

read_creates_dirs_then_reads() ->
    %% A nested path written by the sibling write tool reads back here.
    erlagent_tool_write_file:execute(
        #{<<"path">> => <<"sub/dir/note.txt">>,
          <<"content">> => <<"atoms fold softly">>}),
    Result = erlagent_tool_read_file:execute(#{<<"path">> => <<"sub/dir/note.txt">>}),
    ?assertEqual(#{<<"path">> => <<"sub/dir/note.txt">>,
                   <<"content">> => <<"atoms fold softly">>,
                   <<"bytes">> => 17,
                   <<"truncated">> => false},
                 Result).

read_missing_file_errors() ->
    Result = erlagent_tool_read_file:execute(#{<<"path">> => <<"nope.txt">>}),
    ?assertEqual(#{<<"error">> => <<"enoent">>}, Result).

read_directory_errors() ->
    ok = file:make_dir(filename:join(root_env(), <<"a_dir">>)),
    Result = erlagent_tool_read_file:execute(#{<<"path">> => <<"a_dir">>}),
    ?assertEqual(#{<<"error">> => <<"eisdir">>}, Result).

read_confines_to_root() ->
    %% Place a file just outside the root that the tool must not reach.
    ok = file:write_file(filename:join(root_parent_env(), <<"secret.txt">>),
                         <<"top secret">>),
    Result = erlagent_tool_read_file:execute(#{<<"path">> => <<"../secret.txt">>}),
    ?assertMatch(#{<<"error">> := _}, Result),
    %% Same for a deeper escape attempt.
    ?assertMatch(#{<<"error">> := _},
                 erlagent_tool_read_file:execute(
                     #{<<"path">> => <<"a/../../../secret.txt">>})).

read_truncates_large_file() ->
    application:set_env(erlagent, read_max_bytes, 8),
    ok = file:write_file(filename:join(root_env(), <<"big.txt">>),
                         <<"ABCDEFGHIJKLMNOPQRSTUVWXYZ">>),
    Result = erlagent_tool_read_file:execute(#{<<"path">> => <<"big.txt">>}),
    ?assertEqual(#{<<"path">> => <<"big.txt">>,
                   <<"content">> => <<"ABCDEFGH">>,
                   <<"bytes">> => 8,
                   <<"truncated">> => true},
                 Result).

missing_arguments_errors() ->
    ?assertMatch(#{<<"error">> := _},
                 erlagent_tool_read_file:execute(#{})),
    ?assertMatch(#{<<"error">> := _},
                 erlagent_tool_read_file:execute(#{<<"path">> => <<>>})),
    ?assertMatch(#{<<"error">> := _},
                 erlagent_tool_read_file:execute(#{<<"other">> => <<"x">>})).

%%%===================================================================
%%% Helpers
%%%===================================================================

root_env() ->
    {ok, Root} = application:get_env(erlagent, file_root),
    Root.

root_parent_env() ->
    filename:dirname(root_env()).
