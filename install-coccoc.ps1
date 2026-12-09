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
    if ($PSCommandPath -and (Test-Path -LiteralPath $PSCommandPath)) {
        # Running from a local file: re-launch THIS file elevated (not the remote copy)
        Start-Process powershell.exe "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -Verb RunAs
    } else {
        Start-Process powershell.exe "-NoProfile -ExecutionPolicy Bypass -Command `"[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; chcp 65001 | Out-Null; irm https://go.bibica.net/coccoc | iex`"" -Verb RunAs
    }
    exit
}

Clear-Host
$installerVersion = "2.7"
Write-Host "Cốc Cốc Browser Installer v$installerVersion" -BackgroundColor DarkGreen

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
        "google-search-clean.crx"               = "https://github.com/bibicadotnet/coccoc-portable/raw/refs/heads/main/Extensions/google-search-clean.crx"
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

function Set-FeatureDefaults {
    # Disable: set the feature's default state to 0 (off)
    # Hide   : change the first character of the feature name string in .rdata, so overrides from the
    #          server (variations) / command line no longer match the name and the feature keeps its default (off)
    param([string]$Path, [string[]]$Disable = @(), [string[]]$Hide = @())

    $done = @()
    $all = @(@($Disable) + @($Hide) | Select-Object -Unique)
    $enc = [Text.Encoding]::GetEncoding(28591)
    $fs  = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::Read)
    try {
        $r = New-Object IO.BinaryReader($fs)

        # PE header
        $fs.Seek(0x3C, 0) | Out-Null
        $coff = $r.ReadUInt32() + 4
        $fs.Seek($coff, 0) | Out-Null
        $hdr    = $r.ReadBytes(22)
        $is64   = [BitConverter]::ToUInt16($hdr, 0) -eq 0x8664
        $isPE32 = [BitConverter]::ToUInt16($hdr, 20) -eq 0x010b
        $wsz    = if ($is64) { 8 } else { 4 }
        $fs.Seek($coff + 20 + 24 + $(if ($isPE32) { 4 } else { 0 }), 0) | Out-Null
        $imageBase = if ($isPE32) { [uint64]$r.ReadUInt32() } else { $r.ReadUInt64() }

        # Sections (.rdata / .data)
        $numSections = [BitConverter]::ToUInt16($hdr, 2)
        $optSize     = [BitConverter]::ToUInt16($hdr, 16)
        $fs.Seek($coff + 20 + $optSize, 0) | Out-Null
        $sec = @{}
        foreach ($n in 1..$numSections) {
            $s = $r.ReadBytes(40)
            $z = [Array]::IndexOf($s, [byte]0)
            $name = $enc.GetString($s, 0, $(if ($z -lt 0) { 8 } else { [math]::Min(8, $z) }))
            if ($name -in '.rdata', '.data') {
                $sec[$name.Substring(1)] = @{
                    addr    = $imageBase + [uint64][BitConverter]::ToUInt32($s, 12)
                    size    = [BitConverter]::ToUInt32($s, 16)
                    filePos = [BitConverter]::ToUInt32($s, 20)
                }
            }
        }
        if (-not ($sec.rdata -and $sec.data)) { throw "Cannot find .rdata/.data section" }

        # .rdata: every position of the string "Name\0" (no need for a preceding \0: the linker may merge string tails, e.g. "kName")
        $cands = @{}
        $fs.Seek($sec.rdata.filePos, 0) | Out-Null
        $cur = 0; $step = 1MB; $overlap = 1KB
        while ($cur -lt $sec.rdata.size) {
            $want = [int][math]::Min([long]$step, [long]$sec.rdata.size - $cur)
            $buf = $r.ReadBytes($want)
            if ($buf.Length -eq 0) { break }
            $str = $enc.GetString($buf)
            foreach ($f in $all) {
                $from = 0
                while (($p = $str.IndexOf("$f`0", $from, [StringComparison]::Ordinal)) -ge 0) {
                    if (-not $cands.ContainsKey($f)) { $cands[$f] = New-Object Collections.ArrayList }
                    [void]$cands[$f].Add([uint64]($sec.rdata.addr + $cur + $p))
                    $from = $p + 1
                }
            }
            if ($cur + $buf.Length -ge $sec.rdata.size) { break }
            $cur += $step - $overlap
            $fs.Seek(-$overlap, [IO.SeekOrigin]::Current) | Out-Null
        }

        # .data: pointer to the feature name; the adjacent word is the default state (0/1)
        $fs.Seek($sec.data.filePos, 0) | Out-Null
        $buf = $r.ReadBytes($sec.data.size)
        # Note: do not assign directly from "if" because PowerShell would unroll the array into object[]
        if ($is64) { $words = [uint64[]]::new($buf.Length -shr 3) } else { $words = [uint32[]]::new($buf.Length -shr 2) }
        [Buffer]::BlockCopy($buf, 0, $words, 0, $words.Length * $wsz)
        $buf = $null
        $wordType = $words[0].GetType()

        foreach ($f in $all) {
            if (-not $cands.ContainsKey($f)) {
                Write-Host "  Not in this build, skipped: $f" -ForegroundColor DarkGray
                continue
            }
            $hits = New-Object Collections.ArrayList
            foreach ($va in ($cands[$f] | Sort-Object -Unique)) {
                $needle = $va -as $wordType
                $i = [Array]::IndexOf($words, $needle)
                while ($i -ge 0) {
                    if ($i + 1 -lt $words.Length -and $words[$i + 1] -in 0, 1) {
                        [void]$hits.Add([pscustomobject]@{ Va = $va; Slot = $i + 1 })
                    }
                    $i = [Array]::IndexOf($words, $needle, $i + 1)
                }
            }
            if ($hits.Count -eq 0) {
                Write-Host "  Feature struct not found, skipped: $f" -ForegroundColor DarkYellow
                continue
            }
            if ($hits.Count -gt 1) {
                Write-Host "  Ambiguous ($($hits.Count) matches), skipped: $f" -ForegroundColor DarkYellow
                continue
            }
            $h = $hits[0]

            if ($f -in $Disable -and $words[$h.Slot] -ne 0) {
                $fs.Seek($sec.data.filePos + $h.Slot * $wsz, 0) | Out-Null
                $fs.WriteByte(0)
            }
            if ($f -in $Hide) {
                $fs.Seek($sec.rdata.filePos + [int64]($h.Va - $sec.rdata.addr), 0) | Out-Null
                $fs.WriteByte(0x5F)   # '_'
            }
            $done += $f
        }
    } finally {
        $fs.Close()
    }
    return $done
}

function Set-UpdateClientsVersion {
    param([string]$Version)

    $guids = @("{430FD4D0-B729-4F61-AA34-91526481799D}", "{C0CC0CBB-47DD-46FF-A04D-7011A06486E1}")
    $hklm  = if ([Environment]::Is64BitOperatingSystem) { "HKLM:\SOFTWARE\WOW6432Node\CocCoc\Update\Clients" } else { "HKLM:\SOFTWARE\CocCoc\Update\Clients" }
    $roots = @($hklm, "HKCU:\SOFTWARE\CocCoc\Update\Clients")

    $okCount = 0
    foreach ($root in $roots) {
        foreach ($g in $guids) {
            $key = Join-Path $root $g
            try {
                if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
                New-ItemProperty -Path $key -Name "pv" -Value $Version -PropertyType String -Force | Out-Null
                $okCount++
            } catch {
                Write-Host "  Warning: Cannot write ${key}: $($_.Exception.Message)" -ForegroundColor Yellow
            }
        }
    }
    if ($okCount -gt 0) { Write-Host "  Installed version set: $Version" -ForegroundColor DarkGray }
}

