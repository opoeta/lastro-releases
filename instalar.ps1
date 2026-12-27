# Instalador do Lastro para Windows (PowerShell 5.1 e 7).
#
#   irm https://raw.githubusercontent.com/opoeta/lastro-releases/main/instalar.ps1 | iex
#
# Com opcoes (iex nao passa parametros):
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/opoeta/lastro-releases/main/instalar.ps1))) -Versao 0.2.0 -Silencioso
# ou por variaveis de ambiente antes do irm | iex:
#   $env:LASTRO_VERSAO='0.2.0'; $env:LASTRO_SILENCIOSO='1'; $env:LASTRO_DESINSTALAR='1'
#
# O que faz: baixa SHA256SUMS e SHA256SUMS.minisig da release, confere a
# assinatura Ed25519 (minisign) com a chave publica embutida abaixo, baixa o
# instalador do Lastro (Lastro-Alpha-<NN>-windows-x86_64-setup.exe, o do lastro.iss;
# nunca o Lastro-V2-...-setup.exe da versao ponte), confere o SHA-256, roda o
# instalador (por usuario, sem administrador) e poe a pasta do Lastro no PATH
# do usuario. Rodar de novo atualiza. -Desinstalar remove o programa; a pasta de
# dados (%APPDATA%\Lastro, catalogos, relatorios) nunca e' apagada.
#
# Para conferir a assinatura usa minisign.exe do PATH; se nao houver, baixa o
# minisign oficial (github.com/jedisct1/minisign) e confere o SHA-256 fixado
# abaixo antes de usar.
#
# Variaveis para testes e espelhos: LASTRO_RELEASES_URL (https://, file:// ou
# pasta; pacotes em <base>/v<versao>/, ultima versao em <base>/latest-alpha.txt,
# ou latest.txt se nao houver),
# LASTRO_CHAVE_PUB (outra chave publica, so' para testes).

[CmdletBinding()]
param(
    [string]$Versao = $env:LASTRO_VERSAO,
    [switch]$Desinstalar = ($env:LASTRO_DESINSTALAR -eq '1'),
    [switch]$Silencioso = ($env:LASTRO_SILENCIOSO -eq '1'),
    [switch]$SemAssinatura = ($env:LASTRO_SEM_ASSINATURA -eq '1'),
    [switch]$Sim = ($env:LASTRO_SIM -eq '1')
)

