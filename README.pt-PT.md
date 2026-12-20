<p align="center"><img src="icons/app-icon.png" width="160" alt="HDR Lock"></p>

# HDR Lock

*[English](README.md) · Português*

Uma app minúscula para a barra de menu do macOS que põe o ecrã externo em
**10-bit · HDR10 · RGB (4:4:4) · Full Range**, o melhor sinal que o monitor aceita, e
o mantém assim: ao arrancar, ao acordar, ao religar o cabo, ao mudar de resolução.
Quando esse modo não está disponível, explica porquê.

## Porquê

Fiz isto para tirar o máximo partido do meu monitor (um VG32AQL1A, 2560×1440, ligado a
um Mac com Apple Silicon).

A 120 Hz com HDR ligado, o macOS escolhe sozinho o sinal **10-bit HDR10 YCbCr 4:2:2
Limited Range**, e as Definições do Sistema não têm nenhuma opção para mudar isso. Na
prática, isso quer dizer duas perdas de qualidade em relação ao que o monitor consegue
mostrar:

- **YCbCr 4:2:2**: a cor vai com metade da resolução na horizontal (*chroma
  subsampling*). Nota-se em texto colorido e em contornos finos, que ficam com franjas.
- **Limited Range**: os valores vão de 64 a 940 (em 10-bit) em vez de 0 a 1023. Se o
  monitor não fizer a conversão bem, os pretos ficam acinzentados e os brancos baços.

E, no entanto, a ligação suporta **10-bit RGB Full Range com HDR10 a 120 Hz**: cor
completa em cada píxel (4:4:4) e a gama toda. O macOS só não o escolhe por defeito, nem o
deixa escolher.

O [BetterDisplay](https://github.com/waydabber/BetterDisplay) resolve isto (e mais cem
coisas). O HDR Lock faz só isto: uma app pequena, sem configuração, assinada e notarizada.

## O que o macOS oferece

Para cada resolução/frequência, o WindowServer tem uma lista de modos de saída. No meu
monitor, a 2560×1440 @ 120 Hz, é esta (`HDRLock --list`):

```
* 0 10-bit HDR10 RGB Full Range <- alvo
  1 10-bit HDR10 YCbCr 4:2:2 Limited Range      ← o que o macOS escolhe sozinho
  2 10-bit SDR RGB Full Range
  3 10-bit SDR YCbCr 4:2:2 Limited Range
  4 8-bit SDR RGB Full Range
  5 8-bit SDR YCbCr 4:4:4 Limited Range
  6 8-bit SDR YCbCr 4:2:2 Limited Range
```

## Quando não está disponível: largura de banda

10-bit RGB precisa de 30 bits por píxel, contando com o *blanking*. O
`HDRLock --diagnose` mostra quanto precisa cada frequência e quanto a ligação aguenta:

```
Ligação DisplayPort: 4 vias a 5.4 Gbps (HBR2) (cerca de 17,3 Gbit/s úteis).
O monitor anuncia 10-bit HDR10 RGB Full Range: sim
  2560×1440 @ 144 Hz   17,8 Gbit/s  ✗
  2560×1440 @ 120 Hz   14,9 Gbit/s  ✓  ← atual
  2560×1440 @  60 Hz    9,4 Gbit/s  ✓
```

Ou seja, na minha montagem os 120 Hz cabem e os 144 Hz não, por pouco. A entrada
DisplayPort do meu monitor é 1.2 (HBR2), por isso é um limite do hardware: **120 Hz é o
máximo com 10-bit RGB Full Range**, e é por isso que o HDR Lock o põe aí. Um monitor com
DisplayPort 1.4 (HBR3, cerca de 25,9 Gbit/s) e um cabo DP 1.4 já levariam os 144 Hz. Quando
o modo falta, o menu explica porquê:

- o monitor não anuncia HDR10, ou não anuncia 10-bit RGB Full Range;
- a frequência atual precisa de mais largura de banda do que a ligação aguenta, e indica
  as frequências que funcionam;
- a ligação é **HDMI**: o HDMI 2.0 aguenta cerca de 14,4 Gbit/s, por isso usa DisplayPort
  1.2 ou mais recente (serve um cabo USB-C/Thunderbolt para DisplayPort) ou HDMI 2.1 nos
  dois lados;
- só **2 das 4** vias DisplayPort estão em uso (acontece muito com hubs e docks USB-C);
- a ligação está à velocidade do **DisplayPort 1.2**: um cabo DP 1.4 só ajuda se a entrada
  do monitor também for DP 1.4 (o macOS não diz qual dos lados é o limite). Se o monitor for
  DP 1.2, a app diz qual é a frequência máxima que funciona.

## Como funciona

- Cada modo de saída é uma *LinkDescription* de 16 bytes: `{BitDepth, Range, EOTF,
  PixelEncoding}`. A app lê a lista com `SLSGetDisplayOutputModeLinkDescriptions` e pede
  ao WindowServer o modo `{10, Full, PQ, RGB}` com `SLSSetDisplayOutputMode` (APIs
  privadas do SkyLight). O próprio macOS liga o HDR e grava a escolha em
  `/Library/Preferences/com.apple.windowserver.displays.plist`.
- Para confirmar o que vai mesmo no cabo, lê (só leitura) o *color element* ativo do DCP
  do ecrã através do `IOMobileFramebuffer`, e compara-o com a lista `ColorElements` do
  IORegistry. O diagnóstico usa também `TimingElements` (que modos de cor cada timing
  permite) e `IOPortTransportStateDisplayPort` (tipo de porta, vias, velocidade).
