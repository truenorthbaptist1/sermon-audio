# True North Baptist Church - Sermon audio maker (runs on the church's home computer)
#
# Every hour while the computer is on (and a few minutes after signing in), Windows runs this script.
# It asks the YouTube Manager which sermons need audio, and for each one:
#   1. downloads only the audio track from YouTube (yt-dlp),
#   2. finds the dead air at the start and end and trims it (or uses the trim times set on the admin page),
#   3. evens out the volume and saves a small MP3 named after the video title (ffmpeg),
#   4. sends the MP3 to the YouTube Manager, which stores it and adds it to the website and podcast,
#   5. deletes its working files.
# It also makes Instagram reels (see "reels" below): it fetches YouTube's word-by-word captions so the
# YouTube Manager can pick the teaching moments, then renders each moment as a vertical video with subtitles.
# Nothing is kept on this computer except the program, its tools, two fonts and a short log (log.txt).
#
# Run it by hand to test:  right-click "Run now.cmd"  (or: powershell -ExecutionPolicy Bypass -File sermon-audio.ps1 -Show)
#
# Three jobs run side by side (1.5.0): this copy makes the sermon audio and starts two helpers, one for the
# sermon reels and one for the Scripture & question posts (the same file with -Part reels / -Part posts).
# While the audio part is busy, the helpers check every minute for new work, so a reel asked for in the
# middle of a long audio run is made within a couple of minutes.

param([switch]$Show, [ValidateSet('audio', 'reels', 'posts')][string]$Part = 'audio')

$Version = '1.9.14'
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Inv = [Globalization.CultureInfo]::InvariantCulture

$Me = $MyInvocation.MyCommand.Path
$Dir = Split-Path -Parent $Me
$Tools = Join-Path $Dir 'tools'
$LogFile = Join-Path $Dir 'log.txt'
$env:PATH = "$Tools;$env:PATH"   # yt-dlp finds deno (needed for YouTube) here too

function Log([string]$m) {
  $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m
  # three parts share the log: if another one is writing this instant, wait a moment and try again
  for ($i = 0; $i -lt 20; $i++) {
    try { [IO.File]::AppendAllText($LogFile, $line + "`r`n", (New-Object Text.UTF8Encoding($false))); break } catch { Start-Sleep -Milliseconds 150 }
  }
  if ($Show) { Write-Host $line }
  Status-FromLog $m
}

# ---------- status for the icon by the clock (status-tray.ps1 reads status.json) ----------
# the audio part writes status.json; the helpers write status-reels.json and status-posts.json
$StatusFile = if ($Part -eq 'audio') { Join-Path $Dir 'status.json' } else { Join-Path $Dir "status-$Part.json" }
$St = @{ version = $Version; part = $Part; state = 'running'; startedAt = (Get-Date -Format o); current = 'Starting'; audio = 0; reels = 0; pid = $PID }
try { $old = Get-Content $StatusFile -Raw -Encoding UTF8 | ConvertFrom-Json; if ($old.lastProblem) { $St.lastProblem = $old.lastProblem; $St.lastProblemAt = $old.lastProblemAt; if ($old.lastProblemFixedAt) { $St.lastProblemFixedAt = $old.lastProblemFixedAt } } } catch {}
# 1.9.6: never stuck again. A heartbeat (beat) in each status file every 30 s; a new run stops a part that has had no
#        heartbeat for 45 minutes and hands its work back. yt-dlp/ffmpeg get time limits, yt-dlp a network timeout.
#        Checks for a new version every run (was daily) and uses it straight away.
# 1.9.5: the full Facebook video reports its progress (download, editing, upload, Facebook processing) to the manager
# 1.9.4: each reel/post/Facebook job works in its own temp folder (a reel and the Facebook video of the same sermon shared one and fought over src.mp4)
# 1.9.3: the internet being down (not YouTube, not the program) - the window explains it in plain words
$NoInternet = 'getaddrinfo failed|Failed to resolve|could not be resolved|No such host is known|Name or service not known|Temporary failure in name resolution|Unable to connect to the remote server|Network is unreachable|No connection could be made|No route to host'
function Save-Status {
  $St = $script:St   # 1.9.10: the script's status record, even if the caller has a variable called $st
  $St.beat = (Get-Date -Format o)  # 1.9.6: proof of life; a part with no beat for 45 minutes is stuck
  try {
    $tmp = $StatusFile + '.tmp'
    [IO.File]::WriteAllText($tmp, ($St | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding($false)))
    Move-Item -Path $tmp -Destination $StatusFile -Force
  } catch {}
}
# 1.9.6: stop a process and everything it started
function Kill-Tree([int]$id) {
  try { & taskkill.exe /T /F /PID $id 2>&1 | Out-Null } catch {}
  try { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue } catch {}
}
# something worked after the last problem: the window then says it is working again
function Problem-Fixed { if ($St.lastProblemAt -and -not $St.lastProblemFixedAt) { $St.lastProblemFixedAt = (Get-Date -Format o) } }
function Status-FromLog([string]$m) {
  $t = $m.Trim()
  if ($t -match '^Working on: (.+)$') { $St.current = 'Making audio: ' + $Matches[1] }
  elseif ($t -match '^Reels: getting captions for (.+)$') { $St.current = 'Getting captions: ' + $Matches[1] }
  elseif ($t -match '^Reels: making reel #(\d+) from (.+)$') { $St.current = "Making reel #$($Matches[1]): $($Matches[2])" }
  elseif ($t -match '^Posts: making the (.+)$') { $St.current = 'Making the ' + $Matches[1] }
  elseif ($t -match '^Facebook: posting the full sermon (.+)$') { $St.current = 'Facebook video: ' + $Matches[1] }
  elseif ($t -match '^Done: ') { $St.audio++; Problem-Fixed }
  elseif ($t -match '^Reel #\d+ made|^Made \d+ file') { $St.reels++; Problem-Fixed }
  elseif ($t -match '^(Problem|Reel problem)[^:]*: (.+)$|^Could not ask|doesn.t accept this computer') { $St.lastProblem = $t; $St.lastProblemAt = (Get-Date -Format o); $St.Remove('lastProblemFixedAt') }
  else { return }
  Save-Status
}

# Keep the log short (the audio part only, before the helpers start)
if ($Part -eq 'audio' -and (Test-Path $LogFile) -and (Get-Item $LogFile).Length -gt 1MB) {
  $keep = Get-Content $LogFile -Tail 3000
  Set-Content -Path $LogFile -Value $keep -Encoding UTF8
}

# Only one copy of each part at a time
$MainMutex = 'Local\TNBCSermonAudio'
$mutexName = if ($Part -eq 'audio') { $MainMutex } else { "$MainMutex-$Part" }
$mutex = New-Object System.Threading.Mutex($false, $mutexName)
# a part stopped from the status icon leaves its mutex "abandoned": taking it over is fine
$got = $false
try { $got = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $got = $true }
# 1.9.6: is the copy that holds it actually working? No heartbeat for 45 minutes means it's stuck: stop it and carry on.
function Stuck-Pid([string]$file) {
  try {
    $j = Get-Content $file -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($j.state -ne 'running') { return 0 }
    # 1.9.7: a part started by 1.9.5 or older has no pid or heartbeat in its status file. If that file hasn't
    # changed for 90 minutes (those versions write it at least once a minute while they wait), find the old
    # part by its command line instead.
    if (-not $j.pid) {
      if (((Get-Date) - (Get-Item $file).LastWriteTime).TotalMinutes -lt 90) { return 0 }
      $part = if ($file -match 'status-(reels|posts)\.json$') { $Matches[1] } else { 'audio' }
      foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" -ErrorAction SilentlyContinue)) {
        if ($p.ProcessId -eq $PID -or $p.CommandLine -notmatch 'sermon-audio\.ps1') { continue }
        $hasPart = $p.CommandLine -match '-Part\s+(reels|posts)'
        if (($part -eq 'audio' -and -not $hasPart) -or ($hasPart -and $Matches[1] -eq $part)) { return [int]$p.ProcessId }
      }
      return 0
    }
    $when = if ($j.beat) { [datetime]$j.beat } else { [datetime]$j.startedAt }
    if (((Get-Date) - $when).TotalMinutes -lt 45) { return 0 }
    $pr = Get-Process -Id ([int]$j.pid) -ErrorAction SilentlyContinue
    if ($pr -and $pr.ProcessName -eq 'powershell') { return [int]$j.pid }
  } catch {}
  return 0
}
if (-not $got) {
  $stuck = Stuck-Pid $StatusFile
  if ($stuck) {
    Log "The $Part part from an earlier run (process $stuck) had stopped responding; stopping it and carrying on."
    Kill-Tree $stuck
    Start-Sleep -Seconds 3
    try { $got = $mutex.WaitOne(10000) } catch [System.Threading.AbandonedMutexException] { $got = $true }
  }
}
if (-not $got) { if ($Show) { Write-Host 'Already running.' }; exit 0 }
function Main-Running {
  $m = $null
  if ([System.Threading.Mutex]::TryOpenExisting($MainMutex, [ref]$m)) { $m.Dispose(); return $true }
  return $false
}
Save-Status

# Stay out of the way of whatever else the computer is doing
try { (Get-Process -Id $PID).PriorityClass = 'BelowNormal' } catch {}

# ---------- settings ----------
$cfgPath = Join-Path $Dir 'config.json'
if (-not (Test-Path $cfgPath)) { Log 'Not set up yet: run Install.cmd.'; exit 1 }
$cfg = Get-Content $cfgPath -Raw | ConvertFrom-Json
$Server = $cfg.server.TrimEnd('/')
try {
  $sec = $cfg.code | ConvertTo-SecureString
  $Code = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
} catch {
  Log 'The saved computer code could not be read (was the program copied from another Windows user?). Run Install.cmd again.'
  exit 1
}

