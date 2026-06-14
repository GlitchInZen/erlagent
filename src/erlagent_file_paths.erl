%%%-------------------------------------------------------------------
%% @doc Shared filesystem-workspace helpers.
%%
%% Both file tools ({@link erlagent_tool_write_file} and
%% {@link erlagent_tool_read_file}) confine access to a single workspace
%% root and resolve user-supplied paths the same way. That logic lives
%% here so the sandbox boundary has exactly one definition.
%%
%% == Workspace root ==
%%
%% The root is the `{file_root, ...}' application env (a binary or list),
%% defaulting to the current working directory at call time. See
%% {@link root/0}.
%%
%% == Path resolution ==
%%
%% The given `path' is interpreted as relative to the root:
%%
%% <ul>
%%   <li>A leading `/` is stripped, so an absolute-looking path like
%%       <em>/tmp/x</em> resolves inside the root, not at the system
%%       root.</li>
%%   <li>`.' and empty segments are ignored.</li>
%%   <li>`..' pops one directory level; a `..' that would climb above the
%%       root is rejected.</li>
%% </ul>
%%
%% {@link resolve/2} returns a canonical absolute path guaranteed to live
%% inside the root, plus the display path relative to the root.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_file_paths).

-export([root/0, resolve/2, reason_to_binary/1]).

%%%===================================================================
%%% API
%%%===================================================================

%% The workspace root: explicit app env, otherwise the current working
%% directory at call time.
-spec root() -> file:name().
root() ->
    case application:get_env(erlagent, file_root) of
        {ok, Dir} when is_binary(Dir); is_list(Dir) -> Dir;
        _ -> file:get_cwd()
    end.

%% Resolve a user-supplied path against the root.
%%
%% Returns:
%%   {ok, AbsPath, RelPath}  — canonical absolute path + relative display
%%   {error, binary()}       — empty path or escape attempt
-spec resolve(Path :: binary(), Root :: file:name()) ->
          {ok, AbsPath :: binary(), RelPath :: binary()} | {error, binary()}.
resolve(Path, Root) ->
    RootAbs = trim_slash(filename:absname(to_binary(Root))),
    Rel = strip_leading_slash(Path),
    case fold_segments(Rel) of
        {ok, []} ->
            {error, <<"path is empty">>};
        {ok, Segs} ->
            Abs = filename:join([RootAbs | Segs]),
            RelOut = iolist_to_binary(join_bin(Segs, <<"/">>)),
            {ok, Abs, RelOut};
        escape ->
            {error, <<"path escapes the file workspace">>}
    end.

%% Render a file:error reason as a compact binary for error maps.
-spec reason_to_binary(term()) -> binary().
reason_to_binary(Reason) when is_atom(Reason) ->
    list_to_binary(atom_to_list(Reason));
reason_to_binary(Reason) ->
    iolist_to_binary(io_lib:format("~w", [Reason])).

%%%===================================================================
%%% Internal
%%%===================================================================

%% Fold raw slash-separated segments into a canonical stack. `..' pops the
%% last pushed segment, or signals `escape' if the stack is already empty.
fold_segments(Rel) ->
    Segs = binary:split(Rel, <<"/">>, [global]),
    fold(Segs, []).

fold([], Acc) ->
    {ok, lists:reverse(Acc)};
fold([<<>> | Rest], Acc) ->
    fold(Rest, Acc);
fold([<<".">> | Rest], Acc) ->
    fold(Rest, Acc);
fold([<<"..">> | Rest], Acc) ->
    case Acc of
        [] -> escape;
        _ -> fold(Rest, tl(Acc))
    end;
fold([Seg | Rest], Acc) ->
    fold(Rest, [Seg | Acc]).

strip_leading_slash(<<"/", Rest/binary>>) ->
    strip_leading_slash(Rest);
strip_leading_slash(Bin) ->
    Bin.

trim_slash(Bin) ->
    case byte_size(Bin) > 1 andalso binary:last(Bin) =:= $/ of
        true -> binary:part(Bin, 0, byte_size(Bin) - 1);
        false -> Bin
    end.

to_binary(B) when is_binary(B) -> B;
to_binary(L) when is_list(L) -> list_to_binary(L).

%% string:join/2 only accepts lists; join binaries manually so segment
%% separators aren't concatenated with `++' (which badarg's on binaries).
join_bin([], _Sep) -> [];
join_bin([S], _Sep) -> [S];
join_bin([S | Rest], Sep) -> [S, Sep | join_bin(Rest, Sep)].
