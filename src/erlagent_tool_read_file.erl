%%%-------------------------------------------------------------------
%% @doc Built-in tool: read a file from the local filesystem.
%%
%% The read counterpart to {@link erlagent_tool_write_file}: reads a file
%% from the configured workspace and returns its bytes. Paths are sandboxed
%% <em>exactly</em> like writes (see {@link erlagent_file_paths}) — the
%% model cannot read outside the workspace root.
%%
%% Large reads are capped to keep the response out of the model's context
%% window. The cap is the `{read_max_bytes, ...}' application env (default
%% 256000 bytes); when a file is longer, the first `MaxBytes' bytes are
%% returned and `<<"truncated">>' is `true'. Only as many bytes as the cap
%% are ever read from disk, so a huge file cannot exhaust memory.
%%
%% On success returns a map shaped like
%%   `#{<<"path">> => binary(), <<"content">> => binary(),
%%      <<"bytes">> => integer(), <<"truncated">> => boolean()}',
%% and on failure `#{<<"error">> => binary()}'. Missing files yield
%% `<<"enoent">>'; directories yield `<<"eisdir">>'.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tool_read_file).
-behaviour(erlagent_tool).

-export([name/0, description/0, parameters/0, execute/1]).

-include_lib("kernel/include/file.hrl").

%% Default cap on the number of bytes returned in a single read.
-define(DEFAULT_MAX_BYTES, 256000).

name() -> <<"read_file">>.

description() ->
    <<"Read a file from the local filesystem workspace and return its text "
      "content. The path is relative to the configured workspace. Very "
      "large files are truncated to a safe size.">>.

parameters() ->
    #{<<"type">> => <<"object">>,
      <<"properties">> =>
          #{<<"path">> =>
                #{<<"type">> => <<"string">>,
                  <<"description">> => <<"File path relative to the "
                                         "workspace, e.g. \"notes/idea.txt\".">>}},
      <<"required">> => [<<"path">>]}.

execute(#{<<"path">> := Path}) when is_binary(Path), Path =/= <<>> ->
    do_read(Path);
execute(_Args) ->
    #{<<"error">> => <<"'path' (non-empty string) is a required argument">>}.

%%%===================================================================
%%% Internal
%%%===================================================================

do_read(Path) ->
    case erlagent_file_paths:resolve(Path, erlagent_file_paths:root()) of
        {ok, AbsPath, RelPath} ->
            read_resolved(AbsPath, RelPath);
        {error, Reason} ->
            #{<<"error">> => Reason}
    end.

%% Stat first so we can report `eisdir'/`enoent' cleanly and read at most
%% `Max' bytes from the handle (memory-bounded). Symlinks are followed,
%% matching {@link erlagent_tool_write_file}'s behaviour.
read_resolved(AbsPath, RelPath) ->
    case file:read_file_info(AbsPath) of
        {ok, #file_info{type = directory}} ->
            #{<<"error">> => <<"eisdir">>};
        {ok, #file_info{type = regular, size = Size}} ->
            open_and_read(AbsPath, RelPath, Size);
        {ok, #file_info{}} ->
            #{<<"error">> => <<"not a regular file">>};
        {error, Reason} ->
            #{<<"error">> => erlagent_file_paths:reason_to_binary(Reason)}
    end.

open_and_read(_AbsPath, RelPath, 0) ->
    #{<<"path">> => RelPath,
      <<"content">> => <<>>,
      <<"bytes">> => 0,
      <<"truncated">> => false};
open_and_read(AbsPath, RelPath, Size) ->
    Max = max_bytes(),
    ToRead = erlang:min(Size, Max),
    case file:open(AbsPath, [read, binary, raw]) of
        {ok, Io} ->
            Result = case file:read(Io, ToRead) of
                {ok, Data} ->
                    #{<<"path">> => RelPath,
                      <<"content">> => Data,
                      <<"bytes">> => byte_size(Data),
                      <<"truncated">> => Size > Max};
                eof ->
                    %% File became empty between stat and read.
                    #{<<"path">> => RelPath,
                      <<"content">> => <<>>,
                      <<"bytes">> => 0,
                      <<"truncated">> => false};
                {error, Reason} ->
                    #{<<"error">> => erlagent_file_paths:reason_to_binary(Reason)}
            end,
            ok = file:close(Io),
            Result;
        {error, Reason} ->
            #{<<"error">> => erlagent_file_paths:reason_to_binary(Reason)}
    end.

%% Cap on a single read: explicit app env, otherwise the default.
max_bytes() ->
    case application:get_env(erlagent, read_max_bytes) of
        {ok, N} when is_integer(N), N > 0 -> N;
        _ -> ?DEFAULT_MAX_BYTES
    end.