$script:PaidIconsPatcherCode = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public static class PaidIconsPatcher
{
    public static bool Quiet;
    public static StringBuilder Buffer = new StringBuilder();
    static void P(string s) { if (Quiet) Buffer.AppendLine(s); else Console.WriteLine(s); }

    class Sec { public string Name; public uint VA, VSize, Raw, RawSize, Chr; }

    static uint U32(byte[] b, long o) { return BitConverter.ToUInt32(b, (int)o); }
    static ushort U16(byte[] b, long o) { return BitConverter.ToUInt16(b, (int)o); }

    static long RvaToOff(List<Sec> secs, uint rva)
    {
        foreach (var s in secs)
        {
            uint span = Math.Max(s.VSize, s.RawSize);
            if (rva >= s.VA && rva < s.VA + span && rva - s.VA < s.RawSize)
                return (long)s.Raw + (rva - s.VA);
        }
        return -1;
    }

    static int FindFunc(uint[] beg, uint[] end, uint rva)
    {
        int lo = 0, hi = beg.Length - 1;
        while (lo <= hi)
        {
            int m = (lo + hi) / 2;
            if (rva < beg[m]) hi = m - 1;
            else if (rva >= end[m]) lo = m + 1;
            else return m;
        }
        return -1;
    }

    // Returns the index of the primary function (follows CHAININFO if rva is inside a cold fragment)
    static int ResolvePrimary(byte[] img, List<Sec> secs, uint[] beg, uint[] end, uint[] unw, int idx)
    {
        for (int hop = 0; hop < 8; hop++)
        {
            uint u = unw[idx];
            if ((u & 1) != 0) return idx; // legacy indirect form, not handled
            long off = RvaToOff(secs, u);
            if (off < 0) return idx;
            int flags = img[off] >> 3;
            if ((flags & 0x4) == 0) return idx; // not chained => this is the primary function
            int count = img[off + 2];
            long parent = off + 4 + (((count + 1) & ~1) * 2);
            uint pBeg = U32(img, parent);
            int pIdx = FindFunc(beg, end, pBeg);
            if (pIdx < 0 || pIdx == idx) return idx;
            idx = pIdx;
        }
        return idx;
    }

    public static int Run(string path, string[] names, bool apply, bool backup)
    {
        byte[] img = File.ReadAllBytes(path);
        int pe = (int)U32(img, 0x3C);
        if (U32(img, pe) != 0x4550) { P("Not a PE file."); return 1; }
        int opt = pe + 24;
        if (U16(img, opt) != 0x20B) { P("Only x64 (PE32+) is supported; x86 builds have no .pdata."); return 1; }
        int nsec = U16(img, pe + 6);
        int optSize = U16(img, pe + 20);
        uint excRva = U32(img, opt + 0x70 + 3 * 8);
        uint excSize = U32(img, opt + 0x70 + 3 * 8 + 4);

        var secs = new List<Sec>();
        int sh = opt + optSize;
        for (int i = 0; i < nsec; i++)
        {
            int o = sh + i * 40;
            var s = new Sec();
            s.Name = Encoding.ASCII.GetString(img, o, 8).TrimEnd('\0');
            s.VSize = U32(img, o + 8); s.VA = U32(img, o + 12);
            s.RawSize = U32(img, o + 16); s.Raw = U32(img, o + 20);
            s.Chr = U32(img, o + 36);
            secs.Add(s);
        }

        long excOff = RvaToOff(secs, excRva);
        if (excOff < 0 || excSize < 12) { P("No exception directory (.pdata) found."); return 1; }
        int n = (int)(excSize / 12);
        uint[] beg = new uint[n], end = new uint[n], unw = new uint[n];
        for (int i = 0; i < n; i++)
        {
            long o = excOff + (long)i * 12;
            beg[i] = U32(img, o); end[i] = U32(img, o + 4); unw[i] = U32(img, o + 8);
        }
        P("Runtime function entries: " + n);

        // 1. Find function-name strings in non-code sections
        var targets = new Dictionary<uint, string>();
        foreach (string name in names)
        {
            byte[] needle = Encoding.ASCII.GetBytes(name + "\0");
            int hits = 0;
            foreach (var s in secs)
            {
                if ((s.Chr & 0x20000000) != 0) continue; // skip code sections
                long a = s.Raw, b = (long)s.Raw + s.RawSize - needle.Length;
                for (long i = a; i <= b; i++)
                {
                    if (img[i] != needle[0]) continue;
                    bool ok = true;
                    for (int k = 1; k < needle.Length; k++) if (img[i + k] != needle[k]) { ok = false; break; }
                    if (!ok) continue;
                    targets[s.VA + (uint)(i - a)] = name;
                    hits++;
                }
            }
            P("  String \"" + name + "\": " + hits + " location(s) in data");
        }

        // 2. Scan code for lea reg,[rip+disp32] pointing at those strings
        var refs = new List<KeyValuePair<string, uint>>();
        foreach (var s in secs)
        {
            if ((s.Chr & 0x20000000) == 0) continue;
            long a = s.Raw, e = (long)s.Raw + s.RawSize - 8;
            for (long i = a; i < e; i++)
            {
                byte b0 = img[i];
                if ((b0 != 0x48 && b0 != 0x4C) || img[i + 1] != 0x8D || (img[i + 2] & 0xC7) != 0x05) continue;
                int disp = BitConverter.ToInt32(img, (int)i + 3);
                uint rva = s.VA + (uint)(i - a);
                uint tgt = unchecked(rva + 7 + (uint)disp);
                string nm;
                if (targets.TryGetValue(tgt, out nm)) refs.Add(new KeyValuePair<string, uint>(nm, rva));
            }
        }

        // 3. Map to function start via .pdata
        int patched = 0, failed = 0;
        foreach (string name in names)
        {
            var starts = new SortedDictionary<uint, int>();
            foreach (var r in refs)
            {
                if (r.Key != name) continue;
                int idx = FindFunc(beg, end, r.Value);
                if (idx < 0) continue;
                idx = ResolvePrimary(img, secs, beg, end, unw, idx);
                starts[beg[idx]] = idx;
            }
            if (starts.Count == 0) { P("[-] " + name + ": no code reference found"); failed++; continue; }
            if (starts.Count > 1)
            {
                P("[!] " + name + ": ambiguous (" + starts.Count + " functions), skipped:");
                foreach (var kv in starts) P("      RVA 0x" + kv.Key.ToString("X"));
                failed++; continue;
            }
            uint fb = 0; int fi = 0;
            foreach (var kv in starts) { fb = kv.Key; fi = kv.Value; }
            uint size = end[fi] - fb;
            long off = RvaToOff(secs, fb);
            var sb = new StringBuilder();
            for (int k = 0; k < 8; k++) sb.Append(img[off + k].ToString("X2")).Append(' ');
            bool already = img[off] == 0x31 && img[off + 1] == 0xC0 && img[off + 2] == 0xC3;
            P("[+] " + name + ": function RVA 0x" + fb.ToString("X") + ", " + size + " bytes, file offset 0x" + off.ToString("X") + ", bytes: " + sb);
            if (already) { P("    Already patched."); continue; }
            if (size < 3) { P("    Function too short, skipped."); failed++; continue; }
            if (apply)
            {
                string bak = path + ".bak";
                if (backup && !File.Exists(bak)) { File.Copy(path, bak); P("    Backup created: " + bak); }
                using (var fs = new FileStream(path, FileMode.Open, FileAccess.Write, FileShare.Read))
                {
                    fs.Seek(off, SeekOrigin.Begin);
                    fs.Write(new byte[] { 0x31, 0xC0, 0xC3 }, 0, 3);
                }
                P("    Patched: xor eax, eax; ret");
                patched++;
            }
        }
        P("");
        if (!apply) P("Dry run: nothing was changed. Add -Apply to patch.");
        else P("Patched " + patched + " function(s), failed/skipped " + failed + ".");
        return failed == 0 ? 0 : 2;
    }
}
'@

# x86 (PE32) variant. No .pdata on x86, so:
#   - refs to the name strings come from the .reloc table (absolute addresses)
#   - function start = nearest 16-byte aligned address preceded by int3 padding
#   - "ret N" is read from the function's epilogues (thiscall/stdcall pop args in callee)
#   - patch = xor eax,eax; ret [N]
$script:PaidIconsPatcherX86Code = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public static class PaidIconsPatcherX86
{
    public static bool Quiet;
    public static StringBuilder Buffer = new StringBuilder();
    static void P(string s) { if (Quiet) Buffer.AppendLine(s); else Console.WriteLine(s); }

    class Sec { public string Name; public uint VA, VSize, Raw, RawSize, Chr; }

    static uint U32(byte[] b, long o) { return BitConverter.ToUInt32(b, (int)o); }
    static ushort U16(byte[] b, long o) { return BitConverter.ToUInt16(b, (int)o); }

    static long RvaToOff(List<Sec> secs, uint rva)
    {
        foreach (var s in secs)
        {
            uint span = Math.Max(s.VSize, s.RawSize);
            if (rva >= s.VA && rva < s.VA + span && rva - s.VA < s.RawSize)
                return (long)s.Raw + (rva - s.VA);
        }
        return -1;
    }
    static Sec SecOfRva(List<Sec> secs, uint rva)
    {
        foreach (var s in secs) if (rva >= s.VA && rva < s.VA + s.RawSize) return s;
        return null;
    }
    static string Hex(byte[] img, long off, int n)
    {
        var sb = new StringBuilder();
        for (int k = 0; k < n && off + k < img.Length; k++) sb.Append(img[off + k].ToString("X2")).Append(' ');
        return sb.ToString();
    }

    // Nearest function start before rva: 16-aligned, previous byte 0xCC, this byte not 0xCC, standard push ebp prologue.
    static long FuncStart(byte[] img, List<Sec> secs, uint rva, out uint start)
    {
        start = 0;
        Sec s = SecOfRva(secs, rva);
        if (s == null) return -1;
        uint p = rva & ~0xFu;
        for (int guard = 0; guard < 0x800 && p >= s.VA + 16; guard++, p -= 16)
        {
            long o = (long)s.Raw + (p - s.VA);
            if (img[o - 1] == 0xCC && img[o] != 0xCC)
            {
                if (img[o] == 0x55 && ((img[o + 1] == 0x89 && img[o + 2] == 0xE5) || (img[o + 1] == 0x8B && img[o + 2] == 0xEC)))
                { start = p; return o; }
                return -1; // nearest boundary is not a frame-pointer prologue: do not guess
            }
        }
        return -1;
    }

    static bool PreRet(byte b)
    {
        return b == 0x5D || b == 0x5E || b == 0x5F || b == 0x5B || b == 0x59 || b == 0x5A || b == 0x58 || b == 0xC9;
    }

    static SortedSet<int> RetScan(byte[] img, long off, out uint size)
    {
        var rets = new SortedSet<int>();
        long i = off;
        long lim = Math.Min(img.Length - 4, off + 0x6000);
        for (; i < lim; i++)
        {
            if (i > off + 3 && img[i] == 0xCC && img[i + 1] == 0xCC) break;
            if (img[i] == 0xC3 && i > off && PreRet(img[i - 1])) rets.Add(0);
            else if (img[i] == 0xC2 && i > off && PreRet(img[i - 1]))
            {
                int n = U16(img, i + 1);
                if (n % 4 == 0 && n <= 0x100) rets.Add(n);
            }
        }
        size = (uint)(i - off);
        return rets;
    }

    public static int Run(string path, string[] names, bool apply)
    {
        byte[] img = File.ReadAllBytes(path);
        int pe = (int)U32(img, 0x3C);
        if (U32(img, pe) != 0x4550) { P("Not a PE file."); return 1; }
        int opt = pe + 24;
        if (U16(img, opt) != 0x10B) { P("Only x86 (PE32) is supported by this patcher."); return 1; }
        uint imageBase = U32(img, opt + 28);
        int nsec = U16(img, pe + 6);
        int optSize = U16(img, pe + 20);
        uint relRva = U32(img, opt + 96 + 5 * 8);
        uint relSize = U32(img, opt + 96 + 5 * 8 + 4);

        var secs = new List<Sec>();
        int sh = opt + optSize;
        for (int i = 0; i < nsec; i++)
        {
            int o = sh + i * 40;
            var s = new Sec();
            s.Name = Encoding.ASCII.GetString(img, o, 8).TrimEnd('\0');
            s.VSize = U32(img, o + 8); s.VA = U32(img, o + 12);
            s.RawSize = U32(img, o + 16); s.Raw = U32(img, o + 20);
            s.Chr = U32(img, o + 36);
            secs.Add(s);
        }

        // 1. name strings in non-code sections
        var targets = new Dictionary<uint, string>();
        foreach (string name in names)
        {
            byte[] needle = Encoding.ASCII.GetBytes(name + "\0");
            int hits = 0;
            foreach (var s in secs)
            {
                if ((s.Chr & 0x20000000) != 0) continue;
                long a = s.Raw, b = (long)s.Raw + s.RawSize - needle.Length;
                for (long i = a; i <= b; i++)
                {
                    if (img[i] != needle[0]) continue;
                    bool ok = true;
                    for (int k = 1; k < needle.Length; k++) if (img[i + k] != needle[k]) { ok = false; break; }
                    if (!ok) continue;
                    targets[s.VA + (uint)(i - s.Raw)] = name; hits++;
                }
            }
            P("  String \"" + name + "\": " + hits + " location(s) in data");
        }

        // 2. absolute refs via .reloc (HIGHLOW); fallback: raw imm32 scan in code sections
        var refs = new List<KeyValuePair<string, uint>>();
        long relOff = relRva != 0 ? RvaToOff(secs, relRva) : -1;
        if (relOff >= 0 && relSize > 0)
        {
            long p = relOff, endp = relOff + relSize;
            while (p + 8 <= endp)
            {
                uint page = U32(img, p); uint bsz = U32(img, p + 4);
                if (bsz < 8) break;
                for (long q = p + 8; q + 2 <= p + bsz; q += 2)
                {
                    ushort e = U16(img, q);
                    if ((e >> 12) != 3) continue;
                    uint rva = page + (uint)(e & 0xFFF);
                    long fo = RvaToOff(secs, rva);
                    if (fo < 0 || fo + 4 > img.Length) continue;
                    uint val = U32(img, fo);
                    string nm;
                    if (val >= imageBase && targets.TryGetValue(val - imageBase, out nm))
                    {
                        Sec sc = SecOfRva(secs, rva);
                        if (sc != null && (sc.Chr & 0x20000000) != 0) refs.Add(new KeyValuePair<string, uint>(nm, rva));
                    }
                }
                p += bsz;
            }
        }
        if (refs.Count == 0)
        {
            foreach (var s in secs)
            {
                if ((s.Chr & 0x20000000) == 0) continue;
                for (long i = s.Raw; i + 4 <= (long)s.Raw + s.RawSize; i++)
                {
                    uint val = U32(img, i);
                    string nm;
                    if (val >= imageBase && targets.TryGetValue(val - imageBase, out nm))
                        refs.Add(new KeyValuePair<string, uint>(nm, s.VA + (uint)(i - s.Raw)));
                }
            }
        }

        // 3. function start + ret N, then patch
        int patched = 0, failed = 0;
        var done = new HashSet<long>();
        foreach (string name in names)
        {
            var starts = new SortedDictionary<uint, long>();
            foreach (var r in refs)
            {
                if (r.Key != name) continue;
                uint st; long fo = FuncStart(img, secs, r.Value, out st);
                if (fo >= 0) starts[st] = fo;
                else { starts[0xFFFFFFFF - r.Value] = -1; } // unresolved ref counts as ambiguity
            }
            if (starts.Count == 0) { P("[-] " + name + ": no code reference found"); failed++; continue; }
            if (starts.Count > 1) { P("[!] " + name + ": ambiguous (" + starts.Count + " candidates), skipped"); failed++; continue; }
            uint fb = 0; long off = -1;
            foreach (var kv in starts) { fb = kv.Key; off = kv.Value; }
            if (off < 0) { P("[!] " + name + ": function start not recognized, skipped"); failed++; continue; }
            uint size;
            var rets = RetScan(img, off, out size);
            P("[+] " + name + ": function RVA 0x" + fb.ToString("X") + ", ~" + size + " bytes, file offset 0x" + off.ToString("X") + ", bytes: " + Hex(img, off, 8));
            if (rets.Count != 1) { P("    cannot determine ret N safely (" + rets.Count + " variants), skipped"); failed++; continue; }
            int N = 0; foreach (int n in rets) N = n;
            byte[] patch = N == 0 ? new byte[] { 0x31, 0xC0, 0xC3 }
                                  : new byte[] { 0x31, 0xC0, 0xC2, (byte)(N & 0xFF), (byte)(N >> 8) };
            bool already = true;
            for (int k = 0; k < patch.Length; k++) if (img[off + k] != patch[k]) already = false;
            if (already || done.Contains(off)) { P("    Already patched."); continue; }
            if (size < patch.Length) { P("    Function too short, skipped."); failed++; continue; }
            if (apply)
            {
                using (var fs = new FileStream(path, FileMode.Open, FileAccess.Write, FileShare.Read))
                {
                    fs.Seek(off, SeekOrigin.Begin);
                    fs.Write(patch, 0, patch.Length);
                }
                done.Add(off);
                P("    Patched: xor eax, eax; ret" + (N == 0 ? "" : " " + N));
                patched++;
            }
        }
        P("");
        P("Patched " + patched + " function(s), failed/skipped " + failed + ".");
        return failed == 0 ? 0 : 2;
    }
}
'@

