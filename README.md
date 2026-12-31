# OBD Classic — diagnóstico OBD2 para iPhone

Aplicativo iOS nativo (Swift + SwiftUI) que conversa com um adaptador OBD2 ELM327 por Bluetooth LE ou Wi-Fi, lê sensores em tempo real, códigos de falha, quadro congelado e monitores, e ajuda a interpretar os dados. Veículo prioritário: **Chevrolet Classic (Corsa Classic) 2014, versão básica**.

## Situação atual — leia antes de usar

| Item | Situação |
|---|---|
| Código do núcleo, do app e dos testes | Escrito |
| Compilação | Feita no GitHub Actions (macOS), que também gera o IPA não assinado. |
| Testes automatizados | Rodam no GitHub Actions a cada envio. |
| Teste com adaptador real | Feito com um adaptador BLE genérico, instalado por sideload. |
| Compatibilidade com o Corsa Classic 2014 | **Parcialmente confirmada em um veículo** (Classic 2014 1.0, adaptador BLE genérico "OBDBLE"): conexão, protocolo ISO 14230-4 KWP2000 fast init, VIN, sensores e leitura de falhas funcionaram com a ignição ligada. A comunicação caía ao dar partida; a recuperação automática foi adicionada e ainda precisa ser confirmada no carro. |

O roteiro de validação abaixo ainda não foi cumprido por inteiro (falta, por exemplo, o teste prolongado com o motor em funcionamento).

## Arquitetura

```
Packages/OBDCore/            Núcleo em Swift puro (só Foundation) — testável sem iPhone
  Transport/                 OBDTransport (contrato do canal de bytes), perfis seriais BLE
  ELM/                       ELM327Client (fila de comandos, tempo limite, eco) e parser de respostas
  OBD/                       Protocolos, PIDs, DTCs, monitores, freeze frame, OBDService
  Knowledge/                 Base de conhecimento de códigos de falha
  Vehicle/                   Perfil do veículo, estimativa de consumo
  Analysis/                  Regras da "Análise do Veículo"
  Storage/                   Histórico local em JSON, comparação de diagnósticos
  Report/                    Conteúdo do relatório
  Tests/                     Testes + adaptador/ECU SIMULADOS (só no alvo de testes)
App/OBDScan/                 Aplicativo
  Transport/                 BLETransport (CoreBluetooth), WiFiTransport (Network.framework)
  AppModel.swift             Estado: conexão, leitura contínua, reconexão, falhas, histórico
  Views/                     Início, Conectar, Sensores, Falhas, Análise, Histórico, Configurações
  Report/PDFExporter.swift   Relatório em PDF
project.yml                  Definição do projeto Xcode (XcodeGen)
.github/workflows/ci.yml     Testes + compilação + IPA não assinado em macOS
```

Pontos de extensão:

- **Novo tipo de adaptador**: implementar `OBDTransport`. O restante do app não conhece o meio físico.
- **Novo veículo**: cadastrar em Configurações; observações específicas entram em `VehicleNotes`.
- **Comandos específicos de montadora**: hoje não existe nenhum. `OBDService` só envia os serviços genéricos 01, 02, 03, 04, 07, 09 e 0A. Um módulo proprietário futuro deve ser um tipo separado, com cada comando documentado (finalidade, parâmetros, riscos) e testado.

## Tecnologias

Swift 5.9+, SwiftUI, Swift Charts, CoreBluetooth, Network.framework, Swift Concurrency (actors), XCTest, XcodeGen. iOS 16 ou superior. Histórico em arquivos JSON locais (sem servidor, sem Core Data — mais simples de testar e de migrar). Sem dependências de terceiros. CoreLocation não é usado.

## Adaptadores

O iOS não oferece o perfil serial do Bluetooth clássico (SPP) a apps comuns. Por isso:

| Tipo | Suporte |
|---|---|
| ELM327 **Bluetooth LE** (4.0+) | Sim. O app descobre o canal serial no próprio adaptador: perfis conhecidos `FFF0`, `FFE0`, `18F0`, Nordic UART e Microchip/ISSC; se nenhum bater, usa qualquer serviço com uma característica de escrita e outra de notificação. |
| ELM327 **Wi-Fi** | Sim, por TCP (padrão `192.168.0.10:35000`, configurável). |
| ELM327 Bluetooth clássico (pareia com PIN 1234) | **Não funciona no iPhone.** |
| Adaptadores MFi (ex.: OBDLink MX+) | Não suportado (exige programa MFi da Apple). |

Nenhum adaptador foi testado com este app. Modelos BLE que usam os perfis acima segundo documentação ou relatos públicos: OBDLink CX (`FFF0`, documentado pelo fabricante), Vgate iCar Pro BLE, Veepeak OBDCheck BLE, vLinker (modo BLE) e clones "ELM327 BLE 4.0".

