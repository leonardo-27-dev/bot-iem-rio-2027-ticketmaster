# Monitor de Ingressos — IEM Rio 2027 (Ticketmaster Brasil)

Monitor local em **PowerShell** (sem dependências externas) para acompanhar a página oficial da **IEM Rio 2027** na Ticketmaster Brasil e avisar em tempo real quando novos lotes, setores, dias ou combos/passes forem liberados.

> **Importante:** este projeto é apenas um **monitor de disponibilidade**. Ele **não** automatiza compras nem contorna fila virtual, CAPTCHA ou verificações anti-bot — quando um ingresso abre, ele toca o alarme, envia notificação e abre o link no seu navegador normal (já logado) para você concluir a compra manualmente.

---

## Recursos

- **Sem instalação de bibliotecas:** roda nativamente no Windows (PowerShell 5.1+).
- **Menu de seleção a cada início:** ao abrir, o monitor lê a página e pergunta quais dias, setores e tipos de ingresso você quer acompanhar.
- **Detecção completa:** monitora todos os dias, setores, tipos (`Inteira`, `Meia-Entrada`, etc.), novos **Combos / Passes** e, opcionalmente, aumento de estoque.
- **Detecção de mudança na página / fila:** avisa caso o site redirecione para fila virtual (Queue-it) ou mude de estrutura.
- **Alarme contínuo no PC:** toca o alarme do Windows (`Alarm01.wav`) em loop até você pressionar qualquer tecla no terminal.
- **Notificação no Windows + navegador:** exibe alerta no Windows, copia o link para a área de transferência e abre a página no seu navegador padrão automaticamente.
- **Alertas no celular e Discord:** integração pronta com **ntfy** (iOS/Android, com prioridade crítica `5`), **Discord Webhook** e **Telegram**.

---

## Como usar (Passo a passo)

### 1. Baixar o projeto
- Clique em **Code → Download ZIP** (e extraia a pasta) **ou** clone via Git:
  ```bash
  git clone https://github.com/leonardo-27-dev/bot-iem-rio-2027-ticketmaster.git
  cd bot-iem-rio-2027-ticketmaster
  ```

### 2. Configurar (opcional, mas recomendado)
- Você pode editar diretamente o arquivo `config.json` **ou** criar uma cópia chamada `config.local.json` na mesma pasta.
- **Coloque seus links de ntfy, Discord e Telegram somente no `config.local.json`.** O `config.json` vai para o GitHub se você fizer `git push`.
- Se existir um `config.local.json`, o script usa ele automaticamente — e ele já está no `.gitignore` para você nunca vazar seus links/webhooks caso dê `git push`.

### 3. Preparar seu navegador antes do lote
- Abra o seu navegador padrão (Chrome, Edge, etc.) e deixe sua conta da **Ticketmaster Brasil já logada**.
- Confira no seu perfil se os dados pessoais e **endereço de cobrança** estão completos para agilizar o checkout.

### 4. Iniciar o monitoramento
- Dê um duplo clique em **`iniciar-monitor.bat`** (ou execute no PowerShell):
  ```powershell
  powershell -ExecutionPolicy Bypass -File ".\monitor.ps1"
  ```
- Antes de começar, o monitor mostra o **menu de seleção** (veja abaixo).
- Para encerrar o monitor, pressione **`Ctrl+C`** ou feche a janela.

---

## Menu de seleção (a cada início)

Sempre que o monitor é iniciado, ele consulta a página do evento, mostra a situação atual de cada dia e setor e faz 5 perguntas:

1. **Monitorar Combos / Passes?** Responda `S` ou `N`.
2. **Quais DIAS?** Lista os dias encontrados na página, com os setores disponíveis em cada um.
3. **Quais SETORES?** Lista os setores, indicando em quais dias ainda há ingresso.
4. **Quais TIPOS de ingresso?** Por exemplo, `Inteira`, `Meia-Entrada` ou `Desc. 50% - Estatuto Idoso`.
5. **Avisar imediatamente se algum ingresso escolhido já estiver disponível agora?**

O menu funciona como uma caixa de diálogo dentro do terminal:

