#
#    DSH one-click launcher (local machine build)
#
#    Purpose: Start the dsh web service in the foreground (default http://127.0.0.1:3080).
#    Browser handling is delegated to dsh itself -- it opens the token-bearing URL on
#    startup (printed in logs). This script does NOT spawn a second browser process,
#    preventing double-opening.
#
#    Changes vs. the copy pulled from the old machine:
#      * node no longer depends on an external environment: first probe PATH for node;
#        if not v24, prepend NodeHome to PATH and probe again. This ensures Explorer
#        double-clicks, terminal runs, and IDE runs all hit the same node binary --
#        native modules are compiled against the v24 ABI and crash immediately on
#        other major versions with NODE_MODULE_VERSION mismatch.
#      * Missing preflight scripts are now only logged as skipped; startup no longer
#        aborts mid-way.
#      * Preflight repairs are summarized on output (max 5 items each); zero noise
#        when nothing is fixed.
#      * Added -NoSelfCheck / -NoBrowser / -NoPause / -DshRoot / -NodeHome / -WebPort
#        switches for troubleshooting.
#      * Automatic orphan cleanup before startup: DSH plugins often run background or
#        daemon logic; when the PowerShell window that launched them closes, node
#        detaches as a windowless orphan process that continues holding the port.
#        The next double-click collides with EADDRINUSE, producing
#        "2 required plugins did not activate" plus a long chain of
#        "waiting for services" -- this is a cascading symptom, not 17 independent
#        plugin failures. See the "Port pre-check" section below.
#
#    All output goes to this window; on unexpected exit the script pauses so the
#    window does not flash away before the error can be read.
#>
[CmdletBinding()]
param(
    [string]$DshRoot  = '',
    [string]$NodeHome = '',
    [int]$WebPort     = 3080,
    [switch]$NoSelfCheck,
    [switch]$NoBrowser,
    [switch]$NoPause,
    [switch]$SessionKitMemory,
    # Policy when $WebPort is already in use; default KillOrphan (auto-kill orphans,
    # prompt for live instances):
    #   OrphanOnly -- kill only windowless orphans; prompt before touching a live
    #                 instance with a parent window (default)
    #   KillAll    -- kill everything unconditionally (use when you know nothing
    #                 else is listening; saves one prompt)
    #   Ask        -- report only; do NOT kill anything
    #   None       -- skip the check entirely; let the collision happen
    [ValidateSet('OrphanOnly', 'KillAll', 'Ask', 'None')]
    [string]$PortConflict = 'OrphanOnly',
    # Keep child processes (auto-memory semantic-js-worker etc.) of the orphan
    # instance when cleaning up. By default we kill the whole tree.
    [switch]$KeepOrphanChildren
)

# $PSScriptRoot is EMPTY inside a param default when this script is started with
# `powershell -File` under Windows PowerShell 5.1 (CmdletBinding scripts bind
# parameters before $PSScriptRoot/$PSCommandPath are populated; it works with
# pwsh 7 or when the script is invoked with &). Resolve it here instead, so the
# documented daily start command works on PS 5.1 too.
if ([string]::IsNullOrWhiteSpace($DshRoot)) {
    $DshRoot = $PSScriptRoot
}

# dsh-session-kit and dsh-auto-memory both register a tool named "memory_read"; DSH
# throws "tool \"memory_read\" is already registered" on collision. Memory tools
# are disabled in session-kit by default, so dsh-auto-memory remains the sole
# provider while session-kit's tasks / sidebar / memory panel stay intact.
# Pass -SessionKitMemory to re-enable both sides (the collision will return).
if (-not $SessionKitMemory) {
    $env:DSH_SESSION_KIT_MEMORY_TOOLS = '0'
} else {
    Remove-Item Env:\DSH_SESSION_KIT_MEMORY_TOOLS -ErrorAction SilentlyContinue
    Write-Host '  [note] -SessionKitMemory: session-kit and auto-memory memory_read will collide' -ForegroundColor Yellow
}

Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $OutputEncoding = [System.Text.Encoding]::UTF8
} catch { }

$ErrorActionPreference = 'Continue'

function Exit-WithError {
    param([string]$Message)
    Write-Host ''
    Write-Host "[DSH] $Message" -ForegroundColor Red
    if (-not $NoPause) {
        Write-Host 'Press Enter to close the window.' -ForegroundColor Yellow
        [void](Read-Host)
    }
    exit 1
}

function Get-NodeVersion {
    $nodeCommand = Get-Command node -ErrorAction SilentlyContinue
    if ($null -eq $nodeCommand) { return $null }
    try { return ((& node --version) 2>$null) } catch { return $null }
}