- Volta a verificar ao arrancar, quando os ecrãs mudam (`CGDisplayRegisterReconfigurationCallback`),
  ao acordar do sleep e a cada 30 s. Se já estiver certo, não faz nada.
- Se outra app estiver a mudar o modo ao mesmo tempo (o BetterDisplay, por exemplo), o
  HDR Lock percebe que está a "lutar" e pausa um minuto em vez de ficar em ciclo.
- As APIs privadas são carregadas em tempo de execução (`dlopen`/`dlsym`). Nada privado é
  ligado ao binário, e a app corre com o hardened runtime que a notarização exige.

## Instalar

1. Descarrega o `HDR-Lock-macos.dmg` da [última release](../../releases/latest).
2. Abre-o e arrasta o **HDR Lock** para **Aplicações**.
3. Abre a app. Aparece um sol na barra de menu, e no primeiro arranque fica registada
   para abrir no login (podes desligar isso no menu). Só o faz a partir de uma pasta
   Aplicações, nunca do DMG, e só corre uma cópia da app de cada vez.

O DMG e a app estão assinados com Developer ID e notarizados pela Apple. Para confirmar:

```bash
spctl --assess --type open --context context:primary-signature -v HDR-Lock-macos.dmg
spctl --assess --type execute -v "/Applications/HDR Lock.app"
```

Se usas o BetterDisplay, fecha-o e tira-o do arranque. Se não, as duas apps vão mexer no
mesmo modo.

## Menu

| Item | O que faz |
| --- | --- |
| ✓ / ✗ *Ecrã: modo atual* | O modo que vai no cabo agora |
| *Porque não está disponível* | Aparece quando o modo falta (ver acima) |
| Aplicar agora | Aplica o modo já |
| Manter automaticamente | Volta a aplicar sozinho sempre que o modo muda (ligado por defeito) |
| Abrir no login | Item de início (`SMAppService`) |

Ícone: ☀︎ cheio = está no modo certo; ☀︎ com aviso = não está (ou o modo não existe
nesta resolução/frequência).

## Línguas

Inglês por defeito, e português (Portugal). O macOS escolhe a língua em Definições do
Sistema ▸ Geral ▸ Idioma e região. As traduções estão em
`Resources/<língua>.lproj/Localizable.strings`: para juntar uma língua, copia `en.lproj`,
traduz os valores e junta o código a `CFBundleLocalizations` no `Info.plist`. Os nomes dos
modos (`10-bit HDR10 RGB Full Range`) ficam em inglês de propósito.

## Linha de comandos

```bash
"/Applications/HDR Lock.app/Contents/MacOS/HDRLock" --status     # modo atual e se está ok
"/Applications/HDR Lock.app/Contents/MacOS/HDRLock" --list       # modos de saída disponíveis
"/Applications/HDR Lock.app/Contents/MacOS/HDRLock" --diagnose   # ligação, largura de banda por frequência, razões
"/Applications/HDR Lock.app/Contents/MacOS/HDRLock" --apply      # aplica o modo e sai
"/Applications/HDR Lock.app/Contents/MacOS/HDRLock" --login      # estado do arranque no login
```

## Requisitos e limites

- Mac com Apple Silicon e macOS 13 ou mais recente. Testado no macOS 27.2 (M6).
- Um ecrã externo com HDR que ofereça 10-bit RGB Full Range na resolução e frequência em
  uso. Se não oferecer, a app explica porquê e não mexe em nada.
- Usa APIs privadas da Apple. Uma atualização do macOS pode estragá-la. Nesse caso o menu
  mostra «Esta versão do macOS não é suportada».

## Compilar

Só precisa das Command Line Tools do Xcode:

```bash
scripts/pack-macos.sh      # dist/HDR Lock.app e dist/HDR-Lock-macos.dmg (assinatura ad-hoc)
scripts/check-dmg.sh       # confirma o conteúdo do DMG
```

Os gráficos vêm de `scripts/render-icons.swift` (ícone e fundo do DMG) e a janela do DMG
de `scripts/dmg-layout.sh`, que grava `icons/dmg.DS_Store`. Só é preciso correr estes dois
quando mudar o aspeto. A janela do DMG tem 920 pt de largura: o Finder recente não a
deixa ficar mais estreita.

## Assinatura

A release (`.github/workflows/release.yml`, ao criar uma tag `vX.Y.Z` igual à versão do
`Info.plist`) assina e notariza a app e o DMG quando estes segredos existem no repo
(Settings → Secrets and variables → Actions). Sem eles a release sai com assinatura
ad-hoc e um aviso no workflow.

| Segredo | O que é |
| --- | --- |
| `MACOS_CERTIFICATE_P12` | Certificado **Developer ID Application** exportado do Keychain em `.p12`, em base64 (`base64 -i cert.p12 \| pbcopy`) |
| `MACOS_CERTIFICATE_PASSWORD` | A palavra-passe com que o `.p12` foi exportado |
| `MACOS_SIGN_IDENTITY` | O nome do certificado, p. ex. `Developer ID Application: Nome (TEAMID)` |
| `APPLE_API_KEY_P8` | Chave da App Store Connect API (`.p8`, papel *Developer*), em base64 |
| `APPLE_API_KEY_ID` | O *Key ID* dessa chave |
| `APPLE_API_ISSUER_ID` | O *Issuer ID* da equipa (um UUID) |

O `scripts/pack-macos.sh` assina a app com hardened runtime e timestamp, notariza-a
(num zip temporário) e agrafa-lhe o ticket. Depois constrói o DMG com essa app, assina-o,
notariza-o e agrafa-o também. A release junta o DMG ao `SHA256SUMS` e a um atestado de
origem do GitHub.

## Licença

[MIT](LICENSE).
