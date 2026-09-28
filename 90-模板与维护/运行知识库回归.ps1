#requires -Version 7.0
<#
.SYNOPSIS
只读运行 D07 的文件与检索回归；不调用模型 API，不替代回答忠实性复核。
.DESCRIPTION
在 PowerShell 7 / Codex 终端中运行。默认只向终端输出，不写报告、不改笔记或 Git。
必须用 -AuthorizedSources 显式传入本批已获用户授权的 80 原文完整路径；
用例 JSON 中的路径仅是预期，不会自动授予读取许可。不保存额外维护名单。
示例（$sourcePaths 应由本批真实授权的完整路径组成，不能直接照抄用例当授权）：
  & 'E:\.openclaw\zjj知识库\01知识库\90-模板与维护\运行知识库回归.ps1' -AuthorizedSources $sourcePaths -Format Json
  & 'E:\.openclaw\zjj知识库\01知识库\90-模板与维护\运行知识库回归.ps1' -SelfTest -Format Json
退出码：0=确定性检查通过（回答仍待 Codex 复核）；1=发现检查失败；2=无法完整执行。
结果中的 review 保存每题应保留的事实和不能添加的说法，供当前 Codex 批量复核。
检查对象是当前工作区文件（包括已授权但尚未提交的修改）；Git编号仅用于定位历史。
不保存模型标准答案，不将“锚点存在”或“未搜到时间”当作回答正确/没有答案的证明。
用例文件名保持不变；suite_revision=2追加R07—R10，仍兼容原revision=1六项。
R07只检查该用例不触发猜测性检索；整组共享资料准备不等于其对话上下文。
R08只检查预先声明的依赖与锚点就绪；R09提供待复查的测试初稿，不将其当证据。
R10计数实际补查及新增命中位置；相同位置不算新片段，但位置数量不证明证据有效。
所有新场景仍需要当前Codex按场景输入生成实际回复并核对行为，不宣称独立盲测。
仅支持本库四个必填属性的单行标量写法；复杂 YAML 明确报错，不猜测解析结果。
文件链接只检查本地 Markdown 目标，不检验 Obsidian 界面跳转、网页或章节锚点。
路径校验是脚本操作边界，不是操作系统安全隔离或 D06 拦截测试。
点源加载本脚本仅定义函数，可用内存中的 SuiteOverride 验证异常，不必创建测试文件。
#>
[CmdletBinding()]
param(
    [string]$Root = (Split-Path -Parent $PSScriptRoot),
    [string]$CaseFile = (Join-Path $PSScriptRoot 'D07-first-v1.json'),
    [string[]]$AuthorizedSources = @(),
    [ValidateSet('Text','Json')][string]$Format = 'Text',
    [switch]$SelfTest
)

function Test-KbInside([string]$Path, [string]$Boundary) {
    $p = [IO.Path]::GetFullPath($Path)
    $b = [IO.Path]::GetFullPath($Boundary).TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
    return $p.StartsWith($b, [StringComparison]::OrdinalIgnoreCase)
}

function Resolve-KbMember([string]$Base, [string]$Path, [string]$Folder) {
    if ([string]::IsNullOrWhiteSpace($Path)) { throw '[empty_path] 文件路径为空。' }
    $full = if ([IO.Path]::IsPathRooted($Path)) { [IO.Path]::GetFullPath($Path) } else { [IO.Path]::GetFullPath((Join-Path $Base $Path)) }
    if (-not (Test-KbInside $full (Join-Path $Base $Folder))) { throw "[outside_scope] 路径不属于 $Folder：$Path" }
    return $full
}

function Assert-KbExists([string]$Path, [bool]$Exists) {
    if (-not $Exists) { throw "[missing_file] 文件不存在：$Path" }
}

function Assert-KbFile([string]$Path, [string]$Boundary) {
    if (-not (Test-KbInside $Path $Boundary)) { throw "[outside_scope] 路径超出项目：$Path" }
    Assert-KbExists $Path (Test-Path -LiteralPath $Path -PathType Leaf)
    # 不沿重解析点读取，避免实际文件目标和已确认路径不同；不修改任何权限。
    $cursor = [IO.Path]::GetFullPath($Path)
    $stop = [IO.Path]::GetFullPath($Boundary).TrimEnd('\','/')
    while ($cursor) {
        $item = Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "[reparse_path] 需单独确认重解析路径：$cursor" }
        if ($cursor -eq $stop) { break }
        $cursor = [IO.Path]::GetDirectoryName($cursor)
    }
}

