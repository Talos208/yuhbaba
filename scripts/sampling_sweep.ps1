param(
    [string[]]$Models = @(
        ".\result\Qwen3.5-0.8B.Q4_K_M.gguf",
        ".\result\Qwen3.5-2B.Q4_K_M.gguf"
    ),
    [string]$EvalFile = ".\data\eval_prompts.json",
    [string]$TrainFile = ".\data\train_large.jsonl",
    [int]$Samples = 10,
    [int]$Port = 18081,
    [string]$OutFile = ".\result\sampling_sweep.txt"
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$SystemPrompt = "あなたはファンタジー作品のキャラクター命名アシスタントです。与えられた設定に合うキャラクター名の候補を、名前のみ出力してください。余計な説明や読み仮名は書かないでください。"

$Presets = @(
    @{ Name = "A_colab (t=0.8, k=20, p=0.95, minp=0.00)"; temp = 0.8; top_k = 20; top_p = 0.95; min_p = 0.0;  repeat_penalty = 1.1 },
    @{ Name = "B_wide  (t=1.0, k=0,  p=1.00, minp=0.05)"; temp = 1.0; top_k = 0;  top_p = 1.0;  min_p = 0.05; repeat_penalty = 1.1 },
    @{ Name = "C_hot   (t=1.2, k=0,  p=1.00, minp=0.03)"; temp = 1.2; top_k = 0;  top_p = 1.0;  min_p = 0.03; repeat_penalty = 1.1 }
)

$evalItems = Get-Content -Raw -Encoding utf8 $EvalFile | ConvertFrom-Json

# 学習データ既出名セット（新規率チェック用）
$trainNames = [System.Collections.Generic.HashSet[string]]::new()
if (Test-Path $TrainFile) {
    Get-Content -Encoding utf8 $TrainFile | ForEach-Object {
        if ($_.Trim()) {
            $o = $_ | ConvertFrom-Json
            $msgs = if ($o.messages) { $o.messages } else { $o.message }
            $ans = ($msgs | Where-Object { $_.role -eq "assistant" }).content
            if ($ans) { [void]$trainNames.Add($ans.Trim()) }
        }
    }
}

$report = [System.Collections.Generic.List[string]]::new()
function Add-Line([string]$s) {
    $report.Add($s)
    Write-Host $s
}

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

function Invoke-ChatOne([int]$p, $item, $preset, [int]$seed) {
    $msgs = @(
        @{ role = "system"; content = $SystemPrompt },
        @{ role = "user";   content = "キャラ設定：$($item.setting)" }
    )
    if ($item.world) {
        $msgs += @{ role = "user"; content = "世界設定：$($item.world)" }
    }
    $bodyObj = @{
        messages = $msgs
        temperature = $preset.temp
        top_k = $preset.top_k
        top_p = $preset.top_p
        min_p = $preset.min_p
        repeat_penalty = $preset.repeat_penalty
        max_tokens = 48
        seed = $seed
        chat_template_kwargs = @{ enable_thinking = $false }
    }
    $json = $bodyObj | ConvertTo-Json -Depth 6 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $resp = Invoke-RestMethod -Uri "http://127.0.0.1:$p/v1/chat/completions" `
        -Method Post -ContentType "application/json; charset=utf-8" -Body $bytes -TimeoutSec 60

    $text = $resp.choices[0].message.content
    if ($null -eq $text) { $text = "" }
    $text = ($text -replace "`r?`n", " ").Trim()
    $tps = 0.0
    if ($resp.timings -and $resp.timings.predicted_per_second) {
        $tps = [double]$resp.timings.predicted_per_second
    }
    return @{ text = $text; tps = $tps }
}

foreach ($modelPath in $Models) {
    if (-not (Test-Path $modelPath)) {
        Add-Line "[SKIP] Not found: $modelPath"
        continue
    }
    $modelName = Split-Path -Leaf $modelPath
    Add-Line ("=" * 78)
    Add-Line "MODEL: $modelName (samples/prompt=$Samples)"
    Add-Line ("=" * 78)

    $errLog = Join-Path $env:TEMP "llama_sweep_$Port.err.log"
    $outLog = Join-Path $env:TEMP "llama_sweep_$Port.out.log"
    $proc = Start-Process -FilePath "llama-server" -ArgumentList @(
        "-m", $modelPath,
        "--host", "127.0.0.1",
        "--port", "$Port",
        "--ctx-size", "1024",
        "--reasoning", "off",
        "--reasoning-budget", "0"
    ) -PassThru -WindowStyle Hidden -RedirectStandardOutput $outLog -RedirectStandardError $errLog

    try {
        if (-not (Wait-ServerReady -p $Port -timeoutSec 60)) {
            $errText = if (Test-Path $errLog) { (Get-Content -Tail 20 $errLog) -join "`n" } else { "" }
            throw "llama-server 起動タイムアウト: $errText"
        }

        $presetStats = @()
        foreach ($preset in $Presets) {
            Add-Line ""
            Add-Line "--- $($preset.Name) ---"
            $totalOut = 0
            $totalUniq = 0
            $totalNovel = 0
            $tpsList = @()

            foreach ($item in $evalItems) {
                $outs = @()
                for ($i = 0; $i -lt $Samples; $i++) {
                    $r = Invoke-ChatOne -p $Port -item $item -preset $preset -seed (3407 + $i)
                    $outs += $r.text
                    if ($r.tps -gt 0) { $tpsList += $r.tps }
                }
                $uniq = ($outs | Select-Object -Unique).Count
                $novel = ($outs | Where-Object { -not $trainNames.Contains($_) }).Count
                $totalOut += $outs.Count
                $totalUniq += $uniq
                $totalNovel += $novel
                Add-Line ("[{0}] uniq={1}/{2} novel={3}/{2}: {4}" -f $item.id, $uniq, $Samples, $novel, ($outs -join " / "))
            }

            $avgTps = if ($tpsList.Count -gt 0) { ($tpsList | Measure-Object -Average).Average } else { 0.0 }
            $presetStats += ("  {0} => uniq={1}/{2} ({3:P0}), novel={4}/{2} ({5:P0}), avg_speed={6:F1} tok/s" -f `
                $preset.Name, $totalUniq, $totalOut, ($totalUniq / $totalOut), $totalNovel, ($totalNovel / $totalOut), $avgTps)
        }

        Add-Line ""
        Add-Line "[Summary: $modelName]"
        foreach ($s in $presetStats) { Add-Line $s }
    } finally {
        if ($proc -and -not $proc.HasExited) {
            Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
        }
    }
}

$outDir = Split-Path -Parent $OutFile
if ($outDir -and -not (Test-Path $outDir)) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }
[System.IO.File]::WriteAllLines((Resolve-Path -Path $outDir).Path + "\" + (Split-Path -Leaf $OutFile), $report, [System.Text.UTF8Encoding]::new($false))
Write-Host "`nSaved report to $OutFile" -ForegroundColor Green
