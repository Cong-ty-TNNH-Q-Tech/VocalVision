# Đo kích thước + vân tay + số ký hiệu JNI của các file .so MA PUB CACHE ĐÃ CÓ
# sẵn (không tải từ mạng). Dùng để đối chiếu với số đo CI in ra từ APK: chính
# script này đã chứng minh sherpa arm64 là 22.249.560 byte / JNI=0, tức file
# 28.637.280 byte nằm trong APK KHÔNG PHẢI bản của sherpa như kết luận ban đầu.
# Luu y: chuoi noi dung (Write-Host) giu ASCII vi Windows PowerShell 5.1 doc
# file .ps1 khong BOM theo bang ma ky tuu dia phuong, se in ra mojibake.
$ErrorActionPreference = 'Stop'
$cache = "$env:LOCALAPPDATA\Pub\Cache\hosted\pub.dev"

function Count-Jni([string]$path) {
  $bytes = [System.IO.File]::ReadAllBytes($path)
  $text = [System.Text.Encoding]::GetEncoding('ISO-8859-1').GetString($bytes)
  ([regex]::Matches($text, 'Java_ai_onnxruntime')).Count
}

Get-ChildItem $cache -Directory -Filter 'sherpa_onnx_android*' | ForEach-Object {
  Write-Host "== $($_.Name)"
  Get-ChildItem $_.FullName -Recurse -Filter '*.so' | ForEach-Object {
    $sha = (Get-FileHash -Algorithm SHA256 -Path $_.FullName).Hash.Substring(0, 12)
    "{0,12} byte JNI={1,-5} sha={2} {3}" -f $_.Length, (Count-Jni $_.FullName), $sha,
      ($_.FullName -replace [regex]::Escape($_.Directory.Parent.Parent.FullName + '\'), '')
  }
}

Write-Host '== flutter_onnxruntime (co .so dong goi san khong?)'
$fonnx = Join-Path $cache 'flutter_onnxruntime-1.9.0'
if (Test-Path $fonnx) {
  $so = Get-ChildItem $fonnx -Recurse -Filter '*.so' -ErrorAction SilentlyContinue
  if ($so) { $so | ForEach-Object { "{0,12} byte {1}" -f $_.Length, $_.FullName } }
  else { Write-Host '  khong co .so nao -> chi dua vao AAR tu Maven' }
  Get-ChildItem $fonnx -Recurse -Include 'build.gradle','build.gradle.kts' -ErrorAction SilentlyContinue |
    ForEach-Object { Write-Host "  -- $($_.FullName)"; Select-String -Path $_.FullName -Pattern 'onnxruntime' | ForEach-Object { "     $($_.Line.Trim())" } }
} else { Write-Host "  khong tim thay $fonnx" }