```
Quais SETORES voce quer monitorar?
   [ ] Todos
   [ ] Arquibancada Inferior  (esgotado em todos os dias)
   [ ] Arquibancada Superior  (disponivel: Sexta-Feira 07/05)
 > [x] Platéia  (esgotado em todos os dias)
       [ PRONTO ]
```

| Tecla | O que faz |
| --- | --- |
| **Seta para cima / para baixo** | Move a seleção |
| **Enter** ou **Espaço** | Marca ou desmarca a opção com `[x]` |
| **Enter** em `[ PRONTO ]` | Confirma e vai para a próxima pergunta |
| **Enter** em `Todos` | Marca ou desmarca todas as opções |
| **Esc** | Mantém a seleção anterior sem alterar nada |
| **Seta para os lados**, **S** ou **N** | Escolhe Sim ou Não nas perguntas de Sim/Não |

Exemplo: você já comprou o Sábado e agora quer só **Domingo na Platéia**. Desmarque os outros dias, deixe só Domingo com `[x]`, vá até `[ PRONTO ]` e faça o mesmo com os setores.

A última escolha fica salva no arquivo `ultima-selecao.json`, que é ignorado pelo Git, e já vem marcada na próxima vez. Para repetir, basta ir direto ao `[ PRONTO ]` em cada pergunta, ou apertar **Esc**.

Se o terminal não aceitar as setas (por exemplo, no PowerShell ISE), o monitor passa automaticamente para o modo de digitação: números separados por vírgula (`1,3`), intervalos (`2-3`), `0` para todos ou Enter para manter. Na primeira execução, as opções marcadas vêm do `config.json` (ou do `config.local.json`).

Para pular o menu e usar apenas os filtros do arquivo de configuração, use `-NoMenu` (veja *Parâmetros avançados*). O menu também é pulado com `-Once`.

---

## Arquivos e atalhos

| Arquivo | Para que serve |
| --- | --- |
| `iniciar-monitor.bat` | Inicia o monitoramento contínuo |
| `monitor.ps1` | Script principal em PowerShell |
| `config.json` | Configurações padrão |
| `config.local.json` | *(opcional, você cria)* Suas configurações pessoais e webhooks. Tem prioridade sobre o `config.json` |
| `ultima-selecao.json` | *(gerado automaticamente)* Última escolha feita no menu |
| `.gitignore` | Ignora arquivos locais (`config.local.json`, `ultima-selecao.json`, logs) |

---

## Configurando `config.json` (ou `config.local.json`)

```json
{
  "Url": "https://www.ticketmaster.com.br/event/iem-rio-2027",
  "IntervalSeconds": 15,
  "WatchCombos": true,
  "WatchDays": [],
  "WatchSectors": [],
  "WatchRates": [
    "Inteira",
    "Meia-Entrada"
  ],
  "AlertOnChangesOnly": true,
  "AlertOnInitialMatch": false,
  "AlertOnStockIncrease": false,
  "PlaySound": true,
  "ContinuousAlarm": true,
  "ShowWindowsNotification": true,
  "OpenBrowserOnAlert": true,
  "CopyUrlToClipboard": true,
  "CooldownMinutes": 5,
  "DiscordWebhookUrl": "",
  "NtfyUrl": "",
  "TelegramBotToken": "",
  "TelegramChatId": ""
}
```

### Principais opções

- **`IntervalSeconds`**: intervalo entre verificações em segundos (mínimo `5`, padrão `15`). *Nota: o CloudFront da página usa `cache-control: max-age=15`, então intervalos entre `10` e `15` segundos já capturam atualizações rapidamente sem sobrecarregar.*
- **`WatchCombos`**: `true` monitora qualquer Combo/Passe adicionado à página.
- **`WatchDays`**: lista de dias para filtrar. Vazio `[]` monitora todos os dias.
  - Exemplo só fim de semana: `["Sábado", "Domingo"]`
- **`WatchSectors`**: lista de setores para filtrar. Vazio `[]` monitora todos os setores.
  - Exemplo só Platéia: `["Platéia"]`
  - Exemplo Platéia e Inferior: `["Platéia", "Arquibancada Inferior"]`