function Test-PeIsX86 {
    param([string]$Path)
    $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $r = New-Object IO.BinaryReader($fs)
        $fs.Seek(0x3C, 0) | Out-Null
        $pe = $r.ReadUInt32()
        $fs.Seek($pe + 24, 0) | Out-Null
        return ($r.ReadUInt16() -eq 0x10B)
    } finally { $fs.Close() }
}

function Disable-PaidIcons {
    param([string]$Path, [string[]]$Functions = @(
        "StartDownloadingPaidIcons", "DownloadAllPaidIcons", "OnLocallyPaidIconsLoaded",
        "OutdatedUpgradeBubble.Show", "OutdatedUpgradeBubble.ShowNoAU"))

    if (Test-PeIsX86 -Path $Path) {
        # x86 target: pure file patching, PowerShell bitness does not matter
        if (-not ([System.Management.Automation.PSTypeName]'PaidIconsPatcherX86').Type) {
            Add-Type -TypeDefinition $script:PaidIconsPatcherX86Code -Language CSharp
        }
        [PaidIconsPatcherX86]::Quiet = $true
        [void][PaidIconsPatcherX86]::Buffer.Clear()
        $rc = [PaidIconsPatcherX86]::Run($Path, $Functions, $true)
        $details = [PaidIconsPatcherX86]::Buffer.ToString()
    } else {
        if (-not [Environment]::Is64BitProcess) { Write-Host "  Skipped code patch: 64-bit PowerShell is required." -ForegroundColor Yellow; return }
        if (-not ([System.Management.Automation.PSTypeName]'PaidIconsPatcher').Type) {
            Add-Type -TypeDefinition $script:PaidIconsPatcherCode -Language CSharp
        }
        [PaidIconsPatcher]::Quiet = $true
        [void][PaidIconsPatcher]::Buffer.Clear()
        $rc = [PaidIconsPatcher]::Run($Path, $Functions, $true, $false)
        $details = [PaidIconsPatcher]::Buffer.ToString()
    }
    if ($rc -eq 0) {
        Write-Host "  Patched: Sidebar Ad Icons, Outdated Browser Update Prompt" -ForegroundColor DarkGray
    } else {
        Write-Host "  Warning: Code patch incomplete (exit $rc). Details:" -ForegroundColor Yellow
        Write-Host $details -ForegroundColor DarkGray
    }
}

$script:AdblockUiPatcherCode = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public static class AdblockUiPatcher
{
    public static bool Quiet;
    public static StringBuilder Buffer = new StringBuilder();
    static void P(string s) { if (Quiet) Buffer.AppendLine(s); else Console.WriteLine(s); }

    class Sec { public string Name; public uint VA, VSize, Raw, RawSize, Chr; }

    static uint U32(byte[] b, long o) { return BitConverter.ToUInt32(b, (int)o); }
    static ushort U16(byte[] b, long o) { return BitConverter.ToUInt16(b, (int)o); }

    static string Hex(byte[] img, long off, int n)
    {
        var sb = new StringBuilder();
        for (int k = 0; k < n && off + k < img.Length; k++) sb.Append(img[off + k].ToString("X2")).Append(' ');
        return sb.ToString().TrimEnd();
    }

    static bool Match(byte[] img, long off, params byte[] pat)
    {
        if (off < 0 || off + pat.Length > img.Length) return false;
        for (int i = 0; i < pat.Length; i++) if (img[off + i] != pat[i]) return false;
        return true;
    }

    static byte[] Cat(params byte[][] parts)
    {
        var l = new List<byte>();
        foreach (var p in parts) l.AddRange(p);
        return l.ToArray();
    }

    public static int Run(string path, string name, bool apply, bool restore)
    {
        byte[] img = File.ReadAllBytes(path);
        int pe = (int)U32(img, 0x3C);
        if (U32(img, pe) != 0x4550) { P("Not a PE file."); return 1; }
        int opt = pe + 24;
        if (U16(img, opt) != 0x20B) { P("Only x64 (PE32+) is supported."); return 1; }
        int nsec = U16(img, pe + 6);
        int optSize = U16(img, pe + 20);
        var secs = new List<Sec>();
        int sh = opt + optSize;
        for (int i = 0; i < nsec; i++)
        {
            int o = sh + i * 40;
            var s = new Sec();
            s.Name = Encoding.ASCII.GetString(img, o, 8).TrimEnd('\0');
            s.VSize = U32(img, o + 8); s.VA = U32(img, o + 12);
            s.RawSize = U32(img, o + 16); s.Raw = U32(img, o + 20);
            s.Chr = U32(img, o + 36);
            secs.Add(s);
        }

        byte[] needle = Encoding.ASCII.GetBytes(name + "\0");
        var targets = new HashSet<uint>();
        foreach (var s in secs)
        {
            if ((s.Chr & 0x20000000) != 0) continue;
            long a = s.Raw, b = (long)s.Raw + s.RawSize - needle.Length;
            for (long i = a; i <= b; i++)
            {
                if (img[i] != needle[0]) continue;
                bool ok = true;
                for (int k = 1; k < needle.Length; k++) if (img[i + k] != needle[k]) { ok = false; break; }
                if (ok) targets.Add(s.VA + (uint)(i - a));
            }
        }
        P("String \"" + name + "\": " + targets.Count + " location(s) in data");

        byte len = (byte)name.Length;
        byte[] keyLen = new byte[] { 0x48, 0xC7, 0x42, 0x08, len, 0x00, 0x00, 0x00 };
        byte[] leaPre = new byte[] { 0x48, 0x8D, 0xBC, 0x24 };

        var regions = new List<long>();
        foreach (var s in secs)
        {
            if ((s.Chr & 0x20000000) == 0) continue;
            long a = s.Raw, e = (long)s.Raw + s.RawSize - 8;
            for (long i = a; i < e; i++)
            {
                byte b0 = img[i];
                if ((b0 != 0x48 && b0 != 0x4C) || img[i + 1] != 0x8D || (img[i + 2] & 0xC7) != 0x05) continue;
                int disp = BitConverter.ToInt32(img, (int)i + 3);
                uint rva = s.VA + (uint)(i - a);
                uint tgt = unchecked(rva + 7 + (uint)disp);
                if (!targets.Contains(tgt)) continue;
                P("lea at RVA 0x" + rva.ToString("X") + " (file off 0x" + i.ToString("X") + ")");

                long found = -1;
                for (long p = i + 7; p < i + 48; p++)
                {
                    if (!Match(img, p, keyLen)) continue;
                    long r = p + keyLen.Length;
                    bool orig = (img[r] == 0xB0 && (img[r + 1] == 0x00 || img[r + 1] == 0x01))
                                && Match(img, r + 2, leaPre) && Match(img, r + 10, 0x88, 0x07, 0x88, 0x47, 0x18);
                    bool patched = Match(img, r, leaPre) && Match(img, r + 8, 0xC6, 0x07, 0x00, 0xC6, 0x47, 0x18, 0x01);
                    if (orig || patched) { found = r; break; }
                }
                if (found < 0) { P("  [!] signature mismatch (different build?). Bytes: " + Hex(img, i, 56)); continue; }
                P("  [+] 15-byte region at RVA 0x" + (s.VA + (uint)(found - a)).ToString("X") + " (file off 0x" + found.ToString("X") + ")");
                P("      current: " + Hex(img, found, 15));
                regions.Add(found);
            }
        }

        if (regions.Count == 0) { P("No patch location found."); return 2; }
        if (regions.Count > 1) { P("Ambiguous (" + regions.Count + " locations), not patched."); return 2; }

        long off = regions[0];
        bool isPatched = Match(img, off, leaPre);
        byte[] lea, wantBytes;
        if (isPatched) lea = new byte[] { img[off], img[off + 1], img[off + 2], img[off + 3], img[off + 4], img[off + 5], img[off + 6], img[off + 7] };
        else lea = new byte[] { img[off + 2], img[off + 3], img[off + 4], img[off + 5], img[off + 6], img[off + 7], img[off + 8], img[off + 9] };

        byte[] origBytes = Cat(new byte[] { 0xB0, 0x01 }, lea, new byte[] { 0x88, 0x07, 0x88, 0x47, 0x18 });
        byte[] newBytes  = Cat(lea, new byte[] { 0xC6, 0x07, 0x00, 0xC6, 0x47, 0x18, 0x01 });
        wantBytes = restore ? origBytes : newBytes;

        if (Match(img, off, wantBytes)) { P("Already patched."); return 0; }

        P("      writing: " + Hex(wantBytes, 0, 15) + (restore ? "   (restore original)" : "   (isAdblockFeatureEnabled = false, type tag kept)"));
        if (!apply) { P(""); P("Dry run: nothing changed."); return 0; }

        using (var fs = new FileStream(path, FileMode.Open, FileAccess.Write, FileShare.Read))
        {
            fs.Seek(off, SeekOrigin.Begin);
            fs.Write(wantBytes, 0, wantBytes.Length);
        }
        P("PATCHED: " + (restore ? "restored original" : name + " -> false"));
        return 0;
    }
}
'@

