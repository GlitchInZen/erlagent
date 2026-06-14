%%%-------------------------------------------------------------------
%% @doc Unit tests for erlagent_skills (discovery + parser).
%%
%% Uses a temp directory for load_dir tests; the gen_server is started
%% fresh per suite.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_skills_tests).

-include_lib("eunit/include/eunit.hrl").

all_test_() ->
    {setup,
     fun setup/0,
     fun teardown/1,
     [fun parse_file_basic/0,
      fun parse_missing_name/0,
      fun parse_no_frontmatter/0,
      fun parse_description_default/0,
      fun load_dir_discovers/0,
      fun load_dir_missing_is_noop/0,
      fun register_and_get/0,
      fun catalogue_shape/0,
      fun catalogue_subset/0]}.

setup() ->
    {ok, Pid} = erlagent_skills:start_link(),
    Pid.

teardown(Pid) ->
    gen_server:stop(Pid).

%%%===================================================================
%%% Parser
%%%===================================================================

parse_file_basic() ->
    Bin = <<"---\nname: code-review\ndescription: How to review code.\n"
            "license: MIT\n---\n# Code Review\nBody text here.\n">>,
    Path = tmp_path(<<"skill_basic.md">>),
    ok = file:write_file(Path, Bin),
    {ok, Skill} = erlagent_skills:parse_file(Path),
    ?assertEqual(<<"code-review">>, maps:get(name, Skill)),
    ?assertEqual(<<"How to review code.">>, maps:get(description, Skill)),
    ?assertEqual(<<"MIT">>, maps:get(<<"license">>, maps:get(meta, Skill, #{}))),
    ?assertEqual(<<"# Code Review\nBody text here.\n">>, maps:get(body, Skill)),
    ?assert(is_binary(maps:get(path, Skill))),
    ?assert(is_binary(maps:get(dir, Skill))),
    file:delete(Path).

parse_missing_name() ->
    Bin = <<"---\ndescription: no name\n---\nbody\n">>,
    Path = tmp_path(<<"skill_noname.md">>),
    ok = file:write_file(Path, Bin),
    ?assertMatch({error, {missing_name, _}}, erlagent_skills:parse_file(Path)),
    file:delete(Path).

parse_no_frontmatter() ->
    Bin = <<"# Just markdown\nno frontmatter\n">>,
    Path = tmp_path(<<"skill_nofm.md">>),
    ok = file:write_file(Path, Bin),
    ?assertMatch({error, {no_frontmatter, _}}, erlagent_skills:parse_file(Path)),
    file:delete(Path).

parse_description_default() ->
    Bin = <<"---\nname: bare\n---\nbody\n">>,
    Path = tmp_path(<<"skill_bare.md">>),
    ok = file:write_file(Path, Bin),
    {ok, Skill} = erlagent_skills:parse_file(Path),
    ?assertEqual(<<>>, maps:get(description, Skill)),
    ?assertEqual(<<"body\n">>, maps:get(body, Skill)),
    file:delete(Path).

%%%===================================================================
%%% load_dir
%%%===================================================================

load_dir_discovers() ->
    Root = tmp_path(<<"skills_root_", (unique_suffix())/binary>>),
    ok = filelib:ensure_dir(filename:join([Root, "x", ".keep"])),
    ok = write_skill(filename:join([Root, "alpha"]), <<"alpha">>, <<"Alpha skill.">>, <<"alpha body">>),
    ok = write_skill(filename:join([Root, "beta"]), <<"beta">>, <<"Beta skill.">>, <<"beta body">>),
    ok = erlagent_skills:load_dir(Root),
    Names = erlagent_skills:names(),
    ?assert(lists:member(<<"alpha">>, Names)),
    ?assert(lists:member(<<"beta">>, Names)),
    {ok, Got} = erlagent_skills:get(<<"alpha">>),
    ?assertEqual(<<"alpha body\n">>, maps:get(body, Got)),
    ?assert(lists:member({<<"alpha">>, <<"Alpha skill.">>}, erlagent_skills:list())),
    ok = erlagent_skills:unregister(<<"alpha">>),
    ok = erlagent_skills:unregister(<<"beta">>),
    del_tree(Root).

load_dir_missing_is_noop() ->
    Missing = filename:join("/tmp", <<"nope_", (unique_suffix())/binary>>),
    ?assertEqual(ok, erlagent_skills:load_dir(Missing)),
    ?assertEqual([], erlagent_skills:names()).

%%%===================================================================
%%% register / get / list
%%%===================================================================

register_and_get() ->
    ok = erlagent_skills:register(
        #{name => <<"x">>, description => <<"x desc">>, body => <<"b">>}),
    ?assertMatch({ok, #{name := <<"x">>, body := <<"b">>}},
                 erlagent_skills:get(<<"x">>)),
    ?assert(lists:member({<<"x">>, <<"x desc">>}, erlagent_skills:list())),
    ok = erlagent_skills:unregister(<<"x">>),
    ?assertEqual(error, erlagent_skills:get(<<"x">>)).

%%%===================================================================
%%% catalogue
%%%===================================================================

catalogue_shape() ->
    ok = erlagent_skills:register(
        #{name => <<"code-review">>, description => <<"Review a PR.">>, body => <<"b">>}),
    Cat = erlagent_skills:catalogue(),
    ?assert(binary:match(Cat, <<"## Skills">>) =/= nomatch),
    ?assert(binary:match(Cat, <<"- code-review: Review a PR.">>) =/= nomatch),
    ?assert(binary:match(Cat, <<"read_skill">>) =/= nomatch),
    ok = erlagent_skills:unregister(<<"code-review">>).

catalogue_subset() ->
    ok = erlagent_skills:register(#{name => <<"a">>, description => <<"A.">>, body => <<"b">>}),
    ok = erlagent_skills:register(#{name => <<"b">>, description => <<"B.">>, body => <<"b">>}),
    ?assertEqual(<<>>, erlagent_skills:catalogue([])),
    Cat = erlagent_skills:catalogue([<<"a">>]),
    ?assert(binary:match(Cat, <<"- a: A.">>) =/= nomatch),
    ?assert(binary:match(Cat, <<"- b: ">>) =:= nomatch),
    %% Unknown names are simply dropped.
    ?assertEqual(<<>>, erlagent_skills:catalogue([<<"nope">>])),
    ok = erlagent_skills:unregister(<<"a">>),
    ok = erlagent_skills:unregister(<<"b">>).

%%%===================================================================
%%% Helpers
%%%===================================================================

tmp_path(Name) ->
    filename:join("/tmp", Name).

unique_suffix() ->
    integer_to_binary(erlang:unique_integer([positive, monotonic])).

write_skill(Dir, Name, Desc, Body) ->
    ok = filelib:ensure_dir(filename:join(Dir, "SKILL.md")),
    Content = <<"---\nname: ", Name/binary, "\ndescription: ", Desc/binary,
                "\n---\n", Body/binary, "\n">>,
    file:write_file(filename:join(Dir, "SKILL.md"), Content).

%% Recursively delete a file or directory tree.
del_tree(Path) ->
    case file:list_dir(Path) of
        {ok, Entries} ->
            [del_tree(filename:join(Path, E)) || E <- Entries],
            file:del_dir(Path);
        _ ->
            file:delete(Path)
    end.