# ------------------------------------------------------------ 1) Node environment ---
Write-Host '[DSH] Checking Node environment' -ForegroundColor Cyan
$nodeVersion = Get-NodeVersion
# $NodeHome 缺省为空串：空串做 Join-Path 会抛 "Cannot bind argument to parameter 'Path'"
# （ParameterBindingException），虽不致命但会污染 stderr、被误判成启动失败。先判空再拼。
if ([string]::IsNullOrWhiteSpace($NodeHome)) {
    $nodeHomeCandidate = $null
} else {
    $nodeHomeCandidate = Join-Path $NodeHome 'node.exe'
}
if ($nodeVersion -notmatch '^v24\.' -and $nodeHomeCandidate -and (Test-Path -LiteralPath $nodeHomeCandidate)) {
    $env:PATH = $NodeHome + ';' + $env:PATH
    $nodeVersion = Get-NodeVersion
    if ($nodeVersion -match '^v24\.') {
        Write-Host ("  Switched to node {1} from {0}" -f $NodeHome, $nodeVersion) -ForegroundColor Yellow
    }
}
if (-not $nodeVersion) {
    Exit-WithError "node not found. Install Node.js v24.x to $NodeHome (or pass -NodeHome to point at your install) and double-click again."
}
Write-Host ("  node {0} <- {1}" -f $nodeVersion, (Get-Command node).Source) -ForegroundColor Green
if ($nodeVersion -notmatch '^v24\.') {
    Write-Host '  [!!] Not v24.x: native modules are compiled for the v24 ABI; a mismatch may crash on startup.' -ForegroundColor Yellow
}

# ------------------------------------------------------------ 2) Workspace check ---
if (-not (Test-Path -LiteralPath $DshRoot)) {
    Exit-WithError "Workspace does not exist: $DshRoot (override with -DshRoot if needed)."
}
$dshLauncher = Join-Path $DshRoot 'node_modules\.bin\dsh.cmd'
if (-not (Test-Path -LiteralPath $dshLauncher)) {
    Exit-WithError "Launcher not found: $dshLauncher (dependencies are missing; run 'npm i' in $DshRoot first)."
}
Set-Location -LiteralPath $DshRoot
Write-Host ("  Workspace {0}" -f $DshRoot) -ForegroundColor Green

# --------------------------------------------- 3) Port pre-check (orphan cleanup) ---
# Background: DSH plugins often run background or daemon logic (auto-memory worker,
# various sidecars). When the PowerShell window that launched them closes, node
# detaches as a windowless orphan process that continues holding the port.
# Next double-click -> EADDRINUSE -> webserver(required) never starts ->
# "2 required plugins did not activate" + 17 plugins stuck waiting for services.
# The long tail is a cascading symptom, not 17 independent failures -- do not
# debug them one by one.
#
# Criterion: inspect the occupier's parent process. Parent still alive = a user has
# a window open (live instance; do NOT kill by default). Parent PID no longer
# resolves = the original window was closed long ago (orphan; safe to auto-clean).
function Get-PortOwner {
    param([int]$Port)
    try {
        $rows = & netstat.exe -ano -p TCP 2>$null
        if ($LASTEXITCODE -ne 0) { return $null }
    } catch { return $null }
    if (-not $rows) { return $null }
    # Match LISTENING rows whose local address is exactly 127.0.0.1:<Port>,
    # 0.0.0.0:<Port>, or [::]:<Port>.
    $pattern = '^\s*TCP\s+(?:127\.0\.0\.1|0\.0\.0\.0|\[::\]|::):{0}\s+\S+\s+LISTENING\s+(\d+)\s*$' -f $Port
    foreach ($row in $rows) {
        if ($row -match $pattern) {
            return [pscustomobject]@{ Port = $Port; Pid = [int]$Matches[1] }
        }
    }
    return $null
}

function Get-ProcessInfo {
    param([int]$Pid_)
    try { return Get-CimInstance Win32_Process -Filter "ProcessId=$Pid_" -ErrorAction Stop }
    catch { return $null }
}

# Orphan test: parent process cannot be found -> the window that started this
# instance is gone; the process is running unattended in the background. Killing
# it will not interrupt any user work.
function Test-IsOrphanProcess {
    param([int]$Pid_)
    $proc = Get-ProcessInfo -Pid_ $Pid_
    if ($null -eq $proc) { return $true }
    $parentPid = [int]$proc.ParentProcessId
    if ($parentPid -le 0) { return $true }
    if ($null -eq (Get-ProcessInfo -Pid_ $parentPid)) { return $true }
    return $false
}

function Format-ProcessAge {
    param([int]$Pid_)
    $proc = Get-ProcessInfo -Pid_ $Pid_
    if ($null -eq $proc -or $null -eq $proc.CreationDate) { return 'unknown' }
    $age = (Get-Date) - $proc.CreationDate
    if ($age.TotalHours -ge 1) {
        return ('{0:N1} h ago' -f $age.TotalHours)
    }
    if ($age.TotalMinutes -ge 1) {
        return ('{0:N0} min ago' -f $age.TotalMinutes)
    }
    return ('{0:N0} s ago' -f $age.TotalSeconds)
}

