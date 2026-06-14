%%%-------------------------------------------------------------------
%% @doc Skill registry and discovery.
%%
%% A "skill" is a catalogue entry that gives the agent specialised
%% instructions for a class of tasks. Each skill lives in a
%% <em>SKILL.md</em> (or <em>SKILLS.md</em>) Markdown file with a small
%% YAML-like frontmatter block:
%%
%% ```
%% ---
%% name: code-review
%% description: How to review a pull request. Use when reviewing code.
%% license: MIT
%% ---
%%
%% # Code Review
%%
%% Detailed instructions the model follows once the skill is loaded.
%% '''
%%
%% Only `name' and `description' are used; other frontmatter keys are kept
%% verbatim in the `meta' field. Parsing is intentionally minimal
%% (single `key: value' lines, no nesting/flow collections) so erlagent
%% needs no external YAML dependency.
%%
%% == How the agent uses skills ==
%%
%% The {@link erlagent_tool_skill} tool exposes a skill's full body to the
%% model on demand. The system prompt only carries a compact catalogue
%% (name + description per skill) produced by {@link catalogue/0};
%% the model calls `read_skill' to pull the instructions it needs.
%%
%% This mirrors {@link erlagent_tools} (gen_server + ETS, read-concurrent)
%% so the two registries are familiar twins.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_skills).

-behaviour(gen_server).

%% API
-export([start_link/0,
         load_dir/1, register/1, unregister/1,
         list/0, names/0, get/1,
         catalogue/0, catalogue/1,
         parse_file/1]).

%% gen_server callbacks
-export([init/1, handle_call/3, handle_cast/2, handle_info/2,
         terminate/2, code_change/3]).

-define(TABLE, ?MODULE).
-define(SERVER, ?MODULE).

%% Filenames recognised as a skill definition (nested or bare).
-define(SKILL_FILES, ["SKILL.md", "SKILLS.md"]).

-define(SKILL_CATALOGUE_HEADER,
    <<"## Skills\n"
      "The following skills provide specialised instructions for specific "
      "tasks. When the user's request matches one, call the `read_skill` "
      "tool with that name to load its full instructions, then follow them:">>).

%%%===================================================================
%%% API
%%%===================================================================

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% Scan a directory for skill files and register each one. Each immediate
%% subdirectory containing a SKILL.md/SKILLS.md is loaded, as is a bare
%% SKILL.md at the directory root (single-file layout). Files that fail to
%% parse are skipped silently; a missing directory is a no-op (not an
%% error) so default setups keep working.
-spec load_dir(file:name()) -> ok | {error, term()}.
load_dir(Dir) ->
    case file:list_dir(Dir) of
        {ok, Entries} ->
            Abs = filename:absname(Dir),
            Paths = skill_roots(Abs, Entries),
            _ = [load_one(P) || P <- Paths],
            ok;
        {error, enoent} ->
            ok;
        {error, _} = E ->
            E
    end.

%% Register a parsed skill map, replacing any existing skill with the same
%% name. Used by {@link load_dir/1} and directly by tests.
-spec register(map()) -> ok | {error, term()}.
register(Skill) when is_map(Skill) ->
    case maps:find(name, Skill) of
        {ok, Name} when is_binary(Name), Name =/= <<>> ->
            gen_server:call(?SERVER, {register, Name, Skill});
        _ ->
            {error, {bad_skill, missing_name}}
    end.

%% Remove a skill by name.
-spec unregister(binary()) -> ok.
unregister(Name) ->
    gen_server:call(?SERVER, {unregister, Name}).

%% All registered skills as sorted `{Name, Description}' pairs.
-spec list() -> [{binary(), binary()}].
list() ->
    Objects = ets:tab2list(?TABLE),
    lists:sort([{N, maps:get(description, S, <<>>)} || {N, S} <- Objects]).

%% Sorted names of all registered skills.
-spec names() -> [binary()].
names() ->
    lists:sort(ets:select(?TABLE, [{{'$1', '_'}, [], ['$1']}])).

