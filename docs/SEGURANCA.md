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
| Entrada por convite | O cadastro público está fechado. O administrador cria a conta sem senha, e o Keycloak envia ao jogador um link, que vale uma vez, por 24 horas |
| Verificação de e-mail | Abrir o convite confirma o e-mail, e só depois a senha é criada. Uma conta com senha e sem e-mail confirmado também não entra |
| Recuperação de senha | A página de resposta é a mesma para conta existente, inexistente ou não confirmada, e também se o envio falhar. O link vale uma vez, por 5 minutos (padrão do Keycloak) |
| Bloqueio temporário | Depois de 5 senhas erradas, a conta fica 1 minuto sem entrar, nem com a senha certa. O prazo cresce até 15 minutos se os erros continuarem. A mensagem é a mesma de uma senha errada. Dois erros em menos de 1 segundo bloqueiam por 1 minuto |
| Senha | De 15 a 128 caracteres, diferente do nome de usuário e do e-mail e fora da lista de senhas comuns. Vale no convite e na recuperação, e a página diz o motivo da recusa |
| E-mails repetidos | O Keycloak espera 30 segundos entre dois e-mails da mesma conta (padrão dele). Na recuperação, a página continua igual durante a espera |

Para usar:

1. Copie `.env.example` para **fora do repositório** e preencha. Sem um valor obrigatório, o Compose não inicia. São necessários: os endereços HTTPS do Keycloak e do jogo, três senhas novas e a conta SMTP (servidor, porta, remetente, usuário e senha).
2. Execute `docker compose --env-file <arquivo> -f infrastructure/docker/keycloak/prepublication/compose.yml up -d --wait`.
3. Coloque um proxy HTTPS na frente da porta local 8082. Ele deve substituir os cabeçalhos `X-Forwarded-*` recebidos, apagar `X-Forwarded-Prefix` e não publicar `/admin` nem `/realms/master`. Informe o endereço do proxy em `KC_PROXY_TRUSTED_ADDRESSES`: por padrão, o Keycloak aceita esses cabeçalhos de qualquer origem. O gateway da [homologação local](DEVOPS.md#homologação-local-persistente) é um exemplo.
4. No servidor do jogo, `OIDC_ISSUER_URI` é o endereço do Keycloak seguido de `/realms/discstrike`, `OIDC_CLIENT_SECRET` é o mesmo segredo e `APP_BASE_URL` é o mesmo endereço do jogo. Não defina `OIDC_BACKCHANNEL_URI` com HTTP: o segredo do cliente e os tokens passariam sem criptografia. Não conte com o Keycloak para recusar isso: com `KC_HOSTNAME` em HTTPS, ele respondeu a chamadas HTTP vindas da rede interna. Por isso, a porta 8080 dele nunca deve ser publicada fora do próprio computador.

O envio de e-mail sempre usa TLS com certificado válido: STARTTLS por padrão, ou TLS direto com `PREPUB_SMTP_IMPLICIT_TLS=true`. Nenhum valor desliga a criptografia; se o servidor de e-mail não a oferecer, nada é enviado. O realm só é importado na primeira vez: depois disso, troque SMTP, limites ou segredo no Keycloak; para o cadastro fechado e a política de senha, veja [Realm já importado](#realm-já-importado). Eles ficam gravados no banco do Keycloak, que precisa da mesma proteção.

Para testar, com o Docker aberto e `openssl` instalado (já vem no Git para Windows), execute `scripts/keycloak-prepublication-test.sh`, ou no PowerShell:

```powershell
& "C:\Program Files\Git\bin\bash.exe" scripts/keycloak-prepublication-test.sh
```

Leva menos de 2 minutos. Usa o Keycloak e o servidor do jogo reais, contas e senhas geradas na hora e receptores de e-mail locais, em uma rede sem internet e sem portas publicadas, e remove tudo no final. Os serviços do teste não guardam logs, e uma falha mostra só a verificação que não passou, sem páginas, links, códigos ou credenciais.

#### Convidar um jogador

O responsável aprovou em 02/01/2027 a beta por convite. Com o ambiente no ar:

```bash
scripts/keycloak-invite.sh <projeto compose> <nome de usuário> <e-mail> <nome> <sobrenome>
```

1. O nome de usuário aparece para os outros jogadores. Combine-o antes e não use o e-mail nem dados pessoais. Nome e sobrenome são exigidos pelo Keycloak, não aparecem no jogo e podem ser um apelido.
2. O jogador recebe a mensagem "Atualize sua conta", confirma e cria a senha. Avise por outro canal que ela vai chegar. O administrador nunca sabe nem define a senha.
3. Se o link vencer, repita o mesmo comando. Ele se recusa a mudar o e-mail de uma conta ou a convidar quem já tem senha; nesse caso, o caminho é a recuperação.

O comando com o e-mail fica no histórico do terminal; trate-o como dado pessoal. Para retirar alguém da beta, desative a conta no Keycloak. Isso impede novos logins, mas não encerra a sessão já aberta no jogo.

#### Política de senha

A senha é o único fator do login, por isso a regra segue o que o [NIST SP 800-63B-4](https://pages.nist.gov/800-63-4/sp800-63b.html) pede nesse caso: pelo menos 15 caracteres, máximo de 64 ou mais, comparação com uma lista de senhas proibidas, sem exigir tipos de caractere e sem troca periódica. Espaços e acentos são aceitos, então uma frase serve. O [OWASP](https://cheatsheetseries.owasp.org/cheatsheets/Authentication_Cheat_Sheet.html) recomenda o mesmo. O limite de 128 evita gastar processamento com textos enormes.

A lista fica em `password-blacklists/common-passwords.txt`, com uma senha por linha. É **pequena e feita à mão**: sequências, repetições, frases óbvias e variações do nome do jogo, só com 15 caracteres ou mais, porque as menores já são recusadas. Ela não contém senhas vazadas. O Keycloak compara a senha inteira, sem diferenciar maiúsculas. Antes da abertura pública, avalie trocá-la por uma lista maior, de origem e licença conhecidas.

#### Realm já importado

Mudar o `realm.json` não altera um realm que já existe. Com o ambiente no ar e a configuração nova (a lista precisa estar montada no contêiner), execute:

```bash
scripts/keycloak-realm-update.sh <projeto compose>
```

O script fecha o cadastro público, aplica a política de senha e informa o endereço do jogo usado nas páginas finais, com os valores do `realm.json`. Só esses campos são enviados, e o script confere no Keycloak se foram gravados. Contas, SMTP e segredos não mudam. Ele usa a senha de administrador do primeiro início; se ela foi trocada no Keycloak, faça as mesmas mudanças com `kcadm.sh`. Pode ser repetido.

O efeito sobre as contas que já existem:

- Ninguém é removido nem desativado. Quem se cadastrou antes continua com acesso. **Antes de disponibilizar a beta, [revise as contas anteriores](DEVOPS.md#revisar-as-contas-anteriores)** e deixe só os convidados autorizados.
- Um cadastro iniciado e não confirmado ainda pode ser concluído por quem recebeu o link ou pede a recuperação. Se não deveria entrar, remova-o.
- Quem já tem senha **continua entrando com a antiga**: a política só vale quando a senha é criada ou trocada. Para exigir a troca, marque a ação obrigatória *Update Password* nas contas desejadas. Isso interrompe o próximo login de cada uma, e a decisão é do responsável.

#### Limite de requisições

O gateway da homologação limita cada endereço de cliente nas páginas da conta. Acima do limite, ele responde 429 com uma página fixa e `Retry-After: 60`, antes de o Keycloak ver o pedido. Por isso, a resposta não depende de conta nenhuma.

| Limite | O que conta | Por minuto | De uma vez | Motivo |
|---|---|---:|---:|---|
| `GATEWAY_LOGIN_*` | Envio de usuário e senha | 30 | 20 | Cabe um grupo atrás do mesmo endereço entrando junto. Erros em uma conta já são tratados pelo bloqueio; este limite contém quem tenta muitas contas |
| `GATEWAY_EMAIL_*` | Pedido de recuperação, e de cadastro se ele for reaberto | 6 | 10 | São raros para uma pessoa e disparam e-mail |
| `GATEWAY_ACTIONS_*` | Todos os passos da conta, inclusive abrir links e reenviar a confirmação | 120 | 60 | Cada login usa poucos passos; serve de teto geral |

Os valores são um ponto de partida, sem medição de uso real. Ajuste com `_RATE` e `_BURST` no arquivo de variáveis e execute `up` de novo. As contagens ficam na memória do gateway e zeram quando ele reinicia.

- **Não são limitados:** jogo, API, WebSocket, retorno do login, `token`, `certs`, `logout`, descoberta OIDC e a abertura da página de login.
- **Identidade do cliente:** é o endereço de quem abriu a conexão. `X-Forwarded-For` só é aceito de `GATEWAY_TRUSTED_PROXY`, vazio por padrão, e vale o último endereço da lista, que é o escrito por esse proxy. Se houver um proxy na frente e ele não for declarado, todos os clientes dividem o mesmo limite.
- **Limites conhecidos:** muitos endereços diferentes, principalmente em IPv6, contornam o controle. No Docker Desktop, todos os clientes do computador chegam com o mesmo endereço. O limite não esconde se uma conta existe.

#### Privacidade da conta

| Página | Resposta pública |
|---|---|
| Login | A mesma mensagem para senha errada, conta inexistente, bloqueada ou desativada |
| Recuperação | A mesma mensagem para qualquer endereço |
| Limite de requisições | A mesma página, sem consultar a conta |
| Cadastro | Fechado: a mesma recusa para todos, sem receber dados |

Fechar o cadastro retirou a página que aceitava um e-mail novo e recusava um já usado. Ainda restam limites, e **não há garantia de que a existência de uma conta fique oculta**:

- **Recuperação:** a mensagem é igual, mas o Keycloak só envia e-mail quando a conta existe. Os testes comparam mensagens; outras diferenças, como o tempo de resposta, não foram medidas nem tratadas. O limite de requisições e a espera entre e-mails reduzem o volume de tentativas, mas não eliminam essa possibilidade.
- **Nome de usuário:** é público no jogo e também serve para entrar. Quem o conhece pode errar a senha de propósito e bloquear a conta por alguns minutos.
- **Caixa de e-mail:** quem lê a caixa do jogador vê o convite e a recuperação.
- **Administração:** quem opera o Keycloak ou lê os logs dele vê contas e endereços.

Reabrir o cadastro traz a diferença de volta. Antes disso, é preciso outra decisão do responsável e, para responder igual a todos, uma extensão própria do Keycloak.

#### Homologação local

A [homologação local persistente](DEVOPS.md#homologação-local-persistente) usa este realm, com HTTPS no navegador e entre o servidor do jogo e o Keycloak. Em 02/01/2027, contas sintéticas confirmaram o e-mail, recuperaram a senha e foram bloqueadas temporariamente. A recuperação mostrou a mesma mensagem para uma conta e para um endereço sem conta, e o bloqueio mostrou a de senha errada.

Os limites desse resultado:

- O receptor local aceita toda mensagem com TLS e senha. Isso prova o envio, não a entrega por um provedor real.
- A homologação persistente ainda está com a versão anterior: cadastro aberto, só no próprio computador, sem a política de senha e sem os limites de requisições. As regras novas foram testadas em ambientes descartáveis. Para levá-las a ela, veja [Atualizar](DEVOPS.md#atualizar).

**A abertura pública continua bloqueada** até que estes pontos sejam resolvidos:

- **Privacidade da conta:** o responsável precisa avaliar os limites que restam, descritos acima. A beta continua só por convite.
- **Validação operacional:** faltam o domínio, o certificado e o provedor de e-mail reais. O roteiro está em [Homologação hospedada](DEVOPS.md#homologação-hospedada).
- **Lista de senhas:** decidir se a lista inicial basta.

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
