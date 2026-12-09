%% Handler gen_event para `erl_signal_server`: intercepta SIGTERM e SIGINT
%% para que a Amélie encerre `mist`, o supervisor principal e `inets` de forma
%% ordenada antes de chamar `init:stop(0)`.
-module(amelie_sinal).
-behaviour(gen_event).

-export([
    init/1,
    handle_event/2,
    handle_call/2,
    handle_info/2,
    terminate/2,
    code_change/3
]).

init({Alvo, _ArgsAntigos}) when is_pid(Alvo) ->
    {ok, #{alvo => Alvo, encerrando => false}};
init(Alvo) when is_pid(Alvo) ->
    {ok, #{alvo => Alvo, encerrando => false}}.

handle_event(Sinal, #{alvo := Alvo, encerrando := false} = Estado)
  when Sinal =:= sigterm; Sinal =:= sigint ->
    Alvo ! {sinal_encerramento, Sinal},
    {ok, Estado#{encerrando := true}};
handle_event(Sinal, #{encerrando := true} = Estado)
  when Sinal =:= sigterm; Sinal =:= sigint ->
    {ok, Estado};
handle_event(sigquit, Estado) ->
    erlang:halt(),
    {ok, Estado};
handle_event(_Outro, Estado) ->
    {ok, Estado}.

handle_call(_Req, Estado) ->
    {ok, ok, Estado}.

handle_info(_Info, Estado) ->
    {ok, Estado}.

terminate(_Reason, _Estado) ->
    ok.

code_change(_OldVsn, Estado, _Extra) ->
    {ok, Estado}.
