# Segurança e integridade competitiva

**Desenho aprovado para o MVP**: Angular servido na mesma origem do Spring por Nginx, OIDC com Authorization Code gerenciado no backend (BFF), cookie de sessão HttpOnly/Secure, CSRF e autorização de recursos. Keycloak próprio com e-mail e senha foi aprovado como IdP do MVP. Evitar implementação própria de tokens e senhas. Não considerar este desenho uma análise de segurança completa.

## Autenticação e sessão

- Spring Security OAuth2 Client, login por redirecionamento. Validar issuer, assinatura, state, nonce e configuração de redirect URI; usar PKCE conforme configuração/provedor. Identificar usuário por issuer+subject; e-mail pode mudar.
- Antes da abertura pública (ADR 018), o realm de produção exige verificação de e-mail, recuperação de senha e bloqueio por tentativas (brute force detection). Credenciais SMTP ficam fora do Git. Respostas não devem revelar se um e-mail está cadastrado.
- Sessão opaca server-side; não disponibilizar tokens no JavaScript ou localStorage. Cookie Secure em produção, HttpOnly, SameSite adequado ao fluxo; rotacionar sessão e expirar inatividade. Ambiente local pode usar configuração segura de desenvolvimento separada sem relaxar produção.
- CSRF em endpoints mutáveis e CONNECT STOMP. Origin exata no WebSocket; não permitir wildcard com credenciais. CORS não substitui autorização.
- Logout POST protegido e revogação de inscrições WS; revalidar autorização quando o papel/estado da sessão mudar.
- Segredos (DB, OIDC, chaves) fora do Git. Configurar via ambiente/secret manager; incluir somente `.env.example` sem segredos.

### Implementado na tarefa 3.2

- Tudo é negado por padrão: só a saúde e as rotas de login são públicas, e `/api` exige um jogador. Pedidos anônimos recusados não criam sessão.
- Login com PKCE, state e nonce. O endereço de retorno é fixo (`APP_BASE_URL`) e não depende dos cabeçalhos do pedido.
- Os tokens ficam na sessão do servidor. O cookie `DISCSTRIKE_SESSION` é HttpOnly, SameSite=Lax e Secure por padrão; `SESSION_COOKIE_SECURE=false` é só para ambiente local sem HTTPS. A sessão expira após 30 minutos sem uso.
- O jogador é criado no primeiro login. O nome público vem do nome de usuário, nunca do e-mail; se não servir, vira "Jogador".

### Implementado na tarefa 5.1

- `/ws` exige a sessão do jogador, como `/api`. O handshake só aceita a origem exata de `APP_BASE_URL`. A conferência do Spring, sozinha, aceitaria pedidos sem `Origin` ou com a origem igual ao `Host`.
- O CONNECT exige o token CSRF da mesma sessão, e nenhum frame é aceito antes dele.
- Cada SUBSCRIBE é conferido no banco: membro da sala ou participante da partida. Destinos são comparados por inteiro, sem curingas. Recurso alheio e inexistente têm a mesma resposta.
- Eventos de sala têm o vínculo conferido de novo a cada entrega, depois da espera na fila de envio, porque o jogador pode sair depois de assinar. Os jogadores de uma partida não mudam.
- O cliente não publica: tudo o que não é CONNECT, SUBSCRIBE, UNSUBSCRIBE, DISCONNECT ou heartbeat é recusado.
- Logout, expiração e novo login na mesma sessão fecham as conexões que ela abriu. A validade da sessão também é conferida a cada frame recebido e antes de entregar cada evento ou frame, depois da espera na fila de envio. Uma conexão encerrada não recebe mais nada.
- As filas `/user/queue/*` usam o ID do jogador, não o identificador do Keycloak, que não chega ao cliente.
- Erros não mostram mensagens internas. Há limites de conexões, assinaturas, frames, tamanho e cliente lento ([WEBSOCKET.md](WEBSOCKET.md)).

Limites conhecidos: a sessão fica na memória, portanto reiniciar o servidor desconecta todos; desativar um jogador impede novos logins, mas não encerra a sessão já aberta nem as conexões dela. Os limites de conexão são por jogador e por conexão, não por endereço IP; os de requisições REST ainda não existem.

### Configuração de pré-publicação do Keycloak (tarefa 6.6)

Os arquivos ficam em `infrastructure/docker/keycloak/prepublication`. É um Keycloak em modo de produção, com projeto Docker, banco, variáveis (`PREPUB_*`) e realm próprios, sem os jogadores de teste. O ambiente de desenvolvimento, o teste de fumaça e os testes Playwright não o usam.