$script:AdblockUiPatcherX86Code = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public static class AdblockUiPatcherX86
{
    public static bool Quiet;
    public static bool Backup;
    public static StringBuilder Buffer = new StringBuilder();
    static void P(string s) { if (Quiet) Buffer.AppendLine(s); else Console.WriteLine(s); }

    class Sec { public string Name; public uint VA, VSize, Raw, RawSize, Chr; }

    static uint U32(byte[] b, long o) { return BitConverter.ToUInt32(b, (int)o); }
    static ushort U16(byte[] b, long o) { return BitConverter.ToUInt16(b, (int)o); }

    static long RvaToOff(List<Sec> secs, uint rva)
    {
        foreach (var s in secs)
        {
            uint span = Math.Max(s.VSize, s.RawSize);
            if (rva >= s.VA && rva < s.VA + span && rva - s.VA < s.RawSize)
                return (long)s.Raw + (rva - s.VA);
        }
        return -1;
    }
    static Sec SecOfRva(List<Sec> secs, uint rva)
    {
        foreach (var s in secs) if (rva >= s.VA && rva < s.VA + s.RawSize) return s;
        return null;
    }
    static string Hex(byte[] img, long off, int n)
    {
        var sb = new StringBuilder();
        for (int k = 0; k < n && off + k < img.Length; k++) sb.Append(img[off + k].ToString("X2")).Append(' ');
        return sb.ToString().TrimEnd();
    }

    // Patch: AddBoolean(name_ptr, len, value) is called as  6A vv | 6A len | 68 <imm32 ptr> | E8 call.
    // Changing the push imm8 value from 1 to 0 sets the feature flag to false.
    public static int Run(string path, string name, bool apply, bool restore)
    {
        byte[] img = File.ReadAllBytes(path);
        int pe = (int)U32(img, 0x3C);
        if (U32(img, pe) != 0x4550) { P("Not a PE file."); return 1; }
        int opt = pe + 24;
        if (U16(img, opt) != 0x10B) { P("Only x86 (PE32) is supported by this patcher."); return 1; }
        uint imageBase = U32(img, opt + 28);
        int nsec = U16(img, pe + 6);
        int optSize = U16(img, pe + 20);
        uint relRva = U32(img, opt + 96 + 5 * 8);
        uint relSize = U32(img, opt + 96 + 5 * 8 + 4);

        var secs = new List<Sec>();
        int sh = opt + optSize;
        for (int i = 0; i < nsec; i++)
        {
            int o = sh + i * 40;
            var s = new Sec();
            s.Name = Encoding.ASCII.GetString(img, o, 8).TrimEnd('\0');
            s.VSize = U32(img, o + 8); s.VA = U32(img, o + 12);
            s.RawSize = U32(img, o + 16); s.Raw = U32(img, o + 20);
            s.Chr = U32(img, o + 36);
            secs.Add(s);
        }

        byte[] needle = Encoding.ASCII.GetBytes(name + "\0");
        var targets = new HashSet<uint>();
        foreach (var s in secs)
        {
            if ((s.Chr & 0x20000000) != 0) continue;
            long a = s.Raw, b = (long)s.Raw + s.RawSize - needle.Length;
            for (long i = a; i <= b; i++)
            {
                if (img[i] != needle[0]) continue;
                bool ok = true;
                for (int k = 1; k < needle.Length; k++) if (img[i + k] != needle[k]) { ok = false; break; }
                if (ok) targets.Add(s.VA + (uint)(i - s.Raw));
            }
        }
        P("String \"" + name + "\": " + targets.Count + " location(s) in data");

        var refs = new List<uint>();
        long relOff = relRva != 0 ? RvaToOff(secs, relRva) : -1;
        if (relOff >= 0 && relSize > 0)
        {
            long p = relOff, endp = relOff + relSize;
            while (p + 8 <= endp)
            {
                uint page = U32(img, p); uint bsz = U32(img, p + 4);
                if (bsz < 8) break;
                for (long q = p + 8; q + 2 <= p + bsz; q += 2)
                {
                    ushort e = U16(img, q);
                    if ((e >> 12) != 3) continue;
                    uint rva = page + (uint)(e & 0xFFF);
                    long fo = RvaToOff(secs, rva);
                    if (fo < 0 || fo + 4 > img.Length) continue;
                    uint val = U32(img, fo);
                    if (val >= imageBase && targets.Contains(val - imageBase))
                    {
                        Sec sc = SecOfRva(secs, rva);
                        if (sc != null && (sc.Chr & 0x20000000) != 0) refs.Add(rva);
                    }
                }
                p += bsz;
            }
        }
        if (refs.Count == 0)
        {
            foreach (var s in secs)
            {
                if ((s.Chr & 0x20000000) == 0) continue;
                for (long i = s.Raw; i + 4 <= (long)s.Raw + s.RawSize; i++)
                {
                    uint val = U32(img, i);
                    if (val >= imageBase && targets.Contains(val - imageBase)) refs.Add(s.VA + (uint)(i - s.Raw));
                }
            }
        }

        byte len = (byte)name.Length;
        var hits = new List<long>();
        foreach (uint rva in refs)
        {
            long off = RvaToOff(secs, rva);
            if (off < 8 || off + 5 > img.Length) continue;
            bool sig = img[off - 1] == 0x68 && img[off - 3] == 0x6A && img[off - 2] == len
                       && img[off - 5] == 0x6A && (img[off - 4] == 0x00 || img[off - 4] == 0x01)
                       && img[off + 4] == 0xE8;
            P("ref at RVA 0x" + rva.ToString("X") + " (file off 0x" + off.ToString("X") + ")");
            if (!sig) { P("  [!] signature mismatch (different build?). Bytes: " + Hex(img, off - 8, 20)); continue; }
            P("  [+] push imm8 at RVA 0x" + (rva - 4).ToString("X") + " (file off 0x" + (off - 4).ToString("X") + "), current = " + img[off - 4].ToString("X2"));
            P("      context: " + Hex(img, off - 8, 20));
            hits.Add(off - 4);
        }

        if (hits.Count == 0) { P("No patch location found."); return 2; }
        if (hits.Count > 1) { P("Ambiguous (" + hits.Count + " locations), not patched."); return 2; }

        long vo = hits[0];
        byte want = (byte)(restore ? 0x01 : 0x00);
        if (img[vo] == want) { P("Already in the wanted state (" + want.ToString("X2") + ")."); return 0; }
        P("      " + img[vo].ToString("X2") + " -> " + want.ToString("X2") + (restore ? "   (restore original)" : "   (isAdblockFeatureEnabled = false)"));
        if (!apply) { P(""); P("Dry run: nothing changed."); return 0; }

        if (Backup)
        {
            string bak = path + ".bak";
            if (!File.Exists(bak)) { File.Copy(path, bak); P("Created " + bak); }
        }
        using (var fs = new FileStream(path, FileMode.Open, FileAccess.Write, FileShare.Read))
        {
            fs.Seek(vo, SeekOrigin.Begin);
            fs.WriteByte(want);
        }
        P("PATCHED: " + (restore ? "restored original" : name + " -> false"));
        return 0;
    }
}

'@

# Hide the Adblock section in Settings (coccoc://settings): sets loadTimeData "isAdblockFeatureEnabled" = false.
# The Settings JS guards every use of routes.ADBLOCK with this flag, so the menu item, route and page are not created.
# x64: rewrites 15 bytes so the value is 0 while the variant type tag stays "bool" (changing the tag too makes Settings go blank).
# x86: changes `push 1` to `push 0` in the AddBoolean call.
function Disable-AdblockUi {
    param([string]$Path, [string]$Name = "isAdblockFeatureEnabled")

    if (Test-PeIsX86 -Path $Path) {
        # x86 target: pure file patching (push 1 -> push 0), PowerShell bitness does not matter
        if (-not ([System.Management.Automation.PSTypeName]'AdblockUiPatcherX86').Type) {
            Add-Type -TypeDefinition $script:AdblockUiPatcherX86Code -Language CSharp
        }
        [AdblockUiPatcherX86]::Quiet = $true
        [AdblockUiPatcherX86]::Backup = $false
        [void][AdblockUiPatcherX86]::Buffer.Clear()
        $rc = [AdblockUiPatcherX86]::Run($Path, $Name, $true, $false)
        $details = [AdblockUiPatcherX86]::Buffer.ToString()
    } else {
        if (-not [Environment]::Is64BitProcess) { Write-Host "  Skipped Adblock settings UI patch: 64-bit PowerShell is required." -ForegroundColor Yellow; return }
        if (-not ([System.Management.Automation.PSTypeName]'AdblockUiPatcher').Type) {
            Add-Type -TypeDefinition $script:AdblockUiPatcherCode -Language CSharp
        }
        [AdblockUiPatcher]::Quiet = $true
        [void][AdblockUiPatcher]::Buffer.Clear()
        $rc = [AdblockUiPatcher]::Run($Path, $Name, $true, $false)
        $details = [AdblockUiPatcher]::Buffer.ToString()
    }
    if ($rc -eq 0) {
        Write-Host "  Patched: Adblock settings UI (hidden)" -ForegroundColor DarkGray
    } else {
        Write-Host "  Warning: Adblock settings UI patch skipped (exit $rc). Details:" -ForegroundColor Yellow
        Write-Host $details -ForegroundColor DarkGray
    }
}