# ---------- helpers ----------
function Quote-Arg([string]$a) {
  if ($a -eq '') { return '""' }
  if ($a -notmatch '[\s"]') { return $a }
  $e = $a -replace '(\\*)"', '$1$1\"'
  $e = $e -replace '(\\+)$', '$1$1'
  return '"' + $e + '"'
}

# 1.9.6: wait for a tool with a heartbeat every 20 s and a time limit (3 hours: the longest real job, a full
# sermon video, takes well under one), so a tool that hangs (often after the computer slept) can't hold things up
function Wait-Tool($p, [string]$exe, $tick) {
  $limit = (Get-Date).AddHours(3)
  while (-not $p.WaitForExit(20000)) {
    Save-Status
    if ($tick) { try { & $tick } catch {} }
    if ((Get-Date) -gt $limit) { Kill-Tree $p.Id; throw "$exe took over 3 hours and was stopped" }
  }
  $p.WaitForExit()
}

# Runs a tool, waits, and returns @{ code; out; err }  ($cwd: folder to run it in)
function Run-Tool([string]$exe, [string[]]$argList, [string]$cwd = '') {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = Join-Path $Tools $exe
  if ($cwd) { $psi.WorkingDirectory = $cwd }
  if ($exe -eq 'yt-dlp.exe' -and $argList -notcontains '--version' -and $argList -notcontains '-U') { $argList = @('--socket-timeout', '60') + $argList }  # 1.9.6
  $psi.Arguments = ($argList | ForEach-Object { Quote-Arg $_ }) -join ' '
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
  $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
  $p = New-Object System.Diagnostics.Process
  $p.StartInfo = $psi
  [void]$p.Start()
  try { $p.PriorityClass = 'BelowNormal' } catch {}
  $o = $p.StandardOutput.ReadToEndAsync()
  $e = $p.StandardError.ReadToEndAsync()
  Wait-Tool $p $exe $null
  return @{ code = $p.ExitCode; out = $o.Result; err = $e.Result }
}

# 1.9.5: like Run-Tool, but runs $tick every 20 seconds while the tool works (progress reports)
function Run-ToolWatch([string]$exe, [string[]]$argList, [string]$cwd, [scriptblock]$tick) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = Join-Path $Tools $exe
  if ($cwd) { $psi.WorkingDirectory = $cwd }
  if ($exe -eq 'yt-dlp.exe' -and $argList -notcontains '--version' -and $argList -notcontains '-U') { $argList = @('--socket-timeout', '60') + $argList }  # 1.9.6
  $psi.Arguments = ($argList | ForEach-Object { Quote-Arg $_ }) -join ' '
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
  $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
  $p = New-Object System.Diagnostics.Process
  $p.StartInfo = $psi
  [void]$p.Start()
  try { $p.PriorityClass = 'BelowNormal' } catch {}
  $o = $p.StandardOutput.ReadToEndAsync()
  $e = $p.StandardError.ReadToEndAsync()
  Wait-Tool $p $exe $tick
  return @{ code = $p.ExitCode; out = $o.Result; err = $e.Result }
}