| Regra | Comportamento |
|---|---|
| Verificação de e-mail | O cadastro não pede senha: ela é criada depois de abrir o link recebido. Uma conta com senha e sem e-mail confirmado também não entra |
| Recuperação de senha | A página de resposta é a mesma para conta existente, inexistente ou não confirmada, e também se o envio falhar. O link vale uma vez, por 5 minutos (padrão do Keycloak) |
| Bloqueio temporário | Depois de 5 senhas erradas, a conta fica 1 minuto sem entrar, nem com a senha certa. O prazo cresce até 15 minutos se os erros continuarem. A mensagem é a mesma de uma senha errada. Dois erros em menos de 1 segundo bloqueiam por 1 minuto |

Para usar:

1. Copie `.env.example` para **fora do repositório** e preencha. Sem um valor obrigatório, o Compose não inicia. São necessários: os endereços HTTPS do Keycloak e do jogo, três senhas novas e a conta SMTP (servidor, porta, remetente, usuário e senha).
2. Execute `docker compose --env-file <arquivo> -f infrastructure/docker/keycloak/prepublication/compose.yml up -d --wait`.
3. Coloque um proxy HTTPS na frente da porta local 8082. Ele deve substituir os cabeçalhos `X-Forwarded-*` recebidos, apagar `X-Forwarded-Prefix` e não publicar `/admin` nem `/realms/master`. Informe o endereço do proxy em `KC_PROXY_TRUSTED_ADDRESSES`: por padrão, o Keycloak aceita esses cabeçalhos de qualquer origem. O gateway da [homologação local](DEVOPS.md#homologação-local-persistente) é um exemplo.
4. No servidor do jogo, `OIDC_ISSUER_URI` é o endereço do Keycloak seguido de `/realms/discstrike`, `OIDC_CLIENT_SECRET` é o mesmo segredo e `APP_BASE_URL` é o mesmo endereço do jogo. Não defina `OIDC_BACKCHANNEL_URI` com HTTP: o segredo do cliente e os tokens passariam sem criptografia. Não conte com o Keycloak para recusar isso: com `KC_HOSTNAME` em HTTPS, ele respondeu a chamadas HTTP vindas da rede interna. Por isso, a porta 8080 dele nunca deve ser publicada fora do próprio computador.

O envio de e-mail sempre usa TLS com certificado válido: STARTTLS por padrão, ou TLS direto com `PREPUB_SMTP_IMPLICIT_TLS=true`. Nenhum valor desliga a criptografia; se o servidor de e-mail não a oferecer, nada é enviado. O realm só é importado na primeira vez: depois disso, troque SMTP, limites ou segredo no console do Keycloak. Eles ficam gravados no banco do Keycloak, que precisa da mesma proteção.

Para testar, com o Docker aberto e `openssl` instalado (já vem no Git para Windows), execute `scripts/keycloak-prepublication-test.sh`, ou no PowerShell:

```powershell
& "C:\Program Files\Git\bin\bash.exe" scripts/keycloak-prepublication-test.sh
```

Leva cerca de 1 minuto e meio. Usa o Keycloak e o servidor do jogo reais, contas e senhas geradas na hora e receptores de e-mail locais, em uma rede sem internet e sem portas publicadas, e remove tudo no final. Os serviços do teste não guardam logs, e uma falha mostra só a verificação que não passou, sem páginas, links, códigos ou credenciais.

#### Homologação local

A [homologação local persistente](DEVOPS.md#homologação-local-persistente) usa este realm sem mudanças, com HTTPS no navegador e entre o servidor do jogo e o Keycloak. Em 02/01/2027, contas sintéticas confirmaram o e-mail, recuperaram a senha e foram bloqueadas temporariamente. A recuperação mostrou a mesma mensagem para uma conta e para um endereço sem conta, e o bloqueio mostrou a de senha errada.

Os limites desse resultado:

- As mensagens iguais são só a parte visível. O teste não mede outras diferenças, e o formulário de cadastro do Keycloak recusa um e-mail já usado. Portanto, **não há garantia de que a existência de uma conta fique oculta**.
- O receptor local aceita toda mensagem com TLS e senha. Isso prova o envio, não a entrega por um provedor real.
- O cadastro continua aberto, como no realm original, mas só no próprio computador.

Medidas disponíveis, **nenhuma aplicada**, porque dependem de uma decisão do responsável:

| Medida | Efeito | O que decidir |
|---|---|---|
| Limite de requisições no gateway (`limit_req`) para login, cadastro e recuperação | Dificulta tentativas em massa e envio abusivo de e-mail. Não esconde a conta | Valores por endereço IP, considerando redes compartilhadas |
| Política de senha do realm: tamanho mínimo, diferente do usuário e lista de senhas comuns | Reduz senhas fracas | Regra e mensagem ao usuário |
| Cadastro por convite, ou fechado na beta | Retira do público o formulário que recusa e-mails já usados | Quem pode se cadastrar |
| CAPTCHA no cadastro e na recuperação | Dificulta automação | Serviço externo, privacidade e acessibilidade |

**A abertura pública continua bloqueada** até que estes pontos sejam resolvidos:

- **Privacidade da conta:** as páginas de login e recuperação são iguais para qualquer conta, mas o serviço ainda não garante que ninguém descubra se um endereço está cadastrado. O cadastro e o comportamento da recuperação precisam de uma decisão.
- **Políticas:** regra de senha e limite de requisições no proxy ainda não foram definidos.
- **Validação operacional:** faltam o domínio, o proxy HTTPS e o provedor de e-mail reais.

## Autorização

| Papel | Permissões |
|---|---|
| Visitante | Visualizar landing page e iniciar login |
| Jogador autenticado | Perfil próprio, lobby público, criação de sala, entrada autorizada |
| Membro de sala | Estado da própria sala, convite apenas se proprietário, marcar pronto |
| Participante de partida | Leitura de partida, eventos/frames; lançar só no seu turno; desistir |
| Espectador (futuro) | Leitura conforme política; não enviar comandos |
| Administrador (futuro) | Operações explícitas de moderação com auditoria; nunca usar permissão ampla por padrão |

Autorizar no serviço de aplicação e nos canais inbound WS, não apenas controller ou rotas Angular. IDs de recurso não são segredo nem autorização. Evitar inscrição cruzada em partidas privadas, manipulação de destino STOMP e envio direto ao broker.

## Antifraude no jogo

- O cliente envia apenas intenção de lançamento. Coordenadas, ângulo, força, giro, membro, fase, versão, prazo, quantidade de tentativas e colisões são validados no servidor. Nem placar, nem posição final, nem vencedor são aceitos do cliente.
- Config física e regras são congeladas/versionadas por partida. Sliders de laboratório só no treino; mira online limitada à linha curta na interface, sem garantia contra cliente modificado; reavaliar antes de ranked.
- commandId + hash + stateVersion, coordenador exclusivo por partida, invariantes e constraints impedem repetição/concorrência abusiva.
- Rate limit por usuário/recurso e limites de tamanho/frequência por endpoint e WS; estabelecer por carga. Metas iniciais para perfil normal: 1 lançamento aceito por turno, controlar spam de inválidos, heartbeat moderado, bloquear excesso de conexões e mensagens. Não permitir clientes forçarem simulação arbitrária.
- Eventos e checkpoints duráveis permitem revisar resultados, não alterar placar diretamente pelo painel administrativo. Registrar motivo de abandono, recuperação e ações de moderação conforme política.
- Validar valores finitos, tamanho de strings, JSON inesperado e limites numéricos. Rejeitar parâmetros desconhecidos sensíveis e erros genéricos sem expor stack trace.

## Operação

- TLS, headers de segurança adequados (CSP compatível com Angular e Canvas, HSTS quando HTTPS consolidado, proteção contra framing), sem debug e Swagger administrativo público.
- Logs estruturados com traceId/shotId/matchId e dados mínimos; mascarar convite, cookies, tokens, credenciais e corpo sensível. Validar dependências e imagens; aplicar patches testados.
- Banco não exposto publicamente; usuário de runtime com menor privilégio, acesso de migrations separado quando viável. Backups com restauração verificada.
- Limites de recursos, timeouts, alertas de falha, disponibilidade e procedimento para indisponibilidade/reconexão. Teste de carga e revisão de superfície de ataque antes da beta.
- Dados pessoais: mínimo necessário, acesso autorizado, retenção definida e mecanismos de correção/remoção/anonimização. Rever LGPD e política de privacidade antes de abrir cadastro público.

## Testes obrigatórios de segurança

401 sem sessão, 403 CSRF e acesso indevido, 404 conforme política de privacidade, tentativa de entrar em sala privada sem convite, assinatura de outro match, spoofing de eventos, envio para broker, payload gigante e inválido, repetição de commandId, lançamento fora do turno, sessão expirada, corridas simultâneas e recuperação depois de falha. Documentar riscos remanescentes.
