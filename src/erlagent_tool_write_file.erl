%%%-------------------------------------------------------------------
%% @doc Built-in tool: write a file on the local filesystem.
%%
%% Creates or overwrites a file with the given text content. Parent
%% directories are created automatically when missing. This covers the
%% "create / write / save" operations in a single call.
%%
%% == Sandboxing ==
%%
%% <strong>Paths are confined to a root directory</strong> so the model
%% cannot clobber arbitrary system files. The root is the `{file_root, ...}'
%% application env, defaulting to the current working directory at the time
%% of the call. The given `path' is interpreted as relative to the root:
%%
%% <ul>
%%   <li>A leading `/` is stripped, so an absolute-looking path like
%%       <em>/tmp/x</em> is written inside the root, not at the system
%%       root.</li>
%%   <li>`.' and empty segments are ignored.</li>
%%   <li>`..' pops one directory level; a `..' that would climb above the
%%       root is rejected (no file is written).</li>
%% </ul>
%%
%% Set `{file_root, "/some/workspace"}' in `config/sys.config' to confine
%% writes to a dedicated directory — recommended, since the agent runs
%% whatever the model requests.
%%
%% On success returns a map shaped like
%%   `#{<<"path">> => binary(), <<"bytes">> => integer()}',
%% and on failure `#{<<"error">> => binary()}'.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tool_write_file).
-behaviour(erlagent_tool).

-export([name/0, description/0, parameters/0, execute/1]).
%% Exposed for testing.
-export([resolve/2]).

name() -> <<"write_file">>.

description() ->
    <<"Create or overwrite a file on the local filesystem with the given "
      "text content. Parent directories are created automatically. The "
      "path is relative to the configured file workspace.">>.

parameters() ->
    #{<<"type">> => <<"object">>,
      <<"properties">> =>
          #{<<"path">> =>
                #{<<"type">> => <<"string">>,
                  <<"description">> => <<"File path relative to the "
                                         "workspace, e.g. \"notes/idea.txt\".">>},
            <<"content">> =>
                #{<<"type">> => <<"string">>,
                  <<"description">> => <<"The full text content to write.">>}},
      <<"required">> => [<<"path">>, <<"content">>]}.

execute(#{<<"path">> := Path, <<"content">> := Content})
  when is_binary(Path), Path =/= <<>>, is_binary(Content) ->
    do_write(Path, Content);
execute(_Args) ->
    #{<<"error">> => <<"'path' (non-empty string) and 'content' (string) "
                       "are required arguments">>}.

%%%===================================================================
%%% Internal
%%%===================================================================

do_write(Path, Content) ->
    Root = root(),
    case resolve(Path, Root) of
        {ok, AbsPath, RelPath} ->
            case filelib:ensure_dir(AbsPath) of
                ok ->
                    case file:write_file(AbsPath, Content) of
                        ok ->
                            #{<<"path">> => RelPath,
                              <<"bytes">> => byte_size(Content)};
                        {error, Reason} ->
                            #{<<"error">> => reason_to_binary(Reason)}
                    end;
                {error, Reason} ->
                    #{<<"error">> => reason_to_binary(Reason)}
            end;
        {error, Reason} ->
            #{<<"error">> => Reason}
    end.

%% The workspace root: explicit app env, otherwise the current working
%% directory at call time.
root() ->
    case application:get_env(erlagent, file_root) of
        {ok, Dir} when is_binary(Dir); is_list(Dir) -> Dir;
        _ -> file:get_cwd()
    end.

%% Resolve a user-supplied path against the root.
%%
%% The path is treated as relative to Root: a leading '/' is stripped, '.'
%% and empty segments are dropped, and '..' pops a level — but a '..' that
%% would climb above the root is rejected. The returned absolute path is
%% therefore guaranteed to live inside Root.
%%
%% Returns:
%%   {ok, AbsPath, RelPath}  — canonical absolute path + relative display
%%   {error, binary()}       — empty path or escape attempt
-spec resolve(binary(), file:name()) -> {ok, binary(), binary()} | {error, binary()}.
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

%% Render a file:error reason as a compact binary for the error map.
reason_to_binary(Reason) when is_atom(Reason) ->
    list_to_binary(atom_to_list(Reason));
reason_to_binary(Reason) ->
    iolist_to_binary(io_lib:format("~w", [Reason])).
