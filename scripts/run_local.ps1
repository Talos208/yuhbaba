param(
    [Parameter(Mandatory = $true)]
    [string]$ModelPath,

    [string]$Setting = "",

    [string]$World = "",

    [switch]$EvalAll,

    [int]$Count = 5,

    [double]$Temp = 1.0,

    [int]$TopK = 0,

    [double]$TopP = 1.0,

    [double]$MinP = 0.05,

    [double]$RepeatPenalty = 1.1,

    [int]$Seed = -1,

    [string]$LlamaServer = "llama-server",

    [int]$Port = 18082,

    [int]$Threads = 0
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

if (-not (Test-Path $ModelPath)) {
    Write-Error "モデルファイルが見つかりません: $ModelPath"
    exit 1
}

if (-not (Get-Command $LlamaServer -ErrorAction SilentlyContinue)) {
    Write-Error "llama-server が見つかりません。'winget install ggml.llamacpp' で導入するか、-LlamaServer でパスを指定してください。"
    exit 1
}

if (-not $EvalAll -and $Setting -eq "") {
    Write-Host "使い方:"
    Write-Host '  .\scripts\run_local.ps1 -ModelPath ".\result\Qwen3.5-2B.Q4_K_M.gguf" -Setting "辺境の村で薬草を摘むエルフの少女" -World "剣と魔法の世界"'
    Write-Host '  .\scripts\run_local.ps1 -ModelPath ".\result\Qwen3.5-2B.Q4_K_M.gguf" -EvalAll -Count 5 -Temp 1.0 -TopK 0 -MinP 0.05'
    exit 0
}

$SystemPrompt = "あなたはファンタジー作品のキャラクター命名アシスタントです。与えられた設定に合うキャラクター名の候補を、名前のみ出力してください。余計な説明や読み仮名は書かないでください。"

$serverArgs = @(
    "-m", $ModelPath,
    "--host", "127.0.0.1",
    "--port", "$Port",
    "--ctx-size", "1024",
    "--reasoning", "off",
    "--reasoning-budget", "0"
)
if ($Threads -gt 0) {
    $serverArgs += @("-t", "$Threads")
}

$errLog = Join-Path $env:TEMP "llama_run_local_$Port.err.log"
$outLog = Join-Path $env:TEMP "llama_run_local_$Port.out.log"
$proc = Start-Process -FilePath $LlamaServer -ArgumentList $serverArgs `
    -PassThru -WindowStyle Hidden -RedirectStandardOutput $outLog -RedirectStandardError $errLog

function Wait-ServerReady([int]$p, [int]$timeoutSec = 60) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        try {
            $res = Invoke-RestMethod -Uri "http://127.0.0.1:$p/health" -Method Get -TimeoutSec 2
            if ($res.status -eq "ok") { return $true }
        } catch {}
        Start-Sleep -Milliseconds 300
    }
    return $false
}

function Invoke-NameGen([string]$settingText, [string]$worldText) {
    $msgs = @(
        @{ role = "system"; content = $SystemPrompt },
        @{ role = "user";   content = "キャラ設定：$settingText" }
    )
    if ($worldText -ne "") {
        $msgs += @{ role = "user"; content = "世界設定：$worldText" }
    }

    $results = @()
    for ($i = 0; $i -lt $Count; $i++) {
        $bodyObj = @{
            messages = $msgs
            temperature = $Temp
            top_k = $TopK
            top_p = $TopP
            min_p = $MinP
            repeat_penalty = $RepeatPenalty
            max_tokens = 48
            chat_template_kwargs = @{ enable_thinking = $false }
        }
        if ($Seed -ge 0) {
            $bodyObj["seed"] = $Seed + $i
        }
        $json = $bodyObj | ConvertTo-Json -Depth 6 -Compress
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
        $resp = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/v1/chat/completions" `
            -Method Post -ContentType "application/json; charset=utf-8" -Body $bytes -TimeoutSec 60
        $text = ($resp.choices[0].message.content -replace "`r?`n", " ").Trim()
        $results += $text
    }
    return $results
}

try {
    if (-not (Wait-ServerReady -p $Port -timeoutSec 60)) {
        $errText = if (Test-Path $errLog) { (Get-Content -Tail 20 $errLog) -join "`n" } else { "" }
        throw "llama-server 起動タイムアウト: $errText"
    }

    if ($EvalAll) {
        $evalPath = Join-Path $PSScriptRoot "..\data\eval_prompts.json"
        $items = Get-Content -Raw -Encoding utf8 $evalPath | ConvertFrom-Json
        foreach ($item in $items) {
            Write-Host ("=" * 60) -ForegroundColor Cyan
            Write-Host "[$($item.id)] $($item.setting)" -ForegroundColor Yellow
            $names = Invoke-NameGen $item.setting ([string]$item.world)
            for ($i = 0; $i -lt $names.Count; $i++) {
                Write-Host ("  {0}. {1}" -f ($i + 1), $names[$i])
            }
        }
    } else {
        $names = Invoke-NameGen $Setting $World
        for ($i = 0; $i -lt $names.Count; $i++) {
            Write-Host ("{0}. {1}" -f ($i + 1), $names[$i])
        }
    }
} finally {
    if ($proc -and -not $proc.HasExited) {
        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    }
}