function Api([string]$path, $body) {
  $json = if ($null -eq $body) { '{}' } else { $body | ConvertTo-Json -Compress -Depth 6 }
  $bytes = [Text.Encoding]::UTF8.GetBytes($json)
  $res = Invoke-WebRequest -Method Post -Uri ($Server + $path) -Headers @{ Authorization = "Bearer $Code" } `
    -ContentType 'application/json; charset=utf-8' -Body $bytes -TimeoutSec 600 -UseBasicParsing
  # Always read the reply as UTF-8 (Windows PowerShell 5.1 otherwise guesses Latin-1 and garbles curly quotes)
  return ([Text.Encoding]::UTF8.GetString($res.RawContentStream.ToArray()) | ConvertFrom-Json)
}

function ApiError($err) {
  try { if ($err.ErrorDetails -and $err.ErrorDetails.Message) { $j = $err.ErrorDetails.Message | ConvertFrom-Json; if ($j.error) { return $j.error } } } catch {}
  try {
    $r = $err.Exception.Response
    if ($r) {
      $sr = New-Object IO.StreamReader($r.GetResponseStream())
      $j = $sr.ReadToEnd() | ConvertFrom-Json
      if ($j.error) { return $j.error }
    }
  } catch {}
  return $err.Exception.Message
}

function Clock([double]$sec) { $t = [TimeSpan]::FromSeconds([Math]::Round($sec)); if ($t.Hours) { return $t.ToString('h\:mm\:ss') } return $t.ToString('m\:ss') }
function Num([string]$s) { return [double]::Parse($s, $Inv) }
function Str([double]$n) { return $n.ToString('0.###', $Inv) }

function Last-Line([string]$text) {
  $lines = $text -split "`r?`n" | Where-Object { $_ -match '\S' -and $_ -notmatch '^\[download\]|^\[youtube\]|^\[info\]' }
  if ($lines) { return ($lines | Select-Object -Last 2) -join ' ' }
  return 'no details'
}

# ---------- finding the sermon inside a whole-service recording ----------
# Singing and instruments are almost continuous sound; preaching has constant short pauses between phrases.
# Every 2 seconds we measure how much of the time is "pause" (compared to the loudness around it), smooth that
# over 10 seconds, and take the longest stretch of speaking (short breaks of up to 30 seconds allowed).
# That stretch is the sermon. If there is no stretch of at least 15 minutes (or 5 minutes with songs all around it),
# nothing is cut but the silence. A recording with no sound at all is not published.
Add-Type -Language CSharp -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.IO;
public static class SermonFinder {
  static int ReadFull(Stream s, byte[] b) {
    int got = 0;
    while (got < b.Length) { int r = s.Read(b, got, b.Length - got); if (r <= 0) break; got += r; }
    return got;
  }
  // pcm: 16-bit mono little-endian at sampleRate. Returns {start, end} in seconds, or null.
  public static double[] Find(string pcm, int sampleRate) {
    int fl = sampleRate / 40;
    List<float> en = new List<float>();
    byte[] buf = new byte[fl * 2];
    using (FileStream fs = File.OpenRead(pcm)) {
      BufferedStream bs = new BufferedStream(fs, 1 << 20);
      while (ReadFull(bs, buf) == buf.Length) {
        double sum = 0;
        for (int i = 0; i < fl; i++) { short v = (short)(buf[2 * i] | (buf[2 * i + 1] << 8)); double d = v / 32768.0; sum += d * d; }
        en.Add((float)(10 * Math.Log10(sum / fl + 1e-10)));
      }
    }
    int n = en.Count, S = 80, W = 400, m = n / S;
    if (m < 10) return null;
    double[] pause = new double[m], loud = new double[m], near = new double[m];
    for (int k = 0; k < m; k++) {
      int c = k * S + S / 2, lo = Math.Max(0, c - W / 2), hi = Math.Min(n, c + W / 2);
      float[] ctx = new float[hi - lo];
      for (int i = lo; i < hi; i++) ctx[i - lo] = en[i];
      Array.Sort(ctx);
      double pos = (ctx.Length - 1) * 0.9; int ip = (int)Math.Floor(pos);
      double p90 = ip + 1 < ctx.Length ? ctx[ip] + (ctx[ip + 1] - ctx[ip]) * (pos - ip) : ctx[ip];
      int below = 0, up = 0;
      for (int i = k * S; i < (k + 1) * S; i++) { if (en[i] < p90 - 18) below++; if (en[i] >= p90 - 10) up++; }
      pause[k] = (double)below / S; loud[k] = p90; near[k] = (double)up / S;
    }
    // 1.9.13: how loud this recording is. A recording with no sound at all is reported, not published.
    double[] ls = (double[])loud.Clone(); Array.Sort(ls);
    double p95 = ls[(int)Math.Floor((ls.Length - 1) * 0.95)];
    if (p95 < -60) return new double[] { -1, -1 };
    // "Too quiet to be speech" is measured from this recording's loud parts, not a fixed level: on some
    // recordings the pulpit mic is 25-30 dB quieter than the music, and a fixed -50 dB lost the preaching.
    double floor = Math.Min(-50, Math.Max(-60, p95 - 40));  // never stricter than the old fixed -50
    bool[] speech = new bool[m];
    int total = 0;
    for (int k = 0; k < m; k++) {
      double t = 0; for (int j = k - 2; j <= k + 2; j++) if (j >= 0 && j < m) t += pause[j];
      speech[k] = t / 5 >= 0.10 && loud[k] > floor;
      if (speech[k]) total++;
    }
    int bestA = -1, bestB = -1, start = -1, last = -1, gap = 0;
    for (int k = 0; k <= m; k++) {
      bool sp = k < m && speech[k];
      if (k < m && !sp && loud[k] <= floor) continue;  // dead air or a dropout isn't a song: it doesn't end the sermon
      if (sp) { if (start < 0) start = k; gap = 0; last = k; }
      else if (start >= 0) {
        gap++;
        if (gap > 15 || k == m) { if (last - start > bestB - bestA) { bestA = start; bestB = last; } start = -1; }
      }
    }
    if (bestA < 0) return null;
    int len = bestB + 1 - bestA;
    if (len * 2 < 900) {
      // 1.9.13: a short message (5-15 minutes) is kept on its own only when the rest of the recording is
      // plainly not speaking (songs): the stretch holds most of the speaking, and almost none is outside it.
      // A whole-sermon recording whose pauses are hard to hear stays uncut, as before.
      if (len * 2 < 300) return null;
      int inside = 0; for (int k = bestA; k <= bestB; k++) if (speech[k]) inside++;
      double share = (double)inside / Math.Max(1, total);
      double outside = (double)(total - inside) / Math.Max(1, m - len);
      if (share < 0.6 || outside > 0.25) return null;
    }
    double st = Math.Max(0, bestA * 2.0 - 1), fin = (bestB + 1) * 2.0 + 2;
    // 1.9.14: the 10-second smoothing can let a song's last chord (and the quiet after it) into the start,
    // and the next song's first notes into the end. Look for held notes in the first and last 40 seconds,
    // compared with how "held" this preacher's own speech is (some recordings hum), and only then move the edge.
    long samples = new FileInfo(pcm).Length / 2;
    int mid = (bestA + bestB) / 2 * S;
    double[] refH = Held(pcm, samples, mid, mid + 60 * 40);
    if (refH.Length > 0) {
      double thr = Math.Max(0.70, Median(refH) + 0.20);
      List<double> sl = new List<double>();
      for (int k = bestA; k <= bestB; k++) if (speech[k]) sl.Add(loud[k]);
      double spLvl = sl.Count > 0 ? Median(sl.ToArray()) : Median(loud);
      // start: only the pattern of a song ending: 2+ held seconds in a row (one strongly held) in the first 10 s
      // (looking from 4 s before the stretch), then a quiet room for 1.5 s (sounds under 0.25 s allowed)
      // within the next 10 s, then the first two blocks in a row that are really talking, and back frame by
      // frame to the first word (until 2 s of quiet, 8 s, or that quiet room). Speech-only starts never move.
      int a0 = Math.Max(0, bestA * S - 4 * 40);
      double[] h0 = Held(pcm, samples, a0, a0 + 40 * 40);
      double thr2 = Math.Max(0.75, thr);
      bool[] ok = new bool[h0.Length + 1];
      for (int j = 0; j < h0.Length; j++) {
        double sum = 0; int cnt = 0;
        for (int i = a0 + j * 40; i < a0 + j * 40 + 40 && i < n; i++) { sum += en[i]; cnt++; }
        ok[j] = h0[j] >= thr - 0.08 && cnt > 0 && sum / cnt >= loud[Math.Min(m - 1, (a0 + j * 40) / S)] - 12;
      }
      int lastRun = -1;
      for (int j = 0; j < Math.Min(10, h0.Length - 1); j++) if (ok[j] && ok[j + 1] && Math.Max(h0[j], h0[j + 1]) >= thr2) lastRun = j;
      if (lastRun >= 0) {
        int j = lastRun + 1;
        while (j + 1 < h0.Length && ok[j + 1]) j++;
        int mend = a0 + (j + 1) * 40;
        double lvl = loud[Math.Min(m - 1, mend / S)];
        int q = 0, loudRun = 0, gapEnd = -1;
        for (int i = mend; i < Math.Min(n, mend + 400); i++) {
          if (en[i] < lvl - 18) { q++; loudRun = 0; }
          else { loudRun++; if (loudRun >= 10) q = 0; }
          if (q >= 60) { gapEnd = i; break; }
        }
        if (gapEnd >= 0) {
          int i = gapEnd, r4 = 0;
          while (i < (bestB + 1) * S) {
            r4 = en[i] >= lvl - 15 ? r4 + 1 : 0;
            if (r4 >= 4) break;
            i++;
          }
          int k = i / S;
          while (k < bestB && !(Talk(pause, near, m, k) && Talk(pause, near, m, k + 1))) k++;
          if (k < bestB) {
            int ii = k * S, qq = 0, rr = 0, best = ii; double lv = loud[k];
            for (int t = 0; t < 320; t++) {
              if (ii - 1 < gapEnd) break;
              ii--;
              if (en[ii] >= lv - 15) { rr++; if (rr >= 4) { qq = 0; best = ii; } }
              else { rr = 0; if (en[ii] < lv - 18) qq++; }
              if (qq >= 80) break;
            }
            st = best * 0.025 - 0.3;
          }
        }
      }
      // end: a song needs 3 held-note seconds in a row (soft piano under a closing prayer doesn't count);
      // then the last word before it, at this preacher's speaking level (room noise is far below it)
      int b1 = (bestB + 1) * S, b0 = b1 - 40 * 40;
      List<int> mus2 = Music(pcm, samples, en, loud, m, S, b0, b1, thr);
      int first3 = -1;
      foreach (int j in mus2) if (mus2.Contains(j + 1) && mus2.Contains(j + 2)) { first3 = j; break; }
      if (first3 >= 0) {
        int i = b0 + first3 * 40 - 1, run = 0;
        while (i > (int)(st / 0.025)) {
          run = en[i] >= spLvl - 20 ? run + 1 : 0;
          if (run >= 4) { fin = (i + 4) * 0.025 + 1; break; }
          i--;
        }
      }
    }
    return new double[] { st, fin };
  }
  static bool Talk(double[] pause, double[] near, int m, int k) {
    return k >= 0 && k < m && pause[k] >= 0.10 && pause[k] <= 0.85 && near[k] >= 0.15;
  }
  static double Median(double[] v) {
    double[] c = (double[])v.Clone(); Array.Sort(c);
    int h = c.Length / 2;
    return c.Length % 2 == 1 ? c[h] : (c[h - 1] + c[h]) / 2;
  }
  // the 1-second chunks of frames f0..f1 that hold a note: held enough, and not just room noise
  static List<int> Music(string pcm, long samples, List<float> en, double[] loud, int m, int S, int f0, int f1, double thr) {
    List<int> r = new List<int>();
    double[] h = Held(pcm, samples, f0, f1);
    for (int j = 0; j < h.Length; j++) {
      if (h[j] < thr) continue;
      double sum = 0; int cnt = 0;
      for (int i = f0 + j * 40; i < f0 + j * 40 + 40 && i < en.Count; i++) { sum += en[i]; cnt++; }
      if (cnt > 0 && sum / cnt >= loud[Math.Min(m - 1, (f0 + j * 40) / S)] - 12) r.Add(j);
    }
    return r;
  }
  // How "held" the sound is, second by second (median of 40 frames): the spectrum 100-2000 Hz compared with
  // the spectrum 0.2 s later. A held chord or a sung note stays the same; speech keeps changing.
  static double[] Held(string pcm, long samples, int f0, int f1) {
    const int N = 1024, FR = 200, LAG = 8, LO = 13, HI = 256;
    if (f0 < 0) f0 = 0;
    f1 = (int)Math.Min(f1, (samples - N) / FR - LAG);
    if (f1 - f0 < 40) return new double[0];
    int nf = f1 - f0 + LAG;
    long first = (long)f0 * FR; int need = (nf - 1) * FR + N;
    short[] x = new short[need];
    using (FileStream fs = File.OpenRead(pcm)) {
      fs.Seek(first * 2, SeekOrigin.Begin);
      byte[] raw = new byte[need * 2];
      int got = ReadFull(fs, raw);
      for (int i = 0; i < got / 2; i++) x[i] = (short)(raw[2 * i] | (raw[2 * i + 1] << 8));
    }
    double[] win = new double[N];
    for (int i = 0; i < N; i++) win[i] = 0.5 - 0.5 * Math.Cos(2 * Math.PI * i / (N - 1));
    int nb = HI - LO;
    double[][] spec = new double[nf][];
    double[] re = new double[N], im = new double[N];
    for (int f = 0; f < nf; f++) {
      for (int i = 0; i < N; i++) { re[i] = x[f * FR + i] / 32768.0 * win[i]; im[i] = 0; }
      Fft(re, im);
      double[] v = new double[nb]; double mean = 0;
      for (int b = 0; b < nb; b++) { v[b] = Math.Sqrt(re[LO + b] * re[LO + b] + im[LO + b] * im[LO + b]); mean += v[b]; }
      mean /= nb;
      double avg = 0;
      for (int b = 0; b < nb; b++) { v[b] = Math.Log(1 + v[b] / (mean + 1e-9)); avg += v[b]; }
      avg /= nb; double norm = 0;
      for (int b = 0; b < nb; b++) { v[b] -= avg; norm += v[b] * v[b]; }
      norm = Math.Sqrt(norm) + 1e-9;
      for (int b = 0; b < nb; b++) v[b] /= norm;
      spec[f] = v;
    }
    int ns = nf - LAG;
    double[] sim = new double[ns];
    for (int f = 0; f < ns; f++) { double d = 0; for (int b = 0; b < nb; b++) d += spec[f][b] * spec[f + LAG][b]; sim[f] = d; }
    int chunks = ns / 40;
    double[] outp = new double[chunks];
    double[] tmp = new double[40];
    for (int c = 0; c < chunks; c++) { Array.Copy(sim, c * 40, tmp, 0, 40); outp[c] = Median(tmp); }
    return outp;
  }
  static void Fft(double[] re, double[] im) {
    int n = re.Length;
    for (int i = 1, j = 0; i < n; i++) {
      int bit = n >> 1;
      for (; (j & bit) != 0; bit >>= 1) j ^= bit;
      j ^= bit;
      if (i < j) { double t = re[i]; re[i] = re[j]; re[j] = t; t = im[i]; im[i] = im[j]; im[j] = t; }
    }
    for (int len = 2; len <= n; len <<= 1) {
      double ang = -2 * Math.PI / len, wr = Math.Cos(ang), wi = Math.Sin(ang);
      for (int i = 0; i < n; i += len) {
        double cr = 1, ci = 0;
        for (int k = 0; k < len / 2; k++) {
          int a = i + k, b = i + k + len / 2;
          double tr = re[b] * cr - im[b] * ci, ti = re[b] * ci + im[b] * cr;
          re[b] = re[a] - tr; im[b] = im[a] - ti; re[a] += tr; im[a] += ti;
          double nr = cr * wr - ci * wi; ci = cr * wi + ci * wr; cr = nr;
        }
      }
    }
  }
}
"@

# ---------- the status icon by the clock (status-tray.ps1): keep it installed, up to date and running ----------
$TrayFile = Join-Path $Dir 'status-tray.ps1'
function Update-Tray {
  try {
    $tmp = Join-Path $Dir 'status-tray.new.ps1'
    Invoke-WebRequest 'https://raw.githubusercontent.com/truenorthbaptist1/sermon-audio/main/windows/status-tray.ps1' -OutFile $tmp -UseBasicParsing -TimeoutSec 60
    $new = Get-Content $tmp -Raw
    $have = if (Test-Path $TrayFile) { Get-Content $TrayFile -Raw } else { '' }
    $nv = if ($new -match 'TrayVersion ([\d.]+)') { [version]$Matches[1] } else { $null }
    $hv = if ($have -match 'TrayVersion ([\d.]+)') { [version]$Matches[1] } else { [version]'0.0' }
    if ($nv -and $nv -gt $hv -and $new -match 'Application\]::Run') { Copy-Item $tmp $TrayFile -Force; Log "Status icon updated to version $nv." }
    Remove-Item $tmp -Force -ErrorAction SilentlyContinue
  } catch {}
}
function Start-Tray {
  try {
    if (-not (Test-Path $TrayFile)) { Update-Tray }
    if (-not (Test-Path $TrayFile)) { return }
    $off = Join-Path $Dir 'tray-off.txt'
    if ((Test-Path $off) -and ((Get-Content $off -Raw).Trim() -eq (Get-Date -Format 'yyyy-MM-dd'))) { return }
    $psArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$TrayFile`""
    # start it when you sign in
    $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    $cmd = "powershell.exe $psArgs"
    if ((Get-ItemProperty -Path $runKey -Name 'TNBC Sermon Audio status' -ErrorAction SilentlyContinue).'TNBC Sermon Audio status' -ne $cmd) {
      Set-ItemProperty -Path $runKey -Name 'TNBC Sermon Audio status' -Value $cmd
    }
    # and now, if it isn't showing
    $m = $null
    if ([System.Threading.Mutex]::TryOpenExisting('Local\TNBCSermonAudioTray', [ref]$m)) { $m.Dispose(); return }
    Start-Process powershell.exe -ArgumentList $psArgs -WindowStyle Hidden
  } catch {}
}

