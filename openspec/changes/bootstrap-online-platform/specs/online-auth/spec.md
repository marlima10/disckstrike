## ADDED Requirements

### Requirement: Sessão autenticada

O servidor SHALL autenticar por OIDC com Keycloak, associar o jogador à identidade estável issuer/subject e proteger a sessão e operações mutáveis. O browser SHALL NOT receber tokens de refresh/access para guardar em localStorage.

#### Scenario: Jogador autenticado

- **WHEN** um usuário conclui o login OIDC com sucesso
- **THEN** GET /api/v1/auth/me SHALL retornar a identidade e perfil permitido

#### Scenario: Acesso anônimo

- **WHEN** um cliente sem sessão consulta recurso protegido
- **THEN** o servidor SHALL negar acesso sem revelar dados privados

### Requirement: Contas em ambiente público

Antes da abertura ao público, o provedor de identidade SHALL exigir e-mail verificado, oferecer recuperação de senha e bloquear temporariamente a conta após tentativas de login malsucedidas repetidas.

#### Scenario: E-mail não verificado

- **WHEN** um usuário cadastrado sem e-mail verificado tenta entrar no ambiente público
- **THEN** o acesso SHALL ser negado até a verificação do e-mail

#### Scenario: Recuperação de senha

- **WHEN** alguém solicita recuperação de senha para qualquer endereço
- **THEN** a resposta SHALL NOT revelar se o endereço está cadastrado

### Requirement: Beta por convite

Durante a beta, o provedor de identidade SHALL manter o cadastro público fechado. A conta SHALL ser criada pelo administrador, sem senha, e o jogador SHALL confirmar o e-mail e criar a própria senha por um link enviado pelo provedor. Reabrir o cadastro público SHALL exigir nova decisão do responsável pelo projeto.

#### Scenario: Cadastro público

- **WHEN** um visitante tenta abrir o cadastro, inclusive pelo endereço direto
- **THEN** o provedor SHALL recusar sem receber dados de conta

#### Scenario: Convite aceito

- **WHEN** o convidado abre o link recebido e cria uma senha que segue a política
- **THEN** o e-mail SHALL ficar confirmado, a conta SHALL poder entrar e o link SHALL NOT funcionar de novo

#### Scenario: Convite não aceito

- **WHEN** alguém tenta entrar com uma conta convidada antes de o convite ser aceito
- **THEN** o acesso SHALL ser negado

#### Scenario: Realm com contas anteriores

- **WHEN** a beta é disponibilizada a partir de um realm que já tinha contas ou cadastros pendentes
- **THEN** o operador SHALL revisá-los antes e manter acesso somente para os convidados autorizados

### Requirement: Autorização por recurso e CSRF

A aplicação SHALL verificar membership/papel em API REST e inscrição WS, validar CSRF para mutações e CONNECT e negar publicação direta ao broker.

#### Scenario: Inscrição em partida alheia

- **WHEN** um jogador tenta se inscrever em destino WS de partida privada sem associação
- **THEN** a inscrição SHALL ser recusada sem transmitir frames ou eventos daquela partida