function Invoke-LastroInstalador {
    param([string]$Versao, [switch]$Desinstalar, [switch]$Silencioso, [switch]$SemAssinatura, [switch]$Sim)

    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'

    $ChavePub = 'RWQ1qQNouTcGMygbgOiz4Aj/zyqbYsAAAJLXUE5M5afWrHOZhi+VUlrQ'
    if ($env:LASTRO_CHAVE_PUB) { $ChavePub = $env:LASTRO_CHAVE_PUB }
    $Repo = 'opoeta/lastro-releases'
    # o AppId do lastro.iss (o mesmo da antiga V2: a troca de nome reaproveita a instalacao)
    $AppId = '{B3C2D1E0-7A44-4F2E-9D61-2E8F5A0C7B19}_is1'
    # minisign oficial para Windows, com hash fixado (conferido com a chave do autor)
    $MinisignUrl = 'https://github.com/jedisct1/minisign/releases/download/0.12/minisign-0.12-win64.zip'
    $MinisignSha = '37b600344e20c19314b2e82813db2bfdcc408b77b876f7727889dbd46d539479'
    if ($env:LASTRO_MINISIGN_ZIP_URL) { $MinisignUrl = $env:LASTRO_MINISIGN_ZIP_URL }

    # o app (canal Alpha) le latest-alpha.txt; latest.txt so' existe com versao estavel
    if ($env:LASTRO_RELEASES_URL) {
        $Base = $env:LASTRO_RELEASES_URL.TrimEnd('/', '\')
        $UrlsLatest = @("$Base/latest-alpha.txt", "$Base/latest.txt")
    } else {
        $Base = "https://github.com/$Repo/releases/download"
        $UrlsLatest = @("https://raw.githubusercontent.com/$Repo/main/latest-alpha.txt", "https://raw.githubusercontent.com/$Repo/main/latest.txt")
    }
    $UrlApi = "https://api.github.com/repos/$Repo/releases/latest"

    $EmWindows = $true
    if ($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) { $EmWindows = $false }
    $Simular = (-not $EmWindows) -and ($env:LASTRO_TESTE_SIMULAR_INSTALADOR -eq '1')

    function Msg([string]$t) { Write-Host "lastro: $t" }
    function Aviso([string]$t) { Write-Host "lastro: AVISO: $t" -ForegroundColor Yellow }

    if ($PSVersionTable.PSVersion.Major -lt 6) {
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        } catch { }
    }

    function Baixar([string]$Url, [string]$Destino) {
        if ($Url -match '^file://') {
            Copy-Item -LiteralPath ([Uri]$Url).LocalPath -Destination $Destino
        } elseif ($Url -match '^(https?)://') {
            Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $Destino -Headers @{ 'User-Agent' = 'lastro-instalar' }
        } else {
            Copy-Item -LiteralPath $Url -Destination $Destino
        }
    }

    function Sha256([string]$Arquivo) { (Get-FileHash -Algorithm SHA256 -LiteralPath $Arquivo).Hash.ToLowerInvariant() }

    function ChaveUninstall {
        foreach ($raiz in 'HKCU:', 'HKLM:') {
            foreach ($sub in 'Software\Microsoft\Windows\CurrentVersion\Uninstall', 'Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall') {
                $p = "$raiz\$sub\$AppId"
                if (Test-Path -LiteralPath $p) { return Get-ItemProperty -LiteralPath $p }
            }
        }
        return $null
    }

    function MudarPathUsuario([string]$Pasta, [bool]$Incluir) {
        $atual = [Environment]::GetEnvironmentVariable('Path', 'User')
        if (-not $atual) { $atual = '' }
        $partes = @($atual -split ';' | Where-Object { $_ -ne '' })
        $alvo = $Pasta.TrimEnd('\')
        $tem = @($partes | Where-Object { $_.TrimEnd('\') -ieq $alvo }).Count -gt 0
        if ($Incluir -and -not $tem) {
            $novo = (@($partes) + $Pasta) -join ';'
            if ($Sim) { Msg "[sim] incluiria no PATH do usuario: $Pasta"; return }
            [Environment]::SetEnvironmentVariable('Path', $novo, 'User')
            $env:Path = "$env:Path;$Pasta"
            Msg "pasta incluida no PATH do usuario: $Pasta (abra um terminal novo)"
        } elseif (-not $Incluir -and $tem) {
            $novo = @($partes | Where-Object { $_.TrimEnd('\') -ine $alvo }) -join ';'
            if ($Sim) { Msg "[sim] tiraria do PATH do usuario: $Pasta"; return }
            [Environment]::SetEnvironmentVariable('Path', $novo, 'User')
            Msg "pasta retirada do PATH do usuario: $Pasta"
        }
    }

    # --- desinstalar -------------------------------------------------------------
    if ($Desinstalar) {
        if (-not $EmWindows) { throw 'desinstalar so existe no Windows (no Linux e macOS use instalar.sh)' }
        $u = ChaveUninstall
        if (-not $u) { Msg 'o Lastro nao parece instalado; nada a remover'; return }
        $pasta = $u.InstallLocation
        if (-not $pasta) { $pasta = $u.'Inno Setup: App Path' }
        $cmd = $u.UninstallString.Trim('"')
        $a = @('/NORESTART', '/SUPPRESSMSGBOXES')
        if ($Silencioso) { $a += '/VERYSILENT' } else { $a += '/SILENT' }
        if ($Sim) { Msg "[sim] rodaria: $cmd $($a -join ' ')" }
        else {
            Msg "rodando: $cmd $($a -join ' ')"
            $p = Start-Process -FilePath $cmd -ArgumentList $a -Wait -PassThru
            if ($p.ExitCode -ne 0) { throw "o desinstalador terminou com codigo $($p.ExitCode)" }
        }
        if ($pasta) { MudarPathUsuario $pasta $false }
        Msg 'Lastro removido. A pasta de dados (%APPDATA%\Lastro: catalogos, relatorios) foi mantida.'
        return
    }

    # --- versao --------------------------------------------------------------------
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("lastro-" + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        if (-not $Versao) {
            foreach ($u in $UrlsLatest) {
                try {
                    $f = Join-Path $tmp 'latest.txt'
                    Remove-Item -LiteralPath $f -ErrorAction SilentlyContinue
                    Baixar $u $f
                    $Versao = (Get-Content -Raw -LiteralPath $f).Trim()
                } catch { }
                if ($Versao) { break }
            }
            if (-not $Versao) {
                if ($env:LASTRO_RELEASES_URL) { throw "nao consegui ler $($UrlsLatest -join ' nem '); use -Versao" }
                $r = Invoke-RestMethod -UseBasicParsing -Uri $UrlApi -Headers @{ 'User-Agent' = 'lastro-instalar' }
                $Versao = $r.tag_name
            }
        }
        $Versao = $Versao -replace '^v', ''
        if ($Versao -notmatch '^[0-9][0-9A-Za-z.+~-]*$') { throw "versao invalida: $Versao" }
        $UrlRel = "$Base/v$Versao"
        $arq = 'x86_64'
        if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { Aviso 'Windows ARM64: usando o pacote x86_64 (emulado)' }
        Msg "versao $Versao, Windows $arq"

        # --- assinatura ------------------------------------------------------------
        $sums = Join-Path $tmp 'SHA256SUMS'
        $sig = Join-Path $tmp 'SHA256SUMS.minisig'
        try { Baixar "$UrlRel/SHA256SUMS" $sums } catch { throw "nao achei SHA256SUMS em $UrlRel (a versao existe?)" }
        $temSig = $true
        try { Baixar "$UrlRel/SHA256SUMS.minisig" $sig } catch { $temSig = $false }

        function ObterMinisign {
            $c = Get-Command minisign.exe, minisign -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($c) { return $c.Source }
            if (-not $EmWindows -and -not $env:LASTRO_TESTE_SO_BAIXAR_MINISIGN) { return $null }
            Msg "baixando o minisign oficial ($MinisignUrl)"
            $zip = Join-Path $tmp 'minisign.zip'
            Baixar $MinisignUrl $zip
            $h = Sha256 $zip
            if ($h -ne $MinisignSha) { throw "SHA-256 do minisign baixado NAO CONFERE (esperado $MinisignSha, obtido $h)" }
            Expand-Archive -LiteralPath $zip -DestinationPath (Join-Path $tmp 'minisign')
            $sub = 'x86_64'
            if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { $sub = 'aarch64' }
            $exe = Join-Path $tmp "minisign\minisign-win64\$sub\minisign.exe"
            if (-not (Test-Path -LiteralPath $exe)) { $exe = Join-Path $tmp "minisign/minisign-win64/$sub/minisign.exe" }
            if (-not (Test-Path -LiteralPath $exe)) { throw 'zip do minisign sem minisign.exe' }
            return $exe
        }

        if ($env:LASTRO_TESTE_SO_BAIXAR_MINISIGN) {
            $m = ObterMinisign
            Msg "minisign pronto: $m"
            return
        }

        if (-not $temSig) {
            if (-not $SemAssinatura) { throw 'a release nao tem SHA256SUMS.minisig; recusando (use -SemAssinatura por sua conta e risco)' }
            $ms = $null
        } else {
            $ms = ObterMinisign
            if (-not $ms -and -not $SemAssinatura) {
                throw 'nao ha minisign para conferir a assinatura; instale-o ou use -SemAssinatura por sua conta e risco'
            }
        }
        if ($ms) {
            $saida = & $ms -Vm $sums -x $sig -P $ChavePub -q 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw "ASSINATURA INVALIDA de SHA256SUMS: o arquivo foi alterado ou nao veio do Lastro. Nada foi instalado. ($saida)"
            }
            Msg 'assinatura conferida (minisign)'
        } else {
            Aviso '=================================================================='
            Aviso '  ASSINATURA NAO CONFERIDA (-SemAssinatura).'
            Aviso '  So o SHA-256 sera conferido, e ele vem do mesmo servidor.'
            Aviso '  Quem controlar o download pode trocar o instalador.'
            Aviso '=================================================================='
        }

        # --- pacote ------------------------------------------------------------------
        # o nome leva o Alpha (Lastro-Alpha-0.0-58-...), nao o numero da versao: procura na lista assinada
        $nome = $null
        $esperado = $null
        foreach ($linha in Get-Content -LiteralPath $sums) {
            $c = $linha -split '\s+', 2
            if ($c.Count -ne 2) { continue }
            $n = $c[1].TrimStart('*').Trim()
            if ($n -match "^Lastro-Alpha-[0-9A-Za-z.-]+-windows-$arq-setup\.exe$") { $nome = $n; $esperado = $c[0].ToLowerInvariant() }
        }
        if (-not $esperado) { throw "a versao $Versao nao tem o instalador do Lastro (Lastro-Alpha-<NN>-windows-$arq-setup.exe; veja $UrlRel)" }
        $exe = Join-Path $tmp $nome
        Msg "baixando $nome"
        Baixar "$UrlRel/$nome" $exe
        $obtido = Sha256 $exe
        if ($obtido -ne $esperado) { throw "SHA-256 NAO CONFERE para $nome (esperado $esperado, obtido $obtido). Nada foi instalado." }
        Msg 'SHA-256 conferido'

        # --- instalar ----------------------------------------------------------------
        $a = @('/CURRENTUSER', '/SP-', '/NORESTART')
        if ($Silencioso) { $a += @('/VERYSILENT', '/SUPPRESSMSGBOXES') }
        if ($Sim) { Msg "[sim] rodaria: $nome $($a -join ' ')"; Msg 'fim da simulacao: nada foi instalado'; return }
        if (-not $EmWindows) {
            if ($Simular) { Msg "(teste) rodaria: $nome $($a -join ' ')"; Msg "Lastro $Versao instalado (simulado)"; return }
            throw 'este instalador e para Windows; no Linux e macOS use instalar.sh'
        }
        Msg "rodando: $nome $($a -join ' ')"
        $p = Start-Process -FilePath $exe -ArgumentList $a -Wait -PassThru
        if ($p.ExitCode -ne 0) { throw "o instalador terminou com codigo $($p.ExitCode)" }

        $u = ChaveUninstall
        $pasta = $null
        if ($u) { $pasta = $u.InstallLocation; if (-not $pasta) { $pasta = $u.'Inno Setup: App Path' } }
        if (-not $pasta) { $pasta = Join-Path $env:LOCALAPPDATA 'Programs\Lastro' }
        $pasta = $pasta.TrimEnd('\')
        if (Test-Path -LiteralPath (Join-Path $pasta 'lastroctl.exe')) { MudarPathUsuario $pasta $true }
        else { Aviso "nao achei lastroctl.exe em $pasta; PATH nao alterado" }
        Msg "Lastro $Versao instalado. Abra 'Lastro' no menu Iniciar ou rode: lastroctl ajuda"
        Msg 'o instalador nao tem assinatura de codigo: se o SmartScreen avisar, use Mais informacoes > Executar assim mesmo'
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

try {
    Invoke-LastroInstalador -Versao $Versao -Desinstalar:$Desinstalar -Silencioso:$Silencioso -SemAssinatura:$SemAssinatura -Sim:$Sim
} catch {
    Write-Host "lastro: ERRO: $($_.Exception.Message)" -ForegroundColor Red
    # Rodando como arquivo (-File): sai com erro. Por irm | iex, nao fecha o terminal.
    if ($MyInvocation.MyCommand.Path) { exit 1 }
}