%% Look up the stored skill map by name.
-spec get(binary()) -> {ok, map()} | error.
get(Name) ->
    case ets:lookup(?TABLE, Name) of
        [{_, Entry}] -> {ok, Entry};
        [] -> error
    end.

%% System-prompt catalogue block for every registered skill, or `<<>>'
%% when none exist.
-spec catalogue() -> binary().
catalogue() ->
    catalogue(names()).

%% System-prompt catalogue block for a subset of skill names (those not
%% registered are dropped). Returns `<<>>' when the subset is empty or
%% none of the names resolve.
-spec catalogue([binary()]) -> binary().
catalogue([]) ->
    <<>>;
catalogue(Names) ->
    Entries = lists:filtermap(
        fun(N) ->
            case ets:lookup(?TABLE, N) of
                [{_, S}] -> {true, S};
                [] -> false
            end
        end, Names),
    case Entries of
        [] ->
            <<>>;
        _ ->
            Sorted = lists:sort(
                fun(A, B) -> name_of(A) =< name_of(B) end, Entries),
            Lines = [[catalogue_line(E), <<"\n">>] || E <- Sorted],
            iolist_to_binary([?SKILL_CATALOGUE_HEADER, <<"\n\n">>, Lines])
    end.

%% Parse a single SKILL.md file into a skill map:
%% `#{name, description, body, path, dir, meta}'.
%%
%% Returns `{error, {no_frontmatter, Path}}' for files lacking a
%% frontmatter block and `{error, {missing_name, Path}}' when the
%% frontmatter has no `name'. Exposed for testing.
-spec parse_file(file:name()) -> {ok, map()} | {error, term()}.
parse_file(Path) ->
    case file:read_file(Path) of
        {ok, Bin} ->
            parse(Bin, Path);
        {error, _} = E ->
            E
    end.

%%%===================================================================
%%% gen_server callbacks
%%%===================================================================

init([]) ->
    Table = ets:new(?TABLE, [named_table, set, public, {read_concurrency, true}]),
    {ok, #{table => Table}}.

handle_call({register, Name, Stored}, _From, State) ->
    ets:insert(?TABLE, {Name, Stored}),
    {reply, ok, State};
handle_call({unregister, Name}, _From, State) ->
    ets:delete(?TABLE, Name),
    {reply, ok, State};
handle_call(_Request, _From, State) ->
    {reply, {error, unknown_request}, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    case ets:info(?TABLE, name) of
        undefined -> ok;
        _ -> ets:delete(?TABLE)
    end,
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

%%%===================================================================
%%% Discovery
%%%===================================================================

%% Candidate skill file paths under Dir: a SKILL.md in each immediate
%% subdirectory, plus an optional bare SKILL.md at the root.
skill_roots(Dir, Entries) ->
    SubDirs = [filename:join(Dir, E) || E <- Entries,
                                        filelib:is_dir(filename:join(Dir, E))],
    Nested = [filename:join(D, F) || D <- SubDirs,
                                     F <- ?SKILL_FILES,
                                     filelib:is_file(filename:join(D, F))],
    Bare = [filename:join(Dir, F) || F <- ?SKILL_FILES,
                                     filelib:is_file(filename:join(Dir, F))],
    Nested ++ Bare.

load_one(Path) ->
    case parse_file(Path) of
        {ok, Skill} -> register(Skill);
        {error, _Reason} = E -> E
    end.

%%%===================================================================
%%% Parsing
%%%===================================================================

parse(Bin0, Path) ->
    Bin = normalize_newlines(Bin0),
    case split_frontmatter(Bin) of
        none ->
            {error, {no_frontmatter, to_binary(filename:absname(Path))}};
        {Front, Body} ->
            case parse_frontmatter(Front) of
                {ok, Meta} ->
                    build_skill(Meta, Body, Path);
                {error, _} = E ->
                    E
            end
    end.

build_skill(Meta, Body, Path) ->
    AbsPath = to_binary(filename:absname(Path)),
    Dir = to_binary(filename:dirname(filename:absname(Path))),
    case maps:find(<<"name">>, Meta) of
        {ok, Name} when is_binary(Name), Name =/= <<>> ->
            {ok, #{name => Name,
                   description => maps:get(<<"description">>, Meta, <<>>),
                   body => Body,
                   path => AbsPath,
                   dir => Dir,
                   meta => Meta}};
        _ ->
            {error, {missing_name, AbsPath}}
    end.

%% Split leading `---'-delimited frontmatter from the body. Returns
%% `{FrontLines, Body}' when the document opens with a `---' fence that is
%% later closed, otherwise `none'.
split_frontmatter(Bin) ->
    Lines = binary:split(Bin, <<"\n">>, [global]),
    case Lines of
        [First | Rest] ->
            case trim(First) of
                <<"---">> -> collect_frontmatter(Rest, []);
                _ -> none
            end;
        _ ->
            none
    end.

collect_frontmatter([], _Acc) ->
    none;
collect_frontmatter([Line | Rest], Acc) ->
    case trim(Line) of
        <<"---">> ->
            {lists:reverse(Acc), body_from(Rest)};
        _ ->
            collect_frontmatter(Rest, [Line | Acc])
    end.

%% Rejoin the body lines with `\n' (the original separators were consumed
%% by binary:split/3). A trailing newline in the file is preserved as a
%% trailing empty element.
body_from([]) ->
    <<>>;