Atenção para o Corsa: se o veículo usar linha K (ISO 9141-2 ou KWP2000), clones baratos de ELM327 costumam ter o circuito da linha K mal implementado. Prefira um adaptador de fabricante conhecido.

## Protocolos

O app **não presume** o protocolo. Sequência na conexão:

1. `ATZ`, `ATE0`, `ATL0`, `ATS0`, `ATH0`, `ATAT1`;
2. `ATSP0` (busca automática do adaptador) + `0100`, com espera longa para a inicialização lenta da linha K;
3. se falhar, tenta um a um: KWP2000 fast init, KWP2000 5 baud, ISO 9141-2, CAN 11/500, CAN 29/500, CAN 11/250, CAN 29/250;
4. `ATDPN` para registrar o protocolo encontrado, exibido na tela Conectar e salvo no perfil do veículo.

A pesquisa feita não encontrou documentação confiável sobre o protocolo ou o modelo da central do Classic 2014. No veículo testado, a detecção automática encontrou ISO 14230-4 KWP2000 (fast init), ou seja, linha K. Nessa linha, a sessão com a central se perde com quedas de tensão (partida do motor) ou ao desligar a ignição; o app detecta as leituras seguidas sem resposta, fecha o protocolo (`ATPC`) e o reabre sem desconectar do adaptador. A tela "Registro da comunicação" mostra os comandos e respostas brutos para diagnóstico.

## PIDs implementados (serviço 01)

Só aparecem como disponíveis os PIDs que a ECU declarar nos mapas `0100`/`0120`/`0140`…

- **Motor**: 0C rotação, 0D velocidade, 05 temperatura do líquido, 0F temperatura do ar, 04 carga, 11 e 45 borboleta, 0E avanço, 0B MAP, 10 MAF, 33 pressão atmosférica, 43 carga absoluta, 1F tempo ligado, 5C temperatura do óleo, 46 temperatura ambiente
- **Combustível**: 03 status do sistema, 06/07 STFT/LTFT banco 1, 08/09 banco 2, 2F nível, 0A pressão, 14–1B sondas lambda (tensão), 24/34 sonda banda larga, 44 lambda comandado, 52 % etanol, 5E consumo, 51 tipo de combustível
- **Elétrico**: 42 tensão do módulo; tensão no conector medida pelo adaptador (`ATRV`), sempre identificada como tal
- **Outros**: 01 monitores e MIL, 1C padrão OBD, 21 e 31 distâncias, 30 ciclos de aquecimento

Situações exibidas: Disponível, Não suportado, Sem resposta, Resposta inválida, Comunicação interrompida. Não há valor fictício nem modo de demonstração.

O consumo é uma **estimativa** (por MAF, ou por MAP + rotação + temperatura do ar com eficiência volumétrica presumida de 80%) e só é calculado depois que o usuário informa o combustível no tanque. As premissas aparecem junto do valor.

## Painel de instrumentos

A tela inicial traz um painel com conta-giros, velocímetro, temperatura, combustível (se a ECU informar), tensão, os demais sensores acompanhados e uma fileira de luzes de advertência. Cada luz tem origem declarada:

| Luz | Origem |
|---|---|
| Injeção (MIL) | Informada pela ECU (PID 01), relida a cada poucos segundos — acompanha a luz do carro |
| Códigos | Resultado da última leitura de falhas feita na sessão |
| Temperatura, Bateria, Combustível, Comunicação | Alertas calculados pelo app sobre os dados lidos (limites genéricos) |
| Óleo, ABS, Airbag, Freio | **Sem acesso pelo OBD2 genérico.** Ficam sempre apagadas e marcadas como "sem acesso", mesmo que acendam no carro |

O carro 3D do topo é um modelo genérico montado com formas simples (SceneKit); o capô acende na cor do alerta mais grave. O usuário pode trocá-lo por uma foto do próprio veículo.

## Computador de bordo

Enquanto o app está conectado, a viagem é registrada: distância, tempo de motor ligado, tempo em movimento, velocidade média (geral e em movimento), velocidade máxima, combustível e consumo estimados, e nível do tanque no início e no fim (se a ECU fornecer o PID 2F). A viagem é salva ao desconectar, ou pelo menu do cartão "Viagem atual", e fica em Histórico > Viagens.

- A distância é a integração da velocidade informada pela ECU — não é o hodômetro.
- Trechos sem leitura por mais de 5 s (falha de comunicação) não são contados, em vez de estimados.
- Combustível e consumo dependem da estimativa de vazão (ver PIDs) e exigem que o usuário informe o combustível no tanque.
- O registro só acontece com o app aberto em primeiro plano.

## Outros serviços

| Serviço | Função |
|---|---|
| 03 / 07 / 0A | Códigos confirmados / pendentes / permanentes (P, C, B, U) |
| 02 | Quadro congelado (freeze frame) |
| 04 | Limpeza das falhas — somente após confirmação do usuário |
| 09 | VIN (02), calibração (04), nome da central (0A), quando a ECU fornecer |

