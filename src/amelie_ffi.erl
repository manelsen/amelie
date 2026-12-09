-module(amelie_ffi).
-include_lib("kernel/include/file.hrl").
-export([get_env/1, now_ms/0,
         memoria_total_mb/0, memoria_processos_mb/0,
         contagem_processos/0, post_multipart_gemini/4,
         video_tem_audio/1,
         validate_bridge_media/1, read_bridge_media/1,
         write_private_media/1, limpar_midias_antigas/1,
         delete_file/1, ensure_applications_started/0,
         criar_vagas/1, reservar_vaga/1, liberar_vaga/1, criar_e_monitorar/1,
         criar_ligado_e_monitorar/1, sair_falha_tarefa/0,
         adquirir_trava/1, liberar_trava/1,
         definir_telefone_sessao/1, limpar_telefone_sessao/0,
         obter_telefone_sessao/0,
         instalar_tratador_sinais/0, aguardar_sinal_encerramento/0,
         encerrar_processo/2, parar_clientes_http/0, encerrar_vm/0]).

%% Retorna timestamp atual em milissegundos.
now_ms() ->
    erlang:system_time(millisecond).

%% Nunca aceita caminhos arbitrários do payload nem links no spool privado.
validate_bridge_media(Path) when is_binary(Path) ->
    Root = media_root(),
    Name = binary_to_list(Path),
    Base = filename:basename(Name),
    ValidName = re:run(Base, "^amelie_midia_[a-zA-Z0-9_.-]+$", [{capture, none}]) =:= match,
    case filename:pathtype(Root) =:= absolute andalso
         filename:dirname(Name) =:= Root andalso
         filename:join(Root, Base) =:= Name andalso ValidName of
        false -> {error, <<"caminho de mídia não permitido"/utf8>>};
        true ->
            case {file:read_link_info(Root), file:read_link_info(Name)} of
                {{ok, #file_info{type = directory, mode = Mode}},
                 {ok, #file_info{type = regular, links = 1, size = Size}}}
                    when Mode band 8#777 =:= 8#700, Size =< 50 * 1024 * 1024 ->
                    {ok, Path};
                _ -> {error, <<"arquivo de mídia não permitido"/utf8>>}
            end
    end.

media_root() ->
    case os:getenv("MEDIA_TEMP_DIR") of
        false -> "/tmp/amelie-media";
        "" -> "/tmp/amelie-media";
        Value -> Value
    end.

%% Arquivos internos nunca incorporam IDs externos nem timestamps previsíveis.
write_private_media(Data) when byte_size(Data) =< 50 * 1024 * 1024 ->
    Root = media_root(),
    case filename:pathtype(Root) of
        absolute ->
            case file:make_dir(Root) of
                ok -> _ = file:change_mode(Root, 8#700);
                _ -> ok
            end,
            case file:read_link_info(Root) of
                {ok, #file_info{type = directory, mode = Mode}} when Mode band 8#777 =:= 8#700 ->
                    Name = "amelie_local_" ++ binary_to_list(binary:encode_hex(crypto:strong_rand_bytes(16))),
                    Path = filename:join(Root, Name),
                    case file:open(Path, [write, binary, exclusive, raw]) of
                        {ok, File} ->
                            Result = case file:change_mode(Path, 8#600) of
                                ok -> file:write(File, Data);
                                Error -> Error
                            end,
                            Closed = file:close(File),
                            case {Result, Closed} of
                                {ok, ok} -> {ok, list_to_binary(Path)};
                                _ -> _ = file:delete(Path), {error, <<"falha ao gravar mídia temporária"/utf8>>}
                            end;
                        _ -> {error, <<"falha ao criar mídia temporária"/utf8>>}
                    end;
                _ -> {error, <<"diretório de mídia não é privado"/utf8>>}
            end;
        _ -> {error, <<"diretório de mídia deve ser absoluto"/utf8>>}
    end;
write_private_media(_) -> {error, <<"mídia excede 50 MiB"/utf8>>}.

%% O diretório 0700 é escrito apenas pelo bridge, com nomes aleatórios.
%% Revalida no momento da leitura e só remove após uma leitura bem-sucedida.
read_bridge_media(Path) ->
    case validate_bridge_media(Path) of
        {ok, Path} ->
            case file:read_file(Path) of
                {ok, Data} ->
                    _ = file:delete(Path),
                    {ok, Data};
                {error, Reason} -> {error, atom_to_binary(Reason, utf8)}
            end;
        Error -> Error
    end.

%% Remove arquivo do disco. Retorna {ok, nil} | {error, Reason}.
delete_file(Path) when is_binary(Path) ->
    case file:delete(Path) of
        ok -> {ok, nil};
        {error, Reason} -> {error, atom_to_binary(Reason, utf8)}
    end;
delete_file(Path) when is_list(Path) ->
    case file:delete(Path) of
        ok -> {ok, nil};
        {error, Reason} -> {error, atom_to_binary(Reason, utf8)}
    end;
delete_file(_) ->
    {error, <<"caminho inválido"/utf8>>}.

%% Varre o diretório de mídias temporárias e remove arquivos órfãos (amelie_midia_*
%% ou amelie_local_*) cuja idade em segundos seja maior ou igual a MaxAgeSeconds.
%% Retorna {ok, QuantidadeRemovida} | {error, Reason}.
limpar_midias_antigas(MaxAgeSeconds) when is_integer(MaxAgeSeconds), MaxAgeSeconds >= 0 ->
    Root = media_root(),
    case file:list_dir(Root) of
        {ok, Filenames} ->
            NowSecs = calendar:datetime_to_gregorian_seconds(erlang:universaltime()),
            Deleted = lists:foldl(
                fun(Name, Count) ->
                    case is_media_temp_file(Name) of
                        true ->
                            FullPath = filename:join(Root, Name),
                            case file:read_link_info(FullPath, [{time, universal}]) of
                                {ok, #file_info{type = regular, mtime = Mtime}} ->
                                    FileSecs = calendar:datetime_to_gregorian_seconds(Mtime),
                                    Age = NowSecs - FileSecs,
                                    case Age >= MaxAgeSeconds of
                                        true ->
                                            case file:delete(FullPath) of
                                                ok -> Count + 1;
                                                _ -> Count
                                            end;
                                        false -> Count
                                    end;
                                _ -> Count
                            end;
                        false -> Count
                    end
                end,
                0,
                Filenames
            ),
            {ok, Deleted};
        {error, enoent} ->
            {ok, 0};
        {error, Reason} ->
            {error, atom_to_binary(Reason, utf8)}
    end;
limpar_midias_antigas(_) ->
    {error, <<"idade máxima inválida"/utf8>>}.

is_media_temp_file(Name) ->
    (lists:prefix("amelie_midia_", Name) orelse lists:prefix("amelie_local_", Name))
    andalso filename:basename(Name) =:= Name.

%% Métricas de memória e processos BEAM.
memoria_total_mb() ->
    erlang:memory(total) div (1024 * 1024).

memoria_processos_mb() ->
    erlang:memory(processes) div (1024 * 1024).

contagem_processos() ->
    erlang:system_info(process_count).

%% Garante que aplicações de rede (ssl, inets) estejam iniciadas no nó BEAM.
%% `ssl` inicia antes de `inets` para que, no shutdown reverso do OTP, `inets`
%% feche conexões HTTP/TLS antes de `ssl` encerrar `tls_connection_sup`.
ensure_applications_started() ->
    {ok, _} = application:ensure_all_started(ssl),
    {ok, _} = application:ensure_all_started(inets),
    nil.

%% Envia corpo multipart já montado em Gleam para a Gemini File API.
%% Usa body_format=binary para retornar binário UTF-8 sem corromper caracteres multibyte.
post_multipart_gemini(UrlBin, ApiKeyBin, ContentTypeBin, BodyBin) ->
    Url = binary_to_list(UrlBin),
    Headers = [
        {"x-goog-upload-protocol", "multipart"},
        {"x-goog-api-key", binary_to_list(ApiKeyBin)}
    ],
    ContentType = binary_to_list(ContentTypeBin),
    BaseOpts = [{timeout, 120000}, {connect_timeout, 10000}, {autoredirect, false}],
    Opts = case binary:match(UrlBin, <<"https://">>) of
        {0, 8} ->
            [{ssl, [{verify, verify_peer}, {cacerts, public_key:cacerts_get()},
                    {server_name_indication, "generativelanguage.googleapis.com"},
                    {customize_hostname_check, [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}]}
             | BaseOpts];
        _ -> BaseOpts
    end,
    case httpc:request(post, {Url, Headers, ContentType, BodyBin}, Opts, [{body_format, binary}]) of
        {ok, {{_, 200, _}, _, RespBin}} ->
            {ok, RespBin};
        {ok, {{_, Status, _}, _, RespBin}} ->
            Msg = iolist_to_binary([
                <<"upload status ">>, integer_to_list(Status),
                <<": ">>, RespBin
            ]),
            {error, Msg};
        {error, Reason} ->
            Msg = list_to_binary(io_lib:format("~p", [Reason])),
            {error, Msg}
    end.

%% Lê variável de ambiente preservando Unicode (utf8/latin1).
%% Retorna {ok, Binary} | {error, nil} — Result(String, Nil) no Gleam.
get_env(Name) ->
    NameChars = unicode:characters_to_list(Name, utf8),
    case os:getenv(NameChars) of
        false -> {error, nil};
        Value ->
            case file:native_name_encoding() of
                utf8 ->
                    {ok, unicode:characters_to_binary(Value, utf8)};
                latin1 ->
                    Raw = list_to_binary(Value),
                    case unicode:characters_to_binary(Raw, utf8) of
                        Bin when is_binary(Bin) -> {ok, Bin};
                        _ -> {ok, unicode:characters_to_binary(Raw, latin1)}
                    end
            end
    end.

%% Verifica se o arquivo de vídeo possui faixa/stream de áudio.
%% Executa em processo efêmero dedicado para nunca poluir a mailbox
%% de atores OTP chamadores (ex: fila_midia) com mensagens do port.
%% Retorna true | false.
video_tem_audio(Path) ->
    case os:find_executable("ffprobe") of
        false ->
            true;
        Ffprobe ->
            Parent = self(),
            Ref = make_ref(),
            spawn_link(fun() ->
                Result = try
                    Port = open_port({spawn_executable, Ffprobe}, [
                        {args, ["-v", "error", "-protocol_whitelist", "file",
                                "-select_streams", "a:0", "-show_entries", "stream=codec_type",
                                "-of", "default=nw=1:nk=1", "-i", binary_to_list(Path)]},
                        binary, exit_status, use_stdio, stderr_to_stdout
                    ]),
                    ffprobe_wait(Port, <<>>, erlang:monotonic_time(millisecond) + 10000)
                catch
                    _:_ -> false
                end,
                Parent ! {Ref, Result}
            end),
            receive
                {Ref, HasAudio} -> HasAudio
            after 11000 ->
                false
            end
    end.

ffprobe_wait(Port, Acc, Deadline) ->
    Remaining = max(0, Deadline - erlang:monotonic_time(millisecond)),
    receive
        {Port, {data, Data}} when byte_size(Acc) + byte_size(Data) =< 4096 ->
            ffprobe_wait(Port, <<Acc/binary, Data/binary>>, Deadline);
        {Port, {data, _}} ->
            catch port_close(Port),
            false;
        {Port, {exit_status, 0}} -> string:trim(Acc) =:= <<"audio">>;
        {Port, {exit_status, _}} -> false
    after Remaining ->
        catch port_close(Port),
        false
    end.

%% Contador isolado de vagas por instância: um atomics sem estado global.
criar_vagas(Max) when is_integer(Max), Max >= 0 ->
    {vagas, atomics:new(1, []), Max}.

%% Compara e troca: só incrementa se ainda couber, para uma tentativa sem
%% vaga não ocupar uma vaga por um instante e recusar outra que caberia.
reservar_vaga({vagas, Ref, Max}) ->
    reservar_vaga_cas(Ref, Max).

reservar_vaga_cas(Ref, Max) ->
    Atual = atomics:get(Ref, 1),
    case Atual < Max of
        false -> false;
        true ->
            case atomics:compare_exchange(Ref, 1, Atual, Atual + 1) of
                ok -> true;
                _Outro -> reservar_vaga_cas(Ref, Max)
            end
    end.

liberar_vaga({vagas, Ref, _Max}) ->
    atomics:sub(Ref, 1, 1),
    nil.

%% Cria o processo já monitorado, de forma atômica. Devolve {Pid, Ref}:
%% #(Pid, Monitor) no Gleam, pois o Monitor do gleam_erlang é a referência.
criar_e_monitorar(Fun) ->
    erlang:spawn_monitor(Fun).

%% Como criar_e_monitorar, mas também ligado a quem cria.
criar_ligado_e_monitorar(Fun) ->
    erlang:spawn_opt(Fun, [link, monitor]).

%% Encerra o processo guardião com motivo controlado quando a tarefa falha.
sair_falha_tarefa() ->
    erlang:exit(falha_tarefa).

%% Trava leve por chave em ETS nomeado (`amelie_locks`) mantido por um processo
%% dono permanente para não desaparecer quando workers efêmeros terminam.
%% Se o processo dono de uma trava morreu anormalmente, a entrada órfã é removida.
adquirir_trava(Chave) when is_binary(Chave) ->
    garantir_tabela_travas(),
    case ets:insert_new(amelie_locks, {Chave, self()}) of
        true -> true;
        false ->
            case ets:lookup(amelie_locks, Chave) of
                [{Chave, Pid}] ->
                    case is_process_alive(Pid) of
                        true -> false;
                        false ->
                            _ = ets:delete_object(amelie_locks, {Chave, Pid}),
                            ets:insert_new(amelie_locks, {Chave, self()})
                    end;
                [] ->
                    ets:insert_new(amelie_locks, {Chave, self()})
            end
    end.

liberar_trava(Chave) when is_binary(Chave) ->
    case ets:whereis(amelie_locks) of
        undefined -> nil;
        _ ->
            ets:delete(amelie_locks, Chave),
            nil
    end.

garantir_tabela_travas() ->
    case ets:whereis(amelie_locks) of
        undefined ->
            Self = self(),
            Ref = make_ref(),
            spawn(fun() ->
                case try register(amelie_locks_owner, self()) of true -> ok catch error:badarg -> ja_existe end of
                    ok ->
                        _ = ets:new(amelie_locks, [named_table, public, set, {write_concurrency, true}]),
                        Self ! {Ref, ok},
                        dono_travas_loop();
                    ja_existe ->
                        Self ! {Ref, ok}
                end
            end),
            receive {Ref, ok} -> ok after 1000 -> ok end,
            case ets:whereis(amelie_locks) of
                undefined -> garantir_tabela_travas();
                _ -> ok
            end;
        _ -> ok
    end.

dono_travas_loop() ->
    receive
        _ -> dono_travas_loop()
    end.

%% Telefone efetivamente logado na ponte WhatsApp (reportado por /health).
definir_telefone_sessao(<<>>) ->
    limpar_telefone_sessao();
definir_telefone_sessao(Tel) when is_binary(Tel) ->
    persistent_term:put({amelie, telefone_sessao}, Tel),
    nil.

limpar_telefone_sessao() ->
    _ = persistent_term:erase({amelie, telefone_sessao}),
    nil.

obter_telefone_sessao() ->
    case persistent_term:get({amelie, telefone_sessao}, undefined) of
        undefined -> none;
        <<>> -> none;
        Tel -> {some, Tel}
    end.

%% Instala handler em `erl_signal_server` para interceptar SIGTERM e SIGINT
%% e notificar o processo atual em vez de acionar `init:stop/0` abruptamente.
instalar_tratador_sinais() ->
    _ = os:set_signal(sigterm, handle),
    _ = os:set_signal(sigint, handle),
    case gen_event:swap_handler(erl_signal_server, {erl_signal_handler, swap}, {amelie_sinal, self()}) of
        ok -> ok;
        {error, _} ->
            _ = gen_event:add_handler(erl_signal_server, amelie_sinal, self()),
            ok
    end,
    nil.

%% Bloqueia até receber `sigterm` ou `sigint` via `amelie_sinal`.
aguardar_sinal_encerramento() ->
    receive
        {sinal_encerramento, Sinal} -> atom_to_binary(Sinal, utf8)
    end.

%% Encerra ordenadamente um processo/supervisor OTP (com `shutdown`),
%% aguardando até `TimeoutMs` antes de forçar `kill`.
%% Ativa `trap_exit` temporariamente no chamador para não encerrar junto caso
%% esteja ligado (`link`) ao processo encerrado.
encerrar_processo(Pid, TimeoutMs) when is_pid(Pid), is_integer(TimeoutMs), TimeoutMs >= 0 ->
    case is_process_alive(Pid) of
        false ->
            {ok, nil};
        true ->
            OldTrap = process_flag(trap_exit, true),
            Ref = erlang:monitor(process, Pid),
            erlang:exit(Pid, shutdown),
            Resultado = receive
                {'DOWN', Ref, process, Pid, _Reason} ->
                    limpar_exit(Pid),
                    {ok, nil}
            after TimeoutMs ->
                erlang:exit(Pid, kill),
                receive
                    {'DOWN', Ref, process, Pid, _} -> ok
                after 1000 -> ok
                end,
                limpar_exit(Pid),
                {error, nil}
            end,
            _ = process_flag(trap_exit, OldTrap),
            Resultado
    end.

limpar_exit(Pid) ->
    receive
        {'EXIT', Pid, _} -> ok
    after 0 -> ok
    end.

%% Para o `inets` (encerrando conexões `httpc`, inclusive long-polling)
%% antes de derrubar a VM, para que o `ssl` feche sem `ShutdownError`.
parar_clientes_http() ->
    _ = application:stop(inets),
    nil.

%% Encerra a VM Erlang ordenadamente com código de saída 0.
encerrar_vm() ->
    ok = init:stop(0),
    receive after infinity -> ok end.