function Stop-OccupierTree {
    # Kill the whole subtree, not just the root. Orphan roots usually have
    # auto-memory semantic-js-worker children; if only the root dies the worker
    # may be re-spawned or left holding another port.
    param([int]$RootPid, [switch]$KeepChildren)
    $stopped = New-Object System.Collections.ArrayList
    [void]$stopped.Add($RootPid)
    if (-not $KeepChildren) {
        $children = Get-CimInstance Win32_Process -Filter "ParentProcessId=$RootPid" -ErrorAction SilentlyContinue
        foreach ($child in @($children)) {
            if ($null -eq $child) { continue }
            # Collect grandchildren too.
            $grandChildren = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($child.ProcessId)" -ErrorAction SilentlyContinue
            foreach ($grand in @($grandChildren)) {
                if ($null -ne $grand) { [void]$stopped.Add([int]$grand.ProcessId) }
            }
            [void]$stopped.Add([int]$child.ProcessId)
        }
    }
    # Children before parent; otherwise the parent may respawn them on exit.
    $ordered = @($stopped | Sort-Object -Descending -Unique)
    $ok = 0
    foreach ($pid_ in $ordered) {
        if ($null -eq (Get-Process -Id $pid_ -ErrorAction SilentlyContinue)) { continue }
        try {
            # Graceful stop first, giving node a chance to clean up. If it
            # refuses, we escalate. Do NOT use $proc.WaitForExit() -- if the
            # process exits between Get-Process and Stop-Process, WaitForExit
            # throws InvalidOperationException and we would miscount a
            # successful termination as a failure ($ok would not increment).
            Stop-Process -Id $pid_ -ErrorAction Stop
        } catch {
            # Exception usually means the process exited on its own;
            # semantically equivalent to "terminated".
        }
        # Poll briefly to confirm exit; escalate to force if it lingers.
        $gone = $false
        for ($wait = 0; $wait -lt 15; $wait++) {
            if ($null -eq (Get-Process -Id $pid_ -ErrorAction SilentlyContinue)) { $gone = $true; break }
            Start-Sleep -Milliseconds 200
        }
        if (-not $gone) {
            try {
                Stop-Process -Id $pid_ -Force -ErrorAction Stop
                Start-Sleep -Milliseconds 300
                $gone = $null -eq (Get-Process -Id $pid_ -ErrorAction SilentlyContinue)
            } catch { }
        }
        if ($gone) { $ok++ }
    }
    return $ok
}

# Releasing a socket takes time (node's shutdown is not instant); wait up to 8 s.
function Wait-PortReleased {
    param([int]$Port, [int]$TimeoutSec = 8)
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        if ($null -eq (Get-PortOwner -Port $Port)) { return $true }
        Start-Sleep -Milliseconds 400
    }
    return $null -eq (Get-PortOwner -Port $Port)
}

function Resolve-PortConflict {
    param([int]$Port)
    $owner = Get-PortOwner -Port $Port
    if ($null -eq $owner) { return $true }   # port already free; nothing to do

    $ownerPid = $owner.Pid
    $proc = Get-ProcessInfo -Pid_ $ownerPid
    $isOrphan = Test-IsOrphanProcess -Pid_ $ownerPid
    $age = Format-ProcessAge -Pid_ $ownerPid

    Write-Host ''
    Write-Host ("[DSH] Port {0} is already in use (PID {1}, started {2})" -f $Port, $ownerPid, $age) -ForegroundColor Yellow
    if ($null -ne $proc -and $proc.CommandLine) {
        $cmd = $proc.CommandLine
        if ($cmd.Length -gt 110) { $cmd = $cmd.Substring(0, 110) + '...' }
        Write-Host ("       {0}" -f $cmd) -ForegroundColor DarkGray
    }

    # Is it one of ours? Only treat it as DSH if the command line mentions dsh's
    # bin.js. Do not accidentally kill unrelated services.
    $isDshProcess = $null -ne $proc -and $proc.CommandLine -and
        $proc.CommandLine -match 'dsh' -and $proc.CommandLine -match 'bin\.js'
    if (-not $isDshProcess) {
        Write-Host '       [!!] Occupier is NOT a DSH process; not touching it. Confirm what it is first.' -ForegroundColor Red
        return $false
    }

    if ($isOrphan) {
        Write-Host '       Verdict: orphan (its parent window is gone) -> auto-cleanup' -ForegroundColor Green
        if ($PortConflict -eq 'Ask') {
            Write-Host '       (-PortConflict Ask: report only, no action)' -ForegroundColor DarkYellow
            return $false
        }
    } else {
        $parentPid = [int]$proc.ParentProcessId
        Write-Host ("       Verdict: live instance, parent PID {0} still alive (someone has it open)" -f $parentPid) -ForegroundColor Yellow
        if ($PortConflict -eq 'OrphanOnly') {
            Write-Host '       A session may still be running.' -ForegroundColor Yellow
            Write-Host '       Force-kill it and restart? (y/N)' -ForegroundColor Yellow
            if ($NoPause) {
                Write-Host '       -NoPause set; cannot prompt -> abort cleanup and exit.' -ForegroundColor Red
                return $false
            }
            $answer = Read-Host '       '
            if ($answer -notmatch '^[yY]') {
                Write-Host '       Keeping existing instance and exiting (it is already serving on http://127.0.0.1:{0})' -f $Port -ForegroundColor Green
                return $false
            }
        }
    }

    Write-Host '       Terminating...' -ForegroundColor Cyan
    $killed = Stop-OccupierTree -RootPid $ownerPid -KeepChildren:$KeepOrphanChildren
    Write-Host ("       Terminated {0} processes" -f $killed) -ForegroundColor Green

    if (Wait-PortReleased -Port $Port) {
        Write-Host ("       Port {0} released" -f $Port) -ForegroundColor Green
        return $true
    }

    Write-Host ("       [!!] Port {0} still not released; another process may have grabbed it. Run: netstat -ano | findstr :{0}" -f $Port, $Port) -ForegroundColor Red
    return $false
}