Base de conhecimento: cerca de 60 códigos P0 genéricos em português, com sistema, gravidade estimada, causas possíveis, componentes e verificações. Códigos P1 (definidos pelo fabricante) são identificados como tal e **não recebem descrição**, porque não há documentação confiável da GM incorporada.

## O que esperar no Corsa Classic 2014

Disponível pelo OBD2 genérico, **se a ECU responder**: sensores do motor, correções de combustível, sonda lambda, códigos de falha, freeze frame, monitores e limpeza de falhas. Quais PIDs existem só se sabe ao conectar.

Fora do alcance desta versão (dependem de comandos proprietários da GM, não documentados aqui): ABS, airbag, imobilizador, painel, carroceria, testes de atuadores, adaptações, descrição de códigos P1, parâmetros específicos da central.

## Ainda não suportado

- Comandos proprietários de qualquer montadora
- Adaptadores Bluetooth clássico e MFi
- Leitura em segundo plano (com a tela bloqueada)
- Serviço 06 (resultados de testes dos monitores) e serviço 05
- Mais de uma ECU respondendo em multi-frame simultâneo no CAN
- Tela de abertura personalizada

## Testes

`Packages/OBDCore/Tests` (XCTest), com adaptador e ECU **simulados** — claramente marcados e fora do aplicativo:

- interpretação das respostas do ELM327 (espaços, várias linhas, multi-frame, erros, lixo);
- identificação do protocolo (KWP, ISO 9141, CAN, busca manual, ignição desligada);
- leitura de rotação, temperatura, velocidade e demais PIDs; PID não suportado, sem resposta, resposta inválida ou de outro PID;
- DTCs confirmados, pendentes e permanentes em KWP e CAN; limpeza só com confirmação;
- freeze frame, monitores, VIN;
- tempo esgotado, queda de conexão, reconexão, comandos concorrentes;
- escolha do canal serial BLE; regras de análise; base de códigos; estimativa de consumo; histórico local; conteúdo do relatório.

```bash
swift test --package-path Packages/OBDCore     # macOS ou Linux
```

Não cobertos por teste automatizado (exigem hardware): CoreBluetooth e TCP reais, e a renderização do PDF.

## Gerar e instalar a versão de testes

Compilar para iOS exige macOS com Xcode 15 ou superior.

**Com um Mac**

```bash
brew install xcodegen
xcodegen generate
open OBDScan.xcodeproj
```

No Xcode: alvo OBDScan > Signing & Capabilities > escolha o seu Team (um Apple ID gratuito serve) e troque o Bundle Identifier. Conecte o iPhone, ative o Modo de Desenvolvedor (Ajustes > Privacidade e Segurança) e rode. Com conta gratuita o app vale 7 dias; com o Apple Developer Program (pago), 1 ano e distribuição por TestFlight.

**Sem Mac (a partir do Windows)**

1. Suba o repositório para o GitHub. O workflow `CI` roda os testes e gera o artefato `OBDScan-unsigned-ipa`.
2. Baixe o artefato e instale no iPhone com uma ferramenta de sideload que assine com o seu Apple ID (por exemplo, Sideloadly ou AltStore). Com conta gratuita, a instalação precisa ser refeita a cada 7 dias.
3. No iPhone: ative o Modo de Desenvolvedor e confie no seu perfil em Ajustes > Geral > VPN e Gerenciamento de Dispositivo.

## Conectar o OBD2

1. Encaixe o adaptador no conector OBD (sob o painel, lado do motorista).
2. Ligue a ignição (o motor pode ficar desligado para ler falhas).
3. **BLE**: não pareie nos Ajustes do iOS. Abra o app > Conectar ao veículo > escolha o adaptador na lista.
   **Wi-Fi**: em Ajustes > Wi-Fi, entre na rede do adaptador; no app, escolha Wi-Fi, confira IP e porta e conecte.
4. Aguarde a detecção do protocolo (na linha K pode levar mais de 10 s).

## Roteiro de validação no veículo

Só depois destes passos a compatibilidade pode ser declarada:

1. Conectar e anotar protocolo, tipo de detecção (automática ou manual) e quantidade de PIDs suportados.
2. Conferir rotação e velocidade com o painel, e temperatura com o comportamento do eletroventilador.
3. Ler falhas com o motor desligado; se houver um scanner de referência, comparar os códigos.
4. Deixar o painel de sensores rodando por 20 minutos e observar a qualidade da conexão e os "Sem resposta".
5. Desligar e religar a ignição com o app aberto para verificar a reconexão.
6. Gerar a análise, salvar o diagnóstico e exportar o PDF.

## Segurança

O app só lê. O único comando que altera a ECU é o serviço 04, exigido por código que venha de uma confirmação do usuário (`ClearConfirmation`). Há intervalo mínimo entre comandos (ajustável), tempo limite por comando, validação de que cada resposta corresponde ao pedido feito e tratamento de queda de conexão. Não opere o app enquanto dirige.
