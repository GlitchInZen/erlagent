%%%-------------------------------------------------------------------
%% @doc Built-in tool: a safe arithmetic calculator.
%%
%% Evaluates a basic arithmetic expression made of numbers and the
%% operators `+ - * /' plus parentheses. No Erlang functions, variables
%% or atoms are reachable, so this is safe to expose to an LLM.
%% @end
%%%-------------------------------------------------------------------
-module(erlagent_tool_calculator).
-behaviour(erlagent_tool).

-export([name/0, description/0, parameters/0, execute/1]).

name() -> <<"calculator">>.

description() ->
    <<"Evaluate a basic arithmetic expression (numbers and + - * / and "
      "parentheses) and return the numeric result.">>.

parameters() ->
    #{<<"type">> => <<"object">>,
      <<"properties">> =>
          #{<<"expression">> =>
                #{<<"type">> => <<"string">>,
                  <<"description">> => <<"e.g. (345 * 12) + 7.5">>}},
      <<"required">> => [<<"expression">>]}.

execute(#{<<"expression">> := Expr}) when is_binary(Expr) ->
    case eval(binary_to_list(Expr)) of
        {ok, Value} -> #{<<"result">> => Value};
        {error, Reason} -> #{<<"error">> => Reason}
    end;
execute(_) ->
    #{<<"error">> => <<"missing 'expression' argument">>}.

%%%===================================================================
%%% Tokenizer
%%%===================================================================

%% A token is {num, number()} | {op, char()}.
tokenize(String) ->
    tokenize(String, []).

tokenize([], Acc) ->
    {ok, lists:reverse(Acc)};
tokenize([C | Rest], Acc) when C =:= $\s; C =:= $\t; C =:= $\n; C =:= $\r ->
    tokenize(Rest, Acc);
tokenize([C | Rest], Acc) when C =:= $+; C =:= $-; C =:= $*; C =:= $/;
                               C =:= $(; C =:= $) ->
    tokenize(Rest, [{op, C} | Acc]);
tokenize([C | _] = S, Acc) when C >= $0, C =< $9 ->
    {Num, Rest} = take_number(S, []),
    tokenize(Rest, [{num, Num} | Acc]);
tokenize([C | _], _Acc) ->
    {error, <<"unexpected character: ", (<<C>>)/binary>>}.

take_number([C | Rest], Acc) when C >= $0, C =< $9 ->
    take_number(Rest, [C | Acc]);
take_number([$. | Rest], Acc) ->
    take_number(Rest, [$. | Acc]);
take_number(Rest, Acc) ->
    {to_number(lists:reverse(Acc)), Rest}.

to_number(Str) ->
    case string:to_float(Str) of
        {error, no_float} -> list_to_integer(Str);
        {F, _} -> F
    end.

%%%===================================================================
%%% Recursive descent parser / evaluator
%%%===================================================================

%% expr   := term (('+' | '-') term)*
%% term   := factor (('*' | '/') factor)*
%% factor := number | '(' expr ')' | ('+' | '-') factor

eval(String) ->
    case tokenize(String) of
        {ok, Toks} ->
            try parse_expr(Toks) of
                {ok, Value, []} -> {ok, Value};
                {ok, _Value, _Leftover} -> {error, <<"trailing tokens">>};
                {error, _} = E -> E
            catch
                throw:Reason -> {error, Reason}
            end;
        {error, _} = E ->
            E
    end.

parse_expr(Toks) ->
    parse_expr_loop(parse_term(Toks)).

parse_expr_loop({ok, Value, [{op, O} | Rest]}) when O =:= $+; O =:= $- ->
    case parse_term(Rest) of
        {ok, RHS, Rest2} ->
            parse_expr_loop({ok, apply_op(O, Value, RHS), Rest2});
        Error ->
            Error
    end;
parse_expr_loop(Result) ->
    Result.

parse_term(Toks) ->
    parse_term_loop(parse_factor(Toks)).

parse_term_loop({ok, Value, [{op, O} | Rest]}) when O =:= $*; O =:= $/ ->
    case parse_factor(Rest) of
        {ok, RHS, Rest2} ->
            parse_term_loop({ok, apply_op(O, Value, RHS), Rest2});
        Error ->
            Error
    end;
parse_term_loop(Result) ->
    Result.

parse_factor([{num, N} | Rest]) ->
    {ok, N, Rest};
parse_factor([{op, $(} | Rest]) ->
    case parse_expr(Rest) of
        {ok, Value, [{op, $)} | Rest2]} ->
            {ok, Value, Rest2};
        {ok, _Value, _Other} ->
            {error, <<"missing ')'">>};
        Error ->
            Error
    end;
parse_factor([{op, Sign} | Rest]) when Sign =:= $+; Sign =:= $- ->
    case parse_factor(Rest) of
        {ok, Value, Rest2} ->
            {ok, apply_unary(Sign, Value), Rest2};
        Error ->
            Error
    end;
parse_factor([]) ->
    {error, <<"unexpected end of expression">>};
parse_factor([{op, _Unexpected} | _]) ->
    {error, <<"unexpected operator">>}.

apply_op($+, A, B) -> A + B;
apply_op($-, A, B) -> A - B;
apply_op($*, A, B) -> A * B;
apply_op($/, _A, B) when B == 0 -> throw(<<"division by zero">>);
apply_op($/, A, B) -> A / B.

apply_unary($-, V) -> -V;
apply_unary($+, V) -> V.
