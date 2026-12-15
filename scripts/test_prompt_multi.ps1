param(
    [string]$ModelPath = ".\result\Qwen3.5-4B.Q4_K_M.gguf",
    [string]$EvalFile = ".\data\eval_prompts.json",
    [int]$Port = 18083,
    [double]$Temp = 1.0,
    [double]$MinP = 0.05,
    [int]$Seed = 3407
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$evalItems = Get-Content -Raw -Encoding utf8 $EvalFile | ConvertFrom-Json

$errLog = Join-Path $env:TEMP "llama_prompt_test_$Port.err.log"
$outLog = Join-Path $env:TEMP "llama_prompt_test_$Port.out.log"
$proc = Start-Process -FilePath "llama-server" -ArgumentList @(
    "-m", $ModelPath,
    "--host", "127.0.0.1",
    "--port", "$Port",
    "--ctx-size", "2048",
    "--reasoning", "off",
    "--reasoning-budget", "0"
) -PassThru -WindowStyle Hidden -RedirectStandardOutput $outLog -RedirectStandardError $errLog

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

function Call-Chat($msgs, [int]$maxTokens, [int]$s, [double]$t, [double]$mp) {
    $bodyObj = @{
        messages = $msgs
        temperature = $t
        top_k = 0
        top_p = 1.0
        min_p = $mp
        repeat_penalty = 1.1
        max_tokens = $maxTokens
        seed = $s
        chat_template_kwargs = @{ enable_thinking = $false }
    }
    $json = $bodyObj | ConvertTo-Json -Depth 6 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $resp = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/v1/chat/completions" `
        -Method Post -ContentType "application/json; charset=utf-8" -Body $bytes -TimeoutSec 60
    return ([string]$resp.choices[0].message.content).Trim()
}

try {
    if (-not (Wait-ServerReady -p $Port)) {
        throw "llama-server 起動失敗"
    }

    Write-Host "=== 実験1: 1回の生成で5候補を要求（プロンプト変更のみ） ===" -ForegroundColor Cyan
    $sys5 = "あなたはファンタジー作品のキャラクター命名アシスタントです。与えられた設定に合うキャラクター名の候補を5つ、重複しない別系統の響きで、番号付きリストで名前のみ出力してください。余計な説明や読み仮名は書かないでください。"
    foreach ($item in $evalItems) {
        $msgs = @(
            @{ role = "system"; content = $sys5 },
            @{ role = "user";   content = "キャラ設定：$($item.setting)" },
            @{ role = "user";   content = "世界設定：$($item.world)" },
            @{ role = "user";   content = "異なる響きの名前候補を5つ挙げてください。" }
        )
        $out = Call-Chat -msgs $msgs -maxTokens 160 -s $Seed -t $Temp -mp $MinP
        Write-Host "`n[$($item.id)] $($item.setting)" -ForegroundColor Yellow
        Write-Host $out
    }

    Write-Host "`n=== 実験2: マルチターンで5回連続生成（学習時と同じ1名出力形式を維持） ===" -ForegroundColor Cyan
    $sys1 = "あなたはファンタジー作品のキャラクター命名アシスタントです。与えられた設定に合うキャラクター名の候補を、名前のみ出力してください。余計な説明や読み仮名は書かないでください。"
    foreach ($item in $evalItems) {
        $msgs = [System.Collections.ArrayList]::new()
        [void]$msgs.Add(@{ role = "system"; content = $sys1 })
        [void]$msgs.Add(@{ role = "user";   content = "キャラ設定：$($item.setting)" })
        [void]$msgs.Add(@{ role = "user";   content = "世界設定：$($item.world)" })

        $names = @()
        for ($k = 0; $k -lt 5; $k++) {
            if ($k -gt 0) {
                [void]$msgs.Add(@{ role = "user"; content = "これまでと被らない、頭文字や響きの違う別の名前候補を1つだけ出力してください。" })
            }
            $ans = (Call-Chat -msgs @($msgs) -maxTokens 48 -s ($Seed + $k) -t $Temp -mp $MinP) -replace "`r?`n", " "
            $names += $ans
            [void]$msgs.Add(@{ role = "assistant"; content = $ans })
        }
        $uniq = ($names | Select-Object -Unique).Count
        Write-Host ("[{0}] uniq={1}/5: {2}" -f $item.id, $uniq, ($names -join " / "))
    }

    Write-Host "`n=== 実験3: 実験2の強化版（t=1.2, min_p=0.03 + マルチターン） ===" -ForegroundColor Cyan
    foreach ($item in $evalItems) {
        $msgs = [System.Collections.ArrayList]::new()
        [void]$msgs.Add(@{ role = "system"; content = $sys1 })
        [void]$msgs.Add(@{ role = "user";   content = "キャラ設定：$($item.setting)" })
        [void]$msgs.Add(@{ role = "user";   content = "世界設定：$($item.world)" })

        $names = @()
        for ($k = 0; $k -lt 5; $k++) {
            if ($k -gt 0) {
                [void]$msgs.Add(@{ role = "user"; content = "これまでと被らない、頭文字や響きの違う別の名前候補を1つだけ出力してください。" })
            }
            $ans = (Call-Chat -msgs @($msgs) -maxTokens 48 -s ($Seed + $k) -t 1.2 -mp 0.03) -replace "`r?`n", " "
            $names += $ans
            [void]$msgs.Add(@{ role = "assistant"; content = $ans })
        }
        $uniq = ($names | Select-Object -Unique).Count
        Write-Host ("[{0}] uniq={1}/5: {2}" -f $item.id, $uniq, ($names -join " / "))
    }
} finally {
    if ($proc -and -not $proc.HasExited) {
        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    }
}
