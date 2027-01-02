# Infraestrutura, DevOps e operação

**Plano proposto.** Já existem os workflows do backend, do frontend e do teste de fumaça (`.github/workflows`), as imagens do servidor e do frontend, o Compose de desenvolvimento e a [configuração de homologação](#homologação), ensaiada só localmente, e uma [homologação local persistente](#homologação-local-persistente), acessível apenas no próprio computador. Não há ambiente publicado; o restante ainda não foi criado. Ambiente previsto para rodar no Windows/Ubuntu com Docker e localmente no repositório GitHub. Inicialmente um único nó, sem Kubernetes.

## Ambiente local

| Serviço | Porta local sugerida | Observação |
|---|---:|---|
| Angular dev | 4200 | Proxy para API e WS, mesmo origin do browser |
| Spring Boot | 8080 | Expor só para desenvolvimento |
| PostgreSQL | 5432 | Rede Compose; publish em localhost só se necessário |
| Keycloak | 8081 | Perfil dev, realm de teste, credenciais não versionadas |
| Nginx | 8088 | Teste do deploy completo na mesma origem |
| Prometheus / Grafana | 9090 / 3000 | Perfil opcional de observabilidade |

Portas parametrizáveis para evitar conflito; em produção apenas Nginx exposto 443 (80 para redirecionamento/certificados quando necessário), backend e DB em rede privada. Nginx deve encaminhar upgrade WebSocket, timeouts compatíveis com heartbeat e headers de proxy corretos; configurar trusted proxy. HTTPS obrigatório.

O nginx da imagem do frontend substitui os cabeçalhos `X-Forwarded-*` enviados pelo navegador, limita o corpo das requisições a 64 KB, envia uma política de conteúdo (CSP) restrita à própria origem e não grava a query string no log de acesso, porque o retorno do login traz um código nela. Do Actuator, só `/actuator/health` passa pelo proxy. Se um proxy com HTTPS ficar à frente dele, será preciso rever o `X-Forwarded-Proto`.

O `docker-compose.yml` sobe a interface, o servidor, PostgreSQL 18.7 e Keycloak 26.8.4, com healthchecks, volumes persistentes e portas só em localhost. O realm de teste (`infrastructure/docker/keycloak`) é importado na primeira execução e recebe os segredos do `.env`. A imagem do servidor já existe (`backend/Dockerfile`, guia em [IMAGEM_LOCAL.md](IMAGEM_LOCAL.md)); a do frontend fica em `frontend/Dockerfile`, com a configuração do nginx em `frontend/nginx`; no Compose, só o nginx, o PostgreSQL e o Keycloak abrem portas; o nginx não alcança o banco nem o Keycloak pela rede interna, e o servidor fica acessível apenas pelo nginx. As duas aplicações rodam sem root, com sistema de arquivos somente leitura e sem capabilities; perfil observability opcional. Imagens fixadas por versão/digest em releases. Variáveis exemplo: DB_URL/DB_USER/DB_PASSWORD, OIDC_ISSUER_URI/OIDC_BACKCHANNEL_URI/OIDC_CLIENT_ID/OIDC_CLIENT_SECRET, APP_BASE_URL, SESSION_COOKIE_SECURE. `OIDC_BACKCHANNEL_URI` só é necessária quando o servidor alcança o Keycloak por um endereço diferente do usado pelo navegador, como no Compose. Não escrever credenciais reais nem volumes do banco no Git.

## CI/CD — GitHub Actions

1. **Pull request:** backend Java 25 + Maven Wrapper, frontend Node compatível com Angular 22 + npm ci, cache de dependências, `mvnw verify`, testes frontend/Playwright conforme ambiente, build, cobertura, validação de contrato, lint/format e análise de dependências.
2. PostgreSQL/Testcontainers em runner Windows com Docker Desktop; fixtures sintéticas. Publicar relatórios JUnit e JaCoCo como artefatos, sem expor credenciais.
   Os workflows do backend, do frontend e do teste de fumaça rodam em todo pull request e em push na `main`, sem filtro de pastas, para poderem ser checagens obrigatórias. As actions são fixadas pelo hash do commit. A execução usa um runner próprio com Windows, que precisa estar ligado; PRs de forks não rodam nele. Os testes do banco (Testcontainers) e o de fumaça exigem o Docker Desktop aberto nesse runner.
3. Branch `main` protegida: revisão e checagens obrigatórias. Não publicar build de PR não confiável com secrets; permissões mínimas do GITHUB_TOKEN. Fixar versões das actions confiáveis.
4. **Release:** build das imagens, tag semântica + commit SHA, scanner de dependências/imagem, publicação opcional em GHCR após configuração e autorização. Nunca depender só de `latest`.
5. **Deploy:** ambiente staging primeiro, backup verificado antes de migration relevante, validação de health/ smoke test REST/WS / login / partida; promoção manual para produção no início.
6. **Rollback:** reverter imagem quando schema compatível; migrations corretivas para mudanças irreversíveis, restauração do backup se for o plano aprovado. Estratégia expand/contract para schema e contratos. Manter versão de engine para partidas ativas, ou drenar mesas antes da mudança.

## Homologação

**Situação:** a configuração e o roteiro existem e foram ensaiados em um ambiente descartável local. Há também uma [homologação local persistente](#homologação-local-persistente). Nenhum servidor hospedado foi criado. Os dados que faltam estão em [Antes do primeiro deploy](#antes-do-primeiro-deploy).

| Arquivo | Papel |
|---|---|
| `infrastructure/docker/staging.compose.yml` | Interface, servidor e PostgreSQL a partir de imagens prontas. Independente do `docker-compose.yml`, que é só de desenvolvimento |
| `infrastructure/docker/staging.env.example` | Modelo das variáveis; o arquivo preenchido fica fora do repositório |
| `application-staging.yml` | Perfil Spring `staging`: métricas, readiness e logs |
| `scripts/staging-smoke.sh` | Confere um ambiente em execução, só com leituras |
| `scripts/staging-db.sh` | Backup, verificação e restauração |
| `scripts/staging-rehearsal.sh` | Ensaio completo e descartável |
| `infrastructure/docker/staging-identity.compose.yml` e `staging-gateway/` | Keycloak e gateway HTTPS com [limite de requisições](SEGURANCA.md#limite-de-requisições), comuns às homologações local e hospedada |
| `infrastructure/docker/staging-local.compose.yml` | O que só a homologação local tem: CA própria, receptor de e-mail e porta no loopback |
| `infrastructure/docker/staging-hosted.compose.yml` e `staging-hosted.env.example` | O que só a [hospedada](#homologação-hospedada) tem: domínio, certificado e provedor de e-mail |
| `scripts/staging-local.sh` | Prepara, inicia e opera a homologação local |
| `scripts/staging-local-check.sh` | Valida a homologação local em execução, inclusive backup e restauração |
| `scripts/staging-account-test.sh` | Testa a homologação local e os limites de requisições em ambientes descartáveis |
| `scripts/staging-gateway-check.sh` | Confere de fora certificado, rotas e cookie, só com leituras |
| `scripts/keycloak-invite.sh` | [Convida um jogador](SEGURANCA.md#convidar-um-jogador) |
| `scripts/keycloak-realm-update.sh` | Fecha o cadastro e leva a política de senha a um realm já importado |

### Ensaio local

```powershell
& "C:\Program Files\Git\bin\bash.exe" scripts/staging-rehearsal.sh
```

Com o Docker Desktop aberto, o comando leva de 2 a 3 minutos. Ele gera as próprias senhas, usa projeto, portas, redes e volumes próprios e remove tudo no final. Na ordem: cria as imagens, sobe os serviços, confere gestão, isolamento e logs, derruba o banco para testar a readiness, joga duas partidas sintéticas, faz o backup com o servidor em uso, restaura em outro volume e confere as partidas pela API no banco restaurado. Ele usa o realm de desenvolvimento em um Keycloak temporário, portanto não avalia a configuração de identidade da homologação.

### Subir e conferir

No host, com Docker e Bash, a partir da raiz do repositório:

```bash
umask 077
cp infrastructure/docker/staging.env.example /etc/loop-arena/staging.env   # preencha
docker volume create loop-arena-db-1                                        # o mesmo nome de POSTGRES_VOLUME
docker compose --env-file /etc/loop-arena/staging.env -f infrastructure/docker/staging.compose.yml up -d --wait
scripts/staging-smoke.sh discstrike-staging https://endereco-da-homologacao
```

O volume do banco é externo ao Compose: `docker compose down --volumes` não o apaga. A interface só abre porta em `127.0.0.1`; um proxy com HTTPS no mesmo host a encaminha. O cookie de sessão é sempre `Secure`, então o login não funciona em um endereço sem HTTPS.

### Saúde e métricas

| Caminho | Quem alcança | Significado |
|---|---|---|
| `/actuator/health` | Público, pelo proxy | `UP` ou `DOWN`, sem detalhes |
| `/actuator/health/liveness` | Rede do servidor | O processo está vivo. Não depende do banco, para que uma queda dele não pareça defeito do servidor |
| `/actuator/health/readiness` | Rede do servidor | Pode atender: inclui o banco. É a checagem de saúde do contêiner |
| `/actuator/metrics` | Só o loopback do servidor | JVM, HTTP, pool do banco, executores e processo |

O proxy responde 404 ao restante do Actuator, e o próprio servidor recusa com 401 quem pede métricas de outro endereço, mesmo com `X-Forwarded-For` forjado: vale o endereço da conexão. `env`, `configprops`, `heapdump`, `threaddump` e `loggers` continuam desligados. Não mude `server.forward-headers-strategy` sem rever `StagingMetricsSecurityConfiguration`, porque isso faria o servidor confiar no endereço informado pelo proxy.

Para ler uma métrica, entre na rede do contêiner do servidor. Um coletor futuro pode usar o mesmo `network_mode`:

```bash
server=$(docker ps -q -f label=com.docker.compose.project=discstrike-staging -f label=com.docker.compose.service=server)
docker run --rm --network "container:$server" curlimages/curl:8.24.0 -s \
  "http://127.0.0.1:8080/actuator/metrics/http.server.requests.percentile?tag=phi:0.95"
```

Úteis para começar: `jvm.memory.used`, `jvm.gc.pause`, `jvm.threads.live`, `process.cpu.usage`, `http.server.requests` (com `tag=uri:` e `tag=status:`), `hikaricp.connections.active`, `.pending` e `.timeout`. Elas ficam na memória e zeram quando o servidor reinicia; não há histórico nem alertas sem um coletor.

### Logs

- O servidor escreve um JSON por linha (Elastic Common Schema), com `@timestamp` em UTC. Nginx e PostgreSQL escrevem texto, também em UTC.
- O Docker guarda até `LOG_MAX_FILES` arquivos de `LOG_MAX_SIZE` por contêiner (padrão: 10 de 20 MB, até 600 MB nos três). A retenção é por tamanho, não por dias, e recriar o contêiner apaga os logs dele. Retenção por prazo exige um coletor externo.
- **Trate os logs como sensíveis.** Eles têm endereços IP, IDs de partidas e consultas SQL em mensagens de erro. O acesso ao Docker do host dá acesso a eles. Os valores gravados não entram nas mensagens de violação do banco (`log_error_verbosity=terse` e `logServerErrorDetail=false`).
- Ao copiar logs para análise, guarde-os fora do repositório e apague-os depois.

### Backup e restauração

Os comandos usam o `pg_dump` e o `pg_restore` da mesma imagem do banco, e o `gpg` do host. Crie a senha dos backups uma vez e guarde uma cópia em outro lugar: **sem ela, nenhum backup pode ser lido**.

```bash
(umask 077; openssl rand -hex 32 > /etc/loop-arena/backup.pass)
export BACKUP_PASSPHRASE_FILE=/etc/loop-arena/backup.pass
scripts/staging-db.sh backup discstrike-staging /var/backups/loop-arena
scripts/staging-db.sh verify /var/backups/loop-arena/discstrike-20270102T001849Z
```

O backup pode ser feito com partidas em andamento. Cada um é uma pasta com a cópia cifrada (AES-256), o resumo das tabelas (linhas e hash, tirados do mesmo snapshot da cópia) e os hashes dos arquivos. A cópia nunca vai para o disco sem cifra, e a pasta só recebe o nome final depois de relida por inteiro. O script recusa pastas dentro de um repositório Git e não apaga backups antigos. No Linux, só o dono lê os arquivos; no Windows, as permissões são as da pasta de destino. Os hashes detectam dano, não adulteração por quem pode gravar na pasta. Restaure só backups feitos por este ambiente: uma cópia executa comandos SQL no banco de destino.

A restauração **só grava em um volume novo**, em um PostgreSQL sem rede, e compara cada tabela com o resumo da origem. Se algo falhar, o volume incompleto é removido. O volume e o contêiner levam a identidade da execução, então a restauração nunca usa nem remove os de outra, mesmo que as duas peçam o mesmo nome ao mesmo tempo; `scripts/staging-db-test.sh` verifica isso sem iniciar um banco. Para recuperar o ambiente:

1. Pare o servidor, que guarda partidas e sessões na memória. Se o banco ainda responder, faça um último backup.
   ```bash
   docker compose --env-file /etc/loop-arena/staging.env -f infrastructure/docker/staging.compose.yml stop web server
   ```
2. Restaure, com a mesma senha de banco do arquivo de variáveis:
   ```bash
   read -rs DB_PASSWORD && export DB_PASSWORD
   scripts/staging-db.sh restore /var/backups/loop-arena/discstrike-20270102T001849Z loop-arena-db-2
   ```
3. Mude `POSTGRES_VOLUME` para `loop-arena-db-2`, suba de novo com o comando de [Subir e conferir](#subir-e-conferir) e execute o `staging-smoke.sh`.
4. Confira uma partida conhecida. Para desistir da troca, volte `POSTGRES_VOLUME` ao volume anterior, que continua intacto.

O que foi gravado depois do backup se perde. Os prazos das partidas continuam correndo, então as que estavam em andamento podem avançar por tempo esgotado assim que o servidor volta. O backup cobre só o banco do jogo. Os jogadores são ligados ao Keycloak pelo identificador da conta: sem um backup próprio do provedor de identidade, contas recriadas viram jogadores novos.

### Resultado do ensaio de 01/01/2027

Docker Desktop 29.10.2 no Windows 11, PostgreSQL 18.7, máquina compartilhada com outros testes. O banco tinha só 2 partidas, 3 lançamentos e 16 eventos (cópia de 12 KB), portanto os tempos **não servem como RTO** de um banco real.

| Etapa | Tempo |
|---|---:|
| Backup com verificação | 2 s |
| Restauração com comparação das 10 tabelas | 5 s |
| Troca para o banco restaurado, até tudo ficar saudável | 18 s |
| Recuperação completa | 23 s |
| Ensaio inteiro | 103 s |

Verificado: as 10 tabelas ficaram iguais à origem; a partida encerrada voltou com estado, placar, discos e eventos idênticos pela API; a partida em andamento voltou com todos os eventos do backup. Sem banco, a readiness respondeu 503 e a liveness 200. Foram recusados: volume existente, cópia alterada, senha errada e pasta dentro do repositório. Nenhuma senha apareceu nos logs.

### Homologação local persistente

É o mesmo `staging.compose.yml`, com o Keycloak de [pré-publicação](SEGURANCA.md#configuração-de-pré-publicação-do-keycloak-tarefa-66), um gateway HTTPS e um receptor de e-mail. Fica no projeto Compose `discstrike-staging-local`, guarda os dados entre reinícios e volta com o Docker Desktop. Não substitui a homologação hospedada.

| Endereço | Uso |
|---|---|
| `https://play.loop-arena.localhost:8443` | Jogo |
| `https://accounts.loop-arena.localhost:8443/realms/discstrike` | Identidade: só as rotas do login |
| `https://mail.loop-arena.localhost:8443` | Caixa com os e-mails de convite e recuperação, com senha |

Os navegadores levam os nomes `*.localhost` ao próprio computador, sem mudar o arquivo hosts. A porta 8443 só abre em `127.0.0.1`; nenhum outro serviço publica portas.

#### Criar e operar

No Git Bash, a partir da raiz do repositório (no PowerShell, use `& "C:\Program Files\Git\bin\bash.exe"` antes do script):

```bash
scripts/staging-local.sh init      # uma única vez; LOCAL_HTTPS_PORT=9443 escolhe outra porta
scripts/staging-local.sh up        # inicia, ou atualiza para o código deste checkout
scripts/staging-local.sh status
scripts/staging-local-check.sh     # validação completa, cerca de 3 minutos
scripts/staging-local.sh compose logs server
scripts/staging-local.sh compose stop
```

Tudo fica em `%LOCALAPPDATA%\loop-arena-staging`, fora do Git e com acesso só do usuário do Windows:

| Item | Conteúdo |
|---|---|
| `staging.env` | Senhas geradas. A caixa de e-mail usa `LOCAL_MAILBOX_USER` e `LOCAL_MAILBOX_PASSWORD`; o administrador do Keycloak usa `PREPUB_KEYCLOAK_ADMIN_PASSWORD` |
| `backup.pass` | Senha que cifra os backups |
| `tls/` | CA, certificados e chaves deste ambiente |
| `deploy/` | Cópia da configuração que os contêineres leem. Por isso o ambiente não depende do worktree que o criou |
| `backups/` | Backups cifrados. Nada é apagado automaticamente |

Os volumes `discstrike-staging-local-db` e `discstrike-staging-local-identity` são externos ao Compose, e `compose down --volumes` não os apaga. O `init` se recusa a substituir segredos ou volumes existentes. O realm só é importado na primeira execução. Para administrar o Keycloak, use `kcadm.sh` dentro do contêiner; o console não é publicado.

#### Atualizar

Para levar este checkout a uma homologação que já existe, sem perder dados:

1. Faça o backup dos dois bancos, como em [Recuperação](#recuperação).
2. Execute `scripts/staging-local.sh up`. Variáveis novas, como as dos limites, têm valor padrão; não é preciso mudar o `staging.env`.
3. Execute `scripts/keycloak-realm-update.sh discstrike-staging-local`, porque o realm só é importado na primeira vez. Leia antes o [efeito sobre as contas existentes](SEGURANCA.md#realm-já-importado).
4. [Revise as contas anteriores](#revisar-as-contas-anteriores) antes de informar o endereço a alguém.
5. Execute `scripts/staging-local-check.sh`.

#### Revisar as contas anteriores

Fechar o cadastro não retira quem já entrou. **Antes de disponibilizar a beta a partir de um realm que já existia, o operador precisa revisar todas as contas e cadastros pendentes e deixar com acesso só os convidados autorizados.** Nenhum script faz isso sozinho. Em um servidor, mantenha `HTTPS_BIND_ADDRESS=127.0.0.1` até terminar.

1. Entre no contêiner com `docker exec -it <contêiner do keycloak> bash` e faça login; a senha é pedida na tela:
   ```bash
   cd /opt/keycloak/bin
   ./kcadm.sh config credentials --config /tmp/review --server http://localhost:8080 --realm master --user admin
   ./kcadm.sh get users --config /tmp/review -r discstrike -q max=1000 --fields id,username,email,enabled,emailVerified
   ```
2. Compare cada conta com a lista de convidados autorizados pelo responsável. `emailVerified: false` indica um cadastro ou convite pendente, que ainda pode ser concluído pelo link ou pela recuperação.
3. Para cada conta **não autorizada**, retire o acesso: `./kcadm.sh update users/<id> --config /tmp/review -r discstrike --no-merge -s enabled=false`. Um cadastro pendente que não deveria existir pode ser removido com `./kcadm.sh delete users/<id> --config /tmp/review -r discstrike`.
4. Liste de novo, confira que só os autorizados estão com `enabled: true`, e apague o login com `rm /tmp/review`.
5. Reinicie o servidor do jogo para encerrar sessões abertas antes da revisão. Isso desconecta todos.

#### Testar sem tocar no ambiente persistente

```bash
scripts/staging-account-test.sh           # as duas partes ao mesmo tempo, cerca de 4 minutos
scripts/staging-account-test.sh limits    # só os limites e a configuração hospedada
scripts/staging-account-test.sh staging   # só a validação completa
```

Cada parte cria a própria pasta, porta, rede, imagens e volumes e remove tudo no final. O bloqueio por tentativas dura 10 segundos nesse ambiente, para não esperar o minuto real.

#### Confiança no certificado

A CA é criada pelo `init`, só pode assinar `loop-arena.localhost` e `mailpit`, e a chave dela é apagada logo depois. O servidor do jogo confia apenas nela; o Keycloak a soma às CAs públicas, para o envio de e-mail. Ela **não** é instalada no Windows. Os certificados valem 397 dias; para trocá-los, use `renew-certificates` e depois `up`.

Para abrir no navegador, importe `tls\ca.crt` só em um perfil de teste:

1. Abra o Chrome com um perfil separado: `& "C:\Program Files\Google\Chrome\Application\chrome.exe" --user-data-dir="$env:LOCALAPPDATA\loop-arena-staging\chrome-profile"`.
2. Nesse perfil, abra `chrome://certificate-manager/localcerts/usercerts` e, em **Certificados confiáveis**, importe `%LOCALAPPDATA%\loop-arena-staging\tls\ca.crt`.
3. Abra o endereço do jogo. O cadastro é por [convite](SEGURANCA.md#convidar-um-jogador): use o projeto `discstrike-staging-local` e um endereço fictício, como `pessoa@players.example.test`. A mensagem chega à caixa local.

**Antivírus que inspeciona HTTPS:** nesta máquina, o Kaspersky Premium troca o certificado antes de o navegador recebê-lo e mostra uma página própria de bloqueio. Importar a CA no navegador não resolve sozinho. Quem administra o computador precisa decidir se exclui os três endereços acima da verificação de conexões encriptadas. Não use a opção de continuar mesmo assim nem desative a proteção inteira. O passo 2 e a abertura do jogo no Chrome ainda não foram confirmados por causa disso.

Com `curl`, passe a CA em cada chamada: `curl --cacert <ca.crt> --ssl-revoke-best-effort https://play.loop-arena.localhost:8443/actuator/health`. A segunda opção só dispensa a lista de revogação, que uma CA local não publica.

#### Rede

- O gateway escreve os cabeçalhos `X-Forwarded-*` e apaga `X-Forwarded-Prefix`, `Forwarded`, `X-Real-IP` e `X-Original-*`. O Keycloak só aceita esses cabeçalhos do endereço fixo do gateway (`KC_PROXY_TRUSTED_ADDRESSES`), em uma rede interna própria.
- As páginas da conta têm [limite de requisições](SEGURANCA.md#limite-de-requisições).
- Do Keycloak passam `auth`, `token`, `certs`, `logout`, a descoberta OIDC, `login-actions` e `resources`. Administração, realm `master`, console da conta, métricas e saúde respondem 404.
- O servidor do jogo chega ao Keycloak pelo endereço público, pelo gateway e com TLS verificado. Só a rede que publica a porta tem saída para a internet.
- Os logs do gateway não gravam a query string, que leva códigos e links.
- Dentro da rede do Docker, o trecho entre o gateway e os serviços é HTTP.

#### Recuperação

O backup cobre os dois bancos. Para o da identidade, o `staging-db.sh` recebe o nome do banco e do serviço:

```bash
export BACKUP_PASSPHRASE_FILE="$LOCALAPPDATA/loop-arena-staging/backup.pass"
scripts/staging-db.sh backup discstrike-staging-local "$LOCALAPPDATA/loop-arena-staging/backups"
DATABASE=keycloak DATABASE_SERVICE=identity-postgres \
  scripts/staging-db.sh backup discstrike-staging-local "$LOCALAPPDATA/loop-arena-staging/backups"
```

Faça os dois em seguida: uma conta criada entre eles pode existir em um banco e não no outro. Para restaurar, siga [Backup e restauração](#backup-e-restauração): pare `gateway`, `web`, `server` e `keycloak`, restaure cada banco em um volume novo, com `DATABASE=keycloak` e a senha `PREPUB_KEYCLOAK_DB_PASSWORD` para o da identidade, e mude `POSTGRES_VOLUME` e `IDENTITY_VOLUME` no `staging.env`.

#### Resultado de 02/01/2027

Windows 11, Docker Desktop 29.10.2, Keycloak 26.8.4 e PostgreSQL 18.7.

| Verificação | Resultado |
|---|---|
| `staging-local-check.sh`, 206 s | Aprovado: HTTPS recusado sem a CA, rotas fechadas, cabeçalhos forjados ignorados, saúde, readiness, métricas só no loopback do servidor e logs sem senhas, links ou códigos |
| Contas e partida, 7 testes | Aprovados: cookie Secure, confirmação de e-mail, logout nos dois lados, recuperação, bloqueio de 60 s depois de 5 erros e partida com eventos por `wss` |
| Backup e restauração dos dois bancos | Todas as tabelas iguais à origem. Em uma cópia temporária do ambiente, as contas entraram e leram a mesma partida |
| Firefox 162 em um contêiner, com a CA só nele | Cadastro, e-mail na caixa local, login, sala com `wss` e logout, sem erros no console. Sem a CA, o site foi recusado. Execução manual, sem script no repositório |
| `compose down` seguido de `up`, 43 s | Contas, jogadores e eventos preservados |

Isto não comprova domínio e certificado públicos, entrega por um provedor de e-mail real, rede externa nem operação em um servidor hospedado. Cada validação deixa no banco do jogo os jogadores e a partida sintéticos; as contas do Keycloak são removidas.

### Homologação hospedada

**Nada disto foi executado em um servidor.** Os arquivos só foram conferidos pelo Compose, com valores sintéticos: só a porta 443 é publicada, não há receptor de e-mail local e nenhum valor obrigatório pode faltar. O gateway e o Keycloak são os mesmos da homologação local.

Antes, o responsável precisa autorizar e informar: o servidor, os dois nomes públicos, o certificado e a conta SMTP de um provedor real. O endereço só deve ser informado a quem for [convidado](SEGURANCA.md#convidar-um-jogador).

```bash
umask 077
cp infrastructure/docker/staging-hosted.env.example /etc/loop-arena/staging.env   # preencha
docker volume create <POSTGRES_VOLUME>
docker volume create <IDENTITY_VOLUME>
staging() {
  docker compose --env-file /etc/loop-arena/staging.env -f infrastructure/docker/staging.compose.yml \
    -f infrastructure/docker/staging-identity.compose.yml -f infrastructure/docker/staging-hosted.compose.yml "$@"
}
staging up -d --wait
```

Comece com `HTTPS_BIND_ADDRESS=127.0.0.1` e só troque pelo endereço público, com autorização, depois do passo 3. Se outro programa do servidor renovar o certificado, recrie o gateway com `staging up -d --force-recreate gateway`. Não há redirecionamento da porta 80.

Roteiro de verificação, com contas de teste criadas para isso e uma caixa de e-mail autorizada:

1. **Configuração:** `staging config --quiet` sem erros, e nenhum arquivo de variáveis no Git.
2. **No servidor, antes de publicar:** com os dois nomes apontados para `127.0.0.1` só no servidor, execute `scripts/staging-smoke.sh discstrike-staging https://<jogo>`. Sem `PUBLIC_SERVICE`, ele reprova qualquer porta fora do loopback, inclusive a do gateway.
3. **Contas:** se o realm já existia, execute `scripts/keycloak-realm-update.sh discstrike-staging` e [revise as contas anteriores](#revisar-as-contas-anteriores). Não publique antes disso.
4. **No servidor, depois da publicação autorizada:** troque `HTTPS_BIND_ADDRESS`, execute `staging up -d --wait` e `PUBLIC_SERVICE=gateway scripts/staging-smoke.sh discstrike-staging https://<jogo>`. Nesse modo, só o gateway pode estar publicado.
5. **De outra máquina:** `scripts/staging-gateway-check.sh https://<jogo> https://<identidade>`, sem `CA_FILE`. Confirma certificado público, rotas fechadas e cookie. Confira também que só a porta 443 responde.
6. **E-mail real:** conferir que o cadastro público está fechado, convidar uma conta de teste, aceitar o convite e entrar. Conferir remetente, pasta de spam e, com o provedor, SPF, DKIM e DMARC do domínio.
7. **Recuperação de senha:** pedir a recuperação da conta de teste, abrir o link recebido e criar outra senha. A nova entra, a antiga não, e o mesmo link não funciona de novo. Pedir uma vez para um endereço de teste sem conta e conferir que a página mostra a mesma mensagem.
8. **Senha:** uma senha curta é recusada no convite e na recuperação, com o motivo.
9. **Bloqueio:** depois de 5 erros em uma conta de teste, a senha certa é recusada com a mensagem de senha errada. Passado 1 minuto, sem novos erros, a senha certa volta a entrar.
10. **Limite de requisições:** com `GATEWAY_LOGIN_BURST=2` e `GATEWAY_LOGIN_RATE=1` por alguns minutos, poucos envios bastam para ver o 429 em um cliente; outro, em rede diferente, entra normalmente. Depois, restaure os valores. Se houver outro proxy na frente, este passo mostra se `GATEWAY_TRUSTED_PROXY` está certo.
11. **Jogo:** login, partida entre duas contas em redes diferentes, com WebSocket, e logout.
12. **Backup:** backup e restauração dos dois bancos em volumes novos.
13. **Logs:** nenhuma senha, link ou código.

Registre data, versão, resultado e quem executou cada passo, sem copiar credenciais, links ou e-mails.

### Antes do primeiro deploy

Falta definir, com o responsável pelo projeto:

- **Host e acesso:** máquina com Docker, quem opera e como se conecta; limites de CPU e memória por contêiner, depois da medição de carga (6.2).
- **Endereço e HTTPS:** domínio, certificado e como ele é renovado. O gateway da [homologação hospedada](#homologação-hospedada) já encaminha o WebSocket.
- **Identidade:** endereço público do Keycloak, conta do provedor de e-mail, quem envia os convites e frequência do backup (6.6).
- **Imagens:** registro e forma de publicação, com digest. Hoje elas só são criadas localmente.
- **Segredos:** onde ficam o arquivo de variáveis e a senha dos backups. No Compose, quem acessa o Docker consegue ler as variáveis dos contêineres.
- **Backups:** RPO, RTO, frequência, agendamento, retenção, descarte e cópia fora do host.
- **Logs e métricas:** prazo de retenção, coletor e destino dos alertas.
- **Banco:** hoje o servidor usa o usuário dono do banco, que também executa as migrations. Separar um usuário com menos privilégios continua pendente.

Referências: [endpoints do Actuator](https://docs.spring.io/spring-boot/reference/actuator/endpoints.html), [logs estruturados](https://docs.spring.io/spring-boot/reference/features/logging.html#features.logging.structured), [pg_dump](https://www.postgresql.org/docs/18/app-pgdump.html) e [pg_restore](https://www.postgresql.org/docs/18/app-pgrestore.html).

## Observabilidade

O que já existe na homologação está em [Saúde e métricas](#saúde-e-métricas) e [Logs](#logs). Métricas próprias do jogo, `traceId`, coletor e alertas continuam propostos.

- Spring Boot Actuator: liveness/readiness/health em rede restrita. Não expor detalhes, env, heapdump ou outros endpoints sensíveis publicamente.
- Micrometer: quantidade de partidas ativas, sessões WS, ticks/s e atraso de tick, tempo de simulação, comandos rejeitados/duplicados, tempo de recuperação, latência HTTP e pool de threads/DB. Evitar tags de alta cardinalidade (matchId, playerId) nas métricas.
- Logs estruturados UTC, traceId, matchId e shotId para rastreio, sem payload sensível. Prometheus e Grafana opcionais.
- Alertas: erro de autenticação anômalo, quedas de WS, simulações stuck, falhas de recuperação/migrations, p95 latência, saturação CPU/heap, falta de disco/backup. Definir runbook e limiares por métricas reais.
- Backups PostgreSQL, retenção definida, testes de restauração, snapshot dos estados das partidas, histórico de versões de config. RPO/RTO a aprovar antes de produção.

## Custos e escala

Começar em ambiente local e depois VM/VPS pequena para beta limitada; dimensionar com perfis reais a partir da [medição local de desempenho](DESEMPENHO.md). Não prometer número de jogadores ou custo sem benchmark e provedores definidos. Adotar Redis, relay STOMP e multi-instância apenas quando necessário, com propriedade exclusiva da partida. Separar tráfego estático e API futuramente, mas manter regras de mesma origem/auth.