# ====================================================================
# About page (coccoc://settings/help): hide the update status / error + icons.
# Same logic as Chrome++ Next (pakpatch.cc / pakfile.cc), but applied once to the pak on disk
# instead of hooking MapViewOfFile at runtime:
#   1. Walk the pak index (v4/v5) and look at every gzip / zstd entry >= 10 KB.
#   2. Decompress it, look for the settings-about-page template strings.
#   3. Replace  ?hidden="${!this.showUpdateStatus_}"      -> hidden="true"
#              ?hidden="${!this.shouldShowIcons_()}"      -> hidden="true"
#      (optional) add an extra "secondary" line under the version number.
#   4. Rebuild the pak with the patched entry stored uncompressed (Chrome accepts raw entries,
#      and because we rewrite the whole file the entry no longer has to fit its old slot).
# gzip entries use .NET; zstd entries need zstd.exe, which is downloaded only if a zstd entry is met.
# ====================================================================
$script:AboutPagePatcherCode = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Text;

public static class AboutPagePatcher
{
    public static bool Quiet;
    public static StringBuilder Buffer = new StringBuilder();
    static void P(string s) { if (Quiet) Buffer.AppendLine(s); else Console.WriteLine(s); }

    // Return codes: 0 patched, 1 unsupported pak, 2 target not found, 3 zstd.exe needed, 4 error
    const int MinCandidateSize = 10 * 1024;       // same threshold as Chrome++ (compressed size)
    const long MaxContentSize = 32L * 1024 * 1024;

    static readonly string[] HideTargets = new string[] {
        "?hidden=\"${!this.showUpdateStatus_}\"",
        "?hidden=\"${!this.shouldShowIcons_()}\""
    };
    const string HideValue = "hidden=\"true\"";
    const string VersionAnchor = "{aboutBrowserVersion}</div>";

    static uint U32(byte[] b, int o) { return BitConverter.ToUInt32(b, o); }
    static ushort U16(byte[] b, int o) { return BitConverter.ToUInt16(b, o); }

    static bool IsGzip(byte[] b, int off, int len)
    {
        return len > 3 && b[off] == 0x1F && b[off + 1] == 0x8B && b[off + 2] == 0x08;
    }
    static bool IsZstd(byte[] b, int off, int len)
    {
        return len > 4 && b[off] == 0x28 && b[off + 1] == 0xB5 && b[off + 2] == 0x2F && b[off + 3] == 0xFD;
    }

    // Pak v4: version(4) count(4) encoding(1) | v5: version(4) encoding(4) count(2) aliases(2).
    // Then (count + 1) entries of { uint16 id; uint32 offset }, the last one (id 0) marks the end of the data.
    static bool ReadIndex(byte[] b, out int entriesPos, out int count)
    {
        entriesPos = 0; count = 0;
        if (b.Length < 16) return false;
        uint version = U32(b, 0);
        if (version == 4)
        {
            if (b[8] != 1) return false;
            count = (int)U32(b, 4);
            entriesPos = 9;
        }
        else if (version == 5)
        {
            if (U32(b, 4) != 1) return false;
            count = U16(b, 8);
            entriesPos = 12;
        }
        else return false;
        if (count <= 0) return false;
        long end = (long)entriesPos + (long)(count + 1) * 6;
        if (end > b.Length) return false;
        if (U16(b, entriesPos + count * 6) != 0) return false;
        return true;
    }

    static byte[] GunzipEntry(byte[] b, int off, int len)
    {
        try
        {
            using (MemoryStream ms = new MemoryStream(b, off, len, false))
            using (GZipStream gz = new GZipStream(ms, CompressionMode.Decompress))
            using (MemoryStream o = new MemoryStream())
            {
                byte[] buf = new byte[65536];
                int r; long total = 0;
                while ((r = gz.Read(buf, 0, buf.Length)) > 0)
                {
                    total += r;
                    if (total > MaxContentSize) return null;
                    o.Write(buf, 0, r);
                }
                return o.ToArray();
            }
        }
        catch { return null; }
    }

    static byte[] ZstdEntry(byte[] b, int off, int len, string exe, string tmp)
    {
        try
        {
            string inF = Path.Combine(tmp, "e.zst");
            string outF = Path.Combine(tmp, "e.bin");
            using (FileStream fs = new FileStream(inF, FileMode.Create, FileAccess.Write)) fs.Write(b, off, len);
            if (File.Exists(outF)) File.Delete(outF);
            ProcessStartInfo psi = new ProcessStartInfo(exe, "-d -q -f \"" + inF + "\" -o \"" + outF + "\"");
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            using (Process p = Process.Start(psi))
            {
                p.WaitForExit();
                if (p.ExitCode != 0) return null;
            }
            if (!File.Exists(outF)) return null;
            if (new FileInfo(outF).Length > MaxContentSize) return null;
            return File.ReadAllBytes(outF);
        }
        catch { return null; }
    }

    public static int Run(string pakPath, string zstdExe, string extraLine)
    {
        string tmp = null;
        try
        {
            byte[] b = File.ReadAllBytes(pakPath);
            int ep, n;
            if (!ReadIndex(b, out ep, out n)) { P("  " + Path.GetFileName(pakPath) + ": not a supported pak (v4/v5, UTF-8)."); return 1; }

            int[] ids = new int[n + 1];
            long[] offs = new long[n + 1];
            for (int i = 0; i <= n; i++) { ids[i] = U16(b, ep + i * 6); offs[i] = U32(b, ep + i * 6 + 2); }
            for (int i = 0; i < n; i++)
                if (offs[i] > offs[i + 1] || offs[i + 1] > b.Length) { P("  Pak index is not ascending, refusing to rebuild."); return 1; }

            // Lossless byte<->string round trip: Latin-1 maps every byte to one char.
            Encoding latin1 = Encoding.GetEncoding(28591);
            string extra = "";
            if (!String.IsNullOrEmpty(extraLine)) extra = latin1.GetString(Encoding.UTF8.GetBytes(extraLine));

            bool needZstd = false;
            List<string> seen = new List<string>();

            for (int i = 0; i < n; i++)
            {
                int off = (int)offs[i];
                int len = (int)(offs[i + 1] - offs[i]);
                if (len < MinCandidateSize) continue;

                byte[] content = null;
                if (IsGzip(b, off, len)) content = GunzipEntry(b, off, len);
                else if (IsZstd(b, off, len))
                {
                    if (zstdExe == null) { needZstd = true; continue; }
                    if (tmp == null)
                    {
                        tmp = Path.Combine(Path.GetTempPath(), "coccoc_pak_" + Guid.NewGuid().ToString("N"));
                        Directory.CreateDirectory(tmp);
                    }
                    content = ZstdEntry(b, off, len, zstdExe, tmp);
                }
                if (content == null) continue;

                string text = latin1.GetString(content);
                int hits = 0;
                foreach (string t in HideTargets)
                {
                    if (text.IndexOf(t, StringComparison.Ordinal) >= 0) { text = text.Replace(t, HideValue); hits++; }
                }
                if (hits == 0)
                {
                    if (seen.Count < 6 && (text.IndexOf("settings-about-page", StringComparison.Ordinal) >= 0 ||
                                           text.IndexOf("showUpdateStatus_", StringComparison.Ordinal) >= 0))
                        seen.Add("id " + ids[i] + " (" + content.Length + " bytes)");
                    continue;
                }

                if (extra.Length > 0)
                {
                    if (text.IndexOf(VersionAnchor, StringComparison.Ordinal) >= 0)
                        text = text.Replace(VersionAnchor, VersionAnchor + "<div class=\"secondary\">" + extra + "</div>");
                    else
                        P("  Extra line skipped: version anchor not found.");
                }

                byte[] patched = latin1.GetBytes(text);
                long delta = (long)patched.Length - len;
                byte[] r = new byte[b.Length + delta];
                Array.Copy(b, 0, r, 0, off);
                Array.Copy(patched, 0, r, off, patched.Length);
                Array.Copy(b, off + len, r, off + patched.Length, b.Length - (off + len));
                for (int k = 0; k <= n; k++)
                {
                    long no = offs[k] + (k > i ? delta : 0);
                    Array.Copy(BitConverter.GetBytes((uint)no), 0, r, ep + k * 6 + 2, 4);
                }

                string newPath = pakPath + ".new";
                File.WriteAllBytes(newPath, r);
                File.SetAttributes(pakPath, FileAttributes.Normal);
                File.Delete(pakPath);
                File.Move(newPath, pakPath);
                P("  " + Path.GetFileName(pakPath) + ": entry id " + ids[i] + " patched (" + hits + " rule(s), " + len + " -> " + patched.Length + " bytes, now stored raw).");
                return 0;
            }

            if (needZstd) return 3;
            P("  " + Path.GetFileName(pakPath) + ": no entry contains the update-status template.");
            if (seen.Count > 0) P("  Entries mentioning the About page but not matching: " + String.Join(", ", seen.ToArray()));
            return 2;
        }
        catch (Exception e) { P("  Error: " + e.Message); return 4; }
        finally
        {
            if (tmp != null) { try { Directory.Delete(tmp, true); } catch { } }
        }
    }
}
'@

function Get-ZstdExe {
    if ($script:ZstdExePath -and (Test-Path $script:ZstdExePath)) { return $script:ZstdExePath }
    $cmd = Get-Command zstd.exe -ErrorAction SilentlyContinue
    if ($cmd) { $script:ZstdExePath = $cmd.Source; return $script:ZstdExePath }

    $asset = if ([Environment]::Is64BitOperatingSystem) { "zstd-v1.5.7-win64.zip" } else { "zstd-v1.5.7-win32.zip" }
    $zip = Join-Path $tempRoot "zstd.zip"
    $dir = Join-Path $tempRoot "zstd"
    Write-Host "  Downloading zstd ($asset)..." -ForegroundColor DarkGray
    $wcZ = New-Object System.Net.WebClient
    try { $wcZ.DownloadFile("https://github.com/facebook/zstd/releases/download/v1.5.7/$asset", $zip) } finally { $wcZ.Dispose() }
    Expand-Archive -Path $zip -DestinationPath $dir -Force
    $exe = Get-ChildItem $dir -Filter "zstd.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $exe) { throw "zstd.exe not found in $asset" }
    $script:ZstdExePath = $exe.FullName
    return $script:ZstdExePath
}

function Disable-AboutUpdateStatus {
    param([string]$VersionDir, [string]$ExtraLine = "")

    if (-not ([System.Management.Automation.PSTypeName]'AboutPagePatcher').Type) {
        Add-Type -TypeDefinition $script:AboutPagePatcherCode -Language CSharp
    }
    [AboutPagePatcher]::Quiet = $true

    # resources.pak first (that is where Chrome++ finds it); the other top-level .pak files are only a fallback
    $paks = @(Get-ChildItem $VersionDir -Filter "*.pak" -File -ErrorAction SilentlyContinue |
        Sort-Object { if ($_.Name -eq "resources.pak") { 0 } else { 1 } })
    if ($paks.Count -eq 0) { Write-Host "  Warning: no .pak file in $VersionDir" -ForegroundColor Yellow; return }

    $details = ""
    foreach ($pak in $paks) {
        [void][AboutPagePatcher]::Buffer.Clear()
        $rc = [AboutPagePatcher]::Run($pak.FullName, $null, $ExtraLine)
        if ($rc -eq 3) {
            try {
                $zstd = Get-ZstdExe
                [void][AboutPagePatcher]::Buffer.Clear()
                $rc = [AboutPagePatcher]::Run($pak.FullName, $zstd, $ExtraLine)
            } catch {
                Write-Host "  Warning: cannot get zstd.exe: $($_.Exception.Message)" -ForegroundColor Yellow
                return
            }
        }
        $details += [AboutPagePatcher]::Buffer.ToString()
        if ($rc -eq 0) {
            Write-Host "  Patched: About page (update status hidden) in $($pak.Name)" -ForegroundColor DarkGray
            return
        }
    }
    Write-Host "  Warning: About page patch skipped. Details:" -ForegroundColor Yellow
    Write-Host $details -ForegroundColor DarkGray
}

