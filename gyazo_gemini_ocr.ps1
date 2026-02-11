<#
gyazo_gemini_ocr.ps1
目的:
  1) クリップボードの Gyazo URL から画像を取得・OCR
  2) Markdown形式でクリップボードに格納
  3) config.json で指定されたフォルダ・ファイルへ追記
  4) logs フォルダへ実行ログ（JSON含む）を保存

使い方:
  1. 同階層に config.json を作成して設定を記述する
  2. Gyazo URL をコピーした状態で本スクリプトを実行
#>

param(
  [switch]$VerboseLog
)

# =========================
# Functions
# =========================

# ▼▼▼ 順序変更: Log関数から呼ぶために先に定義します ▼▼▼
function Write-LogFile {
    param (
        [string]$Content,
        [string]$Label = "INFO"
    )
    
    # ログ保存先: スクリプトと同じフォルダの "logs"
    $logDir = Join-Path $PSScriptRoot "logs"
    if (-not (Test-Path $logDir)) {
        New-Item -ItemType Directory -Force -Path $logDir | Out-Null
    }

    # ファイル名: yyMMdd.log
    $todayStr = Get-Date -Format "yyMMdd"
    $logFile = Join-Path $logDir "${todayStr}.log"

    # 日時
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    
    # 書き込み内容の整形
    $logEntry = @"
[$timestamp] [$Label]
$Content
--------------------------------------------------
"@

    # 追記 (UTF-8)
    Add-Content -Path $logFile -Value $logEntry -Encoding UTF8
}
# ▲▲▲ 順序変更ここまで ▲▲▲

# ▼▼▼ 修正: ログファイルへの出力を追加しました ▼▼▼
function Log([string]$msg) {
  # 1. 画面表示 (VerboseLogスイッチがONのときのみ)
  if ($VerboseLog) { Write-Host ("[INFO] " + $msg) }

  # 2. ログファイルへの記録 (常に記録します)
  # もし「画面に出ないときはログにも書かない」なら、if ($VerboseLog) { ... } の中に入れてください
  Write-LogFile -Label "INFO" -Content $msg
}
# ▲▲▲ 修正ここまで ▲▲▲

function Get-ClipboardText {
  try { return (Get-Clipboard -Raw).Trim() } catch { return "" }
}

function Normalize-GyazoPageUrl([string]$raw) {
  if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
  $candidate = $raw.Split("`n") | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^https?://gyazo\.com/' } | Select-Object -First 1
  if (-not $candidate) { return $null }
  $candidate = ($candidate -replace '[\?#].*$', '')
  $candidate = $candidate.TrimEnd('/')
  $candidate = $candidate -replace '^http://', 'https://'
  return $candidate
}

function Extract-GyazoId([string]$pageUrl) {
  if ($pageUrl -match '^https://gyazo\.com/([0-9a-fA-F]+)$') { return $Matches[1] }
  return $null
}

function Resolve-GyazoImageUrl([string]$gyazoId) {
  $extCandidates = @("png","jpg","jpeg","gif","webp")
  foreach ($ext in $extCandidates) {
    $url = "https://i.gyazo.com/$gyazoId.$ext"
    try {
      Log "HEAD $url"
      $resp = Invoke-WebRequest -Uri $url -Method Head -MaximumRedirection 5 -UseBasicParsing -ErrorAction Stop
      if ($resp.StatusCode -ge 200 -and $resp.StatusCode -lt 400) {
        Log "Resolved image URL: $url"
        return $url
      }
    } catch { continue }
  }
  return "https://i.gyazo.com/$gyazoId.png"
}

function Download-Image([string]$imageUrl, [string]$gyazoId) {
  $tmpDir = $env:TEMP
  $ext = "img"
  if ($imageUrl -match '\.([a-zA-Z0-9]+)$') { $ext = $Matches[1].ToLower() }
  $tmpPath = Join-Path $tmpDir ("gyazo_{0}.{1}" -f $gyazoId, $ext)

  Log "Downloading to: $tmpPath"
  Invoke-WebRequest -Uri $imageUrl -OutFile $tmpPath -MaximumRedirection 5 -UseBasicParsing -ErrorAction Stop

  if (-not (Test-Path $tmpPath)) { throw "Download failed: $tmpPath" }

  $mime = switch ($ext) {
    "png"  { "image/png" }
    "jpg"  { "image/jpeg" }
    "jpeg" { "image/jpeg" }
    "gif"  { "image/gif" }
    "webp" { "image/webp" }
    default { "application/octet-stream" }
  }
  return @{ Path = $tmpPath; Mime = $mime }
}