body_from(Lines) ->
    iolist_to_binary(join_lines(Lines)).

join_lines([L]) ->
    L;
join_lines([L | Rest]) ->
    [L, <<"\n">> | join_lines(Rest)].

%% Parse frontmatter lines into a `#{binary() => binary()}' map. Blank
%% lines and lines without a colon are ignored leniently.
parse_frontmatter(Lines) ->
    parse_front_lines(Lines, #{}).

parse_front_lines([], Acc) ->
    {ok, Acc};
parse_front_lines([Line | Rest], Acc) ->
    case trim(Line) of
        <<>> ->
            parse_front_lines(Rest, Acc);
        Trimmed ->
            %% binary:split/2 splits on the first colon only (no `global').
            case binary:split(Trimmed, <<":">>) of
                [K, V] ->
                    parse_front_lines(Rest, Acc#{trim(K) => trim(V)});
                [_NoColon] ->
                    parse_front_lines(Rest, Acc)
            end
    end.

%%%===================================================================
%%% Catalogue rendering
%%%===================================================================

name_of(S) -> maps:get(name, S, <<>>).

catalogue_line(#{name := N} = S) ->
    D = maps:get(description, S, <<>>),
    <<"- ", N/binary, ": ", D/binary>>.

%%%===================================================================
%%% Small helpers
%%%===================================================================

normalize_newlines(Bin) ->
    binary:replace(Bin, <<"\r\n">>, <<"\n">>, [global]).

to_binary(B) when is_binary(B) -> B;
to_binary(L) when is_list(L) -> iolist_to_binary(L).

%% Trim leading/trailing whitespace from a binary (spaces, tabs, CR, LF).
trim(Bin) when is_binary(Bin) ->
    trim_trailing(trim_leading(Bin)).

trim_leading(<<C, R/binary>>) when C =:= $\s; C =:= $\t; C =:= $\r; C =:= $\n ->
    trim_leading(R);
trim_leading(Bin) ->
    Bin.

trim_trailing(Bin) ->
    trim_trailing(Bin, byte_size(Bin)).

trim_trailing(_Bin, 0) ->
    <<>>;
trim_trailing(Bin, Size) ->
    case binary:at(Bin, Size - 1) of
        C when C =:= $\s; C =:= $\t; C =:= $\r; C =:= $\n ->
            trim_trailing(binary:part(Bin, 0, Size - 1), Size - 1);
        _ ->
            Bin
    end.