Write-Host "Patching browser.dll..." -ForegroundColor Cyan
Get-ChildItem $installDir -Filter "browser.dll" -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
    $dllPath = $_.FullName
    try {
        $patchedFeatures = Set-FeatureDefaults -Path $dllPath -Disable @("OutdatedBuildDetector") -Hide @("CocCocAskAi", "OutdatedBuildDetector")
        if ($patchedFeatures) { Write-Host "  Patched features: $($patchedFeatures -join ', ')" -ForegroundColor DarkGray }
        Disable-PaidIcons -Path $dllPath
        Disable-AdblockUi -Path $dllPath
    } catch {
        Write-Host "Warning: patch failed for ${dllPath}: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}


Write-Host "Patching About page..." -ForegroundColor Cyan
# Extra line shown under the version number on the About page (same idea as "Powered by Chrome++ Next 1.20.2 (64-bit)").
# Same HTML shape as Chrome++: Powered by <a>Name</a> version. Set to "" to skip.
$aboutArch = if ($useArch -eq "x64") { "64-bit" } else { "32-bit" }
$aboutExtraLine = 'Powered by <a target="_blank" href="https://github.com/bibicadotnet/coccoc-debloat">Cốc Cốc Debloat</a> v' + $installerVersion + " ($aboutArch)"
Get-ChildItem $installDir -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' } |
    ForEach-Object { Disable-AboutUpdateStatus -VersionDir $_.FullName -ExtraLine $aboutExtraLine }

Write-Host "Suppressing outdated-browser update notification..." -ForegroundColor Cyan
$verDir = Get-ChildItem $installDir -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' } |
    Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
$runningVersion = if ($verDir) { $verDir.Name } else { $version }
Set-UpdateClientsVersion -Version $runningVersion

Write-Host "Applying registry tweaks..." -ForegroundColor Cyan
try {
    $regFile = Join-Path $tempRoot "debloat.reg"
    Invoke-WebRequest -Uri "https://raw.githubusercontent.com/bibicadotnet/coccoc-debloat/refs/heads/main/coccoc-debloat.reg" `
        -OutFile $regFile -UseBasicParsing -TimeoutSec 15
    Start-Process "regedit.exe" -ArgumentList "/s `"$regFile`"" -Wait -NoNewWindow
} catch {
    Write-Host "Skipped registry tweaks: $($_.Exception.Message)" -ForegroundColor DarkGray
}

# Unlock uBlock Origin Lite: remove managed policy (read-only, locks the dashboard).
# Done here so it also works if the remote .reg still contains the policy block,
# and so machines installed with an older version get unlocked on re-run.
$ubolId = "ddkjiahejlhfcafbddmgiahcphecmpfh"
foreach ($hive in @("HKLM", "HKCU")) {
    Remove-Item "${hive}:\SOFTWARE\Policies\CocCoc\3rdparty\extensions\$ubolId" -Recurse -Force -ErrorAction SilentlyContinue
}

$browserExe = Get-ChildItem $installDir -Filter "browser.exe" -Recurse -ErrorAction SilentlyContinue |
    Select-Object -First 1

if ($browserExe) {
    $browserPath = $browserExe.FullName
    Write-Host "Creating shortcuts..." -ForegroundColor Cyan

    @([Environment]::GetFolderPath("Desktop"), [Environment]::GetFolderPath("CommonPrograms")) | ForEach-Object {
        if (-not (Test-Path $_)) { return }
        $shell    = New-Object -ComObject WScript.Shell
        $tempLnk  = Join-Path $_ "temp_coccoc.lnk"
        $finalLnk = Join-Path $_ "Cốc Cốc.lnk"

        $lnk = $shell.CreateShortcut($tempLnk)
        $lnk.TargetPath   = $browserPath
        $lnk.IconLocation = "$browserPath,0"
        $lnk.Save()
        [System.Runtime.Interopservices.Marshal]::ReleaseComObject($shell) | Out-Null

        if (Test-Path $tempLnk) {
            Move-Item $tempLnk $finalLnk -Force -ErrorAction SilentlyContinue
        }
        Remove-Item $tempLnk -ErrorAction SilentlyContinue
    }
} else {
    Write-Host "Warning: browser.exe not found in $installDir" -ForegroundColor Yellow
}

# ====================================================================
# uBOL soft defaults (user can change everything afterwards). No policy, nothing locked.
#
# First install (no uBOL storage yet): the whole storage.local (LevelDB) is built from
#   $ubolDesiredJson below, written into the profile before the browser's first launch.
#   It uses the same format as uBOL's "Backup to file" ("version" is ignored):
#     "+id" = ruleset enabled, "-id" = a default ruleset turned off, plus developerMode and filteringModes.
#   To change the install config, only replace that JSON.
#   List URLs ("+https://...") only get a bare entry; uBOL downloads and compiles them itself when the browser starts.
# Later runs (update): read the existing storage offline (log + compacted .ldb tables) and touch ONLY one thing:
#   every "+https://..." list in the JSON must exist and be enabled (added/enabled if not). Everything else is kept as the user set it.
# ====================================================================
$ubolDesiredJson = @'
{
  "version": "2026.1204.2038",
  "developerMode": true,
  "rulesets": [
    "+annoyances-ai",
    "+vie-1",
    "+https://filters.bibica.net/coc-coc-savior.txt",
    "-ublock-badware",
    "-urlhaus-full"
  ],
  "filteringModes": {
    "none": [],
    "basic": [],
    "optimal": [],
    "complete": [
      "all-urls"
    ]
  }
}
'@
# Constants that uBOL's Backup JSON does not contain.
$ubolDefaultRulesetIds = @('ublock-filters', 'easylist', 'easyprivacy', 'pgl', 'ublock-badware', 'urlhaus-full')
$ubolManifestB64 = 'cEXVcSQAAQEabGV2ZWxkYi5CeXRld2lzZUNvbXBhcmF0b3ICAwkAAwQECg=='

$script:UbolLevelDbV2Code = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public static class UbolLevelDbV2
{
    const int Block = 32768;
    static readonly uint[] T = MakeTable();

    static uint[] MakeTable()
    {
        uint[] t = new uint[256];
        for (uint i = 0; i < 256; i++)
        {
            uint c = i;
            for (int k = 0; k < 8; k++) c = (c & 1) != 0 ? (c >> 1) ^ 0x82F63B78u : c >> 1;
            t[i] = c;
        }
        return t;
    }

    // CRC32C over (type byte + payload), then LevelDB's "mask"
    static uint MaskedCrc(byte type, byte[] b, int off, int len)
    {
        uint c = 0xFFFFFFFFu;
        c = T[(c ^ type) & 0xFF] ^ (c >> 8);
        for (int i = 0; i < len; i++) c = T[(c ^ b[off + i]) & 0xFF] ^ (c >> 8);
        c ^= 0xFFFFFFFFu;
        return unchecked(((c >> 15) | (c << 17)) + 0xA282EAD8u);
    }

    static int ReadVarint(byte[] b, ref int p)
    {
        int r = 0, s = 0;
        while (true)
        {
            byte x = b[p++];
            r |= (x & 0x7F) << s;
            s += 7;
            if ((x & 0x80) == 0) return r;
        }
    }

    static void WriteVarint(MemoryStream o, int n)
    {
        while (n >= 0x80) { o.WriteByte((byte)((n & 0x7F) | 0x80)); n >>= 7; }
        o.WriteByte((byte)n);
    }

    static void ApplyBatch(byte[] rec, Dictionary<string, string> kv)
    {
        int count = BitConverter.ToInt32(rec, 8);
        int q = 12;
        for (int i = 0; i < count; i++)
        {
            byte op = rec[q++];
            int kl = ReadVarint(rec, ref q);
            string k = Encoding.UTF8.GetString(rec, q, kl); q += kl;
            if (op == 1)
            {
                int vl = ReadVarint(rec, ref q);
                kv[k] = Encoding.UTF8.GetString(rec, q, vl); q += vl;
            }
            else kv.Remove(k);
        }
    }

    // Replays one .log file into kv (later calls override earlier ones). Throws on CRC mismatch.
    public static void ReadLog(byte[] data, Dictionary<string, string> kv)
    {
        int p = 0;
        MemoryStream asm = new MemoryStream();
        while (true)
        {
            int left = Block - (p % Block);
            if (left < 7) { p += left; continue; }
            if (p + 7 > data.Length) break;
            uint crc = BitConverter.ToUInt32(data, p);
            int len = data[p + 4] | (data[p + 5] << 8);
            byte ty = data[p + 6];
            if (ty == 0 && len == 0) { p += left; continue; }
            if (p + 7 + len > data.Length) break;
            if (MaskedCrc(ty, data, p + 7, len) != crc) throw new InvalidDataException("LevelDB log CRC mismatch at offset " + p);
            if (ty == 1 || ty == 2) asm.SetLength(0);
            asm.Write(data, p + 7, len);
            p += 7 + len;
            if (ty == 1 || ty == 4) { ApplyBatch(asm.ToArray(), kv); asm.SetLength(0); }
        }
    }

    static void Emit(MemoryStream o, byte[] rec)
    {
        int pos = 0;
        bool first = true;
        while (true)
        {
            int left = Block - (int)(o.Length % Block);
            if (left < 7) { o.Write(new byte[left], 0, left); left = Block; }
            int frag = Math.Min(left - 7, rec.Length - pos);
            bool last = (pos + frag == rec.Length);
            byte ty = (byte)((first && last) ? 1 : first ? 2 : last ? 4 : 3);
            uint crc = MaskedCrc(ty, rec, pos, frag);
            o.Write(BitConverter.GetBytes(crc), 0, 4);
            o.WriteByte((byte)(frag & 0xFF));
            o.WriteByte((byte)(frag >> 8));
            o.WriteByte(ty);
            o.Write(rec, pos, frag);
            pos += frag;
            first = false;
            if (last) break;
        }
    }

    // One WriteBatch (one key) per record, sequence numbers 1..N.
    public static byte[] BuildLog(Dictionary<string, string> kv)
    {
        MemoryStream o = new MemoryStream();
        long seq = 1;
        foreach (KeyValuePair<string, string> e in kv)
        {
            byte[] kb = Encoding.UTF8.GetBytes(e.Key);
            byte[] vb = Encoding.UTF8.GetBytes(e.Value);
            MemoryStream r = new MemoryStream();
            r.Write(BitConverter.GetBytes(seq), 0, 8);
            r.Write(BitConverter.GetBytes(1), 0, 4);
            r.WriteByte(1);
            WriteVarint(r, kb.Length); r.Write(kb, 0, kb.Length);
            WriteVarint(r, vb.Length); r.Write(vb, 0, vb.Length);
            Emit(o, r.ToArray());
            seq++;
        }
        return o.ToArray();
    }

    // ------------------------------------------------------------------
    // Full reader: *.log (WAL) + *.ldb / *.sst (compacted SSTables, snappy or raw).
    // Every entry carries its sequence number, so the newest version of a key wins
    // and deletions (tombstones) are honoured, no matter which file holds it.
    // ------------------------------------------------------------------
    class Item { public ulong Seq; public string Val; public bool Del; }

    static ulong ReadVarint64(byte[] b, ref int p)
    {
        ulong r = 0; int s = 0;
        while (true)
        {
            if (p >= b.Length || s > 63) throw new InvalidDataException("Bad varint");
            byte x = b[p++];
            r |= ((ulong)(x & 0x7F)) << s;
            s += 7;
            if ((x & 0x80) == 0) return r;
        }
    }

    static void Put(Dictionary<string, Item> all, string k, ulong seq, string v, bool del)
    {
        Item it;
        if (all.TryGetValue(k, out it) && it.Seq >= seq) return;
        if (it == null) { it = new Item(); all[k] = it; }
        it.Seq = seq; it.Val = v; it.Del = del;
    }

    static void ApplyBatchSeq(byte[] rec, Dictionary<string, Item> all)
    {
        ulong seq = BitConverter.ToUInt64(rec, 0);
        int count = BitConverter.ToInt32(rec, 8);
        int q = 12;
        for (int i = 0; i < count; i++)
        {
            byte op = rec[q++];
            int kl = ReadVarint(rec, ref q);
            string k = Encoding.UTF8.GetString(rec, q, kl); q += kl;
            if (op == 1)
            {
                int vl = ReadVarint(rec, ref q);
                Put(all, k, seq + (ulong)i, Encoding.UTF8.GetString(rec, q, vl), false); q += vl;
            }
            else Put(all, k, seq + (ulong)i, null, true);
        }
    }

    static void ReadLogSeq(byte[] data, Dictionary<string, Item> all)
    {
        int p = 0;
        MemoryStream asm = new MemoryStream();
        while (true)
        {
            int left = Block - (p % Block);
            if (left < 7) { p += left; continue; }
            if (p + 7 > data.Length) break;
            uint crc = BitConverter.ToUInt32(data, p);
            int len = data[p + 4] | (data[p + 5] << 8);
            byte ty = data[p + 6];
            if (ty == 0 && len == 0) { p += left; continue; }
            if (p + 7 + len > data.Length) break;
            if (MaskedCrc(ty, data, p + 7, len) != crc) throw new InvalidDataException("LevelDB log CRC mismatch at offset " + p);
            if (ty == 1 || ty == 2) asm.SetLength(0);
            asm.Write(data, p + 7, len);
            p += 7 + len;
            if (ty == 1 || ty == 4) { ApplyBatchSeq(asm.ToArray(), all); asm.SetLength(0); }
        }
    }

    static byte[] Snappy(byte[] src, int off, int len)
    {
        int p = off, end = off + len;
        ulong ulen = 0; int sh = 0;
        while (true)
        {
            if (p >= end || sh > 35) throw new InvalidDataException("Bad snappy header");
            byte x = src[p++];
            ulen |= ((ulong)(x & 0x7F)) << sh; sh += 7;
            if ((x & 0x80) == 0) break;
        }
        if (ulen > 256UL * 1024 * 1024) throw new InvalidDataException("Snappy size too large");
        byte[] dst = new byte[(int)ulen];
        int d = 0;
        while (p < end)
        {
            int tag = src[p++];
            int ty = tag & 3;
            if (ty == 0)
            {
                int l = tag >> 2;
                if (l < 60) l += 1;
                else
                {
                    int nb = l - 59; l = 0;
                    for (int i = 0; i < nb; i++) l |= src[p++] << (8 * i);
                    l += 1;
                }
                if (p + l > end || d + l > dst.Length) throw new InvalidDataException("Snappy literal overrun");
                Buffer.BlockCopy(src, p, dst, d, l);
                p += l; d += l;
            }
            else
            {
                int l, o;
                if (ty == 1) { l = ((tag >> 2) & 7) + 4; o = ((tag >> 5) << 8) | src[p++]; }
                else if (ty == 2) { l = (tag >> 2) + 1; o = src[p] | (src[p + 1] << 8); p += 2; }
                else { l = (tag >> 2) + 1; o = BitConverter.ToInt32(src, p); p += 4; }
                if (o <= 0 || o > d || d + l > dst.Length) throw new InvalidDataException("Snappy copy out of range");
                for (int i = 0; i < l; i++) { dst[d] = dst[d - o]; d++; }
            }
        }
        if (d != dst.Length) throw new InvalidDataException("Snappy length mismatch");
        return dst;
    }

    // block = contents(size) + type(1) + crc(4)
    static byte[] ReadBlock(byte[] f, long off, long size)
    {
        if (off < 0 || size < 0 || off + size + 5 > f.Length) throw new InvalidDataException("Block outside file");
        byte t = f[off + size];
        if (t == 0)
        {
            byte[] r = new byte[size];
            Buffer.BlockCopy(f, (int)off, r, 0, (int)size);
            return r;
        }
        if (t == 1) return Snappy(f, (int)off, (int)size);
        throw new InvalidDataException("Unsupported block compression type " + t);
    }

    // Prefix-compressed entries: shared, non_shared, value_len, key_delta, value. Restart array at the end.
    static List<KeyValuePair<byte[], byte[]>> ParseBlock(byte[] blk)
    {
        var res = new List<KeyValuePair<byte[], byte[]>>();
        int n = blk.Length;
        if (n < 4) throw new InvalidDataException("Block too small");
        int restarts = BitConverter.ToInt32(blk, n - 4);
        long limit = (long)n - 4 - 4L * restarts;
        if (restarts < 0 || limit < 0) throw new InvalidDataException("Bad restart array");
        int p = 0;
        byte[] key = new byte[0];
        while (p < limit)
        {
            int shared = ReadVarint(blk, ref p);
            int nonShared = ReadVarint(blk, ref p);
            int vlen = ReadVarint(blk, ref p);
            if (shared > key.Length || p + nonShared + vlen > limit) throw new InvalidDataException("Bad block entry");
            byte[] nk = new byte[shared + nonShared];
            Buffer.BlockCopy(key, 0, nk, 0, shared);
            Buffer.BlockCopy(blk, p, nk, shared, nonShared);
            p += nonShared;
            byte[] val = new byte[vlen];
            Buffer.BlockCopy(blk, p, val, 0, vlen);
            p += vlen;
            key = nk;
            res.Add(new KeyValuePair<byte[], byte[]>(nk, val));
        }
        return res;
    }

    static void ReadTable(byte[] f, Dictionary<string, Item> all)
    {
        if (f.Length < 48) throw new InvalidDataException("Table too small");
        int fp = f.Length - 48;
        if (BitConverter.ToUInt64(f, f.Length - 8) != 0xdb4775248b80fb57UL) throw new InvalidDataException("Bad table magic");
        ReadVarint64(f, ref fp); ReadVarint64(f, ref fp);          // metaindex handle (unused)
        ulong idxOff = ReadVarint64(f, ref fp);
        ulong idxSize = ReadVarint64(f, ref fp);
        byte[] index = ReadBlock(f, (long)idxOff, (long)idxSize);
        foreach (var ie in ParseBlock(index))
        {
            int hp = 0;
            ulong bo = ReadVarint64(ie.Value, ref hp);
            ulong bs = ReadVarint64(ie.Value, ref hp);
            byte[] data = ReadBlock(f, (long)bo, (long)bs);
            foreach (var e in ParseBlock(data))
            {
                byte[] ik = e.Key;
                if (ik.Length < 8) continue;
                ulong tag = BitConverter.ToUInt64(ik, ik.Length - 8);
                ulong seq = tag >> 8;
                bool del = (tag & 0xFF) == 0;
                string uk = Encoding.UTF8.GetString(ik, 0, ik.Length - 8);
                Put(all, uk, seq, del ? null : Encoding.UTF8.GetString(e.Value), del);
            }
        }
    }

    // Returns the live key/value state of the whole LevelDB directory. Throws if anything cannot be read.
    public static Dictionary<string, string> ReadAll(string dir)
    {
        var all = new Dictionary<string, Item>();
        var files = new List<string>(Directory.GetFiles(dir));
        files.Sort(StringComparer.OrdinalIgnoreCase);
        foreach (string fn in files)
        {
            string ext = Path.GetExtension(fn).ToLowerInvariant();
            if (ext == ".ldb" || ext == ".sst") ReadTable(File.ReadAllBytes(fn), all);
            else if (ext == ".log") ReadLogSeq(File.ReadAllBytes(fn), all);
        }
        var res = new Dictionary<string, string>();
        foreach (KeyValuePair<string, Item> kv in all) if (!kv.Value.Del) res[kv.Key] = kv.Value.Val;
        return res;
    }
}
'@

function ConvertFrom-JsonArray {
    # Windows PowerShell 5.1 returns a JSON array as ONE object; assigning first and then piping always enumerates it
    param([string]$Json)
    $r = ConvertFrom-Json -InputObject $Json
    @($r | ForEach-Object { $_ })
}

function ConvertTo-JsonStringArray {
    param($Items)
    '[' + ((@($Items) | ForEach-Object { ConvertTo-Json -InputObject ([string]$_) -Compress }) -join ',') + ']'
}

function New-UbolImportedEntry {
    param([string]$Id)
    # updated = 0 makes the list look stale, so uBOL fetches and compiles it on startup
    [ordered]@{
        enabled = $true; expires = 7
        filters = [ordered]@{ accepted = 0; rejected = 0; total = 0 }
        group = 'imported'; homeURL = $Id; id = $Id; name = $Id
        rules = [ordered]@{ plain = 0; regex = 0; total = 0 }
        time = [ordered]@{ added = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds(); updated = 0 }
    }
}

function Save-UbolDb {
    param([string]$Dir, $State, [string]$ManifestB64)
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
    # MANIFEST-000001 names log 000003
    [IO.File]::WriteAllBytes("$Dir\000003.log", [UbolLevelDbV2]::BuildLog($State))
    [IO.File]::WriteAllBytes("$Dir\MANIFEST-000001", [Convert]::FromBase64String($ManifestB64))
    [IO.File]::WriteAllBytes("$Dir\CURRENT", [Text.Encoding]::ASCII.GetBytes("MANIFEST-000001`n"))
}

function Sync-UbolConfig {
    param([string]$Dir, [string]$DesiredJson, [string[]]$DefaultIds, [string]$ManifestB64)

    if (-not ([System.Management.Automation.PSTypeName]'UbolLevelDbV2').Type) {
        Add-Type -TypeDefinition $script:UbolLevelDbV2Code -Language CSharp
    }
    $desired = $DesiredJson | ConvertFrom-Json
    $hasData = (Test-Path $Dir) -and @(Get-ChildItem $Dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.log', '.ldb' }).Count -gt 0

    # ---------- first install: build everything from the JSON ----------
    if (-not $hasData) {
        $state = New-Object 'System.Collections.Generic.Dictionary[string,string]'

        $default = @($DefaultIds)
        $plus  = @($desired.rulesets | Where-Object { $_ -like '+*' } | ForEach-Object { $_.Substring(1) })
        $minus = @($desired.rulesets | Where-Object { $_ -like '-*' } | ForEach-Object { $_.Substring(1) })
        $enabled = @($default | Where-Object { $_ -notin $minus }) + @($plus | Where-Object { $_ -notin $default -and $_ -notin $minus })

        # imported lists ("+http...") get a bare entry; uBOL downloads/compiles them at startup
        $imported = @()
        foreach ($id in @($enabled | Where-Object { $_ -match '^https?://' })) { $imported += New-UbolImportedEntry $id }
        if ($imported.Count -gt 0) { $state['rulesets.imported'] = (ConvertTo-Json -InputObject @($imported) -Depth 10 -Compress) }

        $cfg = [ordered]@{
            autoReload              = $true
            developerMode           = [bool]$desired.developerMode
            enabledRulesets         = [string[]]$enabled
            hasBroadHostPermissions = $true
            popupBlockMode          = $true
            showBlockedCount        = $true
            strictBlockMode         = $true
            userScripts             = $false
            version                 = [string]$desired.version
        }
        $state['rulesetConfig'] = ($cfg | ConvertTo-Json -Depth 5 -Compress)

        $parts = @()
        foreach ($m in 'basic', 'complete', 'none', 'optimal') {
            $w = @(); if ($null -ne $desired.filteringModes.$m) { $w = @($desired.filteringModes.$m) }
            $parts += ('"{0}":{1}' -f $m, (ConvertTo-JsonStringArray $w))
        }
        $state['filteringModeDetails']         = '{' + ($parts -join ',') + '}'
        $state['defaultRulesetIds']            = ConvertTo-JsonStringArray $DefaultIds
        $state['importedFilters.dnrRules']     = '[]'
        $state['userDnrRuleCount']             = '0'
        $state['importedFilters.userScripts']  = '{"ISOLATED":[],"MAIN":[]}'
        $state['sandboxFilters.userScripts']   = '{"ISOLATED":[],"MAIN":[]}'
        $state['permissions.hostnames']        = '["all-urls"]'

        Save-UbolDb -Dir $Dir -State $state -ManifestB64 $ManifestB64
        Write-Host "  uBOL: config written (rulesets: $($enabled -join ', '))." -ForegroundColor DarkGray
        return
    }

    # ---------- later runs: only make sure the "+https://..." lists exist and are enabled ----------
    # Read the whole storage offline: *.log (WAL) + *.ldb (compacted SSTables) are merged by sequence number,
    # so it does not matter whether Chromium has already compacted the DB or not.
    $state = $null
    try {
        $state = [UbolLevelDbV2]::ReadAll($Dir)
    } catch {
        Write-Host "  Cannot read uBOL storage ($($_.Exception.Message)); left untouched." -ForegroundColor Yellow
        return
    }
    if ($state.Count -eq 0) {
        Write-Host "  uBOL storage is empty; left untouched." -ForegroundColor Yellow
        return
    }

    $changes = New-Object System.Collections.ArrayList
    $imported = @()
    if ($state.ContainsKey('rulesets.imported')) { $imported = ConvertFrom-JsonArray $state['rulesets.imported'] }
    $cfg = $null
    if ($state.ContainsKey('rulesetConfig')) { $cfg = $state['rulesetConfig'] | ConvertFrom-Json }

    # every "+https://..." list in the JSON must exist and be enabled
    foreach ($id in @($desired.rulesets | Where-Object { $_ -like '+http*' } | ForEach-Object { $_.Substring(1) })) {
        $entry = @($imported | Where-Object { $_.id -eq $id })
        $msg = $null
        if ($entry.Count -eq 0) {
            $imported = @($imported) + (New-UbolImportedEntry $id)
            $msg = "+ add and enable $id"
        } elseif (-not $entry[0].enabled) {
            $entry[0].enabled = $true
            $msg = "+ enable $id"
        }
        if ($null -ne $cfg -and $id -notin @($cfg.enabledRulesets)) {
            $cfg.enabledRulesets = [string[]](@($cfg.enabledRulesets) + $id)
            if ($null -eq $msg) { $msg = "+ enable $id" }
        }
        if ($null -ne $msg) { [void]$changes.Add($msg) }
    }

    if ($changes.Count -eq 0) {
        Write-Host "  uBOL: nothing to change." -ForegroundColor DarkGray
        return
    }
    $state['rulesets.imported'] = (ConvertTo-Json -InputObject @($imported) -Depth 10 -Compress)
    if ($null -ne $cfg) { $state['rulesetConfig'] = ($cfg | ConvertTo-Json -Depth 10 -Compress) }
    foreach ($c in $changes) { Write-Host "  $c" -ForegroundColor DarkGray }

    $bak = "$Dir.coccoc-install.bak"
    Remove-Item $bak -Recurse -Force -ErrorAction SilentlyContinue
    Copy-Item $Dir $bak -Recurse -Force -ErrorAction SilentlyContinue
    Get-ChildItem $Dir -Force | Remove-Item -Recurse -Force -ErrorAction Stop
    Save-UbolDb -Dir $Dir -State $state -ManifestB64 $ManifestB64
}

$ubolStorageDir = "$env:LOCALAPPDATA\CocCoc\Browser\User Data\Default\Local Extension Settings\$ubolId"
Write-Host "Syncing uBlock Origin Lite config..." -ForegroundColor Cyan
if (-not (Get-Process browser -ErrorAction SilentlyContinue)) {
    try {
        Sync-UbolConfig -Dir $ubolStorageDir -DesiredJson $ubolDesiredJson `
            -DefaultIds $ubolDefaultRulesetIds -ManifestB64 $ubolManifestB64
    } catch {
        Write-Host "  Warning: uBOL sync failed: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

Write-Host "Disabling built-in Adblock..." -ForegroundColor Cyan
$prefsDir = "$env:LOCALAPPDATA\CocCoc\Browser\User Data\Default"
$prefsPath = Join-Path $prefsDir "Preferences"

if (!(Test-Path $prefsDir)) {
    New-Item -ItemType Directory -Path $prefsDir -Force | Out-Null
}

$utf8NoBom = New-Object System.Text.UTF8Encoding $false
if (Test-Path $prefsPath) {
    Copy-Item $prefsPath "$prefsPath.coccoc-install.bak" -Force -ErrorAction SilentlyContinue
}
$prefs = if (Test-Path $prefsPath) {
    try {
        Get-Content $prefsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        Write-Host "  Warning: could not parse Preferences, starting from empty settings (backup: Preferences.coccoc-install.bak)." -ForegroundColor Yellow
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

Write-Host "Disabling Cốc Cốc Split View and Sidebar..." -ForegroundColor Cyan
if ($null -eq $prefs.browser) { $prefs | Add-Member -NotePropertyName "browser" -NotePropertyValue (New-Object PSObject) }
if ($null -eq $prefs.browser.pin_split_tab_button) {
    $prefs.browser | Add-Member -NotePropertyName "pin_split_tab_button" -NotePropertyValue $false -Force
} else {
    $prefs.browser.pin_split_tab_button = $false
}

# Equivalent to --no-default-browser-check
if ($null -eq $prefs.browser.check_default_browser) {
    $prefs.browser | Add-Member -NotePropertyName "check_default_browser" -NotePropertyValue $false -Force
} else {
    $prefs.browser.check_default_browser = $false
}

if ($null -eq $prefs.side_panel) { $prefs | Add-Member -NotePropertyName "side_panel" -NotePropertyValue (New-Object PSObject) }
if ($null -eq $prefs.side_panel.coccoc_sidebar_docking_mode) {
    $prefs.side_panel | Add-Member -NotePropertyName "coccoc_sidebar_docking_mode" -NotePropertyValue $false -Force
} else {
    $prefs.side_panel.coccoc_sidebar_docking_mode = $false
}

$newPrefsJson = $prefs | ConvertTo-Json -Depth 100 -Compress
[System.IO.File]::WriteAllText($prefsPath, $newPrefsJson, $utf8NoBom)

# Equivalent to --no-first-run: Chromium skips first-run if a "First Run" file exists in User Data
$firstRunPath = Join-Path (Split-Path $prefsDir) "First Run"
if (!(Test-Path $firstRunPath)) { New-Item -ItemType File -Path $firstRunPath -Force | Out-Null }

# Reset Sidebar Ad Icons if it exists
$adIconsPath = Join-Path $prefsDir "Sidebar\Ad Icons"
if (Test-Path $adIconsPath) {
    Write-Host "Sidebar Ad Icons file found. Removing it..." -ForegroundColor Yellow
    Remove-Item $adIconsPath -Force -ErrorAction SilentlyContinue
}

Write-Host "Disabling Cốc Cốc auto-launch on Windows startup..." -ForegroundColor Cyan
$localStatePath = "$env:LOCALAPPDATA\CocCoc\Browser\User Data\Local State"
$localStateDir = Split-Path $localStatePath
if (!(Test-Path $localStateDir)) {
    New-Item -ItemType Directory -Path $localStateDir -Force | Out-Null
}
if (Test-Path $localStatePath) {
    Copy-Item $localStatePath "$localStatePath.coccoc-install.bak" -Force -ErrorAction SilentlyContinue
}
$localState = if (Test-Path $localStatePath) {
    try {
        Get-Content $localStatePath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        Write-Host "  Warning: could not parse Local State, starting from empty settings (backup: Local State.coccoc-install.bak)." -ForegroundColor Yellow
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
$newLocalStateJson = $localState | ConvertTo-Json -Depth 100 -Compress
[System.IO.File]::WriteAllText($localStatePath, $newLocalStateJson, $utf8NoBom)

Remove-Item $tempRoot -Recurse -Force -ErrorAction SilentlyContinue

Write-Host "`nCốc Cốc $version ($useArch) installed!" -BackgroundColor DarkGreen

Write-Host "`nNOTICE: To update Cốc Cốc when needed, please:" -ForegroundColor Cyan -BackgroundColor DarkGreen
Write-Host "1. Open PowerShell with Administrator privileges" -ForegroundColor White
Write-Host "2. Run the following command: irm https://go.bibica.net/coccoc | iex" -ForegroundColor Yellow
Write-Host "3. Wait for the installation process to complete" -ForegroundColor White
