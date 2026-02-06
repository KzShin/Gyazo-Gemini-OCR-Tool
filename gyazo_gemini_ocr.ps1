<#
gyazo_gemini_ocr.ps1
目的:
  1) クリップボードの Gyazo URL から画像を取得・OCR
  2) Markdown形式でクリップボードに格納
  3) 同階層の config.json で指定されたフォルダ・ファイルへ追記

使い方:
  1. 同階層に config.json を作成して設定を記述する
     (APIキーは環境変数 GEMINI_API_KEY または config.json の ApiKey に設定)
  2. Gyazo URL をコピーした状態で本スクリプトを実行
#>

param(
  [switch]$VerboseLog
)

# =========================
# Functions
# =========================

function Log([string]$msg) {
  if ($VerboseLog) { Write-Host ("[INFO] " + $msg) }
}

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
      $texts = @()
      if ($resp.candidates) {
        foreach ($c in $resp.candidates) {
          if ($c.content.parts) { foreach ($p in $c.content.parts) { if ($p.text) { $texts += $p.text } } }
        }
      }
      return (($texts -join "`n").Trim())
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

# 1. 設定ファイル読み込み
try {
    $config = Load-Config
    $saveDirectory = $config.SaveDirectory
    $dateFormat    = $config.DateFormat
    $fileSuffix    = $config.FileNameSuffix
    $modelName     = $config.ModelName
    $configApiKey  = $config.ApiKey  # JSON内のAPIキー

    if ([string]::IsNullOrWhiteSpace($saveDirectory)) { throw "config.json に SaveDirectory が設定されていません。" }
    
    # デフォルト値の設定
    if ([string]::IsNullOrWhiteSpace($dateFormat))    { $dateFormat = "yyMMdd" }
    if ([string]::IsNullOrWhiteSpace($fileSuffix))     { $fileSuffix = "_ReadingBook.md" }
    if ([string]::IsNullOrWhiteSpace($modelName))      { $modelName  = "models/gemini-2.0-flash" }

    Log "Config Loaded:"
    Log " - SaveDir: $saveDirectory"
    Log " - File: ($dateFormat)$fileSuffix"
    Log " - Model: $modelName"

} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    return
}

# 2. API Key 解決 (環境変数 > config.json)
$apiKey = $null

if (-not [string]::IsNullOrWhiteSpace($env:GEMINI_API_KEY)) {
    $apiKey = $env:GEMINI_API_KEY
    Log "Using API Key from Environment Variable."
}
elseif (-not [string]::IsNullOrWhiteSpace($configApiKey)) {
    $apiKey = $configApiKey
    Log "Using API Key from config.json."
}

if ([string]::IsNullOrWhiteSpace($apiKey)) {
  Write-Host "エラー: Gemini API Key が見つかりません。" -ForegroundColor Red
  Write-Host "以下のいずれかを設定してください:"
  Write-Host "  1. 環境変数: GEMINI_API_KEY"
  Write-Host "  2. config.json の 'ApiKey' 項目"
  return
}

# 3. URL取得 & 画像ダウンロード
$rawClip = Get-ClipboardText
$pageUrl = Normalize-GyazoPageUrl $rawClip
if (-not $pageUrl) {
  Write-Host "Gyazo の URL がクリップボードにありません。" -ForegroundColor Yellow
  return
}

$gyazoId = Extract-GyazoId $pageUrl
Log "Gyazo ID: $gyazoId"
$imageUrl = Resolve-GyazoImageUrl $gyazoId

try {
  $dl = Download-Image -imageUrl $imageUrl -gyazoId $gyazoId
} catch {
  Write-Host $_.Exception.Message -ForegroundColor Red
  return
}

# 4. OCR 実行
try {
  $bytes = [System.IO.File]::ReadAllBytes($dl.Path)
  Write-Host "Gemini ($modelName) で OCR 中..." -NoNewline
  
  $ocrText = Invoke-GeminiOcr -apiKey $apiKey -modelName $modelName -mimeType $dl.Mime -bytes $bytes
  Write-Host "完了" -ForegroundColor Green
} catch {
  Write-Host "`nOCRエラー: $($_.Exception.Message)" -ForegroundColor Red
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
  # フォルダ作成
  if (-not (Test-Path $saveDirectory)) {
      New-Item -ItemType Directory -Force -Path $saveDirectory | Out-Null
      Log "ディレクトリ作成: $saveDirectory"
  }

  # ファイル名生成
  $todayStr = Get-Date -Format $dateFormat
  $fileName = "${todayStr}${fileSuffix}"
  $filePath = Join-Path $saveDirectory $fileName

  # 追記
  $contentToAppend = $markdown
  if (Test-Path $filePath) {
      $contentToAppend = "`n" + $markdown
  }
  
  Add-Content -Path $filePath -Value $contentToAppend -Encoding UTF8
  Write-Host "ファイルに追記しました: $fileName" -ForegroundColor Cyan

} catch {
  Write-Error "ファイル書き込みエラー: $($_.Exception.Message)"
}