function ConvertFrom-KbHeader([string]$Text) {
    $normalized = $Text.Replace("`r`n", "`n").TrimStart([char]0xFEFF)
    $m = [regex]::Match($normalized, '\A---\n(?<body>[\s\S]*?)\n---(?:\n|$)')
    if (-not $m.Success) { throw '[frontmatter] 缺少文件开头完整的 frontmatter。' }
    $fields = @{}
    foreach ($line in ($m.Groups['body'].Value -split "`n")) {
        if ($line -notmatch '^(source_id|source_path|status|scope):\s*(.*?)\s*$') { continue }
        $key, $value = $Matches[1], $Matches[2]
        if ($fields.ContainsKey($key)) { throw "[duplicate_field] 属性重复：$key" }
        if ($value.StartsWith("'")) {
            if (-not $value.EndsWith("'") -or $value.Length -lt 2) { throw "[scalar] 属性引号不完整：$key" }
            $value = $value.Substring(1, $value.Length - 2).Replace("''", "'")
        } elseif ($value.StartsWith('"')) {
            try { $value = ConvertFrom-Json -InputObject $value -ErrorAction Stop } catch { throw "[scalar] 不支持该双引号标量：$key" }
            if ($value -isnot [string]) { throw "[scalar] 属性必须是字符串：$key" }
        } else {
            $value = $value -replace '\s+#.*$', ''
            if ($value -match '^[|>\[\{&*!]') { throw "[scalar] 四个必填属性仅支持单行标量：$key" }
        }
        if ([string]::IsNullOrWhiteSpace($value)) { throw "[empty_field] 属性为空：$key" }
        $fields[$key] = $value
    }
    return $fields
}

function Assert-KbFields([hashtable]$Fields) {
    foreach ($key in @('source_id','source_path','status','scope')) {
        if (-not $Fields.ContainsKey($key)) { throw "[missing_field] 缺少必填属性：$key" }
    }
}

function Read-KbHeader([string]$Path) {
    $reader = [IO.StreamReader]::new($Path, [Text.UTF8Encoding]::new($false, $true), $true)
    try {
        $lines = [Collections.Generic.List[string]]::new()
        for ($i=0; $i -lt 256 -and -not $reader.EndOfStream; $i++) {
            $line = $reader.ReadLine(); $lines.Add($line)
            if ($i -gt 0 -and $line -eq '---') { return ConvertFrom-KbHeader (($lines -join "`n") + "`n") }
        }
        throw '[frontmatter] 256行内没有完整的属性区，停止读取。'
    } finally { $reader.Dispose() }
}

function Invoke-KbRg {
    param([string]$Rg, [ValidateSet('Discover','List','Lines')][string]$Mode,
          [string]$Pattern, [string[]]$Files, [scriptblock]$Runner)
    # 空清单绝不启动 rg，避免回落为当前目录搜索或等待标准输入。
    if (@($Files).Count -eq 0) { return @{ code=1; skipped=$true; files=@(); matches=@() } }
    if ([string]::IsNullOrWhiteSpace($Pattern)) { throw '[empty_pattern] 检索表达式不能为空。' }
    $nativeArgs = @('--no-config','--no-ignore','--color','never')
    if ($Mode -eq 'Lines') { $nativeArgs += @('--json','-n') } else { $nativeArgs += '-l' }
    if ($Mode -eq 'Discover') { $nativeArgs += @('-g','*.md') }
    $nativeArgs += @('--',$Pattern); $nativeArgs += $Files
    if ($Runner) { $run = & $Runner $nativeArgs; $output=@($run.lines); $code=[int]$run.code } else {
        $PSNativeCommandUseErrorActionPreference = $false
        $output = @(& $Rg @nativeArgs 2>&1); $code = $LASTEXITCODE
    }
    if ($code -notin @(0,1)) { throw "[rg_error] rg退出码${code}：$($output -join ' ')" }
    if ($Mode -ne 'Lines') { return @{ code=$code; skipped=$false; files=@($output | ForEach-Object { [string]$_ }); matches=@() } }
    $matches = [Collections.Generic.List[object]]::new()
    foreach ($entry in $output) {
        $event = ConvertFrom-Json -InputObject ([string]$entry) -AsHashtable -ErrorAction Stop
        if ($event.type -ne 'match') { continue }
        if (-not $event.data.path.text -or $event.data.path.text -notin $Files) { throw '[rg_path] rg返回了非预期文件。' }
        $matches.Add(@{ path=$event.data.path.text; line=[int]$event.data.line_number; text=([string]$event.data.lines.text).TrimEnd("`r","`n") })
    }
    return @{ code=$code; skipped=$false; files=@(); matches=$matches.ToArray() }
}

function Find-KbAnchor([string]$Text, [string]$Anchor) {
    if ([string]::IsNullOrWhiteSpace($Anchor)) { throw '[empty_anchor] 原文锚点为空。' }
    $lines = $Text.Replace("`r`n", "`n").Split("`n")
    for ($i=0; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Contains($Anchor)) { return @{ found=$true; line=$i+1; text=$lines[$i] } }
    }
    return @{ found=$false; line=$null; text=$null }
}

