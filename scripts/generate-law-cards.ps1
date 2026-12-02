[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)]
  [ValidateNotNullOrEmpty()]
  [string]$LawId,

  [Parameter(Mandatory = $false)]
  [string]$LawName,

  [Parameter(Mandatory = $false)]
  [string]$Pcode,

  [Parameter(Mandatory = $false)]
  [string]$OutputPath,

  [Parameter(Mandatory = $false)]
  [ValidatePattern('^\d{4}-\d{2}-\d{2}$')]
  [string]$VerifiedAt = (Get-Date -Format 'yyyy-MM-dd'),

  [Parameter(Mandatory = $false)]
  [switch]$Overwrite
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ([string]::IsNullOrWhiteSpace($LawName) -and [string]::IsNullOrWhiteSpace($Pcode)) {
  throw '請至少提供 -LawName 或 -Pcode，以準確篩選法規。'
}

try {
  [void][DateTime]::ParseExact($VerifiedAt, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
} catch {
  throw "verifiedAt 必須是有效的 YYYY-MM-DD 日期：$VerifiedAt"
}

$projectRoot = Split-Path -Parent $PSScriptRoot
$xmlPath = Join-Path $projectRoot 'official-data/laws.xml.xml'
if ([string]::IsNullOrWhiteSpace($OutputPath)) {
  $OutputPath = "src/data/$LawId.generated.json"
}
$resolvedOutputPath = [System.IO.Path]::GetFullPath((Join-Path $projectRoot $OutputPath))

if (-not (Test-Path -LiteralPath $xmlPath -PathType Leaf)) {
  throw "找不到官方 XML：$xmlPath"
}
if ((Test-Path -LiteralPath $resolvedOutputPath -PathType Leaf) -and -not $Overwrite) {
  throw "輸出檔已存在，為避免覆寫資料已停止：$resolvedOutputPath（確認後才使用 -Overwrite）"
}

$xml = [System.Xml.XmlDocument]::new()
$xml.PreserveWhitespace = $true
$xml.XmlResolver = $null
$xml.Load($xmlPath)

$matchingRecords = [System.Collections.Generic.List[System.Xml.XmlElement]]::new()
foreach ($record in $xml.DocumentElement.SelectNodes('./法規')) {
  $titleNode = $record.SelectSingleNode('./法規名稱')
  $urlNode = $record.SelectSingleNode('./法規網址')
  if (-not $titleNode -or -not $urlNode) { continue }

  $titleMatches = [string]::IsNullOrWhiteSpace($LawName) -or $titleNode.InnerText.Trim() -ceq $LawName
  $pcodeMatches = [string]::IsNullOrWhiteSpace($Pcode) -or
    $urlNode.InnerText -match "[?&]pcode=$([regex]::Escape($Pcode))(?:&|$)"

  if ($titleMatches -and $pcodeMatches) {
    $matchingRecords.Add($record)
  }
}

if ($matchingRecords.Count -ne 1) {
  throw "依指定的法規名稱／pcode 找到 $($matchingRecords.Count) 筆資料；必須剛好找到一筆才會產生字卡。"
}

$law = $matchingRecords[0]
$lawTitle = $law.SelectSingleNode('./法規名稱').InnerText.Trim()
$sourceUrl = $law.SelectSingleNode('./法規網址').InnerText.Trim()
$amendmentDate = $law.SelectSingleNode('./最新異動日期').InnerText.Trim()
if ($amendmentDate -notmatch '^\d{8}$') {
  throw "XML 的最新異動日期不是 YYYYMMDD：$amendmentDate"
}
$lawVersion = '{0}-{1}-{2}' -f $amendmentDate.Substring(0, 4), $amendmentDate.Substring(4, 2), $amendmentDate.Substring(6, 2)

$articleNodes = $law.SelectNodes('./法規內容/條文')
if (-not $articleNodes -or $articleNodes.Count -eq 0) {
  throw '指定法規沒有找到任何 <法規內容>/<條文> 節點。'
}

$cards = [System.Collections.Generic.List[object]]::new()
$seenArticles = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$seenIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)

foreach ($articleNode in $articleNodes) {
  $numberNode = $articleNode.SelectSingleNode('./條號')
  $textNode = $articleNode.SelectSingleNode('./條文內容')
  if (-not $numberNode -or -not $textNode) {
    throw '發現缺少 <條號> 或 <條文內容> 的條文節點；未輸出任何資料。'
  }

  $article = $numberNode.InnerText.Trim()
  $articleText = $textNode.InnerText
  if ([string]::IsNullOrWhiteSpace($articleText)) {
    throw "發現空白法條：$article；未輸出任何資料。"
  }
  if ($article -notmatch '^第\s*(?<number>\d+(?:-\d+)?)\s*條$') {
    throw "無法安全轉換條號格式 '$article'；未輸出任何資料。"
  }
  if (-not $seenArticles.Add($article)) {
    throw "發現重複條號：$article；未輸出任何資料。"
  }

  $articleId = $Matches['number']
  $id = "$LawId-article-$articleId"
  if (-not $seenIds.Add($id)) {
    throw "產生重複字卡 ID：$id；未輸出任何資料。"
  }

  $cards.Add([ordered]@{
    id = $id
    cardType = 'article'
    lawId = $LawId
    lawName = $lawTitle
    article = $article
    articleText = $articleText
    sourceUrl = $sourceUrl
    lawVersion = $lawVersion
    verifiedAt = $VerifiedAt
  })
}

$outputDirectory = Split-Path -Parent $resolvedOutputPath
if (-not (Test-Path -LiteralPath $outputDirectory -PathType Container)) {
  New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
}

$json = ConvertTo-Json -InputObject @($cards) -Depth 5
[System.IO.File]::WriteAllText($resolvedOutputPath, $json + [Environment]::NewLine, [System.Text.UTF8Encoding]::new($false))

Write-Output "法規：$lawTitle"
Write-Output "條文數：$($cards.Count)"
Write-Output "最新異動日期（lawVersion）：$lawVersion"
Write-Output "施行日期欄位：未寫入字卡；XML 的生效日期為 '$($law.SelectSingleNode('./生效日期').InnerText.Trim())'"
Write-Output "輸出：$resolvedOutputPath"
