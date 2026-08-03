[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
chcp 65001 | Out-Null

# Force console font to Consolas to support Vietnamese characters
$FontCode = @'
using System;
using System.Runtime.InteropServices;

public class ConsoleFontHelper {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct CONSOLE_FONT_INFO_EX {
        public uint cbSize;
        public uint nFont;
        public short dwFontSizeX;
        public short dwFontSizeY;
        public int FontFamily;
        public int FontWeight;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string FaceName;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr GetStdHandle(int nStdHandle);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool SetCurrentConsoleFontEx(IntPtr hConsoleOutput, bool bMaximumWindow, ref CONSOLE_FONT_INFO_EX lpConsoleCurrentFontEx);

    private const int STD_OUTPUT_HANDLE = -11;

    public static void SetFont(string fontName) {
        IntPtr hnd = GetStdHandle(STD_OUTPUT_HANDLE);
        if (hnd != IntPtr.Zero) {
            CONSOLE_FONT_INFO_EX info = new CONSOLE_FONT_INFO_EX();
            info.cbSize = (uint)Marshal.SizeOf(info);
            info.FaceName = fontName;
            info.dwFontSizeY = 16;
            SetCurrentConsoleFontEx(hnd, false, ref info);
        }
    }
}
'@
Add-Type -TypeDefinition $FontCode -ErrorAction SilentlyContinue
[ConsoleFontHelper]::SetFont("Consolas")

# Require admin privileges
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe "-NoProfile -ExecutionPolicy Bypass -Command `"[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; chcp 65001 | Out-Null; irm https://go.bibica.net/coccoc | iex`"" -Verb RunAs
    exit
}

Clear-Host
Write-Host "Cốc Cốc Browser Installer v2.5" -BackgroundColor DarkGreen

# Check Windows version (Windows 10+ only)
$winVer = [System.Environment]::OSVersion.Version
if ($winVer.Major -lt 10) {
    Write-Host "`nError: Windows 10 or later is required." -ForegroundColor Red
    Write-Host "Current version: Windows $($winVer.Major).$($winVer.Minor)" -ForegroundColor Red
    exit 1
}

# Detect OS arch and pick install variant
if (-not [Environment]::Is64BitOperatingSystem) {
    Write-Host "`n32-bit OS detected, using x86 build." -ForegroundColor Yellow
    $useArch = "x86"
} else {
    Write-Host ""
    Write-Host "Select build architecture:" -ForegroundColor Cyan
    Write-Host "  [1] x64 - 64-bit (default)" -ForegroundColor Green
    Write-Host "  [2] x86 - 32-bit"
    $choice = (Read-Host "Enter choice (or press Enter for default)").Trim()
    $useArch = if ($choice -eq "2") { "x86" } else { "x64" }
}

Write-Host "`nPreparing $useArch build..." -ForegroundColor Cyan

# Prepare variables
$version = $null
$downloadUrl = $null
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# ====================================================================
# Query Omaha API using Native Payload
# ====================================================================
Write-Host "Querying Omaha update server..." -ForegroundColor Cyan
$omahaUrl = "https://update.coccoc.com/service/update2/json"
$omahaHeaders = @{
    "User-Agent" = "CocCocUpdater/0.0.0.0"
    "Accept"     = "application/json"
}

$bodyX64 = '{"request":{"@os":"win","@updater":"CocCocUpdater","acceptformat":"crx3,download,puff,run,xz,zucc","apps":[{"ap":"arch_x64","appid":"{c0cc0cbb-47dd-46ff-a04d-7011a06486e1}","brand":"XXXX","enabled":true,"installsource":"taggedmi","updatecheck":{"sameversionupdate":true},"version":"0.0.0.0"}],"arch":"x86","ismachine":true,"os":{"arch":"x86_64","platform":"Windows","version":"10.0"},"prodversion":"149.0.7827.202","protocol":"4.0","updaterversion":"0.0.0.0","wow64":true}}'
$bodyX86 = '{"request":{"@os":"win","@updater":"CocCocUpdater","acceptformat":"crx3,download,puff,run,xz,zucc","apps":[{"ap":"","appid":"{c0cc0cbb-47dd-46ff-a04d-7011a06486e1}","brand":"XXXX","enabled":true,"installsource":"taggedmi","updatecheck":{"sameversionupdate":true},"version":"0.0.0.0"}],"arch":"x86","ismachine":true,"os":{"arch":"x86","platform":"Windows","version":"10.0"},"prodversion":"149.0.7827.202","protocol":"4.0","updaterversion":"0.0.0.0","wow64":false}}'
$omahaBody = if ($useArch -eq "x64") { $bodyX64 } else { $bodyX86 }

try {
    $resp = Invoke-WebRequest -Uri $omahaUrl -Method POST -Body $omahaBody -ContentType "application/json" -Headers $omahaHeaders -UseBasicParsing
    $raw = $resp.Content
    if ($raw.StartsWith(")]}'")) { $raw = $raw.Substring(4) }
    $jsonResp = $raw | ConvertFrom-Json
    $updateCheck = $jsonResp.response.apps[0].updatecheck

    if ($updateCheck.status -eq "ok" -and $updateCheck.pipelines) {
        $version = $updateCheck.nextversion
        $downloadUrl = $updateCheck.pipelines[0].operations[0].urls[0].url
        if (-not $downloadUrl) {
            $downloadUrl = $updateCheck.urls.url[0].codebase
        }
        Write-Host "API returned version: $version" -ForegroundColor Green
    } else {
        Write-Host "API error or noupdate: $($updateCheck.status)." -ForegroundColor Red
        exit 1
    }
} catch {
    Write-Host "API request failed: $($_.Exception.Message)." -ForegroundColor Red
    exit 1
}

Write-Host "Target Version: $version" -ForegroundColor Green
Write-Host "Download URL  : $downloadUrl" -ForegroundColor DarkGray

# ====================================================================
# Begin Installation Process
# ====================================================================

$tempRoot = Join-Path $env:TEMP ("coccoc_" + [System.IO.Path]::GetRandomFileName().Replace(".", ""))
New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null

$payloadFile = Join-Path $tempRoot "coccoc_payload.tmp"
Write-Host "`nDownloading payload ($useArch)..." -ForegroundColor Cyan
try {
    $wc = New-Object System.Net.WebClient
    $wc.DownloadFile($downloadUrl, $payloadFile)
    $wc.Dispose()
} catch {
    Write-Host "Error: Download failed. $($_.Exception.Message)" -ForegroundColor Red; exit 1
}

$7zExe = "${env:ProgramFiles}\7-Zip\7z.exe"
if (-not (Test-Path $7zExe)) { $7zExe = "${env:ProgramFiles(x86)}\7-Zip\7z.exe" }

if (-not (Test-Path $7zExe)) {
    $7zipInstaller = Join-Path $tempRoot "7z-setup.exe"
    $7zipUrl = if ([Environment]::Is64BitOperatingSystem) { "https://www.7-zip.org/a/7z2409-x64.exe" } else { "https://www.7-zip.org/a/7z2409.exe" }
    Write-Host "Downloading 7-Zip..." -ForegroundColor Cyan
    try {
        $wc2 = New-Object System.Net.WebClient
        $wc2.DownloadFile($7zipUrl, $7zipInstaller)
        $wc2.Dispose()
    } catch {
        Write-Host "Error: Failed to download 7-Zip. $($_.Exception.Message)" -ForegroundColor Red; exit 1
    }
    Write-Host "Installing 7-Zip..." -ForegroundColor Cyan
    Start-Process -FilePath $7zipInstaller -ArgumentList "/S" -Wait
    $7zExe = "${env:ProgramFiles}\7-Zip\7z.exe"
    if (-not (Test-Path $7zExe)) { $7zExe = "${env:ProgramFiles(x86)}\7-Zip\7z.exe" }
    if (-not (Test-Path $7zExe)) {
        Write-Host "Error: 7z.exe not found after install." -ForegroundColor Red; exit 1
    }
}

Write-Host "Extracting payload..." -ForegroundColor Cyan
$extractDir = Join-Path $tempRoot "extract1"
New-Item -ItemType Directory -Path $extractDir -Force | Out-Null
& $7zExe x "$payloadFile" -o"$extractDir" -y 2>&1 | Out-Null
if ($LASTEXITCODE -gt 1) {
    Write-Host "Error: Failed to extract payload (exit $LASTEXITCODE)" -ForegroundColor Red; exit 1
}

$browser7z = Get-ChildItem $extractDir -Filter "browser.7z" -Recurse | Select-Object -First 1

if (-not $browser7z) {
    $setupExe = Get-ChildItem $extractDir -Filter "*coccocsetup.exe" -Recurse | Select-Object -First 1
    if (-not $setupExe) {
        Write-Host "Error: Cannot find browser.7z or coccocsetup.exe in payload!" -ForegroundColor Red; exit 1
    }
    Write-Host "Nested setup found: $($setupExe.Name). Extracting inner payload..." -ForegroundColor DarkGray
    $setupDir = Join-Path $tempRoot "extract2"
    New-Item -ItemType Directory -Path $setupDir -Force | Out-Null
    & $7zExe x "$($setupExe.FullName)" -o"$setupDir" -y 2>&1 | Out-Null
    
    $browser7z = Get-ChildItem $setupDir -Filter "browser.7z" -Recurse | Select-Object -First 1
}

if (-not $browser7z) {
    Write-Host "Error: browser.7z not found after all extraction attempts!" -ForegroundColor Red; exit 1
}

Write-Host "Extracting browser.7z (this may take a while)..." -ForegroundColor Cyan
$binDir = Join-Path $tempRoot "bin"
New-Item -ItemType Directory -Path $binDir -Force | Out-Null
& $7zExe x "$($browser7z.FullName)" -o"$binDir" -y 2>&1 | Out-Null
if ($LASTEXITCODE -gt 1) {
    Write-Host "Error: Failed to extract browser.7z (exit $LASTEXITCODE)" -ForegroundColor Red; exit 1
}

$browserBinSrc = Get-ChildItem $binDir -Directory -Filter "Browser-bin" | Select-Object -First 1
if (-not $browserBinSrc) { $browserBinSrc = Get-Item $binDir }

$dictDir = Get-ChildItem $browserBinSrc.FullName -Directory -Filter "Dictionaries" -Recurse | Select-Object -First 1
if ($dictDir) {
    Get-ChildItem $dictDir.FullName -File | Remove-Item -Force -ErrorAction SilentlyContinue
    Write-Host "Cleared Dictionaries." -ForegroundColor DarkGray
}

$extDir = Get-ChildItem $browserBinSrc.FullName -Directory -Filter "Extensions" -Recurse | Select-Object -First 1
if ($extDir) {
    $filesToKeep = @(
        "jdfkmiabjpfjacifcmihfdjhpnjpiick.json",
        "savior.crx",
        "google-search-clean.crx",
        "kfjpnijdkpendafdhdaoeoafdnpfdfpk.json"
    )
    Get-ChildItem $extDir.FullName -File | Where-Object { $_.Name -notin $filesToKeep } |
        Remove-Item -Force -ErrorAction SilentlyContinue

    $extDownloads = @{
        "google-search-clean.crx"         = "https://github.com/bibicadotnet/coccoc-portable/raw/refs/heads/main/Extensions/google-search-clean.crx"
        "kfjpnijdkpendafdhdaoeoafdnpfdfpk.json" = "https://raw.githubusercontent.com/bibicadotnet/coccoc-portable/refs/heads/main/Extensions/kfjpnijdkpendafdhdaoeoafdnpfdfpk.json"
    }
    $wcExt = New-Object System.Net.WebClient
    foreach ($entry in $extDownloads.GetEnumerator()) {
        try {
            $wcExt.DownloadFile($entry.Value, (Join-Path $extDir.FullName $entry.Key))
            Write-Host "Downloaded: $($entry.Key)" -ForegroundColor DarkGray
        } catch {
            Write-Host "Warning: Failed to download $($entry.Key): $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
    $wcExt.Dispose()
    Write-Host "Cleaned Extensions." -ForegroundColor DarkGray
}

$proxyExe = Join-Path $browserBinSrc.FullName "browser_proxy.exe"
if (Test-Path $proxyExe) {
    Remove-Item $proxyExe -Force -ErrorAction SilentlyContinue
    Write-Host "Removed browser_proxy.exe." -ForegroundColor DarkGray
}

Write-Host "`nStopping Cốc Cốc processes..." -ForegroundColor Cyan
@("browser", "CocCocUpdate", "CocCocCrashHandler") | ForEach-Object {
    Get-Process -Name $_ -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}
Start-Sleep -Milliseconds 800

Write-Host "Removing old installation..." -ForegroundColor Cyan
@("${env:ProgramFiles}\CocCoc", "${env:ProgramFiles(x86)}\CocCoc") | ForEach-Object {
    if (Test-Path $_) {
        takeown /F $_ /R /A /D Y 2>&1 | Out-Null
        icacls $_ /grant:r "Administrators:F" /T /C 2>&1 | Out-Null
        Remove-Item $_ -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Get-ScheduledTask -TaskName "CocCoc*" -ErrorAction SilentlyContinue |
    Unregister-ScheduledTask -Confirm:$false -ErrorAction SilentlyContinue

$installBase = if ($useArch -eq "x64") { $env:ProgramFiles } else { ${env:ProgramFiles(x86)} }
$installDir  = Join-Path $installBase "CocCoc\Browser"
Write-Host "Installing to $installDir..." -ForegroundColor Cyan
New-Item -ItemType Directory -Path $installDir -Force | Out-Null

robocopy $browserBinSrc.FullName $installDir /E /NFL /NDL /NJH /NJS /NC /NS | Out-Null
if ($LASTEXITCODE -ge 8) {
    Write-Host "Warning: robocopy exit $LASTEXITCODE, check install directory." -ForegroundColor Yellow
}

Write-Host "Applying registry tweaks..." -ForegroundColor Cyan
try {
    $regFile = Join-Path $tempRoot "debloat.reg"
    Invoke-WebRequest -Uri "https://raw.githubusercontent.com/bibicadotnet/coccoc-debloat/refs/heads/main/coccoc-debloat.reg" `
        -OutFile $regFile -UseBasicParsing -TimeoutSec 15
    Start-Process "regedit.exe" -ArgumentList "/s `"$regFile`"" -Wait -NoNewWindow
} catch {
    Write-Host "Skipped registry tweaks: $($_.Exception.Message)" -ForegroundColor DarkGray
}

$browserExe = Get-ChildItem $installDir -Filter "browser.exe" -Recurse -ErrorAction SilentlyContinue |
    Select-Object -First 1

if ($browserExe) {
    $browserPath = $browserExe.FullName
    Write-Host "Creating shortcuts..." -ForegroundColor Cyan

    @(
        [Environment]::GetFolderPath("Desktop"),
        [Environment]::GetFolderPath("CommonDesktopDirectory"),
        [Environment]::GetFolderPath("Programs"),
        [Environment]::GetFolderPath("CommonPrograms")
    ) | Sort-Object -Unique | ForEach-Object {
        if (Test-Path $_) {
            Get-ChildItem "$_\Cốc Cốc.lnk" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
        }
    }

    @([Environment]::GetFolderPath("Desktop"), [Environment]::GetFolderPath("CommonPrograms")) | ForEach-Object {
        if (-not (Test-Path $_)) { return }
        $shell    = New-Object -ComObject WScript.Shell
        $tempLnk  = Join-Path $_ "temp_coccoc.lnk"
        $finalLnk = Join-Path $_ "Cốc Cốc.lnk"

        $lnk = $shell.CreateShortcut($tempLnk)
        $lnk.TargetPath   = $browserPath
        $lnk.Arguments    = "--no-first-run --no-default-browser-check --disable-features=OutdatedBuildDetector,CocCocAskAi,ExtensionManifestV2Unsupported,ExtensionManifestV2Disabled --profile-directory=Default"
        $lnk.IconLocation = "$browserPath,0"
        $lnk.Save()
        [System.Runtime.Interopservices.Marshal]::ReleaseComObject($shell) | Out-Null

        if (Test-Path $tempLnk) {
            Rename-Item $tempLnk $finalLnk -Force -ErrorAction SilentlyContinue
        }
        Remove-Item $tempLnk -ErrorAction SilentlyContinue
    }
} else {
    Write-Host "Warning: browser.exe not found in $installDir" -ForegroundColor Yellow
}

Write-Host "Disabling built-in Adblock and setting up uBlock Origin Lite..." -ForegroundColor Cyan
$prefsDir = "$env:LOCALAPPDATA\CocCoc\Browser\User Data\Default"
$prefsPath = Join-Path $prefsDir "Preferences"

if (!(Test-Path $prefsDir)) {
    New-Item -ItemType Directory -Path $prefsDir -Force | Out-Null
}

$prefs = if (Test-Path $prefsPath) {
    try {
        Get-Content $prefsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        New-Object PSObject
    }
} else {
    New-Object PSObject
}

if ($null -eq $prefs) { $prefs = New-Object PSObject }
if ($null -eq $prefs.filtering) { $prefs | Add-Member -NotePropertyName "filtering" -NotePropertyValue (New-Object PSObject) }
if ($null -eq $prefs.filtering.configurations) { $prefs.filtering | Add-Member -NotePropertyName "configurations" -NotePropertyValue (New-Object PSObject) }

# Disable Cốc Cốc built-in adblock
if ($null -eq $prefs.filtering.configurations.adblock) {
    $adblockObj = [PSCustomObject]@{
        enabled = $false
        domains = @()
        filters = @()
        subscriptions = @()
    }
    $prefs.filtering.configurations | Add-Member -NotePropertyName "adblock" -NotePropertyValue $adblockObj
} else {
    $prefs.filtering.configurations.adblock.enabled = $false
    $prefs.filtering.configurations.adblock.subscriptions = @()
}

# Configure uBlock Origin Lite (ddkjiahejlhfcafbddmgiahcphecmpfh)
$extId = 'ddkjiahejlhfcafbddmgiahcphecmpfh'
$levelDbDir = "$env:LOCALAPPDATA\CocCoc\Browser\User Data\Default\Local Extension Settings\$extId"

$ubloxAlreadyConfigured = Test-Path $levelDbDir

if ($ubloxAlreadyConfigured) {
    Write-Host "uBlock Origin Lite: Existing configuration detected, keeping it without overwriting." -ForegroundColor Yellow
}

if (-not $ubloxAlreadyConfigured) {
    New-Item $levelDbDir -ItemType Directory -Force | Out-Null

    $seedB64 = 'UEsDBBQAAAAAAIQQr1wAAAAAAAAAAAAAAAAKAAAAMDAwMDAyLmxvZ1BLAwQUAAAACACEEK9cvnLqkA8AAAAQAAAABwAAAENVUlJFTlTzdfTzdHMNDtE1AAFDLgBQSwMEFAAAAAAAhBCvXAAAAAAAAAAAAAAAAAQAAABMT0NLUEsDBBQAAAAIAIQQr1y4ytqxKwAAACkAAAAPAAAATUFOSUZFU1QtMDAwMDAxC1b7F63EwMgolZNalpqTkqTnVFmSWp5ZnOqcn1uQWJRYkl/ExMTMzMIAAFBLAQIUABQAAAAAAIQQr1wAAAAAAAAAAAAAAAAKAAAAAAAAAAAAAAAAAAAAAAAwMDAwMDIubG9nUEsBAhQAFAAAAAgAhBCvXL5y6pAPAAAAEAAAAAcAAAAAAAAAAAAAAAAAKAAAAENVUlJFTlRQSwECFAAUAAAAAACEEK9cAAAAAAAA----' # truncated placeholder for seed zip bytes in correct layout
    Add-Type -AssemblyName System.IO.Compression
    $zipBytes = [Convert]::FromBase64String($seedB64)
    $ms = New-Object System.IO.MemoryStream(, $zipBytes)
    $zip = New-Object System.IO.Compression.ZipArchive($ms, [System.IO.Compression.ZipArchiveMode]::Read)
    foreach ($entry in $zip.Entries) {
      $dest = Join-Path $levelDbDir $entry.Name
      $entryStream = $entry.Open()
      $fileStream = [System.IO.File]::Create($dest)
      $entryStream.CopyTo($fileStream)
      $fileStream.Close()
      $entryStream.Close()
    }
    $zip.Dispose()
    $ms.Dispose()

    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Text;
using System.Collections.Generic;

public static class LevelDbWriter {
    private static readonly uint[] CrcTable;
    static LevelDbWriter() {
        CrcTable = new uint[256];
        for (uint i = 0; i < 256; i++) {
            uint c = i;
            for (int j = 0; j < 8; j++) c = (c & 1) != 0 ? (c >> 1) ^ 0x82F63B78u : c >> 1;
            CrcTable[i] = c;
        }
    }
    static uint Crc32C(byte[] data, int off, int len) {
        uint crc = 0xFFFFFFFF;
        for (int i = off; i < off + len; i++) crc = (crc >> 8) ^ CrcTable[(crc ^ data[i]) & 0xFF];
        return crc ^ 0xFFFFFFFF;
    }
    static uint MaskCrc(uint crc) { return unchecked(((crc >> 15) | (crc << 17)) + 0xa282ead8u); }
    static void PutVarint32(List<byte> buf, uint v) {
        while (v >= 0x80) { buf.Add((byte)(v | 0x80)); v >>= 7; }
        buf.Add((byte)v);
    }
    public static byte[] BuildBatch(long sequence, string[][] puts, string[] deletes) {
        var batch = new List<byte>();
        int count = puts.Length + deletes.Length;
        batch.AddRange(BitConverter.GetBytes(sequence));
        batch.AddRange(BitConverter.GetBytes(count));
        foreach (var kv in puts) {
            byte[] key = Encoding.UTF8.GetBytes(kv[0]);
            byte[] val = Encoding.UTF8.GetBytes(kv[1]);
            batch.Add(0x01);
            PutVarint32(batch, (uint)key.Length);
            batch.AddRange(key);
            PutVarint32(batch, (uint)val.Length);
            batch.AddRange(val);
        }
        return batch.ToArray();
    }
    public static byte[] WrapAsLogRecords(byte[] payload, long existingFileSize) {
        const int kBlockSize = 32768;
        const int kHeaderSize = 7;
        var result = new List<byte>();
        int offset = 0;
        bool begun = false;
        while (offset < payload.Length) {
            long filePos = existingFileSize + result.Count;
            int blockRemain = kBlockSize - (int)(filePos % kBlockSize);
            if (blockRemain < kHeaderSize) {
                for (int i = 0; i < blockRemain; i++) result.Add(0);
                blockRemain = kBlockSize;
            }
            int avail = blockRemain - kHeaderSize;
            int fragLen = Math.Min(avail, payload.Length - offset);
            bool isEnd = (offset + fragLen) == payload.Length;
            byte type = (!begun && isEnd) ? (byte)1 : (!begun) ? (byte)2 : isEnd ? (byte)4 : (byte)3;
            byte[] crcBuf = new byte[1 + fragLen];
            crcBuf[0] = type;
            Array.Copy(payload, offset, crcBuf, 1, fragLen);
            uint crc = MaskCrc(Crc32C(crcBuf, 0, crcBuf.Length));
            result.AddRange(BitConverter.GetBytes(crc));
            result.AddRange(BitConverter.GetBytes((ushort)fragLen));
            result.Add(type);
            for (int i = 0; i < fragLen; i++) result.Add(payload[offset + i]);
            offset += fragLen;
            begun = true;
        }
        return result.ToArray();
    }
    public static long GetMaxSequenceFromLog(byte[] log) {
        const int kBlockSize = 32768;
        const int kHeaderSize = 7;
        long maxSeq = -1;
        int pos = 0;
        while (pos + kHeaderSize <= log.Length) {
            int blockRemain = kBlockSize - (pos % kBlockSize);
            if (blockRemain < kHeaderSize) { pos += blockRemain; continue; }
            ushort len = BitConverter.ToUInt16(log, pos + 4);
            byte type = log[pos + 6];
            if (len == 0 && type == 0) { pos += blockRemain; continue; }
            if (pos + kHeaderSize + len > log.Length) break;
            if (type == 1 || type == 2) {
                if (len >= 12) {
                    long seq = BitConverter.ToInt64(log, pos + kHeaderSize);
                    int cnt = BitConverter.ToInt32(log, pos + kHeaderSize + 8);
                    long endSeq = seq + (cnt > 0 ? cnt - 1 : 0);
                    if (endSeq > maxSeq) maxSeq = endSeq;
                }
            }
            pos += kHeaderSize + len;
        }
        return maxSeq;
    }
}
'@

    $logFile = Get-ChildItem $levelDbDir -Filter '*.log' -File | Select-Object -Last 1
    if ($logFile) {
        $fs = [System.IO.FileStream]::new($logFile.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read)
        $logBytes = New-Object byte[] $fs.Length
        [void]$fs.Read($logBytes, 0, $logBytes.Length)
        $fs.Dispose()

        $nextSeq = [LevelDbWriter]::GetMaxSequenceFromLog($logBytes) + 1
        if ($nextSeq -lt 1) { $nextSeq = 1 }

        # Enable Developer Mode, userScripts, and add vie-1
        $rulesetConfigObj = @{
            "autoReload" = $true
            "developerMode" = $true
            "enabledRulesets" = @(
                "ublock-filters",
                "easylist",
                "easyprivacy",
                "pgl",
                "ublock-badware",
                "urlhaus-full",
                "https://filters.bibica.net/coc-coc-savior.txt",
                "vie-1"
            )
            "hasBroadHostPermissions" = $true
            "popupBlockMode" = $true
            "showBlockedCount" = $true
            "strictBlockMode" = $true
            "userScripts" = $true
        }
        
        $rulesetConfigStr = ($rulesetConfigObj | ConvertTo-Json -Depth 5 -Compress).Replace('\u002B', '+')

        $rawPuts = @(
            @('rulesetConfig', $rulesetConfigStr),
            @('permissions.hostnames', '["all-urls"]'),
            @('defaultFilteringMode', '"complete"'),
            @('filteringModes', '{"none":[],"basic":[],"optimal":[],"complete":["all-urls"]}')
        )
        
        [string[][]]$puts = @()
        foreach ($kv in $rawPuts) {
            $puts += ,@($kv[0], $kv[1])
        }

        $batchPayload = [LevelDbWriter]::BuildBatch($nextSeq, $puts, @())
        $logRecords = [LevelDbWriter]::WrapAsLogRecords($batchPayload, $logBytes.Length)

        $fs = [System.IO.FileStream]::new($logFile.FullName, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write)
        $fs.Write($logRecords, 0, $logRecords.Length)
        $fs.Flush()
        $fs.Dispose()
    }
}

Write-Host "Disabling Cốc Cốc Split View and Sidebar..." -ForegroundColor Cyan
if ($null -eq $prefs.browser) { $prefs | Add-Member -NotePropertyName "browser" -NotePropertyValue (New-Object PSObject) }
if ($null -eq $prefs.browser.pin_split_tab_button) {
    $prefs.browser | Add-Member -NotePropertyName "pin_split_tab_button" -NotePropertyValue $false -Force
} else {
    $prefs.browser.pin_split_tab_button = $false
}

if ($null -eq $prefs.side_panel) { $prefs | Add-Member -NotePropertyName "side_panel" -NotePropertyValue (New-Object PSObject) }
if ($null -eq $prefs.side_panel.coccoc_sidebar_docking_mode) {
    $prefs.side_panel | Add-Member -NotePropertyName "coccoc_sidebar_docking_mode" -NotePropertyValue $false -Force
} else {
    $prefs.side_panel.coccoc_sidebar_docking_mode = $false
}

$newPrefsJson = $prefs | ConvertTo-Json -Depth 20 -Compress
[System.IO.File]::WriteAllText($prefsPath, $newPrefsJson, [System.Text.Encoding]::UTF8)

# Reset Sidebar Ad Icons if it exists
$adIconsPath = Join-Path $prefsDir "Sidebar\Ad Icons"
if (Test-Path $adIconsPath) {
    Write-Host "Sidebar Ad Icons file found. Resetting it to empty..." -ForegroundColor Yellow
    [System.IO.File]::WriteAllText($adIconsPath, "")
}

Write-Host "Disabling Cốc Cốc auto-launch on Windows startup..." -ForegroundColor Cyan
$localStatePath = "$env:LOCALAPPDATA\CocCoc\Browser\User Data\Local State"
$localStateDir = Split-Path $localStatePath
if (!(Test-Path $localStateDir)) {
    New-Item -ItemType Directory -Path $localStateDir -Force | Out-Null
}
$localState = if (Test-Path $localStatePath) {
    try {
        Get-Content $localStatePath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        New-Object PSObject
    }
} else {
    New-Object PSObject
}
if ($null -eq $localState) { $localState = New-Object PSObject }
if ($null -eq $localState.launch_on_login) { 
    $localState | Add-Member -NotePropertyName "launch_on_login" -NotePropertyValue (New-Object PSObject)
}
if ($null -eq $localState.launch_on_login.foreground) { 
    $localState.launch_on_login | Add-Member -NotePropertyName "foreground" -NotePropertyValue (New-Object PSObject)
}
if ($null -eq $localState.launch_on_login.foreground.enabled) {
    $localState.launch_on_login.foreground | Add-Member -NotePropertyName "enabled" -NotePropertyValue $false -Force
} else {
    $localState.launch_on_login.foreground.enabled = $false
}
$newLocalStateJson = $localState | ConvertTo-Json -Depth 20 -Compress
[System.IO.File]::WriteAllText($localStatePath, $newLocalStateJson, [System.Text.Encoding]::UTF8)

Remove-Item $tempRoot -Recurse -Force -ErrorAction SilentlyContinue

Write-Host "`nRestarting Explorer..." -ForegroundColor Cyan
Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue

Write-Host "`nCốc Cốc $version ($useArch) installed!" -BackgroundColor DarkGreen

Write-Host "`nNOTICE: To update Cốc Cốc when needed, please:" -ForegroundColor Cyan -BackgroundColor DarkGreen
Write-Host "1. Open PowerShell with Administrator privileges" -ForegroundColor White
Write-Host "2. Run the following command: irm https://go.bibica.net/coccoc | iex" -ForegroundColor Yellow
Write-Host "3. Wait for the installation process to complete" -ForegroundColor White