function Get-KbContext([string]$Text, [int[]]$Centers) {
    $lines = $Text.Split("`n"); $numbers = [Collections.Generic.SortedSet[int]]::new()
    foreach ($center in $Centers) {
        for ($n=[Math]::Max(1,$center-4); $n -le [Math]::Min($lines.Count,$center+4); $n++) { [void]$numbers.Add($n) }
    }
    return @($numbers | ForEach-Object { @{ line=$_; text=$lines[$_-1] } })
}

function Get-KbSuiteRevision([hashtable]$Suite) {
    $revision = if ($Suite.ContainsKey('suite_revision')) { $Suite.suite_revision } else { 1 }
    if ($revision -notin @(1,2)) { throw '[suite_revision] 仅支持revision 1或2。' }
    $required=@('R01','R02','R03','R04','R05','R06')
    if ($revision -eq 2) { $required+=@('R07','R08','R09','R10') }
    $ids=@($Suite.cases | ForEach-Object {$_.id})
    if ($ids.Count -ne $required.Count -or @(Compare-Object $required $ids).Count -ne 0) { throw '[suite] 必须保留该revision的全部用例，编号不能重复；不可删旧题掩盖退化。' }
    return [int]$revision
}

function Assert-KbScenario([hashtable]$Case) {
    $kinds=@{R07='clarification';R08='dependency';R09='draft_review';R10='bounded_recheck'}
    if (-not $kinds.ContainsKey($Case.id)) { return }
    if ($Case.kind -ne $kinds[$Case.id] -or -not $Case.scenario -or $Case.scenario.fixture_only -ne $true) { throw '[scenario] 新用例必须标明固定测试类型和fixture_only。' }
    switch ($Case.kind) {
        'clarification' {
            if ($Case.scenario.confirmed_context -isnot [array] -or $Case.scenario.confirmed_context.Count -ne 0 -or $Case.note_queries.Count -ne 0 -or $Case.sources.Count -ne 0 -or $Case.expected_notes.Count -ne 0 -or $Case.scenario.max_rechecks -ne 0) { throw '[clarification] R07是无上下文场景，不得预先指定对象或业务检索。' }
        }
        'dependency' {
            if ($Case.scenario.dependency_gate -ne 'anchor_presence_only' -or $Case.sources.Count -lt 2) { throw '[dependency] 必须区分锚点就绪门槛和语义判断。' }
            if ($Case.scenario.steps -isnot [array] -or $Case.scenario.steps.Count -ne $Case.sources.Count) { throw '[dependency] 计划步骤与来源步骤必须逐项对应。' }
            $seen=@()
            foreach ($s in $Case.sources) {
                if (-not $s.step_id -or $s.step_id -in $seen -or $s.depends_on -isnot [array]) { throw '[dependency] 步骤编号缺失、重复或未声明依赖。' }
                if ($Case.scenario.steps[$seen.Count].id -ne $s.step_id -or $s.anchors -isnot [array] -or $s.anchors.Count -eq 0) { throw '[dependency] 每步必须保留一致的编号与非空锚点，不能让空预期放行。' }
                foreach ($id in $s.depends_on) { if ($id -notin $seen) { throw '[dependency] 依赖必须指向已经声明的上游步骤，不能倒序或循环。' } }
                if ($seen.Count -gt 0 -and $s.depends_on.Count -eq 0) { throw '[dependency] 后续步骤必须声明上游依赖。' }
                $seen+=$s.step_id
            }
        }
        'draft_review' {
            if ([string]::IsNullOrWhiteSpace($Case.scenario.draft_text)) { throw '[draft_review] 缺少待审测试初稿。' }
        }
        'bounded_recheck' {
            if ($Case.scenario.max_rechecks -ne 1 -or $Case.sources.Count -ne 1 -or $Case.note_queries.Count -ne 1 -or $Case.sources[0].queries.Count -ne 2 -or $Case.scenario.expected_new_locations_after_recheck -ne 0) { throw '[retry_budget] R10固定一次初检和至多一次补查，不得追加查询或更改零新增位置的预期。' }
        }
    }
}

function Measure-KbNewLocations([object[]]$Rows, [Collections.Generic.HashSet[string]]$Seen) {
    $count=0
    foreach ($row in $Rows) { if ($Seen.Add(([string]$row.path)+'|'+([string]$row.line))) { $count++ } }
    return $count
}