if ($Part -eq 'audio') {
# ---------- keep this program up to date (1.9.6: checks every run and switches to a new version at once) ----------
$selfStamp = Join-Path $Dir 'last-self-update.txt'
$updatedTo = $null
if ($true) {
  try {
    $newTmp = Join-Path $Dir 'sermon-audio.new.ps1'
    Invoke-WebRequest 'https://raw.githubusercontent.com/truenorthbaptist1/sermon-audio/main/windows/sermon-audio.ps1' -OutFile $newTmp -UseBasicParsing -TimeoutSec 60
    $newText = Get-Content $newTmp -Raw
    $mine = $MyInvocation.MyCommand.Path
    if ($newText -match "Version = '([\d.]+)'" -and ([version]$Matches[1] -gt [version]$Version) -and $newText -match 'SermonAudioEnd') {
      Copy-Item $newTmp $mine -Force
      Log "Program updated to version $($Matches[1])."
      $updatedTo = $Matches[1]
    }
    Remove-Item $newTmp -Force -ErrorAction SilentlyContinue
  } catch {}
  Update-Tray
  Set-Content -Path $selfStamp -Value (Get-Date -Format o)
}
if ($updatedTo) {
  # run the new version now, in this same window (or hidden, as now), and stop this one
  $St.state = 'done'; $St.current = $null; Save-Status
  $mutex.ReleaseMutex()
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Me)
  if ($Show) { $a += '-Show' }
  & powershell.exe @a
  exit $LASTEXITCODE
}
Start-Tray

# ---------- keep yt-dlp up to date (YouTube changes often) ----------
$stamp = Join-Path $Tools 'last-update.txt'
$needUpdate = -not (Test-Path $stamp) -or ((Get-Date) - (Get-Item $stamp).LastWriteTime).TotalDays -ge 7
if ($needUpdate) {
  $u = Run-Tool 'yt-dlp.exe' @('-U')
  Log ('Checked for a yt-dlp update: ' + (Last-Line ($u.out + "`n" + $u.err)))
  Set-Content -Path $stamp -Value (Get-Date -Format o)
}

# ---------- say hello (also checks the internet is there) ----------
$ytv = (Run-Tool 'yt-dlp.exe' @('--version')).out.Trim()
try {
  $hello = Api '/api/audio/hello' @{ version = $Version; tools = "yt-dlp $ytv" }
} catch {
  $msg = ApiError $_
  if ($msg -match 'not valid') { Log "The YouTube Manager doesn't accept this computer's code: $msg" }
  elseif ($Show) { Log "Couldn't reach the YouTube Manager (no internet?): $msg" }
  exit 0
}
$limit = [int]$hello.perSession
if ($limit -lt 1) { $limit = 10 }
}

