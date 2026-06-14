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
%% cannot clobber arbitrary system files. Path resolution and the workspace
%% root are shared with {@link erlagent_tool_read_file} via
%% {@link erlagent_file_paths} (see that module for the full rules). In
%% short: a leading `/` is ignored, `.' and empty segments are dropped, and
%% a `..' that would climb above the root is rejected.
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
    case resolve(Path, erlagent_file_paths:root()) of
        {ok, AbsPath, RelPath} ->
            case filelib:ensure_dir(AbsPath) of
                ok ->
                    case file:write_file(AbsPath, Content) of
                        ok ->
                            #{<<"path">> => RelPath,
                              <<"bytes">> => byte_size(Content)};
                        {error, Reason} ->
                            #{<<"error">> => erlagent_file_paths:reason_to_binary(Reason)}
                    end;
                {error, Reason} ->
                    #{<<"error">> => erlagent_file_paths:reason_to_binary(Reason)}
            end;
        {error, Reason} ->
            #{<<"error">> => Reason}
    end.

%% Delegated to {@link erlagent_file_paths} so the sandbox boundary has a
%% single definition shared with {@link erlagent_tool_read_file}. Kept (and
%% exported) so existing tests and callers keep working unchanged.
-spec resolve(Path :: binary(), Root :: file:name()) ->
          {ok, AbsPath :: binary(), RelPath :: binary()} | {error, binary()}.
resolve(Path, Root) ->
    erlagent_file_paths:resolve(Path, Root).
