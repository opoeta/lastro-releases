# Lastro — instaladores

Este repositório guarda **só os instaladores** do Lastro (cópia segura com verificação, gravação
em fita LTO com LTFS nativo e catálogo), as somas `SHA256SUMS`, a assinatura `SHA256SUMS.minisig`
e os scripts de instalação. O código-fonte não fica aqui.

Cada versão está em [Releases](https://github.com/opoeta/lastro-releases/releases). O arquivo
`latest.txt` diz qual é a mais recente.

## Instalar com uma linha

### Linux (Debian, Ubuntu, Fedora, RHEL, Rocky, Alma, openSUSE e outras) e macOS

```sh
curl -fsSL https://raw.githubusercontent.com/opoeta/lastro-releases/main/instalar.sh | sh
```

Uma versão específica, ou outras opções:

```sh
curl -fsSL https://raw.githubusercontent.com/opoeta/lastro-releases/main/instalar.sh | sh -s -- --versao 0.2.0
curl -fsSL https://raw.githubusercontent.com/opoeta/lastro-releases/main/instalar.sh | sh -s -- --sim          # só mostra o que faria
curl -fsSL https://raw.githubusercontent.com/opoeta/lastro-releases/main/instalar.sh | sh -s -- --desinstalar
```

O script escolhe o pacote: `.deb` no Debian/Ubuntu, `.rpm` no Fedora/RHEL/Rocky/Alma/openSUSE,
`.tar.gz` (em `~/.local`) nas demais distribuições e `.dmg` no macOS (o app vai para
`/Applications` e `lastroctl` para `/usr/local/bin`). Ele confere a assinatura e o SHA-256 antes de
instalar e só pede `sudo` para o passo de instalação (mostrando o comando antes). No Linux também:

- ativa a regra udev das unidades de fita (grupo `tape`, modo 0660);
- inclui o seu usuário no grupo `tape` (vale depois de abrir uma nova sessão);
- grava `/var/lib/lastro/hw.json` com `lastroctl licenca gravar-hw`, quando a versão tem esse comando.

`--sem-pos` pula esses três passos. Rodar de novo atualiza. `--desinstalar` remove o programa e
**nunca** apaga seus dados: `~/.local/share/lastro` (Linux), `~/Library/Application Support/Lastro`
(macOS), catálogos e relatórios ficam.

Para conferir a assinatura o script usa o `minisign`, se estiver instalado (`apt install minisign`,
`dnf install minisign`, `brew install minisign`); senão, o OpenSSL 3 (`openssl pkeyutl -rawin`).
No macOS sem nenhum dos dois, baixa o minisign oficial (versão 0.12) e só o usa se o SHA-256 bater
com o fixado no script. No Linux sem nenhum dos dois ele recusa, a não ser com `--sem-assinatura`
(não recomendado).

### Windows (PowerShell 5.1 ou 7)

```powershell
irm https://raw.githubusercontent.com/opoeta/lastro-releases/main/instalar.ps1 | iex
```

Com opções:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/opoeta/lastro-releases/main/instalar.ps1))) -Versao 0.2.0 -Silencioso
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/opoeta/lastro-releases/main/instalar.ps1))) -Desinstalar
```

(ou, antes do `irm | iex`: `$env:LASTRO_VERSAO='0.2.0'`, `$env:LASTRO_SILENCIOSO='1'`,
`$env:LASTRO_DESINSTALAR='1'`.)

O instalador é por usuário (sem administrador). O script confere a assinatura com o `minisign.exe`
do PATH; se não houver, baixa o minisign oficial (github.com/jedisct1/minisign, versão 0.12) e só o
usa se o SHA-256 do arquivo bater com o fixado no script. Depois põe a pasta do Lastro no PATH do
usuário. `-Desinstalar` remove o programa e mantém `%APPDATA%\Lastro`.

O Lastro não tem assinatura de código da Apple nem da Microsoft: no macOS, na primeira abertura,
clique com o botão direito > Abrir; no Windows, se o SmartScreen avisar, "Mais informações" >
"Executar assim mesmo". A garantia de origem é a assinatura minisign abaixo.

## Conferir à mão

Chave pública das releases do Lastro (também em [`lastro-releases.pub`](lastro-releases.pub)):

```
untrusted comment: minisign public key 330637B96803A935
RWQ1qQNouTcGMygbgOiz4Aj/zyqbYsAAAJLXUE5M5afWrHOZhi+VUlrQ
```

Baixe da release o pacote, `SHA256SUMS` e `SHA256SUMS.minisig`, e rode:

```sh
minisign -Vm SHA256SUMS -P RWQ1qQNouTcGMygbgOiz4Aj/zyqbYsAAAJLXUE5M5afWrHOZhi+VUlrQ
sha256sum -c --ignore-missing SHA256SUMS        # macOS: shasum -a 256 -c --ignore-missing SHA256SUMS
```

No Windows:

```powershell
minisign -Vm SHA256SUMS -P RWQ1qQNouTcGMygbgOiz4Aj/zyqbYsAAAJLXUE5M5afWrHOZhi+VUlrQ
(Get-FileHash .\Lastro-Alpha-0.0-58-windows-x86_64-setup.exe -Algorithm SHA256).Hash   # compare com a linha em SHA256SUMS
```

A primeira linha tem de dizer `Signature and comment signature verified`; a segunda, `OK` para o
arquivo baixado. Se qualquer uma falhar, não instale.

## Arquivos de cada release

| Arquivo | Sistema |
|---|---|
| `lastro_<versão>-1_amd64.deb` | Debian, Ubuntu e derivados |
| `lastro-<versão>-1.x86_64.rpm` | Fedora, RHEL, Rocky, Alma (EL9 ou mais novo), openSUSE |
| `lastro-<versão>-linux-x86_64.tar.gz` | qualquer Linux x86_64 (instala em `~/.local`) |
| `Lastro-<versão>-macos-universal.dmg` | macOS (Apple Silicon e Intel) |
| `Lastro-Alpha-<NN>-windows-x86_64-setup.exe` | Windows 10/11 (instalador) |
| `Lastro-V2-Alpha-<NN>-windows-x86_64-setup.exe` | versão ponte: atualiza a instalação de antes da troca de nome |
| `Lastro-V2-Alpha-<NN>-windows-x86_64.zip` | Windows (portátil) |
| `SHA256SUMS`, `SHA256SUMS.minisig` | somas e assinatura |
| `instalar.sh`, `instalar.ps1` | os scripts de instalação desta versão |