- **`WatchRates`**: tipos de ingresso. Padrão `["Inteira", "Meia-Entrada"]` (ignora `Desc. 50% - Estatuto Idoso`). Para monitorar tudo, deixe `[]`.
- **`AlertOnChangesOnly`**: `true` avisa apenas quando algo novo abre (setor esgotado que volta a ficar disponível, novo dia/setor ou novo combo).
- **`AlertOnStockIncrease`**: `false` (padrão) ignora oscilações de estoque em setores que **já estavam abertos**, o que evita alarmes falsos. Use `true` se quiser ser avisado também quando o limite por compra ou a quantidade aumentar.
- **`AlertOnInitialMatch`**: se `true`, também dispara o alerta logo ao abrir o script caso um alvo filtrado já esteja disponível no momento inicial. *(Útil se você filtrar apenas setores atualmente esgotados, como `["Platéia"]`.)*
- **`ContinuousAlarm`**: `true` mantém o som tocando em loop até você apertar qualquer tecla no terminal.
- **`OpenBrowserOnAlert`**: `true` abre a URL no navegador padrão ao detectar vaga (com intervalo mínimo definido em `CooldownMinutes` para evitar abrir várias abas seguidas).

---

## Notificações no celular e Discord

### Opção 1: Celular (iPhone e Android) via `ntfy` (gratuito e instantâneo)

1. Instale o aplicativo gratuito **ntfy** na App Store (iPhone) ou Google Play (Android).
2. Abra o app, toque em **+** (*Subscribe to topic*) e digite um nome **único e secreto** que só você saiba (ex.: `iem-rio-2027-meu-topico-xyz123`).
   > **Atenção:** no `ntfy.sh` público qualquer pessoa que souber o nome do tópico pode ler ou enviar mensagens para ele — use um nome aleatório e não compartilhe seu tópico.
3. No arquivo `config.json` (ou `config.local.json`), preencha:
   ```json
   "NtfyUrl": "https://ntfy.sh/iem-rio-2027-meu-topico-xyz123"
   ```
4. **No iPhone (para tocar MESMO no modo silencioso / Não Perturbe):**
   - No app **ntfy**, abra as configurações e ative **Critical alerts for max priority** (*Alertas Críticos*).
   - Aceite quando o iOS pedir permissão.
   - Confira também em **Ajustes do iPhone → Notificações → ntfy** se **Permitir Notificações**, **Entrega Imediata**, **Banners**, **Sons** e **Alertas Críticos** estão todos ligados.
   - *(Dica: no iOS, notificações não aparecem em banner enquanto o app `ntfy` está aberto na frente; deixe em segundo plano ou com a tela bloqueada.)*
5. **Smartwatch:** se seu relógio estiver pareado com o celular (via app da Samsung/Galaxy Wearable no Android ou espelhamento no iPhone/Tizen), ative as notificações do `ntfy` (ou `Discord`) no gerenciador do relógio para vibrar também no pulso.

### Opção 2: Discord (Webhook pessoal)

1. No seu servidor privado do Discord, vá em **Configurações do Canal** → **Integrações** → **Webhooks** → **Novo Webhook**.
2. Clique em **Copiar URL do Webhook**.
3. Cole no campo `"DiscordWebhookUrl"` do `config.json` (ou `config.local.json`):
   ```json
   "DiscordWebhookUrl": "https://discord.com/api/webhooks/..."
   ```

### Opção 3: Telegram (opcional)

1. Crie um bot com o `@BotFather` no Telegram para obter o `TelegramBotToken`.
2. Pegue seu `TelegramChatId` (ex.: via `@userinfobot` ou `/getUpdates`).
3. Preencha `"TelegramBotToken"` e `"TelegramChatId"` na configuração.

---

## Parâmetros avançados (linha de comando)

```powershell
# Rodar uma única checagem e encerrar
powershell -ExecutionPolicy Bypass -File ".\monitor.ps1" -Once

# Trocar intervalo pela linha de comando (ex: 10s)
powershell -ExecutionPolicy Bypass -File ".\monitor.ps1" -IntervalSeconds 10

# Pular o menu e usar só os filtros do config.json / config.local.json
powershell -ExecutionPolicy Bypass -File ".\monitor.ps1" -NoMenu
```