function Invoke-GeminiOcr([string]$apiKey, [string]$modelName, [string]$mimeType, [byte[]]$bytes) {
  $endpoint = "https://generativelanguage.googleapis.com/v1beta/$modelName`:generateContent?key=$apiKey"
  $b64 = [Convert]::ToBase64String($bytes)
  
  $prompt = @"
You are an OCR engine.
Extract the main body text from the image.
Handle both vertical and horizontal Japanese text correctly.
Preserve natural reading order and line breaks.
IMPORTANT:
- Ignore ruby / furigana readings.
- Ignore marginalia.
Return text only.
"@

  $bodyObj = @{
    contents = @(
      @{ parts = @( @{ inline_data = @{ mime_type = $mimeType; data = $b64 } }, @{ text = $prompt } ) }
    )
  }
  $json = $bodyObj | ConvertTo-Json -Depth 20

  $maxAttempts = 6
  $attempt = 1
  while ($true) {
    try {
      $resp = Invoke-RestMethod -Uri $endpoint -Method Post -ContentType "application/json" -Body $json -ErrorAction Stop
      
      $rawResponseJson = $resp | ConvertTo-Json -Depth 20 -Compress

      $texts = @()
      if ($resp.candidates) {
        foreach ($c in $resp.candidates) {
          if ($c.content.parts) { foreach ($p in $c.content.parts) { if ($p.text) { $texts += $p.text } } }
        }
      }
      
      return @{
        Text = ($texts -join "`n").Trim()
        RawJson = $rawResponseJson
      }

    } catch {
      $statusCode = 0
      try { $statusCode = [int]$_.Exception.Response.StatusCode } catch {}
      
      if (($statusCode -ne 429 -and ($statusCode -lt 500 -or $statusCode -gt 599)) -or $attempt -ge $maxAttempts) {
        throw "Gemini API Error: $_"
      }
      $sleepSec = [Math]::Pow(2, ($attempt - 1)) * 2
      Write-Host "Gemini busy ($statusCode). Retrying in ${sleepSec}s..."
      Start-Sleep -Seconds $sleepSec
      $attempt++
    }
  }
}

function Quote-ForMarkdown([string]$text) {
  $t = ($text -replace "`r`n", "`n" -replace "`r", "`n").TrimEnd()
  if ([string]::IsNullOrWhiteSpace($t)) { return "> (OCR結果なし)" }
  $lines = $t.Split("`n")
  return ($lines | ForEach-Object { if ($_.Trim().Length -eq 0) { ">" } else { "> " + $_.TrimEnd() } }) -join "`r`n"
}

function Load-Config {
    $configPath = Join-Path $PSScriptRoot "config.json"
    if (-not (Test-Path $configPath)) {
        throw "設定ファイルが見つかりません: $configPath`n同じフォルダに config.json を作成してください。"
    }
    try {
        $json = Get-Content -Path $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
        return $json
    } catch {
        throw "設定ファイルの読み込みに失敗しました (JSON形式を確認してください): $($_.Exception.Message)"
    }
}

# =========================
# Main
# =========================

Write-LogFile -Label "START" -Content "Script started."

# 1. 設定ファイル読み込み
try {
    $config = Load-Config
    $saveDirectory = $config.SaveDirectory
    $dateFormat    = $config.DateFormat
    $fileSuffix    = $config.FileNameSuffix
    $modelName     = $config.ModelName
    $configApiKey  = $config.ApiKey 

    if ([string]::IsNullOrWhiteSpace($saveDirectory)) { throw "config.json に SaveDirectory が設定されていません。" }
    
    if ([string]::IsNullOrWhiteSpace($dateFormat))    { $dateFormat = "yyMMdd" }
    if ([string]::IsNullOrWhiteSpace($fileSuffix))     { $fileSuffix = "_ReadingBook.md" }
    if ([string]::IsNullOrWhiteSpace($modelName))      { $modelName  = "models/gemini-2.0-flash" }

    Log "Config Loaded: Save to $saveDirectory"

} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    Write-LogFile -Label "ERROR" -Content "Config Load Error: $($_.Exception.Message)"
    return
}

