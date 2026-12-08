# Amélie: assistente de acessibilidade para WhatsApp e Telegram

> Versão estável atual: [`v1.0.0`](CHANGELOG.md).

A Amélie é uma assistente de inteligência artificial para WhatsApp e Telegram, criada para ampliar a autonomia e o acesso à informação de pessoas com deficiência.

Pessoas cegas, com baixa visão, surdas, ensurdecidas, neurodivergentes ou com mobilidade reduzida podem encaminhar fotos, áudios, vídeos, figurinhas, documentos e links públicos. A Amélie transforma esse conteúdo em texto limpo, estruturado e adequado a leitores de tela.

## O que a Amélie faz

A Amélie funciona como um contato privado no WhatsApp ou no Telegram.

### Audiodescrição de fotos e imagens

Ao receber uma foto, captura de tela ou imagem, a Amélie descreve:

- pessoas, animais, objetos e cenário;
- cores, iluminação e posição espacial dos elementos;
- textos visíveis, como placas, cardápios, avisos e contas;
- expressões faciais, roupas e ações.

### Transcrição de mensagens de voz e áudios

A Amélie ouve o áudio enviado e devolve a transcrição completa em texto, removendo marcações de tempo desnecessárias.

### Audiodescrição e legenda de vídeos

Envie um arquivo de vídeo para receber o resumo visual e a transcrição das falas, ou ative `.legenda` para focar nas falas. Depois do envio, você pode fazer perguntas de acompanhamento sobre o vídeo recente. Downloads de links de redes sociais estão desativados por segurança; envie o arquivo diretamente.

### Interpretação de figurinhas e memes

Figurinhas costumam ser inacessíveis em leitores de tela. A Amélie:

- descreve figurinhas estáticas, identificando personagens e textos;
- analisa figurinhas animadas quadro a quadro para explicar o movimento e o humor visual;
- usa os metadados declarados como recurso alternativo quando a figurinha expira no servidor.

### Leitura e resumo de documentos

Encaminhe arquivos PDF ou texto para receber um resumo estruturado em tópicos, incluindo leitura de boletos, contas e avisos.

### Perguntas sobre mídias e leitura de links públicos

A Amélie mantém foco em acessibilidade e análise de mídia. Você pode fazer perguntas de acompanhamento sobre imagens, áudios, vídeos e documentos enviados na conversa, ou enviar links públicos de artigos para leitura limpa. Mensagens de texto soltas sem contexto de mídia recebem uma orientação curta para enviar o arquivo desejado.

## Recursos de acessibilidade

- **Modo audiodescrição detalhada (`.cego` ou `/cego`).** Prioriza posição espacial, vestimentas, expressões faciais e detalhes do ambiente.
- **Controle de tamanho (`.curto` e `.longo`).** Alterna entre respostas diretas e descrições aprofundadas.
- **Saída limpa para leitores de tela.** Texto sem decorações excessivas de caracteres e com pontuação natural para TalkBack, VoiceOver, NVDA e JAWS.
- **Respostas citadas.** Cada resposta cita a mensagem original para deixar claro a qual arquivo ou pergunta ela se refere.
- **Conversas privadas apenas.** No WhatsApp a Amélie sai automaticamente se for adicionada a um grupo. No Telegram grupos são recusados.

## Comandos disponíveis

Todos os comandos de usuário aceitam prefixo `.` ou `/`.

### Ajuda e configuração

- `.ajuda`: lista todos os comandos e funções.
- `.resumo`: resume a conversa recente e compacta o histórico.
- `.cego`: ativa a audiodescrição minuciosa de imagens.
- `.curto`: define respostas diretas e concisas.
- `.longo`: define descrições detalhadas.
- `.reset`: limpa o histórico da conversa e restaura os padrões.

### Alternar tipos de mídia

Cada comando abaixo liga ou desliga o processamento daquele tipo de arquivo na conversa:

- `.audio`: transcrição de mensagens de voz e áudios.
- `.imagem`: audiodescrição de fotos e imagens.
- `.video`: análise e descrição de vídeos.
- `.doc`: leitura e resumo de documentos.
- `.legenda`: alterna o modo de vídeo entre resumo visual e transcrição de falas.

### Modelo de inteligência artificial

- `.modelo`: mostra o provedor e o modelo ativos na conversa.
- `.modelo provedor/modelo`: altera provedor e modelo (restrito ao administrador).

### Administração remota no Telegram

Disponível apenas em conversa privada para o identificador configurado em `TELEGRAM_ADMIN_CHAT_ID`:

- `/status`: mostra estado do WhatsApp e do Telegram, uso de memória e processos da BEAM e contadores de mensagens.
- `/reset_whatsapp`: limpa a sessão do WhatsApp e gera novo código de pareamento.
- `/parear <numero>`: solicita um novo código de pareamento para o número informado.
- `/ban <chat_id>`: bane permanentemente um chat (persistido em SQLite).
- `/unban <chat_id>`: remove quarentena temporária ou banimento permanente de um chat.
- `/spammers`: lista incidentes recentes e chats com mais ocorrências de anti-spam.

## Dicas para usuários de leitores de tela

1. **Contas, embalagens e cartas.** Tire a foto com boa iluminação e envie. A Amélie lê os textos visíveis na ordem em que aparecem.
2. **Objetos e roupas.** Envie a foto com uma pergunta direta, como "Qual é a cor desta blusa?" ou "Qual é o nome deste remédio?".
3. **Áudios longos.** Encaminhe o áudio para ler a transcrição completa em texto.

## Visão técnica

A Amélie é software livre escrito em [Gleam](https://gleam.run/) sobre a máquina virtual Erlang/OTP (BEAM), com ponte WhatsApp em Go (`whatsmeow-bridge/`).

- **Arquitetura hexagonal.** Camadas `dominio/`, `core/`, `portas/`, `adaptadores/` e `shell/` separadas e validadas em CI por `test/arquitetura_test.gleam`.
- **Provedores de IA.** Google Gemini como provedor principal (`gemini-3.5-flash-lite` para mídias; `gemini-4-hydrogen` para texto e resumos de bloco com `serviceTier: "flex"` e cache implícito de prefixo) e OpenRouter como alternativa.
- **Processamento de mídia.** `ffmpeg`, Python com Pillow e `libwebp-tools` (`webpmux` e `dwebp`).
- **Deploy.** Podman Pod rootless com dois containers isolados (`amelie-bridge` e `amelie-app`) via `systemd --user` em produção, ou Docker Compose em container unificado para desenvolvimento local.

## Documentação

- [DEPLOYMENT.md](DEPLOYMENT.md): guia completo de deploy em Podman Pod rootless, multi-instância, Docker Compose, variáveis de ambiente, backup e resolução de problemas.
- [deploy/podman/README.md](deploy/podman/README.md): guia rápido das units `systemd --user` para Podman.
- [SECURITY.md](SECURITY.md): política de segurança, isolamento de containers, proteções contra SSRF e histórico de auditoria.
- [AGENTS.md](AGENTS.md): guia técnico único para desenvolvedores e agentes (arquitetura, comandos, testes e CI).
- [CHANGELOG.md](CHANGELOG.md): histórico oficial de versões e mudanças.
- [ROADMAP.md](ROADMAP.md): estado atual de validação e próximas prioridades.
- [TODO.md](TODO.md): registro histórico de paridade da `v1.0.0`.