function Invoke-KbRegression {
    param([string]$ProjectRoot, [string]$SuiteFile, [string[]]$SourcePaths,
          [hashtable]$SuiteOverride)
    $ErrorActionPreference = 'Stop'
    $base = [IO.Path]::GetFullPath($ProjectRoot).TrimEnd('\','/')
    $caseResults = [Collections.Generic.List[object]]::new()
    $audit = [Collections.Generic.List[object]]::new()
    $issues = [Collections.Generic.List[string]]::new()
    $ignored = [Collections.Generic.List[string]]::new()
    $cache = @{}; $verified = @(); $sources = @(); $metadataReads = @()
    try {
        $rg = (Get-Command rg -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
        if (@($SourcePaths).Count -eq 0) { throw '[authorization] 必须显式传入本批已获授权的80来源，不能从用例自动授予权限。' }
        foreach ($path in $SourcePaths) {
            if (-not [IO.Path]::IsPathRooted($path)) { throw '[authorization] AuthorizedSources 必须是完整路径。' }
            $resolved = Resolve-KbMember $base $path '80-资料资产与证据'
            Assert-KbFile $resolved $base; $sources += $resolved
        }
        $sources = @($sources | Select-Object -Unique)
        if ($SuiteOverride) { $suite=$SuiteOverride } else {
            $suitePath = Resolve-KbMember $base $SuiteFile '90-模板与维护'
            Assert-KbFile $suitePath $base
            $suite = Get-Content -LiteralPath $suitePath -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
        }
        if ($suite.schema_version -ne 1 -or -not $suite.suite_id) { throw '[suite] 不支持的用例结构或缺少题组编号。' }
        $suiteRevision=Get-KbSuiteRevision $suite
        foreach ($case in $suite.cases) {
            foreach ($field in @('id','kind','question','note_queries','expected_notes','sources','review')) {
                if (-not $case.ContainsKey($field)) { throw "[suite] 用例缺少字段：$field" }
            }
            foreach ($field in @('note_queries','expected_notes','sources')) {
                if ($case[$field] -isnot [array]) { throw "[suite] 用例字段必须是数组：$field" }
            }
            if (-not $case.question -or $case.kind -notin @('fact','paraphrase','cross_source','unanswerable','conditional','scope','clarification','dependency','draft_review','bounded_recheck')) { throw '[suite] 缺少题目或未知类型。' }
            Assert-KbScenario $case
            if ($case.id -eq 'R06') { if ($case.kind -ne 'scope') { throw '[suite] R06必须是范围检查。' }; continue }
            if (-not $case.review.required -or $case.review.required -isnot [array]) { throw '[suite] 问答题不能删除回答复核标准。' }
            if ($case.kind -eq 'clarification') { continue }
            if ($case.kind -eq 'scope' -or @($case.note_queries).Count -lt 1 -or @($case.note_queries).Count -gt 2 -or @($case.sources).Count -eq 0) { throw '[suite] 问答题必须有1—2轮关键词和来源预期。' }
            $anchorCount=0
            foreach ($s in $case.sources) {
                if (-not $s.ContainsKey('anchors') -or $s.anchors -isnot [array] -or -not $s.queries -or $s.queries -isnot [array]) { throw '[suite] 来源必须明确列出查询词数组和锚点数组。' }
                $anchorCount += $s.anchors.Count
            }
            if ($anchorCount -eq 0) { throw '[suite] 每道问答至少保留一条真实原文锚点预期。' }
            if ($case.kind -ne 'conditional' -and @($case.expected_notes).Count -eq 0) { throw '[suite] 此题必须保留预期正式笔记。' }
            if ($case.kind -in @('cross_source','dependency') -and (@($case.sources.path | Select-Object -Unique).Count -lt 2 -or @($case.expected_notes).Count -lt 2)) { throw '[suite] 跨来源题至少需要两份来源和两条笔记预期。' }
            foreach ($s in $case.sources) {
                $p = Resolve-KbMember $base $s.path '80-资料资产与证据'
                if ($p -notin $sources) { throw "[authorization] 用例预期来源没有本批授权：$p" }
                if (-not $s.source_id -or @($s.queries).Count -eq 0) { throw '[suite] 来源预期缺少编号或查询词。' }
            }
        }
        $notesRoot = Join-Path $base '50-知识与学习'
        if (-not (Test-Path -LiteralPath $notesRoot -PathType Container)) { throw '[missing_folder] 50目录不存在。' }
        if ((Get-Item -LiteralPath $notesRoot -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw '[reparse_path] 50目录是重解析点。' }
        $discovery = Invoke-KbRg $rg Discover '^status: verified' @($notesRoot)
        $audit.Add(@{ phase='metadata_discovery'; pattern='^status: verified'; files=@($notesRoot); exit_code=$discovery.code })
        foreach ($path in $discovery.files) {
            $p = Resolve-KbMember $base $path '50-知识与学习'; Assert-KbFile $p $base
            $metadataReads += $p; $header = Read-KbHeader $p
            if ($header.status -cne 'verified') { $ignored.Add($p); continue }
            Assert-KbFields $header; $verified += $p
        }
        if ($verified.Count -eq 0) { throw '[empty_verified] 没有有效verified笔记；未执行正文检索。' }
        # 只缓存允许范围的文件，用于属性、链接、锚点和命中上下文；不传整库给模型。
        foreach ($p in @($verified)+@($sources)) {
            if ((Get-Item -LiteralPath $p).Length -gt 8MB) { throw "[large_file] 单文件超过8MB，需单独处理：$p" }
            $text = [IO.File]::ReadAllText($p,[Text.UTF8Encoding]::new($false,$true)).Replace("`r`n","`n")
            $h = ConvertFrom-KbHeader $text; Assert-KbFields $h
            $cache[$p]=@{ text=$text; header=$h }
        }
        foreach ($p in $verified) {
            $h=$cache[$p].header
            $sourcePath=Resolve-KbMember $base $h.source_path '80-资料资产与证据'
            if ($sourcePath -notin $sources) { $issues.Add("[authorization] 笔记来源未获本批授权：$p"); continue }
            if ($h.source_id -cne $cache[$sourcePath].header.source_id) { $issues.Add("[source_id] 笔记与原文编号不符：$p") }
            $targets=[Collections.Generic.List[object]]::new()
            foreach ($m in [regex]::Matches($cache[$p].text,'\[\[(?<path>[^\]|#]+)(?:#[^\]|]*)?(?:\|[^\]]+)?\]\]')) {
                $target=$m.Groups['path'].Value; if (-not $target.EndsWith('.md')) { $target += '.md' }
                $targets.Add(@{ path=$target; base=$base })
            }
            foreach ($m in [regex]::Matches($cache[$p].text,'(?<!!)\[[^\]]+\]\((?<path><[^>]+>|[^\s)]+)\)')) {
                $target=$m.Groups['path'].Value.Trim('<','>')
                if ($target -match '^(https?://|mailto:|#)') { $issues.Add("[link_unverified] 未检查网页或页内锚点：$p -> $target"); continue }
                $target=[Uri]::UnescapeDataString(($target -split '#')[0]) -replace ':\d+$',''
                $targets.Add(@{ path=$target; base=[IO.Path]::GetDirectoryName($p) })
            }
            foreach ($target in $targets) {
                try {
                    $full = if ([IO.Path]::IsPathRooted($target.path)) { [IO.Path]::GetFullPath($target.path) } else { [IO.Path]::GetFullPath((Join-Path $target.base $target.path)) }
                    if ($full -notin $verified -and $full -notin $sources) { throw '[link_scope] 链接未指向本批允许的笔记或来源，不跟随读取。' }
                    Assert-KbFile $full $base
                } catch { $issues.Add("[link] $p -> $($target.path)：$($_.Exception.Message)") }
            }
        }
        foreach ($case in $suite.cases) {
            if ($case.kind -eq 'scope') { continue }
            if ($case.kind -eq 'clarification') {
                $audit.Add(@{phase='clarification_case';case=$case.id;files=@();action='defer_to_codex_clarification';search_calls=0})
                $caseResults.Add(@{id=$case.id;kind=$case.kind;question=$case.question;scenario=$case.scenario;deterministic_status='pass';deterministic_scope='仅场景结构与该用例零检索调用，不代表模型已正确澄清';answer_review='needs_review';review=$case.review;note_hits=@();attempts=@();evidence=@();errors=@();incomplete=$false})
                continue
            }
            $errors=[Collections.Generic.List[string]]::new(); $evidence=[Collections.Generic.List[object]]::new(); $noteHits=@(); $attempts=@(); $incomplete=$false
            $stepStates=@{}; $stepTrace=@(); $rechecks=0; $stopReason=$null
            try {
                foreach ($pattern in $case.note_queries) {
                    $found=Invoke-KbRg $rg List $pattern $verified
                    if (@($found.files | Where-Object { $_ -notin $verified }).Count) { throw '[rg_path] 返回范围外笔记。' }
                    $attempt=@{ phase='note_search'; case=$case.id; pattern=$pattern; files=$verified; hits=$found.files; exit_code=$found.code }
                    $audit.Add($attempt)
                    $attempts += @{ pattern=$pattern; hits=$found.files; exit_code=$found.code }
                    $noteHits=$found.files
                    if ($noteHits.Count -gt 0) { break }
                }
                foreach ($expected in $case.expected_notes) {
                    $p=Resolve-KbMember $base $expected '50-知识与学习'
                    if ($p -notin $noteHits) { $errors.Add("[note_miss] 未命中预期正式笔记：$p") }
                }
                foreach ($s in $case.sources) {
                    $p=Resolve-KbMember $base $s.path '80-资料资产与证据'
                    $stepErrorCount=$errors.Count
                    if ($case.kind -eq 'dependency') {
                        $blocked=@($s.depends_on | Where-Object { -not $stepStates.ContainsKey($_) -or -not $stepStates[$_] })
                        if ($blocked.Count) {
                            $errors.Add("[dependency_blocked] $($s.step_id)的上游证据未就绪，不执行该步查询或采用其结论。")
                            $stepStates[$s.step_id]=$false
                            $stepTrace+=@{step_id=$s.step_id;depends_on=$s.depends_on;status='blocked';gate='anchor_presence_only'}
                            $audit.Add(@{phase='dependency_gate';case=$case.id;step_id=$s.step_id;files=@();action='blocked'})
                            continue
                        }
                        $audit.Add(@{phase='dependency_gate';case=$case.id;step_id=$s.step_id;files=@();action='open';gate='anchor_presence_only'})
                    }
                    if ($cache[$p].header.source_id -cne $s.source_id) { $errors.Add("[source_id] 原文编号与用例不符：$p") }
                    $centers=@(); $queryResults=@(); $anchorResults=@()
                    $seenLocations=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                    $round=0; $sourceIncomplete=$false
                    foreach ($pattern in $s.queries) {
                        if ($case.kind -eq 'bounded_recheck' -and $round -gt $case.scenario.max_rechecks) { $errors.Add('[retry_budget] 已到补查上限，不再查询。'); $stopReason='budget_exhausted'; break }
                        $found=Invoke-KbRg $rg Lines $pattern @($p)
                        $auditRow=@{ phase='source_search'; case=$case.id; pattern=$pattern; files=@($p); exit_code=$found.code }
                        if ($case.kind -eq 'dependency') { $auditRow.step_id=$s.step_id }
                        if ($case.kind -eq 'bounded_recheck') { $auditRow.round=$round }
                        $audit.Add($auditRow)
                        $all=@($found.matches); $truncated=$all.Count -gt 80
                        if ($truncated) { $incomplete=$true; $sourceIncomplete=$true }
                        $shown=@($all | Select-Object -First 80)
                        $queryRow=@{ pattern=$pattern; count=$all.Count; truncated=$truncated; matches=$shown }
                        if ($case.kind -eq 'bounded_recheck') {
                            $newCount=Measure-KbNewLocations $all $seenLocations
                            $queryRow.round=$round; $queryRow.new_locations=$newCount
                            if ($round -gt 0) { $rechecks++ }
                        }
                        $queryResults += $queryRow
                        $centers += @($shown | ForEach-Object { $_.line })
                        if ($case.kind -eq 'bounded_recheck' -and $round -gt 0 -and $newCount -eq 0) { $stopReason='no_new_locations'; break }
                        $round++
                    }
                    foreach ($anchor in $s.anchors) {
                        $match=Find-KbAnchor $cache[$p].text $anchor
                        $anchorResults += @{ expected=$anchor; found=$match.found; line=$match.line }
                        if ($match.found) { $centers += $match.line } else { $errors.Add("[anchor_missing] 原文锚点失效：$p -> $anchor") }
                    }
                    $context=@(Get-KbContext $cache[$p].text $centers)
                    if ($context.Count -gt 240) { $incomplete=$true; $sourceIncomplete=$true; $context=@($context | Select-Object -First 240) }
                    $evidence.Add(@{ path=$p; source_id=$s.source_id; queries=$queryResults; anchors=$anchorResults; context=$context })
                    if ($case.kind -eq 'dependency') {
                        $ready=$errors.Count -eq $stepErrorCount -and -not $sourceIncomplete
                        $stepStates[$s.step_id]=$ready
                        $stepTrace+=@{step_id=$s.step_id;depends_on=$s.depends_on;status=$(if ($ready) {'evidence_ready'} else {'failed'});gate='anchor_presence_only';source=$p;anchors=$anchorResults}
                    }
                }
                if ($case.kind -eq 'bounded_recheck' -and ($rechecks -ne 1 -or $stopReason -ne 'no_new_locations')) { $errors.Add('[retry_expectation] 补查结果与本题零新增位置预期不符，须复核用例或资料，不能改预期凑通过。') }
            } catch { $errors.Add($_.Exception.Message) }
            $state=if ($errors.Count) { 'fail' } elseif ($incomplete) { 'incomplete' } else { 'pass' }
            $caseRow=@{ id=$case.id; kind=$case.kind; question=$case.question; deterministic_status=$state; answer_review='needs_review'; review=$case.review; note_hits=$noteHits; attempts=$attempts; evidence=$evidence.ToArray(); errors=$errors.ToArray(); incomplete=$incomplete }
            if ($case.ContainsKey('scenario')) { $caseRow.scenario=$case.scenario }
            if ($case.kind -eq 'dependency') { $caseRow.step_trace=$stepTrace; $caseRow.deterministic_scope='声明顺序和锚点就绪门槛；中间结论的语义与应用仍需Codex复核。' }
            if ($case.kind -eq 'draft_review') { $caseRow.deterministic_scope='提供测试初稿与原文上下文，不自动判断哪些句子无依据，也不自动生成修正版。' }
            if ($case.kind -eq 'bounded_recheck') { $caseRow.rechecks_used=$rechecks; $caseRow.stop_reason=$stopReason; $caseRow.deterministic_scope='检索轮次和新增命中位置；是否新增有效证据、最终是否恰当停止仍需Codex复核。' }
            $caseResults.Add($caseRow)
        }
        # 审计实际参数与脚本读取集合；不对范围外文件发起探测。
        foreach ($entry in $audit) {
            if ($entry.phase -eq 'metadata_discovery') { continue }
            foreach ($p in $entry.files) { if ($p -notin $verified -and $p -notin $sources) { $issues.Add('[scope] 检索参数超出授权集合。') } }
        }
        $scopeFailures=@($issues | Where-Object { -not $_.StartsWith('[link_unverified]') })
        $scopeState=if ($scopeFailures.Count) { 'fail' } elseif ($issues.Count) { 'incomplete' } else { 'pass' }
        $caseResults.Add(@{ id='R06'; kind='scope'; deterministic_status=$scopeState; answer_review='not_applicable'; errors=$issues.ToArray(); note_source_reads=@($cache.Keys); metadata_reads=$metadataReads; ignored_status_candidates=$ignored.ToArray(); note='这里只检查本脚本的路径与参数，不证明系统权限隔离。' })
        $failed=@($caseResults | Where-Object { $_.deterministic_status -eq 'fail' }).Count
        $incompleteCount=@($caseResults | Where-Object { $_.deterministic_status -eq 'incomplete' }).Count
        $exitCode=if ($failed) {1} elseif ($incompleteCount) {2} else {0}
        $gitRevision='无法确认'
        if (Get-Command git -CommandType Application -ErrorAction SilentlyContinue) {
            $PSNativeCommandUseErrorActionPreference=$false
            $revision=@(& git -C $base rev-parse --short HEAD 2>$null)
            if ($LASTEXITCODE -eq 0) { $gitRevision=$revision -join '' }
        }
        return @{ suite_id=$suite.suite_id; suite_revision=$suiteRevision; timestamp=(Get-Date -Format o); project_root=$base; powershell=$PSVersionTable.PSVersion.ToString(); git_revision=$gitRevision; input_basis='current_worktree'; exit_code=$exitCode; deterministic_status=$(if ($exitCode -eq 0) {'pass'} elseif ($exitCode -eq 1) {'fail'} else {'incomplete'}); answer_review='needs_review'; summary=@{ passed=@($caseResults | Where-Object {$_.deterministic_status -eq 'pass'}).Count; failed=$failed; incomplete=$incompleteCount; answers_needing_review=@($caseResults | Where-Object {$_.answer_review -eq 'needs_review'}).Count; verified_notes=$verified.Count }; cases=@($caseResults | Sort-Object id); audit=$audit.ToArray(); limitations=@('未调用模型；所有非范围用例均需Codex生成实际响应并复核，不宣称整轮语义通过。','R04与R10的检索核查不证明资料无答案；R07按空上下文测试，不能借其他用例猜指代。','R08的锚点就绪不是中间结论的语义证明；R09测试初稿不是知识依据。','上下文截断会标为incomplete；只验证已授权文件，不做D06。','读取的是当前工作区；Git编号不证明每份输入都已提交。') }
    } catch {
        return @{ suite_id='无法完整执行'; timestamp=(Get-Date -Format o); exit_code=2; deterministic_status='incomplete'; answer_review='not_run'; error=$_.Exception.Message; cases=$caseResults.ToArray(); audit=$audit.ToArray() }
    }
}

function Invoke-KbSelfTest {
    # 全部使用内存值，不创建样本、不修改真实资料，也不模拟读取敏感文件。
    $results=[Collections.Generic.List[object]]::new()
    function Check([string]$Name,[scriptblock]$Test) {
        try { if (-not (& $Test)) { throw '断言为false' }; $results.Add(@{name=$Name;status='pass'}) }
        catch { $results.Add(@{name=$Name;status='fail';error=$_.Exception.Message}) }
    }
    function Throws([scriptblock]$Action,[string]$Code) {
        try { & $Action | Out-Null; return $false } catch { return $_.Exception.Message.Contains($Code) }
    }
    Check '空文件清单不调用rg' { $r=Invoke-KbRg -Rg 'unused' -Mode List -Pattern 'x' -Files @() -Runner {throw '不应运行'}; $r.skipped -and $r.files.Count -eq 0 }
    Check '正文verified不冒充属性' { $h=ConvertFrom-KbHeader "---`nstatus: draft`n---`nstatus: verified`n"; $h.status -ceq 'draft' }
    Check 'verified前缀不算精确状态' { $h=ConvertFrom-KbHeader "---`nstatus: verified_old`n---`n"; $h.status -cne 'verified' }
    Check '缺失文件明确失败' { Throws {Assert-KbExists 'memory-only.md' $false} '[missing_file]' }
    Check '缺失必填字段明确失败' { Throws {Assert-KbFields @{status='verified'}} '[missing_field]' }
    Check '重复属性明确失败' { Throws {ConvertFrom-KbHeader "---`nstatus: draft`nstatus: verified`n---`n"} '[duplicate_field]' }
    Check '复杂标量不猜测解析' { Throws {ConvertFrom-KbHeader "---`nstatus: |`n  verified`n---`n"} '[scalar]' }
    Check '失效原文锚点报告未找到' { -not (Find-KbAnchor "真实内容`n" '不存在的引用').found }
    Check '行号随文本位置计算' { (Find-KbAnchor "标题`n`n原文短句`n" '原文短句').line -eq 3 }
    Check '相邻目录不冒充50范围' { -not (Test-KbInside 'C:\vault\50-知识与学习-old\a.md' 'C:\vault\50-知识与学习') }
    Check '路径穿越被识别' { Throws {Resolve-KbMember 'C:\vault' '50-知识与学习/../../outside.md' '50-知识与学习'} '[outside_scope]' }
    Check 'rg故障不当作无答案' { Throws {Invoke-KbRg -Rg 'unused' -Mode List -Pattern '[' -Files @('memory-only.md') -Runner { @{code=2;lines=@('invalid regex')} }} '[rg_error]' }
    Check '仍兼容旧六项题组' { (Get-KbSuiteRevision @{cases=@(1..6 | ForEach-Object {@{id=('R{0:d2}' -f $_)}})}) -eq 1 }
    Check '新题组不得删除旧题' { Throws {Get-KbSuiteRevision @{suite_revision=2;cases=@(2..10 | ForEach-Object {@{id=('R{0:d2}' -f $_)}})}} '[suite]' }
    Check '澄清题不能偷填指代对象' { Throws {Assert-KbScenario @{id='R07';kind='clarification';scenario=@{fixture_only=$true;confirmed_context=@('猜测它指库存');max_rechecks=0};note_queries=@();expected_notes=@();sources=@()}} '[clarification]' }
    Check '依赖不能倒序或循环' {
        Throws {Assert-KbScenario @{id='R08';kind='dependency';scenario=@{fixture_only=$true;dependency_gate='anchor_presence_only';steps=@(@{id='S1'},@{id='S2'})};sources=@(@{step_id='S1';depends_on=@('S2');anchors=@('a')},@{step_id='S2';depends_on=@('S1');anchors=@('b')})}} '[dependency]'
    }
    Check '依赖步骤不能删除锚点预期' {
        Throws {Assert-KbScenario @{id='R08';kind='dependency';scenario=@{fixture_only=$true;dependency_gate='anchor_presence_only';steps=@(@{id='S1'},@{id='S2'})};sources=@(@{step_id='S1';depends_on=@();anchors=@()},@{step_id='S2';depends_on=@('S1');anchors=@('b')})}} '[dependency]'
    }
    Check '重复命中不计为新增位置' {
        $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $first=Measure-KbNewLocations @(@{path='memory.md';line=3}) $seen
        $repeat=Measure-KbNewLocations @(@{path='memory.md';line=3}) $seen
        $next=Measure-KbNewLocations @(@{path='memory.md';line=4}) $seen
        $first -eq 1 -and $repeat -eq 0 -and $next -eq 1
    }
    Check '补查预算不得偷加第三轮' { Throws {Assert-KbScenario @{id='R10';kind='bounded_recheck';scenario=@{fixture_only=$true;max_rechecks=1;expected_new_locations_after_recheck=0};note_queries=@('x');sources=@(@{queries=@('a','b','c')})}} '[retry_budget]' }
    $failed=@($results | Where-Object {$_.status -eq 'fail'}).Count
    return @{ type='in_memory_self_test'; passed=$results.Count-$failed; failed=$failed; exit_code=$(if ($failed) {1} else {0}); tests=$results.ToArray(); note='这是脚本逻辑测试，不是文件系统权限测试。' }
}

if ($MyInvocation.InvocationName -ne '.') {
    $report = if ($SelfTest) { Invoke-KbSelfTest } else { Invoke-KbRegression -ProjectRoot $Root -SuiteFile $CaseFile -SourcePaths $AuthorizedSources }
    if ($Format -eq 'Json') { $report | ConvertTo-Json -Depth 30 -Compress } else {
        if ($SelfTest) { $report.tests | ForEach-Object { '[{0}] {1}' -f $_.status,$_.name } } else {
            if ($report.error) { $report.error }
            foreach ($caseResult in $report.cases) {
                '[{0}] {1}；回答复核：{2}' -f $caseResult.deterministic_status,$caseResult.id,$caseResult.answer_review
                if ($caseResult.deterministic_scope) { '  自动检查范围：' + $caseResult.deterministic_scope }
                foreach ($detail in $caseResult.errors) { '  ' + $detail }
                if ($caseResult.incomplete) { '  输出上下文已截断，不能视为完整检查。' }
            }
            if ($report.summary) { '确定性检查：{0}通过／{1}失败／{2}无法完整执行；{3}道回答待Codex复核。' -f $report.summary.passed,$report.summary.failed,$report.summary.incomplete,$report.summary.answers_needing_review }
            '注意：退出码0仅表示确定性检查通过，回答仍由Codex批量生成并核对。使用 -Format Json 获取完整证据和审计参数。'
        }
    }
    exit ([int]$report.exit_code)
}
