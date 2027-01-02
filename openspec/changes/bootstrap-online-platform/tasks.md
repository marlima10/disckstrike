## 1. Fundação e decisões

- [x] 1.1 Revisar stack/ADRs e decidir IdP, regras digitais e escopo MVP com responsável.
- [x] 1.2 Inicializar Maven Wrapper, parent Boot 4.2.1, Java 25, módulos engine/server; testes mínimos.
- [x] 1.3 Inicializar Angular 22, CLI/Node/TS compatíveis e scripts, lockfile, layout Loop Arena.
- [x] 1.4 Configurar PostgreSQL e Keycloak para desenvolvimento, com `.env.example` sem segredos. Verificar que os dois serviços ficam saudáveis no Compose. Acompanhar as entregas 1.6 a 1.9 na [issue #12](https://github.com/marlima10/ProjectLoopArena/issues/12).
- [x] 1.5 Criar CI, JaCoCo, testes, ArchUnit, lint e README de execução; rodar build real.
- [x] 1.6 Criar a imagem Docker do servidor com build multiestágio, Java 25, Maven Wrapper e execução sem privilégios. Após a tarefa 1.2, verificar o build da imagem e a resposta da rota de saúde no contêiner. [Issue #44](https://github.com/marlima10/ProjectLoopArena/issues/44).
- [x] 1.7 Criar a imagem Docker do frontend Angular com build via lockfile e Nginx como proxy REST e WebSocket na mesma origem. Após a tarefa 1.3, verificar o build da imagem e o acesso direto a uma rota do Angular. [Issue #45](https://github.com/marlima10/ProjectLoopArena/issues/45).
- [x] 1.8 Integrar as imagens das tarefas 1.6 e 1.7 ao Compose com PostgreSQL e Keycloak, rede interna e verificações de saúde. Validar `docker compose config`, subir com `docker compose up --build` e confirmar que a rota de saúde do backend responde pelo proxy. [Issue #46](https://github.com/marlima10/ProjectLoopArena/issues/46).
- [x] 1.9 Automatizar o teste de fumaça do ambiente da tarefa 1.8. Verificar que o frontend abre e chama o backend pelo proxy. Confirmar que uma falha gera código de saída diferente de zero, registra logs e encerra os serviços de teste. Documentar o comando local e reutilizá-lo na CI da tarefa 1.5. [Issue #47](https://github.com/marlima10/ProjectLoopArena/issues/47).

## 2. Engine Java

- [x] 2.1 Criar value objects e config versionada, unidades e validação.
- [x] 2.2 Portar scoring, zonas, posições válidas e fronteiras com testes JUnit.
- [x] 2.3 Portar integração fixed-step, colisões, restituição, giro e atrito; métricas.
- [x] 2.4 Implementar regra de turno, 8 tentativas, desempate, intervalo e melhor de cinco (relógio externo); anular e repetir após falha física (ADR 019).
- [x] 2.5 Extrair fixtures autorizadas do simulador 0.3; testar paridade, determinismo e degenerações.
- [x] 2.6 Medir cobertura e validar critérios PHY/RULE do plano de testes.

## 3. Identidade e salas

- [x] 3.1 Definir migrations player, room, room_member, match e restantes; Testcontainers PostgreSQL.
- [x] 3.2 Integrar Spring Security OIDC/BFF, sessão, CSRF e perfil autorizado; testes de acesso.
- [x] 3.3 Implementar lobby/sala pública e privada, convite opaco, capacidade 2, prontidão e owner.
- [x] 3.4 Implementar início da partida, sorteio persistido e checkpoint inicial.
- [x] 3.5 Documentar rotas e garantir autorização por recurso, testes de concorrência de entrada.

## 4. Comandos e persistência

- [x] 4.1 Implementar coordenador serial, agregado/versionamento, deadline UTC e scheduler.
- [x] 4.2 Implementar POST shots validado, commandId + hash e retorno 202 durável; testar retries/corridas.
- [x] 4.3 Runner de ticks fora de transação e checkpoint/score/turno em commit de liquidação; persistir lançamento anulado (ADR 019).
- [x] 4.4 Implementar timeout, intervalo de 60 s com prontidão dos dois jogadores, resultado, desistência, desconexão e novo prazo após lançamento anulado (ADRs 015, 016 e 019).
- [x] 4.5 Implementar GET snapshot, shot, eventos e histórico; recuperação após falha.
- [x] 4.6 Validar contratos, códigos de erro, transações, restart e cobertura.

## 5. Realtime e frontend

- [x] 5.1 Configurar WebSocket/STOMP same-origin, CSRF CONNECT, membership em SUBSCRIBE e negar SEND ao broker.
- [x] 5.2 Publicar eventos duráveis pós-commit, inclusive SHOT_VOIDED, e frames completos limitados ~20 Hz.
- [x] 5.3 Implementar telas login/perfil/lobby, sala/prontidão e controles Canvas com linha de mira de 250 mm configurável, sem mira automática (ADRs 014 e 017).
- [x] 5.4 Consumo de snapshots, interpolação, placar e relógio server-authoritative.
- [x] 5.5 Reconexão, buffer/ordem/deduplicação, GET snapshot e retry commandId sem duplicar.
- [x] 5.6 Testar dois contextos de navegador, teclado/touch e autorização. Preservar simulador original.

## 6. Beta e aceite

- [x] 6.1 Executar mvnw verify, frontend tests/build, Playwright, integração e testes de segurança.
- [x] 6.2 Medir carga inicial, CPU/GC, latência e atraso de tick; ajustar sem alterar física silenciosamente.
- [ ] 6.3 Configurar health/metrics, logs e backup/restauração em staging.
- [ ] 6.6 Antes da abertura pública: configurar e testar no Keycloak verificação de e-mail, recuperação de senha e bloqueio por tentativas (ADR 018).
- [x] 6.4 Revisar documentação/contratos, resolver ou documentar pendências e resultados reais.
- [ ] 6.5 Validar mudança OpenSpec, finalizar critérios de aceite; arquivar somente após aprovação e execução real.

### Evidências do staging local persistente

O [PR #85](https://github.com/marlima10/ProjectLoopArena/pull/85), integrado no commit `2bb3b44`, adicionou a [homologação local persistente](../../../docs/DEVOPS.md#homologação-local-persistente). Backend CI, Frontend CI, Smoke test, Dependency check e CodeQL passaram no PR.

- **6.3 — [#39](https://github.com/marlima10/ProjectLoopArena/issues/39).** Validados HTTPS no loopback, liveness, readiness, métricas restritas, logs e persistência após reinício. Os bancos do jogo e do Keycloak foram restaurados em volumes novos. As tabelas conferiram e o ambiente restaurado permitiu autenticar e consultar a mesma partida. A validação em host de staging externo e a definição de RPO/RTO seguem pendentes.
- **6.6 — [#78](https://github.com/marlima10/ProjectLoopArena/issues/78).** Sete testes funcionais no staging local cobriram confirmação de e-mail, recuperação com mensagem uniforme, bloqueio temporário, sessão com cookie Secure, logout e eventos de partida por WSS. O envio usou SMTP local autenticado com TLS. A política de senha, os limites do proxy e a privacidade das contas foram tratados depois, na [proteção das contas](#evidências-da-proteção-das-contas-66). Consulte [SEGURANCA.md](../../../docs/SEGURANCA.md#homologação-local).
- **6.5 — [#41](https://github.com/marlima10/ProjectLoopArena/issues/41).** As evidências locais e os resultados do PR integram o aceite. A conclusão da fase e o arquivamento aguardam a validação hospedada e as pendências de pré-publicação.

### Evidências da proteção das contas (6.6)

O responsável pelo projeto aprovou a beta por convite, registrada em [online-auth](specs/online-auth/spec.md). Os testes abaixo passaram em 2027-01-02, em ambientes locais descartáveis, com contas e e-mails sintéticos. O staging persistente não foi alterado e continua com as regras anteriores.

- **Convite e senha** (`scripts/keycloak-prepublication-test.sh`): cadastro público fechado, convite de uso único que confirma o e-mail, política de senha no convite e na recuperação, e bloqueio temporário. Um realm com as regras antigas foi atualizado, e o restante da configuração do realm e do cliente, inclusive o SMTP, ficou igual.
- **Contas no staging** (`scripts/staging-account-test.sh staging`): convite e reenvio entregues à caixa sintética, com a senha criada pelo link novo; recuperação, logout, partida por WSS e restauração dos bancos.
- **Limites do gateway** (`scripts/staging-account-test.sh limits`): limites por endereço nos fluxos de conta e endereço do cliente aceito só do proxy confiável. A conferência de portas recusou uma porta fora do loopback e, no modo de depois da publicação, outro serviço além do gateway.
- **Regressão:** `scripts/staging-rehearsal.sh` e `scripts/staging-db-test.sh` passaram.

A 6.6 continua aberta. Faltam:

- domínio público com certificado HTTPS válido e envio por SMTP externo;
- o [roteiro da homologação hospedada](../../../docs/DEVOPS.md#homologação-hospedada), com a revisão das contas anteriores antes de disponibilizar a beta;
- a avaliação, pelo responsável, dos limites de privacidade descritos em [SEGURANCA.md](../../../docs/SEGURANCA.md).