# ---------- Instagram reels and posts (made by the two helpers, side by side with the audio) ----------
$FontDir = Join-Path $Dir 'reels-fonts'
# YouTube's captions with a time for every word (json3), English, automatic ones if nobody typed any.
# Returns @{ text = "ms<TAB>word" lines; count }. Used for reels and (1.7.0) the sermon transcripts.
function Caption-Words([string]$id, [string]$work) {
  $cap = Run-Tool 'yt-dlp.exe' @('--skip-download', '--write-subs', '--write-auto-subs', '--sub-langs', 'en-orig,en,en-US,en-GB',
    '--sub-format', 'json3', '--no-playlist', '--retries', '10', '--socket-timeout', '30',
    '-o', (Join-Path $work 'cap.%(ext)s'), ('https://www.youtube.com/watch?v=' + $id))
  $files = @(Get-ChildItem -Path $work -Filter 'cap*.json3')
  if (-not $files.Count) {
    if ($cap.code -ne 0) { throw ('Getting the captions failed: ' + (Last-Line $cap.err)) }
    throw 'YouTube has no English captions for this video yet.'
  }
  $file = ($files | Sort-Object { if ($_.Name -like '*en-orig*') { 0 } elseif ($_.Name -like '*.en.*') { 1 } else { 2 } } | Select-Object -First 1)
  $j = [IO.File]::ReadAllText($file.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json
  $sb = New-Object Text.StringBuilder
  $count = 0
  foreach ($ev in $j.events) {
    if (-not $ev.segs) { continue }
    $t0 = [double]$ev.tStartMs
    $dur = if ($ev.dDurationMs) { [double]$ev.dDurationMs } else { 2000 }
    $segs = @($ev.segs | Where-Object { $_.utf8 -and $_.utf8.Trim() })
    for ($k = 0; $k -lt $segs.Count; $k++) {
      $segStart = $t0 + [double]$segs[$k].tOffsetMs
      $en = if ($k + 1 -lt $segs.Count) { $t0 + [double]$segs[$k + 1].tOffsetMs } else { $t0 + $dur }
      $ws = @($segs[$k].utf8.Trim() -split '\s+' | Where-Object { $_ })
      for ($q = 0; $q -lt $ws.Count; $q++) {
        $wt = $segStart + ($en - $segStart) * $q / $ws.Count
        [void]$sb.Append(([Math]::Round($wt)).ToString($Inv)).Append("`t").Append($ws[$q]).Append("`n")
        $count++
      }
    }
  }
  if ($count -lt 200) { throw "The captions have only $count words." }
  return @{ text = $sb.ToString(); count = $count }
}

# Sends a sermon's transcript words to the manager (1.7.0); none=1 when YouTube has none, so it isn't asked again
function Send-Words([string]$id, [string]$work) {
  try { $w = Caption-Words $id $work }
  catch {
    Invoke-RestMethod -Method Put -Uri ($Server + '/api/audio/words?none=1&id=' + $id) -Headers @{ Authorization = "Bearer $Code" } -Body '' -TimeoutSec 60 -UseBasicParsing | Out-Null
    return "no transcript ($($_.Exception.Message))"
  }
  Invoke-RestMethod -Method Put -Uri ($Server + '/api/audio/words?id=' + $id) -Headers @{ Authorization = "Bearer $Code" } `
    -ContentType 'text/plain; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($w.text)) -TimeoutSec 300 -UseBasicParsing | Out-Null
  return "transcript sent ($($w.count) words)"
}

function Reel-Captions($job, [string]$work) {
  $w = Caption-Words $job.id $work
  $count = $w.count
  $bytes = [Text.Encoding]::UTF8.GetBytes($w.text)
  $res = Invoke-RestMethod -Method Put -Uri ($Server + '/api/reels/captions?id=' + $job.id) -Headers @{ Authorization = "Bearer $Code" } `
    -ContentType 'text/plain; charset=utf-8' -Body $bytes -TimeoutSec 600 -UseBasicParsing
  Log "  Captions sent ($count words). Moments picked: $($res.clips)."
}

# Fonts (kept between runs) and the church logo, copied into the job's working folder
function Prepare-Art($job, [string]$work) {
  if (-not (Test-Path $FontDir)) { New-Item -ItemType Directory -Path $FontDir | Out-Null }
  $fonts = Join-Path $work 'fonts'
  New-Item -ItemType Directory -Path $fonts | Out-Null
  foreach ($f in $job.fonts) {
    $have = Join-Path $FontDir $f.name
    if (-not (Test-Path $have) -or (Get-Item $have).Length -lt 10000) { Invoke-WebRequest -Uri $f.url -OutFile $have -TimeoutSec 120 -UseBasicParsing }
    Copy-Item $have (Join-Path $fonts $f.name)
  }
  $logo = Join-Path $work 'logo.png'
  try { Invoke-WebRequest -Uri $job.logo -OutFile $logo -TimeoutSec 60 -UseBasicParsing } catch {}
  if (-not (Test-Path $logo) -or (Get-Item $logo).Length -lt 500) {
    [void](Run-Tool 'ffmpeg.exe' @('-hide_banner', '-y', '-f', 'lavfi', '-i', 'color=c=black@0.0:s=8x8,format=rgba', '-frames:v', '1', $logo))
  }
}

# Scripture and question posts: images, carousel slides or a short reel, drawn exactly as the manager says
function Post-Render($job, [string]$work) {
  Prepare-Art $job $work
  if ($job.bg) { Invoke-WebRequest -Uri $job.bg -OutFile (Join-Path $work 'bg.mp4') -TimeoutSec 600 -UseBasicParsing }
  if ($job.music) { Invoke-WebRequest -Uri $job.music -OutFile (Join-Path $work 'music.m4a') -TimeoutSec 300 -UseBasicParsing }
  $assets = @()
  $v2 = [bool]$job.v2   # 1.5.1: upload every file, then tell the manager once (a quick post can outrun its storage)
  foreach ($o in $job.outputs) {
    [IO.File]::WriteAllText((Join-Path $work ('s' + $o.i + '.ass')), [string]$o.ass, (New-Object Text.UTF8Encoding($false)))
    $enc = Run-Tool 'ffmpeg.exe' ([string[]]$o.args) $work
    $file = Join-Path $work ('out' + $o.i + '.' + $o.ext)
    if ($enc.code -ne 0 -or -not (Test-Path $file) -or (Get-Item $file).Length -lt 5000) { throw ('Making the picture failed: ' + (Last-Line $enc.err)) }
    $type = if ($o.ext -eq 'jpg') { 'image/jpeg' } else { 'video/mp4' }
    for ($try = 1; ; $try++) {
      try {
        $uri = $Server + '/api/posts/upload?id=' + [uri]::EscapeDataString($job.id) + '&i=' + $o.i + $(if ($v2) { '&v=2' } else { '' })
        $res = Invoke-WebRequest -Method Put -Uri $uri -InFile $file -ContentType $type `
          -Headers @{ Authorization = "Bearer $Code" } -TimeoutSec 1800 -UseBasicParsing
        if ($v2) { $assets += ([Text.Encoding]::UTF8.GetString($res.RawContentStream.ToArray()) | ConvertFrom-Json).asset }
        break
      } catch {
        $httpStatus = 0; try { $httpStatus = [int]$_.Exception.Response.StatusCode } catch {}
        if ($try -ge 4 -or ($httpStatus -ge 400 -and $httpStatus -lt 500)) { throw }
        Start-Sleep -Seconds (30 * $try)
      }
    }
  }
  if ($v2) { Api '/api/posts/done' @{ id = $job.id; job = $job.job; assets = $assets } | Out-Null }
  Log "  Made $($job.outputs.Count) file(s) for $($job.title)."
}

function Reel-Render($job, [string]$work) {
  Prepare-Art $job $work
  [IO.File]::WriteAllText((Join-Path $work 'clip.ass'), [string]$job.ass, (New-Object Text.UTF8Encoding($false)))

  # just this part of the video, up to 1080p
  $section = '*' + (Str ([double]$job.start)) + '-' + (Str ([double]$job.end))
  $dl = Run-Tool 'yt-dlp.exe' @(
    '-f', 'bv*[height<=1080][vcodec^=avc1]+ba[ext=m4a]/bv*[height<=1080]+ba/b[height<=1080]/b',
    '--download-sections', $section, '--force-keyframes-at-cuts', '--merge-output-format', 'mp4',
    '--no-playlist', '--no-progress', '--no-part', '--retries', '20', '--fragment-retries', '20', '--socket-timeout', '30',
    '-o', (Join-Path $work 'src.%(ext)s'), ('https://www.youtube.com/watch?v=' + $job.id))
  $src = Get-ChildItem -Path $work -Filter 'src.*' | Select-Object -First 1
  if ($dl.code -ne 0 -or -not $src) { throw ('YouTube download failed: ' + (Last-Line $dl.err)) }

  # a very soft hymn underneath (when the manager asks for one)
  $musicArgs = @()
  if ($job.music) {
    Invoke-WebRequest -Uri $job.music -OutFile (Join-Path $work 'music.m4a') -TimeoutSec 300 -UseBasicParsing
    $musicArgs = @('-stream_loop', '-1', '-i', 'music.m4a')
  }
  $out = Join-Path $work 'reel.mp4'
  $enc = Run-Tool 'ffmpeg.exe' (@('-hide_banner', '-nostats', '-y', '-i', $src.Name, '-i', 'logo.png') + $musicArgs + @(
    '-filter_complex', [string]$job.filter, '-map', '[v]', '-map', '[a]', '-t', (Str ([double]$job.duration)),
    '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '21', '-profile:v', 'high', '-level', '4.1',
    '-c:a', 'aac', '-b:a', '128k', '-ar', '48000', '-movflags', '+faststart', 'reel.mp4')) $work
  if ($enc.code -ne 0 -or -not (Test-Path $out) -or (Get-Item $out).Length -lt 50000) { throw ('Making the video failed: ' + (Last-Line $enc.err)) }

  # 1.6.0: the cover picture for the Instagram grid (a still of the preacher with the reel's title); sent before
  # the video. A cover problem never stops the reel: Instagram then uses the first frame as before.
  if ($job.cover) {
    try {
      [IO.File]::WriteAllText((Join-Path $work 'cover.ass'), [string]$job.cover.ass, (New-Object Text.UTF8Encoding($false)))
      # 1.8.0: pictures the cover needs (the series thumbnail), each with fallbacks
      foreach ($in in @($job.cover.inputs)) {
        if (-not $in) { continue }
        $got = $false
        foreach ($u in @($in.urls)) {
          try { Invoke-WebRequest -Uri $u -OutFile (Join-Path $work $in.name) -TimeoutSec 60 -UseBasicParsing; $got = (Get-Item (Join-Path $work $in.name)).Length -gt 5000 } catch {}
          if ($got) { break }
        }
        if (-not $got) { throw "couldn't download $($in.name)" }
      }
      $cargs = [string[]]@($job.cover.args | ForEach-Object { if ($_ -eq 'SRC') { $src.Name } else { [string]$_ } })
      $cv = Run-Tool 'ffmpeg.exe' $cargs $work
      $cfile = Join-Path $work 'cover.jpg'
      if ($cv.code -ne 0 -or -not (Test-Path $cfile)) { throw ('ffmpeg: ' + (Last-Line $cv.err)) }
      Invoke-WebRequest -Method Put -Uri ($Server + '/api/reels/cover?id=' + $job.id + '&n=' + $job.n) -InFile $cfile -ContentType 'image/jpeg' `
        -Headers @{ Authorization = "Bearer $Code" } -TimeoutSec 300 -UseBasicParsing | Out-Null
    } catch { Log ('  Cover picture skipped: ' + $_.Exception.Message) }
  }

  for ($try = 1; ; $try++) {
    try {
      Invoke-WebRequest -Method Put -Uri ($Server + '/api/reels/upload?id=' + $job.id + '&n=' + $job.n) -InFile $out -ContentType 'video/mp4' `
        -Headers @{ Authorization = "Bearer $Code" } -TimeoutSec 1800 -UseBasicParsing | Out-Null
      break
    } catch {
      $httpStatus = 0; try { $httpStatus = [int]$_.Exception.Response.StatusCode } catch {}
      if ($try -ge 4 -or ($httpStatus -ge 400 -and $httpStatus -lt 500)) { throw }
      Start-Sleep -Seconds (30 * $try)
    }
  }
  Log "  Reel #$($job.n) made: $([Math]::Round([double]$job.duration)) seconds, $([Math]::Round((Get-Item $out).Length / 1MB, 1)) MB."
}

# 1.9.0: the whole sermon on the church's Facebook Page: the sermon part of the YouTube video, a short
# "Listen to more!" end card with the website, the series thumbnail as the cover, and the manager's caption.
function Fb-Form($client, [string]$url, [hashtable]$fields, [byte[]]$chunk) {
  $form = New-Object System.Net.Http.MultipartFormDataContent
  foreach ($k in $fields.Keys) { $form.Add((New-Object System.Net.Http.StringContent([string]$fields[$k], [Text.Encoding]::UTF8)), ('"' + $k + '"')) }   # quoted names: some servers want them
  if ($chunk) {
    $bc = New-Object System.Net.Http.ByteArrayContent(, $chunk)
    $bc.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse('application/octet-stream')
    $form.Add($bc, '"video_file_chunk"', '"chunk.mp4"')
  }
  $resp = $client.PostAsync($url, $form).Result
  $text = $resp.Content.ReadAsStringAsync().Result
  $form.Dispose()
  $j = $null; try { $j = $text | ConvertFrom-Json } catch {}
  if (-not $resp.IsSuccessStatusCode -or ($j -and $j.error)) {
    $m = if ($j -and $j.error) { $j.error.message } else { "HTTP $([int]$resp.StatusCode)" }
    throw "Facebook: $m"
  }
  return $j
}

# 1.9.5: tell the manager how far along the Facebook video is (at most every 45 s, or when the stage changes)
$script:FbLast = @{ at = [datetime]::MinValue; stage = '' }
function FB-Progress([string]$id, [string]$stage, [double]$pct) {
  if ($stage -eq $script:FbLast.stage -and ((Get-Date) - $script:FbLast.at).TotalSeconds -lt 45) { return }
  $script:FbLast = @{ at = (Get-Date); stage = $stage }
  # 1.9.8: the status window on this computer shows the same progress bar as the manager
  $script:St.fb = @{ id = $id; stage = $stage; pct = [int][Math]::Round($pct); at = (Get-Date -Format o) }
  Save-Status
  # 1.9.9: the manager says "stop" when the sermon was marked as already on Facebook (or handed elsewhere)
  try { $r = Api '/api/fbvideo/progress' @{ id = $id; stage = $stage; pct = [Math]::Round($pct) }; if ($r -and $r.stop) { $script:FbStop = $true } } catch {}
}

function FB-Video($job, [string]$work) {
  $script:FbLast = @{ at = [datetime]::MinValue; stage = '' }
  $script:FbStop = $false
  FB-Progress $job.id 'download' 1
  Prepare-Art $job $work
  [IO.File]::WriteAllText((Join-Path $work 'endcard.ass'), [string]$job.endcard, (New-Object Text.UTF8Encoding($false)))

  # the whole video, up to 1080p. 1.9.12 (Nov 29): no more --download-sections: that hands the download to ffmpeg,
  # which pulls the stream at about playing speed and sat at "Downloading 5%" for an hour or more. yt-dlp's own
  # downloader, 4 pieces at a time, takes minutes; the sermon is cut out in the editing step below.
  $cut = ($null -ne $job.start -and $job.end -and [double]$job.end -gt [double]$job.start)
  $dlArgs = @('-f', 'bv*[height<=1080][vcodec^=avc1]+ba[ext=m4a]/bv*[height<=1080]+ba/b[height<=1080]/b',
    '-N', '4', '--merge-output-format', 'mp4', '--no-playlist', '--no-progress', '--retries', '20', '--fragment-retries', '20',
    '--socket-timeout', '30', '-o', (Join-Path $work 'src.%(ext)s'), ('https://www.youtube.com/watch?v=' + $job.id))
  $fbId = [string]$job.id
  # the bar moves with what has arrived so far (about 0.6 MB a second of 1080p video), 1% to 9%
  $expect = [Math]::Max(1.0, 0.6MB * $(if ($job.duration) { [double]$job.duration } else { 5400 }))
  $dl = Run-ToolWatch 'yt-dlp.exe' $dlArgs '' {
    $gotBytes = 0.0
    try { $gotBytes = (Get-ChildItem -Path $work -Filter 'src*' -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum } catch {}
    FB-Progress $fbId 'download' (1 + 8 * [Math]::Min(1, [double]$gotBytes / $expect))
  }
  # the finished file only (not the separate video/audio pieces or a half-downloaded part)
  $src = Get-ChildItem -Path $work -Filter 'src.*' | Where-Object { $_.Name -notmatch '\.(part|ytdl)$|\.f\d+\.' } | Select-Object -First 1
  if ($dl.code -ne 0 -or -not $src) { throw ('YouTube download failed: ' + (Last-Line $dl.err)) }
  FB-Progress $fbId 'encode' 10

  $dur = 0.0
  $probe = Run-Tool 'ffprobe.exe' @('-v', 'error', '-show_entries', 'format=duration', '-of', 'default=nw=1:nk=1', $src.FullName)
  [void][double]::TryParse(($probe.out.Trim()), [Globalization.NumberStyles]::Float, $Inv, [ref]$dur)
  if ($dur -lt 60) { if ($job.duration) { $dur = [double]$job.duration } else { throw "The video is too short ($dur s)." } }
  # 1.9.12: the sermon part is cut out here (the whole video was downloaded)
  $seek = @()
  if ($cut) {
    $s0 = [double]$job.start; $s1 = [Math]::Min([double]$job.end, $dur)
    if ($s1 - $s0 -ge 60) { $seek = @('-ss', (Str $s0), '-t', (Str ($s1 - $s0))); $dur = $s1 - $s0 }
  }
  $fade = Str ([Math]::Max(0, $dur - 1))

  # the cover: the series thumbnail from YouTube
  $thumb = Join-Path $work 'thumb.jpg'
  foreach ($u in @($job.thumbs)) {
    try { Invoke-WebRequest -Uri $u -OutFile $thumb -TimeoutSec 60 -UseBasicParsing; if ((Get-Item $thumb).Length -gt 5000) { break } } catch {}
  }

  # 1.9.1: the video opens on the series thumbnail for 4 seconds (the user, Nov 5: the Jonah video started on
  # the preacher), so Facebook's own preview frame is the series picture too, not just the cover set below.
  $hasThumb = (Test-Path $thumb) -and (Get-Item $thumb).Length -gt 5000
  $filter = "[0:v]scale=1280:720:force_original_aspect_ratio=decrease,pad=1280:720:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=30,format=yuv420p,fade=t=out:st=${fade}:d=1[m];" +
    "[0:a]aresample=48000,aformat=channel_layouts=stereo,afade=t=out:st=${fade}:d=1[ma];" +
    "[2:v]scale=170:-1[lg];[1:v][lg]overlay=(W-w)/2:90,subtitles=endcard.ass:fontsdir=fonts,setsar=1,format=yuv420p[e];"
  $inputs = @('-hide_banner', '-nostats', '-y') + $seek + @('-i', $src.Name,
    '-f', 'lavfi', '-t', '6', '-i', 'color=c=0x0b1626:s=1280x720:r=30', '-i', 'logo.png',
    '-f', 'lavfi', '-t', '6', '-i', 'anullsrc=r=48000:cl=stereo')
  if ($hasThumb) {
    $inputs += @('-loop', '1', '-framerate', '30', '-t', '4', '-i', 'thumb.jpg', '-f', 'lavfi', '-t', '4', '-i', 'anullsrc=r=48000:cl=stereo')
    $filter += "[4:v]scale=1280:720:force_original_aspect_ratio=decrease,pad=1280:720:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=30,format=yuv420p,fade=t=out:st=3.5:d=0.5[i];" +
      "[i][5:a][m][ma][e][3:a]concat=n=3:v=1:a=1[v][a]"
  } else {
    $filter += "[m][ma][e][3:a]concat=n=2:v=1:a=1[v][a]"
  }
  # editing runs from 10% to 65%, from ffmpeg's own progress file
  $progFile = Join-Path $work 'progress.txt'
  $total = $dur + 6 + $(if ($hasThumb) { 4 } else { 0 })
  $enc = Run-ToolWatch 'ffmpeg.exe' ($inputs + @(
    '-filter_complex', $filter, '-map', '[v]', '-map', '[a]',
    '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '23', '-profile:v', 'high', '-level', '4.1',
    '-c:a', 'aac', '-b:a', '128k', '-ar', '48000', '-movflags', '+faststart', '-progress', 'progress.txt', 'fb.mp4')) $work {
      $t = 0.0
      try {
        $fsr = New-Object IO.FileStream($progFile, 'Open', 'Read', 'ReadWrite')
        try { $txt = (New-Object IO.StreamReader($fsr)).ReadToEnd() } finally { $fsr.Close() }
        $m = [regex]::Matches($txt, 'out_time_us=(\d+)')
        if ($m.Count) { $t = [double]$m[$m.Count - 1].Groups[1].Value / 1e6 }
      } catch {}
      FB-Progress $fbId 'encode' (10 + 55 * [Math]::Min(1, $t / [Math]::Max(1, $total)))
    }
  $out = Join-Path $work 'fb.mp4'
  if ($enc.code -ne 0 -or -not (Test-Path $out) -or (Get-Item $out).Length -lt 100000) { throw ('Making the video failed: ' + (Last-Line $enc.err)) }
  $size = (Get-Item $out).Length
  Log "  Video made: $([Math]::Round($dur / 60)) minutes, $([Math]::Round($size / 1MB)) MB. Sending to Facebook..."

  # Facebook's resumable upload: start, send the file in pieces, finish with the title and caption
  Add-Type -AssemblyName System.Net.Http
  $client = New-Object System.Net.Http.HttpClient
  $client.Timeout = [TimeSpan]::FromMinutes(30)
  $videoHost = if ($job.page.videoHost) { [string]$job.page.videoHost } else { 'https://graph-video.facebook.com' }
  $graphHost = if ($job.page.graphHost) { [string]$job.page.graphHost } else { 'https://graph.facebook.com' }
  $url = "$videoHost/$($job.page.api)/$($job.page.id)/videos"
  $tok = [string]$job.page.token
  try {
    # 1.9.9 (Nov 13): last check before uploading, so a sermon already on the Page (marked "Already on Facebook"
    # in the manager, or found there) is never posted twice
    $chk = $null
    try { $chk = Api '/api/fbvideo/progress' @{ id = $job.id; stage = 'upload'; pct = 65 } } catch {}
    if ($script:FbStop -or ($chk -and $chk.stop)) { Log "  Not uploading $($job.title): the manager says it's already on Facebook."; return }
    FB-Progress $fbId 'upload' 65
    # 1.9.10 (Nov 17): this was $st, which PowerShell treats as the same name as the status record $St, so the
    # progress report right after it failed ("The property 'fb' cannot be found") and every upload stopped there
    $upStart = Fb-Form $client $url @{ access_token = $tok; upload_phase = 'start'; file_size = [string]$size } $null
    $session = [string]$upStart.upload_session_id; $videoId = [string]$upStart.video_id
    $from = [long]$upStart.start_offset; $to = [long]$upStart.end_offset
    $fs = [IO.File]::OpenRead($out)
    try {
      while ($from -lt $to) {
        $len = [int]($to - $from); $buf = New-Object byte[] $len
        [void]$fs.Seek($from, 'Begin'); $got = 0
        while ($got -lt $len) { $r = $fs.Read($buf, $got, $len - $got); if ($r -le 0) { break }; $got += $r }
        for ($try = 1; ; $try++) {
          try { $tr = Fb-Form $client $url @{ access_token = $tok; upload_phase = 'transfer'; upload_session_id = $session; start_offset = [string]$from } $buf; break }
          catch { if ($try -ge 4) { throw }; Start-Sleep -Seconds (20 * $try) }
        }
        $from = [long]$tr.start_offset; $to = [long]$tr.end_offset
        FB-Progress $fbId 'upload' (65 + 30 * $from / [Math]::Max(1, $size))
      }
    } finally { $fs.Close() }
    [void](Fb-Form $client $url @{ access_token = $tok; upload_phase = 'finish'; upload_session_id = $session
        title = [string]$job.fbTitle; description = [string]$job.description; published = 'true' } $null)
    FB-Progress $fbId 'processing' 96
    # 1.9.11 (Nov 17): always wait for Facebook to finish processing (up to 45 minutes). If Facebook says the video
    # failed, report the failure with its reason instead of "posted" (a failed one showed as posted but wasn't on the Page).
    $vs = ''; $why = ''
    for ($w = 0; $w -lt 90; $w++) {
      try {
        $sr = $client.GetAsync("$graphHost/$($job.page.api)/$videoId" + '?fields=status&access_token=' + [Uri]::EscapeDataString($tok)).Result
        $sj = $sr.Content.ReadAsStringAsync().Result | ConvertFrom-Json
        $vs = [string]$sj.status.video_status
        if ($vs -eq 'error') {
          foreach ($ph in 'uploading_phase', 'processing_phase', 'publishing_phase') {
            $e = $sj.status.$ph.errors; if ($e) { $why = (@($e) | ForEach-Object { [string]$_.message }) -join '; '; break }
          }
          break
        }
        if ($vs -eq 'ready') { break }
      } catch {}
      FB-Progress $fbId 'processing' 97
      Start-Sleep -Seconds 30
    }
    if ($vs -eq 'error') { throw ('Facebook could not process the video' + $(if ($why) { ": $why" } else { '' }) + " (video $videoId). Try again.") }
    if ($vs -ne 'ready') { Log "  Facebook is still processing $($job.title) after 45 minutes (status: '$vs'); it should appear on the Page when it's done." }
    # the series thumbnail as the cover (a cover problem never stops the post). 1.9.1: Facebook ignores a cover
    # sent while it is still processing the video, so the wait above comes first; then try up to 3 times.
    if ($hasThumb) {
      for ($c = 1; $c -le 3; $c++) {
        try {
          $form = New-Object System.Net.Http.MultipartFormDataContent
          $form.Add((New-Object System.Net.Http.StringContent($tok)), '"access_token"')
          $form.Add((New-Object System.Net.Http.StringContent('true')), '"is_preferred"')
          $ic = New-Object System.Net.Http.ByteArrayContent(, [IO.File]::ReadAllBytes($thumb))
          $ic.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse('image/jpeg')
          $form.Add($ic, '"source"', '"thumb.jpg"')
          $tr2 = $client.PostAsync("$graphHost/$($job.page.api)/$videoId/thumbnails", $form).Result
          if ($tr2.IsSuccessStatusCode) { Log '  Cover picture set.'; break }
          Log ('  Cover picture not set (try ' + $c + '): ' + $tr2.Content.ReadAsStringAsync().Result)
        } catch { Log ('  Cover picture not set (try ' + $c + '): ' + $_.Exception.Message) }
        Start-Sleep -Seconds 60
      }
    }
  } finally { $client.Dispose() }
  Api '/api/fbvideo/done' @{ id = $job.id; videoId = $videoId } | Out-Null
  Log "  Posted to Facebook: $($job.title)"
}

# Makes reels/posts until none are left. $only: 'reels', 'posts' or '' (both, the old way).
# Sets $script:LastCheck to the manager's clock at the last look, so the helper knows when new work arrived.
$script:LastCheck = 0
$script:PauseUntil = Get-Date
function Reel-Work([string]$only) {
  if ($Part -ne 'audio') { $St.current = 'Checking for ' + $Part; Save-Status }
  $q = if ($only) { '?only=' + $only } else { '' }
  for ($n = 0; $n -lt 30; $n++) {
    try { $r = Api ('/api/reels/next' + $q) @{ version = $Version } } catch { if ($Show) { Log ('Reels: ' + (ApiError $_)) }; break }
    if ($r.now) { $script:LastCheck = [double]$r.now }
    $job = $r.job
    if (-not $job) { break }
    # each job gets its own folder: the reels and posts helpers can work on the same sermon at once (a reel and the
    # full Facebook video), and a shared folder made one delete or overwrite the other's src.mp4
    $work = Join-Path ([IO.Path]::GetTempPath()) ('tnbc-' + $job.type + '-' + ($job.id -replace '[^\w-]', '') + $(if ($job.n) { '-' + $job.n } else { '' }) + '-' + $PID)
    try {
      if (Test-Path $work) { Remove-Item $work -Recurse -Force }
      New-Item -ItemType Directory -Path $work | Out-Null
      if ($job.type -eq 'captions') { Log "Reels: getting captions for $($job.title)"; Reel-Captions $job $work }
      elseif ($job.type -eq 'render') { Log "Reels: making reel #$($job.n) from $($job.title)"; Reel-Render $job $work }
      elseif ($job.type -eq 'post') { Log "Posts: making the $($job.title)"; Post-Render $job $work }
      elseif ($job.type -eq 'fbvideo') { Log "Facebook: posting the full sermon $($job.title)"; FB-Video $job $work }
      else { break }
    } catch {
      $msg = ApiError $_
      Log "  Reel problem: $msg"
      $body = @{ id = $job.id; error = $msg }
      if ($job.type -eq 'render') { $body.n = $job.n }
      $failPath = if ($job.type -eq 'post') { '/api/posts/fail' } elseif ($job.type -eq 'fbvideo') { '/api/fbvideo/fail' } else { '/api/reels/fail' }
      try { Api $failPath $body | Out-Null } catch {}
      if ($msg -match 'download failed|captions failed') { $script:PauseUntil = (Get-Date).AddMinutes(45); break }  # YouTube is probably blocking; try again later
    } finally {
      if (Test-Path $work) { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }
      if ($script:St.ContainsKey('fb')) { $script:St.Remove('fb'); Save-Status }
    }
  }
  if ($Part -ne 'audio') { $St.current = 'Watching for new ' + $Part; Save-Status }
}

# ---------- the reels and posts helpers ----------
if ($Part -ne 'audio') {
  Reel-Work $Part
  # keep looking (one small check a minute) while the audio part is still working, at most 12 hours
  $until = (Get-Date).AddHours(12)
  while ((Get-Date) -lt $until -and (Main-Running)) {
    Start-Sleep -Seconds 60
    Save-Status
    if ((Get-Date) -lt $script:PauseUntil) { continue }
    try { $pk = Api ('/api/reels/peek?part=' + $Part) @{} } catch { continue }
    if ([double]$pk.poke -gt $script:LastCheck) { Reel-Work $Part }
  }
  $St.summary = if ($St.reels) { "made $($St.reels) $Part" } else { 'nothing waiting' }
  $St.state = 'done'; $St.current = $null; $St.finishedAt = (Get-Date -Format o)
  Save-Status
  $mutex.ReleaseMutex()
  exit 0
}

# ---------- audio part: start the two helpers, so reels and posts are made at the same time as the audio ----------
# 1.9.6: a helper left over from an earlier run that has stopped responding (no heartbeat for 45 minutes) is stopped,
# and the work it held is handed back so it can be made again now
$killed = $false
foreach ($h in @('reels', 'posts')) {
  $hm = New-Object System.Threading.Mutex($false, "$MainMutex-$h")
  $free = $false
  try { $free = $hm.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $free = $true }
  if ($free) { $hm.ReleaseMutex() }
  else {
    $sp = Stuck-Pid (Join-Path $Dir "status-$h.json")
    if ($sp) { Log "The $h helper from an earlier run (process $sp) had stopped responding; stopping it."; Kill-Tree $sp; $killed = $true }
  }
  $hm.Dispose()
}
if ($killed) {
  Start-Sleep -Seconds 3
  try { $rel = Api '/api/pc/release' @{}; Log "  Handed back $($rel.released) unfinished item(s) to make again." } catch {}
}

$helpersOk = $true
foreach ($h in @('reels', 'posts')) {
  try {
    Start-Process powershell.exe -WindowStyle Hidden -ArgumentList ("-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Me`" -Part $h")
  } catch { $helpersOk = $false; Log "Couldn't start the $h helper ($($_.Exception.Message)); making them here first." }
}
if (-not $helpersOk) { Reel-Work '' }

# ---------- make audio ----------
$made = 0
# 1.9.2: keep going until the list is empty or the manager's limit is reached, but don't start a new sermon after
# 3.5 hours: Task Scheduler ends a run at 4 hours, and the next hourly start carries on.
$audioStart = Get-Date
for ($n = 0; $n -lt $limit; $n++) {
  if (((Get-Date) - $audioStart).TotalMinutes -ge 210) { Log 'This run has gone 3.5 hours; the next run carries on.'; break }
  try { $r = Api '/api/audio/next' @{ version = $Version; tools = "yt-dlp $ytv" } }
  catch { Log ('Could not ask for the next sermon: ' + (ApiError $_)); break }
  $job = $r.job
  if (-not $job) { break }

  $work = Join-Path ([IO.Path]::GetTempPath()) ('tnbc-audio-' + $job.id)
  $stage = 'starting'
  $stopAfter = $false
  if ($job.type -eq 'words') {
    # 1.7.0: a transcript for a sermon whose audio was made before (a few seconds; no download)
    try {
      if (Test-Path $work) { Remove-Item $work -Recurse -Force }
      New-Item -ItemType Directory -Path $work | Out-Null
      Log "Transcript for: $($job.title): $(Send-Words $job.id $work)"
    } catch { Log "  Transcript problem: $($_.Exception.Message)" }
    finally { if (Test-Path $work) { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue } }
    continue
  }
  try {
    if (Test-Path $work) { Remove-Item $work -Recurse -Force }
    New-Item -ItemType Directory -Path $work | Out-Null
    Log "Working on: $($job.title)"

    # 1. audio only from YouTube
    $stage = 'download'
    $dl = Run-Tool 'yt-dlp.exe' @(
      '-f', 'bestaudio[ext=m4a]/bestaudio/best', '--no-playlist', '--no-progress', '--no-part',
      '--retries', '20', '--fragment-retries', '20', '--retry-sleep', '5', '--socket-timeout', '30',
      '-o', (Join-Path $work 'source.%(ext)s'), ('https://www.youtube.com/watch?v=' + $job.id))
    $src = Get-ChildItem -Path $work -Filter 'source.*' | Select-Object -First 1
    if ($dl.code -ne 0 -or -not $src) {
      $stopAfter = $true  # if YouTube is blocking downloads, the next ones would fail too
      throw ('YouTube download failed: ' + (Last-Line $dl.err))
    }

    # 2. where the sermon starts and ends
    $stage = 'trim'
    $probe = Run-Tool 'ffprobe.exe' @('-v', 'error', '-show_entries', 'format=duration', '-of', 'default=nw=1:nk=1', $src.FullName)
    $total = Num ($probe.out.Trim())
    $start = 0.0
    $end = $total
    $how = 'silence only'
    if ($null -eq $job.start -or $null -eq $job.end) {
      # whole-service recordings: keep only the sermon
      $pcm = Join-Path $work 'pcm.raw'
      $pc = Run-Tool 'ffmpeg.exe' @('-hide_banner', '-nostats', '-y', '-i', $src.FullName, '-ac', '1', '-ar', '8000', '-f', 's16le', $pcm)
      $found = $null
      if ($pc.code -eq 0) { try { $found = [SermonFinder]::Find($pcm, 8000) } catch { Log "  Couldn't look for the sermon: $($_.Exception.Message)" } }
      Remove-Item $pcm -Force -ErrorAction SilentlyContinue
      if ($found -and $found[0] -lt 0) {
        throw "The YouTube audio has no sound (silent the whole way through). Check the video on YouTube; nothing was published."
      }
      if ($found) {
        $start = [Math]::Max(0, $found[0])  # 1.9.14: the finder's times already include the small margins
        $end = [Math]::Min($total, $found[1])
        $how = 'sermon found'
      } else {
        $sd = Run-Tool 'ffmpeg.exe' @('-hide_banner', '-nostats', '-i', $src.FullName, '-af', 'silencedetect=noise=-45dB:d=3', '-f', 'null', '-')
        $starts = @([regex]::Matches($sd.err, 'silence_start: ([\d.]+)') | ForEach-Object { Num $_.Groups[1].Value })
        $ends = @([regex]::Matches($sd.err, 'silence_end: ([\d.]+)') | ForEach-Object { Num $_.Groups[1].Value })
        # dead air right at the start
        if ($starts.Count -and $ends.Count -and $starts[0] -lt 1) { $start = [Math]::Max(0, $ends[0] - 1) }
        # dead air that runs to the very end
        if ($starts.Count) {
          $trailing = ($starts.Count -gt $ends.Count) -or ($ends.Count -and $ends[-1] -ge $total - 1)
          if ($trailing -and $starts[-1] -gt $start + 60) { $end = [Math]::Min($total, $starts[-1] + 1.5) }
        }
      }
    } else { $how = 'trim times from the admin page' }
    if ($null -ne $job.start) { $start = [double]$job.start }
    if ($null -ne $job.end) { $end = [Math]::Min($total, [double]$job.end) }
    if ($end - $start -lt 30 -and $null -eq $job.start -and $null -eq $job.end) { $start = 0; $end = $total }  # safety: never cut a sermon to nothing
    if ($end -le $start) { throw "The trim times leave nothing (start $(Str $start)s, end $(Str $end)s). Fix them on the admin page." }

    # Artwork for the MP3: the series thumbnail (or the church cover), placed on a square background
    $artFile = Join-Path $work 'art.jpg'
    $haveArt = $false
    foreach ($u in @($job.art, $job.artFallback)) {
      if (-not $u -or $haveArt) { continue }
      try { Invoke-WebRequest -Uri $u -OutFile $artFile -TimeoutSec 60 -UseBasicParsing; $haveArt = (Get-Item $artFile).Length -gt 2000 } catch {}
    }

    # 3. MP3: mono 64 kbps (good for speech, ~30 MB an hour), volume evened out, title and series inside the file
    $stage = 'convert'
    $out = Join-Path $work 'sermon.mp3'
    $artArgs = @()
    if ($haveArt) {
      $artArgs = @('-i', $artFile, '-map', '0:a', '-map', '1:v', '-c:v', 'mjpeg', '-q:v', '3',
        '-vf', 'scale=1000:1000:force_original_aspect_ratio=decrease,pad=1000:1000:(ow-iw)/2:(oh-ih)/2:color=0x13233a',
        '-disposition:v:0', 'attached_pic', '-metadata:s:v', 'title=Album cover', '-metadata:s:v', 'comment=Cover (front)')
    }
    $enc = Run-Tool 'ffmpeg.exe' (@(
      '-hide_banner', '-nostats', '-y', '-ss', (Str $start), '-to', (Str $end), '-i', $src.FullName) + $artArgs + @(
      '-af', 'loudnorm=I=-19:TP=-1.5:LRA=11', '-ac', '1', '-ar', '44100', '-c:a', 'libmp3lame', '-b:a', '64k',
      '-id3v2_version', '3', '-write_xing', '1',
      '-metadata', ('title=' + $job.title), '-metadata', ('artist=' + $job.artist), '-metadata', ('album_artist=' + $job.artist),
      '-metadata', ('album=' + $job.album), '-metadata', ('date=' + ([string]$job.date + '    ').Substring(0, 4).Trim()),
      '-metadata', ('comment=' + $job.comment), '-metadata', 'genre=Sermon', $out))
    if ($enc.code -ne 0 -or -not (Test-Path $out) -or (Get-Item $out).Length -lt 20000) {
      throw ('Converting to MP3 failed: ' + (Last-Line $enc.err))
    }
    # A copy under the video's own title, in case anyone opens the working folder
    $named = Join-Path $work $job.filename
    try { Copy-Item $out $named -ErrorAction SilentlyContinue } catch {}

    # 4. send it
    $stage = 'upload'
    $q = 'id=' + $job.id + '&duration=' + (Str ($end - $start)) + '&start=' + (Str $start) + '&end=' + (Str $end)
    # a short internet drop shouldn't waste the work: try the upload up to 5 times, waiting longer each time
    for ($try = 1; ; $try++) {
      try {
        $res = Invoke-WebRequest -Method Put -Uri ($Server + '/api/audio/upload?' + $q) -InFile $out -ContentType 'audio/mpeg' `
          -Headers @{ Authorization = "Bearer $Code" } -TimeoutSec 1800 -UseBasicParsing
        break
      } catch {
        $why = ApiError $_
        $httpStatus = 0; try { $httpStatus = [int]$_.Exception.Response.StatusCode } catch {}
        if ($try -ge 5 -or ($httpStatus -ge 400 -and $httpStatus -lt 500)) { throw }
        Log "  Upload didn't go through ($why); trying again in $(30 * $try) seconds..."
        Start-Sleep -Seconds (30 * $try)
      }
    }
    $mb = [Math]::Round((Get-Item $out).Length / 1MB, 1)
    $mins = [Math]::Round(($end - $start) / 60)
    Log "  Done: $mins min, $mb MB. Kept $(Clock $start) to $(Clock $end) of the video ($how)."
    $made++
    if ($job.words) { try { Log "  $(Send-Words $job.id $work)" } catch { Log "  Transcript problem: $($_.Exception.Message)" } }
  } catch {
    $msg = if ($stage -eq 'upload') { ApiError $_ } else { $_.Exception.Message }
    Log "  Problem ($stage): $msg"
    # 1.9.3: no internet isn't this sermon's fault, so it doesn't count as one of its tries
    if ($msg -match $NoInternet) { $stopAfter = $true }
    else { try { Api '/api/audio/fail' @{ id = $job.id; error = "$stage`: $msg" } | Out-Null } catch {} }
    if ($stopAfter) { Log '  Stopping for now; will try again next hour.'; break }
  } finally {
    if (Test-Path $work) { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }
  }
}
if ($made -or $Show) { Log "Finished: $made sermon(s) made this time." }
$parts = @()
if ($St.audio) { $parts += "$($St.audio) sermon(s)" }
if ($St.reels) { $parts += "$($St.reels) reel(s) or post(s)" }
$St.summary = if ($parts.Count) { 'made ' + ($parts -join ' and ') } else { 'nothing waiting' }
$St.state = 'done'; $St.current = $null; $St.finishedAt = (Get-Date -Format o)
Save-Status
$mutex.ReleaseMutex()
# SermonAudioEnd (marks a complete download of this file)