if ($PortConflict -ne 'None') {
    if (-not (Resolve-PortConflict -Port $WebPort)) {
        Exit-WithError "Port $WebPort could not be freed; dsh web cannot start. If the old instance is expendable, re-run with -PortConflict KillAll."
    }
} else {
    Write-Host '  Port pre-check skipped (-PortConflict None)' -ForegroundColor DarkGray
}

# ----------------------------- 4) Startup preflight (missing scripts = skip, no aborts) ---
if (-not $NoSelfCheck) {
    $checks = @(
        # RETIRED 2026-12-07: DSH-fix-liangshen-lever-state.ps1 removed entirely.
        # The dsh-liangshen plugin is no longer installed (absent from profile
        # dependencies, dsh.profile.bundles and node_modules), so the script had
        # no target and only ever reported a skip. File deleted from the repo.
        # Prerequisite: profile node_modules is the install tree for every plugin.
        # After migration or disk changes, pnpm hard links can break, resolving
        # to the old machine's paths; symptom is 20+ bundles all "skipping /
        # cannot resolve". Detection criteria:
        #   1) node_modules missing  2) .modules.yaml missing  3) < 20 top-level
        #      dirs (hoisted linker normally yields 100+). On damage: rename as
        #      backup, then pnpm install --prefer-offline to rebuild.
        # Encoding repair MUST run before every other script: a duplicated BOM makes a
        # .ps1 unparsable under PS5.1 (the second U+FEFF breaks <# / param), so any
        # script checked before this one would fail to even load. Idempotent.
        @{ File = 'DSH-fix-plugin-script-encoding.ps1'; Label = 'plugin .ps1 UTF-8 BOM repair' },
        # MUST be first among the fix scripts -- all subsequent fix scripts
        # (shadowed-deps, session-kit-memory, etc.) depend on profile node_modules
        # already existing.
        @{ File = 'DSH-fix-profile-node-modules.ps1'; Label = 'profile node_modules health (auto-rebuild broken hard links after migration)' },
        @{ File = 'DSH-fix-profile-shadowed-deps.ps1'; Label = 'profile physical copies -> junction' },
        # Idempotent: zero change when already patched. pnpm upgrades overwrite
        # plugins wholesale and wipe the patch, so we re-apply it every launch.
        # This is exactly why the previous fault kept recurring.
        @{ File = 'DSH-fix-session-kit-memory.ps1'; Label = 'session-kit memory-tools disabled (avoid collision with auto-memory)' },
        # ⚠ ORDER MATTERS (2026-12-11 clean-clone Bug 1): kernel patches MUST run
        # BEFORE DSH-fix-compaction-settings.ps1.
        # Reason: both edit the SAME compaction-basic constructor:
        #   - patch-agent-loop.mjs `p4-breaker-fields` anchors on the pristine text
        #       this.config = resolveConfig(config);
        #       if (this.config.auto) this._registerAutomaticCompaction();
        #     and inserts the breaker fields between them.
        #   - DSH-fix-compaction-settings.ps1 rewrites that constructor into a
        #     `Object.defineProperty(this, "config", { get ... })` form, which
        #     REMOVES the `this.config = resolveConfig(config);` line entirely.
        # So compaction-settings-first makes the P4 anchor match 0 times →
        # "ANCHOR DRIFT ... p4-breaker-fields: find matched 0 time(s)" on 5 copies,
        # and the silent-turn-end breaker silently never lands. This was invisible
        # on the build machine only because a committed patch ledger short-circuited
        # it to "already patched"; 78922be moved the ledger out of the repo, so a
        # clean machine must really apply it and the conflict surfaced.
        # Ordering kernel-first is proven safe: P4 lands on the pristine anchor, then
        # the volatile rewrite layers on top, and both markers coexist (p4=True
        # volatile=True). DSH-fix-kernel-patches.ps1 entry lives further down.
        # Idempotent. Exposes dsh-compaction-basic's tunable knobs in the Settings page:
        # patches the pnpm-store copy's Config schema with .volatile() (wiped by every
        # pnpm install / DSH upgrade) and keeps the dsh-compaction-settings plugin mounted
        # in the profile. Without this, compaction thresholds are hardcoded defaults and
        # the model can hit native forced compaction before the soft prompt is honored.
        # (see the ORDER MATTERS note below — it must come AFTER kernel-patches)
        # @{ File = 'DSH-fix-compaction-settings.ps1'; ... } MOVED: runs after
        # DSH-fix-kernel-patches.ps1 below, see the note there.
        # RETIRED 2026-12-07: DSH-fix-session-kit-route-guard.ps1 removed entirely.
        # It existed because the running host was believed to be 0.2.0-rc.2, whose
        # OperatorPeer lacked `principal`, making peer.principal?.kind always
        # undefined -> every plugin route 403. The host actually in use is
        # 0.2.2-rc.5, and dsh-client-connection/lib/index.js:670 already takes
        # options.principal while :714 pins browserPeer to { kind: "owner" } --
        # the 403 scenario cannot occur, so the patch has neither anchor nor
        # purpose. File deleted from the repo.
        # Long-session window capping moved OUT of the kernel: it is now the
        # dsh-session-window plugin (https://github.com/JiewiW/dsh-session-window),
        # installed via `dsh plugin --profile web add github:JiewiW/dsh-session-window`.
        # Rationale: the old kernel patch had to be re-applied on every launch and
        # silently dropped whenever pnpm upgraded the package (anchor mismatch),
        # which is exactly when long sessions got slow again. The plugin wraps the
        # session event source at runtime instead, so upgrades cannot break it.
        # Do NOT re-add a kernel patch for this: two trimmers would fight.
        # Idempotent: zero change when no residue. Removes plaintext .jsonl
        # leftovers (opposite of the backend's zstd compression) from the
        # session root -- these cause workspaceRegistry whole-tree init to fail
        # with encodingMismatch, dragging session-controller / workspace-controller
        # / ui-deliverables / session-kit / fusion-board into pending together.
        # We quarantine (not delete): move to <DshRoot>\backup\session-encoding-strays
        # with a manifest; -Restore to undo.
        @{ File = 'DSH-fix-session-encoding-strays.ps1'; Label = 'session-root encoding stray quarantine (prevents whole-tree workspace init failure)' },
        # Idempotent. Patches the composer leading-placeholder token split
        # style. pnpm upgrades wipe it wholesale. Skipping causes: "/command
        # placeholder -> click elsewhere to blur -> retype" triggers Lexical
        # normalization loops exceeding 99 iterations, throwing error #14; the
        # input box thereafter only displays but does not accept input, Backspace
        # only moves the cursor without deleting, and a page reload is required.
        # RETIRED 2026-11-27: host 0.2.2 rewrote the composer -- placeholders are
        # now a plain HTML placeholder attribute (no claim-token split), so the
        # Lexical error #14 loop mechanism no longer exists and the old anchor
        # cannot match. Keep patch-claim-split-tail-style.ps1 for old installs,
        # but do not run it here (it would only report anchor drift).
        # Idempotent: zero change when no debris. Cleans dsh-auto-memory
        # config-lock.js lock leftovers: .lock.acquire is a "grab gate" that
        # normally lives only milliseconds and has no deadlock reclaimer
        # upstream. A force-killed process leaves the gate file behind ->
        # tryAcquire EEXIST -> every config read/write waits 10 s and throws
        # config-lock-timeout -> fills the browser's 6 per-origin connections ->
        # side-coder file list, model switch, reasoning level, plugin page all
        # queue for tens of seconds. Running this at preflight (after the old
        # instance is gone) also races against "the old instance exiting and
        # leaving the gate file" edge cases.
        @{ File = 'DSH-fix-stale-locks.ps1'; Label = 'auto-memory stale lock cleanup (residue causes 10 s stalls and side-coder failure)' },
        # Idempotent. Fixes two independent bugs in dsh-agent-loop kernel +
        # adds production-grade TypeError stack logging to disk.
        # Bug A: abortedCancelCause() -- switch(cause.kind) throws TypeError
        # when signal.reason=undefined.
        # Bug B: preStep() decision.kind has no guard; agent/pre-step waterfall
        # exceptions leave decision=undefined and it blows up.
        # Telemetry: turn() catch block logs full stack/turn/step/target/signal
        # to <DSH_ROOT>\logs\kind-warning-*.log when TypeError message contains
        # "reading 'kind'", so similar failures can be inspected after the fact
        # without staring at live stdout.
        @{ File = 'tools/patch-kernel-kind-guards.ps1'; Label = 'kernel .kind safety guards (abortedCancelCause + preStep decision + TypeError disk log)' },
        # RETIRED 2026-11-27: host 0.2.2 removed soft-cut from dsh-agent-loop
        # entirely (no decideSoftCutBudget / shouldShortCircuitSoftCut /
        # phase.abortTurn). "Unlimited soft cut" is the new upstream behavior, so
        # DSH-fix-softcut-unlimited.ps1 and DSH-restore-softcut-unlimited.ps1 no
        # longer have anchors (they only produced ANCHOR DRIFT noise). Both
        # scripts are kept on disk for old installs but are not run here.
        # Idempotent. Kernel patches still worth re-applying every launch:
        #   a) patch-agent-loop.mjs apply -- P6 blocked-reason (+ compaction
        #      breaker); the P4/P5 soft-cut blocks are auto-skipped on new
        #      kernels by the tool's selectPatchPlan().
        # 2026-11-27: patch-session-append-ignorable.mjs and
        # patch-session-format-unknown-events.mjs are retired -- dsh-session
        # 0.2.2 supports SessionEvent.ignorable natively and the
        # dsh-session-format* packages no longer exist. pnpm install/upgrade
        # still overwrites node_modules wholesale, so this wrapper still runs
        # every launch.
        # ⚠ ORDER MATTERS (2026-12-11 clean-clone Bug 1) — this MUST stay ABOVE
        # DSH-fix-compaction-settings.ps1: patch-agent-loop.mjs `p4-breaker-fields`
        # anchors on the pristine `this.config = resolveConfig(config);` line of the
        # compaction-basic constructor, which the volatile rewrite (compaction-settings)
        # deletes. Kernel-first lets both coexist; the reverse order is permanent
        # ANCHOR DRIFT on 5 copies and the silent-turn-end breaker never lands.
        @{ File = 'DSH-fix-kernel-patches.ps1'; Label = 'kernel P6 blocked-reason + compaction breaker (prevents silent turn ends)' },
        # 2026-12-11 第二轮报告 Bug 3：dsh-gitbash-shell 在同一 ready 钩子里并发两个 profile
        # 写入（terminal 采纳 + global PTC SDK），锁目标同为 <profile>/package.json，而
        # atomic-write 的 DEFAULT_LOCK_WAIT_MS=2000 且指数退避，约 1.3 秒就耗尽 → 抢输方抛
        # "timed out waiting for the writer lock"，异常被吞成一行 warning，terminal bundle
        # 采纳静默失败（cordis.patch.yml 的 mtime 停在 bootstrap 时刻）。
        # 幂等；上游修好后自动判 UPSTREAM-FIXED 跳过。
        @{ File = 'DSH-fix-gitbash-shell-lock.ps1'; Label = 'gitbash-shell profile write lock contention (serialise terminal adoption + global PTC)' },
        # Idempotent. Exposes dsh-compaction-basic's tunable knobs in the Settings page:
        # patches the pnpm-store copy's Config schema with .volatile() (wiped by every
        # pnpm install / DSH upgrade) and keeps the dsh-compaction-settings plugin mounted
        # in the profile. Without this, compaction thresholds are hardcoded defaults and
        # the model can hit native forced compaction before the soft prompt is honored.
        # MUST run AFTER DSH-fix-kernel-patches.ps1 (see the ORDER MATTERS note above).
        @{ File = 'DSH-fix-compaction-settings.ps1'; Label = 'compaction knobs exposed in Settings (volatile schema + settings plugin)' },
        # Idempotent. Two remaining local patches (2026-11-05 trimmed from 9:
        # the 7 derive-watcher ones are already fixed upstream):
        #   a) governor-banner-stdout -- dsh-step-governor's startup banner goes
        #      to stderr (console.warn); PowerShell's 2>&1 renders it as a red
        #      NativeCommandError line that looks like a startup failure.
        #   b) terminal-shell-gitbash-path -- the sidebar terminal shell path
        #      must point at the real Git Bash (D:/Git/bin/bash.exe).
        # Both live in files pnpm upgrades overwrite wholesale, so re-apply
        # every launch.
        @{ File = 'DSH-fix-derive-watcher-patches.ps1'; Label = 'governor banner stdout + sidebar terminal gitbash path (trimmed 2026-11-05)' }
    )
    foreach ($check in $checks) {
        $scriptPath = Join-Path $DshRoot $check.File
        if (-not (Test-Path -LiteralPath $scriptPath)) {
            Write-Host ("  [skip] {0}: {1} not found" -f $check.Label, $check.File) -ForegroundColor DarkYellow
            continue
        }
        try {
            # 仅对声明了 -DshRoot 的脚本传参：PS 5.1 下 param 默认值拿不到 $PSScriptRoot，
            # 这些脚本需要显式根目录才不会把补丁打到默认路径（缺陷报告 #4.1/#8）。
            # 其余脚本不接受该参数，盲传会报「未知参数」，故按参数元数据判断。
            $acceptsRoot = $false
            try { $acceptsRoot = (Get-Command $scriptPath -ErrorAction Stop).Parameters.ContainsKey('DshRoot') } catch { }
            if ($acceptsRoot) { $result = & $scriptPath -Silent -DshRoot $DshRoot }
            else { $result = & $scriptPath -Silent }
        }
        catch {
            Write-Host ("  [fail] {0}: {1}" -f $check.Label, $_.Exception.Message) -ForegroundColor Yellow
            continue
        }
        foreach ($field in @('FixedSymbolSplit', 'FixedLinks', 'FixedItems')) {
            # Do NOT write @($result.$field) directly -- when the property does
            # not exist it returns $null, and @($null) has count 1, which would
            # misreport "fixed 1 item" when nothing was fixed. Go through
            # PSObject.Properties to test field existence first.
            $property = $result.PSObject.Properties[$field]
            if ($null -eq $property) { continue }
            $items = @($property.Value)
            if ($items.Count -eq 0) { continue }
            Write-Host ("  [fixed] {0}: {1} items" -f $check.Label, $items.Count) -ForegroundColor Yellow
            foreach ($item in ($items | Select-Object -First 5)) {
                Write-Host ("         - {0}" -f $item) -ForegroundColor Yellow
            }
            if ($items.Count -gt 5) {
                Write-Host ("         ... {0} more omitted" -f ($items.Count - 5)) -ForegroundColor DarkGray
            }
        }
        # Fix scripts signal anchor mismatch by refusing to write (not throwing),
        # so we must read the Failed field separately or the failure is silently
        # swallowed. Failed accepts two shapes:
        #   a) boolean $true        -- anchor mismatch (existing script convention)
        #   b) non-empty array       -- multiple failure entries (e.g. profile-node-
        #                              modules lists details per profile)
        $failedProperty = $result.PSObject.Properties['Failed']
        if ($null -ne $failedProperty) {
            $failedVal = $failedProperty.Value
            $isBoolTrue  = ($failedVal -is [bool]) -and $failedVal -eq $true
            $isNonEmptyArr = @($failedVal).Count -gt 0 -and -not ($failedVal -is [bool])
            if ($isBoolTrue) {
                # 2026-12-11 第二轮报告 Bug 4：有的修复脚本（如 DSH-fix-kernel-patches.ps1）
                # 只返回 Failed + Detail，没有 AnchorName/AnchorHits 字段。旧版无条件读这两个
                # 属性，拼出 "anchor '' matched  times"，锚点名和命中次数都是空的，读者只能猜。
                # 这里改为：有锚点信息才打锚点，否则把 Detail 打出来（脚本已把
                # "ANCHOR DRIFT / failures=5" 之类写进 Detail）。
                $anchorNameProp = $result.PSObject.Properties['AnchorName']
                $anchorHitsProp = $result.PSObject.Properties['AnchorHits']
                $anchorName = if ($null -ne $anchorNameProp) { [string]$anchorNameProp.Value } else { '' }
                $detailProp = $result.PSObject.Properties['Detail']
                $detailText = if ($null -ne $detailProp) { [string]$detailProp.Value } else { '' }
                if (-not [string]::IsNullOrWhiteSpace($anchorName)) {
                    Write-Host ("  [fail] {0}: anchor '{1}' matched {2} times (expected 1); upstream structure may have changed, file left untouched" -f `
                        $check.Label, $anchorName, $anchorHitsProp.Value) -ForegroundColor Red
                } elseif (-not [string]::IsNullOrWhiteSpace($detailText)) {
                    Write-Host ("  [fail] {0}:" -f $check.Label) -ForegroundColor Red
                    foreach ($line in ($detailText -split "`n")) {
                        if (-not [string]::IsNullOrWhiteSpace($line)) {
                            Write-Host ("         {0}" -f $line.TrimEnd()) -ForegroundColor Red
                        }
                    }
                } else {
                    Write-Host ("  [fail] {0}: 脚本报告失败但未提供锚点或明细（上游结构可能已变化，文件未改动）" -f $check.Label) -ForegroundColor Red
                }
            } elseif ($isNonEmptyArr) {
                Write-Host ("  [fail] {0}: {1} items" -f $check.Label, @($failedVal).Count) -ForegroundColor Red
                foreach ($item in (@($failedVal) | Select-Object -First 5)) {
                    Write-Host ("         - {0}" -f $item) -ForegroundColor Red
                }
            }
        }
    }

    # Memory-attribution check: session-kit memory tools MUST stay disabled,
    # otherwise they collide with auto-memory AND break session-kit's own task
    # archive (404). Read-only here; failure does not block startup.
    $memoryCheck = Join-Path $DshRoot 'DSH-fix-session-kit-memory.ps1'
    if (Test-Path -LiteralPath $memoryCheck) {
        try {
            $memoryState = & $memoryCheck -Status
            if ($memoryState.PluginInstalled) {
                if ($memoryState.MemoryToolsDisabled) {
                    Write-Host ("  memory auto-memory {0} / session-kit {1} (session-kit memory disabled)" -f `
                        $memoryState.AutoMemoryVersion, $memoryState.SessionKitVersion) -ForegroundColor Green
                } else {
                    Write-Host ("  [!!] session-kit {0} memory tools NOT disabled; will collide with auto-memory {1} (task archive 404)" -f `
                        $memoryState.SessionKitVersion, $memoryState.AutoMemoryVersion) -ForegroundColor Red
                    Write-Host '       Patch did not stick; likely failed to re-apply after an upgrade. Check anchor hits in the [fail] lines above.' -ForegroundColor Yellow
                }
            }
        } catch {
            Write-Host ("  [skip] memory-attribution check: {0}" -f $_.Exception.Message) -ForegroundColor DarkYellow
        }
    }

    # RETIRED 2026-12-07: the session-kit route-guard check was removed together
    # with DSH-fix-session-kit-route-guard.ps1. Its premise (host 0.2.0-rc.2, no
    # peer.principal -> blanket 403) no longer holds on 0.2.2-rc.5, where
    # browserPeer is constructed with principal { kind: "owner" }.

    # Long-session window is no longer a kernel patch; it is the
    # dsh-session-window plugin (github:JiewiW/dsh-session-window). Report
    # whether that bundle is present in the active profile, since the symptom
    # of a missing plugin ("long session pages are slow") is otherwise hard to
    # connect back to a dropped install. Purely informational: a missing plugin
    # is not a startup failure.
    try {
        $profileManifest = Join-Path (Join-Path $env:USERPROFILE '.dsh\profiles\web') 'package.json'
        if (Test-Path -LiteralPath $profileManifest) {
            $profileJson = Get-Content -LiteralPath $profileManifest -Raw -Encoding UTF8 | ConvertFrom-Json
            $bundles = @($profileJson.dsh.profile.bundles)
            if ($bundles -contains 'dsh-session-window') {
                Write-Host '  long-session window: dsh-session-window plugin installed (resident cap 2MB, renderable-bytes only)' -ForegroundColor Green
            } else {
                Write-Host '  [note] long-session window: dsh-session-window plugin NOT installed; long sessions will get slow.' -ForegroundColor DarkYellow
                Write-Host '         install: dsh plugin --profile web add github:JiewiW/dsh-session-window' -ForegroundColor DarkGray
            }
        }
    } catch {
        Write-Host ("  [skip] long-session window check: {0}" -f $_.Exception.Message) -ForegroundColor DarkYellow
    }

    # Session-root encoding check: backend only understands zstd; if plaintext
    # .jsonl (a second encoding) leaks into the session directory,
    # workspaceRegistry whole-tree init fails with encodingMismatch and
    # session-controller / workspace-controller / ui-deliverables / session-kit
    # / fusion-board all hang pending together. The isolation fix (idempotent)
    # runs at the top of preflight; this is a post-check to confirm the tree
    # is actually clean; leftover residue is reported in red.
    $encodingCheck = Join-Path $DshRoot 'DSH-fix-session-encoding-strays.ps1'
    if (Test-Path -LiteralPath $encodingCheck) {
        try {
            $encState = & $encodingCheck -Status
            if ($encState.Patched) {
                Write-Host ("  session-root encoding clean (backend compression={0})" -f $encState.Compression) -ForegroundColor Green
            } else {
                Write-Host ("  [!!] {0} encoding strays in session root; workspace whole-tree init will fail. See [fixed]/[fail] above." -f $encState.StrayCount) -ForegroundColor Red
            }
        } catch {
            Write-Host ("  [skip] session-root encoding check: {0}" -f $_.Exception.Message) -ForegroundColor DarkYellow
        }
    }

    # Turn silent-blocked repair check: kernel p6-blocked-reason patch is wiped
    # wholesale by pnpm upgrades, so we re-apply it every launch (idempotent)
    # via a dedicated script and then verify governor soft-stop behavior.
    # Symptom if skipped: during long model-code search turns are intercepted by
    # pre-step and the UI vanishes with no message at all.
    $silentBlockedCheck = Join-Path $DshRoot 'DSH-fix-silent-blocked.ps1'
    if (Test-Path -LiteralPath $silentBlockedCheck) {
        try {
            $silentBlocked = & $silentBlockedCheck -Silent -DshRoot $DshRoot
            if ($silentBlocked.Failed) {
                Write-Host ("  [!!] turn silent-blocked repair NOT applied: {0}" -f $silentBlocked.Detail) -ForegroundColor Red
                Write-Host '       Kernel p6-blocked-reason patch re-apply failed; upstream structure may have changed. Run DSH-fix-silent-blocked.ps1 manually to inspect anchors.' -ForegroundColor Yellow
            } else {
                Write-Host ("  turn blocked-reason markers in {0}/{1} kernel files - governor soft-stop {2}" -f `
                    $silentBlocked.MarkerCount, $silentBlocked.TotalFiles, $(if ($silentBlocked.GovernorOk) { 'present' } else { 'missing' })) -ForegroundColor Green
            }
        } catch {
            Write-Host ("  [skip] turn silent-blocked check: {0}" -f $_.Exception.Message) -ForegroundColor DarkYellow
        }
    }
}

# ------------------------------------------------------------ 5) Foreground launch ---
Write-Host ''
Write-Host ("[DSH] Starting dsh web: http://127.0.0.1:{0} (Ctrl+C to exit)" -f $WebPort) -ForegroundColor Cyan
Write-Host ''
# Browser opened by dsh itself with its token URL. Passes --no-open when -NoBrowser
# is set, so the service starts without opening any window.
# -WebPort must be passed explicitly to dsh (the flag is --port), otherwise the
# script prints $WebPort while dsh still binds to 3080.
$dshArgs = @('web', '--port', $WebPort)
if ($NoBrowser) { $dshArgs += '--no-open' }
& $dshLauncher @dshArgs 2>&1
$exitCode = $LASTEXITCODE

# 0 = normal exit; 130 / 0xC000013A (-1073741510) = user Ctrl+C interrupt -- no
# pause needed in either case.
$interrupted = @(130, -1073741510) -contains $exitCode
if (-not $interrupted -and $exitCode -ne 0) {
    Write-Host ''
    Write-Host "[DSH] dsh web exited unexpectedly (exit code $exitCode)." -ForegroundColor Yellow
    # EADDRINUSE is the #1 failure path; upstream launcher output may flash it
    # by too quickly to read. Re-check the port here so we can tell the user
    # why startup failed.
    if ($null -ne (Get-PortOwner -Port $WebPort)) {
        $owner = Get-PortOwner -Port $WebPort
        $ownerProc = Get-ProcessInfo -Pid_ $owner.Pid
        $orphanHint = if (Test-IsOrphanProcess -Pid_ $owner.Pid) { '(orphan, no window to close)' } else { '(has a parent window - likely a living instance)' }
        Write-Host ''
        Write-Host ("[DSH] Root cause: port {0} still held by PID {1}{2}" -f $WebPort, $owner.Pid, $orphanHint) -ForegroundColor Red
        if ($null -ne $ownerProc -and $ownerProc.CommandLine) {
            Write-Host ("       {0}" -f $ownerProc.CommandLine) -ForegroundColor DarkGray
        }
        Write-Host '       The long waiting-for-services chain above is a side effect, not independent plugin failures.' -ForegroundColor Yellow
        Write-Host ("       Fix: double-click this script again (it will auto-clean), or manually run Stop-Process -Id {0} -Force" -f $owner.Pid) -ForegroundColor Yellow
    }
    if (-not $NoPause) {
        Write-Host 'Press Enter to close the window.' -ForegroundColor Yellow
        [void](Read-Host)
    }
}
exit $exitCode