# 2. API Key 解決
$apiKey = $null
if (-not [string]::IsNullOrWhiteSpace($env:GEMINI_API_KEY)) {
    $apiKey = $env:GEMINI_API_KEY
    Log "Using API Key from Environment Variable."
} elseif (-not [string]::IsNullOrWhiteSpace($configApiKey)) {
    $apiKey = $configApiKey
    Log "Using API Key from config.json."
}

if ([string]::IsNullOrWhiteSpace($apiKey)) {
  $errMsg = "Gemini API Key not found."
  Write-Host $errMsg -ForegroundColor Red
  Write-LogFile -Label "ERROR" -Content $errMsg
  return
}

# 3. URL取得 & 画像ダウンロード
$rawClip = Get-ClipboardText
$pageUrl = Normalize-GyazoPageUrl $rawClip

if (-not $pageUrl) {
  Write-Host "Gyazo の URL がクリップボードにありません。" -ForegroundColor Yellow
  return
}

Write-LogFile -Label "GYAZO_URL" -Content $pageUrl

$gyazoId = Extract-GyazoId $pageUrl
Log "Gyazo ID: $gyazoId"
$imageUrl = Resolve-GyazoImageUrl $gyazoId

try {
  $dl = Download-Image -imageUrl $imageUrl -gyazoId $gyazoId
} catch {
  Write-Host $_.Exception.Message -ForegroundColor Red
  Write-LogFile -Label "ERROR" -Content "Image Download Error: $($_.Exception.Message)"
  return
}

# 4. OCR 実行
try {
  $bytes = [System.IO.File]::ReadAllBytes($dl.Path)
  Write-Host "Gemini ($modelName) で OCR 中..." -NoNewline
  
  $ocrResult = Invoke-GeminiOcr -apiKey $apiKey -modelName $modelName -mimeType $dl.Mime -bytes $bytes
  
  $prettyJson = $ocrResult.RawJson | ConvertFrom-Json | ConvertTo-Json -Depth 20
  Write-LogFile -Label "GEMINI_JSON" -Content $prettyJson

  $ocrText = $ocrResult.Text
  Write-Host "完了" -ForegroundColor Green

} catch {
  $errMsg = "OCR Error: $($_.Exception.Message)"
  Write-Host "`n$errMsg" -ForegroundColor Red
  Write-LogFile -Label "ERROR" -Content $errMsg
  return
}

# 5. Markdown 生成
$quoted = Quote-ForMarkdown $ocrText
$doubleQuoted = $quoted -replace '(?m)^>', '>>'
$markdown = @"
> [![Image from Gyazo]($imageUrl)]($pageUrl)
$doubleQuoted
"@

Set-Clipboard $markdown
Write-Host "Markdownをクリップボードに格納しました。"

# 6. ファイル追記処理
try {
  if (-not (Test-Path $saveDirectory)) {
      New-Item -ItemType Directory -Force -Path $saveDirectory | Out-Null
  }

  $todayStr = Get-Date -Format $dateFormat
  $fileName = "${todayStr}${fileSuffix}"
  $filePath = Join-Path $saveDirectory $fileName

  $contentToAppend = $markdown
  if (Test-Path $filePath) {
      $contentToAppend = "`n" + $markdown
  }
  
  Add-Content -Path $filePath -Value $contentToAppend -Encoding UTF8
  Write-Host "ファイルに追記しました: $fileName" -ForegroundColor Cyan

  Write-LogFile -Label "APPENDED_MARKDOWN" -Content "File: $filePath`n`n$contentToAppend"

} catch {
  $errMsg = "File Write Error: $($_.Exception.Message)"
  Write-Error $errMsg
  Write-LogFile -Label "ERROR" -Content $errMsg
}