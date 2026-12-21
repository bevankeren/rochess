<#
.SYNOPSIS
    Builds 51\main.lua from modular files in 51\src\*.lua.
    Verifies Luau block structure and reports UI coverage metrics.
#>
param(
    [switch]$Quiet
)

$ErrorActionPreference = "Stop"

$Root = $PSScriptRoot
$SrcDir = Join-Path $Root "src"
$OutPath = Join-Path $Root "main.lua"

if (-not (Test-Path $SrcDir)) {
    throw "Source directory not found: $SrcDir"
}

$Files = Get-ChildItem -Path $SrcDir -Filter "*.lua" | Sort-Object Name
if ($Files.Count -eq 0) {
    throw "No .lua files found in $SrcDir"
}

$Sb = New-Object System.Text.StringBuilder
foreach ($File in $Files) {
    $Raw = [System.IO.File]::ReadAllText($File.FullName, [System.Text.Encoding]::UTF8)
    $Norm = $Raw.Replace("`r`n", "`n").Replace("`r", "`n").TrimEnd("`n", "`r")
    [void]$Sb.Append($Norm)
    [void]$Sb.Append("`n`n")
}

$Bundle = $Sb.ToString().TrimEnd("`n") + "`n"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

$CSharpSource = @'
using System;
using System.Collections.Generic;
using System.Text;

public static class RcBlockVerifier
{
    public static string Check(string src)
    {
        int n = src.Length;
        var clean = new StringBuilder(n);
        int i = 0;

        while (i < n)
        {
            char c = src[i];
            if (c == '\n') { clean.Append('\n'); i++; continue; }

            if (c == '-' && i + 1 < n && src[i + 1] == '-')
            {
                i += 2;
                int eqs = -1;
                if (i < n && src[i] == '[')
                {
                    int j = i + 1;
                    while (j < n && src[j] == '=') j++;
                    if (j < n && src[j] == '[') { eqs = j - (i + 1); i = j + 1; }
                }
                if (eqs >= 0)
                {
                    while (i < n)
                    {
                        if (src[i] == '\n') clean.Append('\n');
                        if (src[i] == ']')
                        {
                            int k = i + 1;
                            int count = 0;
                            while (k < n && src[k] == '=' && count < eqs) { k++; count++; }
                            if (count == eqs && k < n && src[k] == ']') { i = k + 1; break; }
                        }
                        i++;
                    }
                }
                else { while (i < n && src[i] != '\n') i++; }
                clean.Append(' ');
                continue;
            }

            if (c == '[')
            {
                int j = i + 1;
                while (j < n && src[j] == '=') j++;
                if (j < n && src[j] == '[')
                {
                    int eqs = j - (i + 1);
                    i = j + 1;
                    while (i < n)
                    {
                        if (src[i] == '\n') clean.Append('\n');
                        if (src[i] == ']')
                        {
                            int k = i + 1;
                            int count = 0;
                            while (k < n && src[k] == '=' && count < eqs) { k++; count++; }
                            if (count == eqs && k < n && src[k] == ']') { i = k + 1; break; }
                        }
                        i++;
                    }
                    clean.Append(" \"\" ");
                    continue;
                }
            }

            if (c == '"' || c == '\'')
            {
                char q = c;
                i++;
                while (i < n)
                {
                    char sc = src[i];
                    if (sc == '\\') { i += 2; continue; }
                    if (sc == '\n') { clean.Append('\n'); i++; break; }
                    if (sc == q) { i++; break; }
                    i++;
                }
                clean.Append(" \"\" ");
                continue;
            }

            if (c == '`')
            {
                i++;
                while (i < n)
                {
                    char sc = src[i];
                    if (sc == '\\') { i += 2; continue; }
                    if (sc == '\n') { clean.Append('\n'); i++; break; }
                    if (sc == '`') { i++; break; }
                    i++;
                }
                clean.Append(" \"\" ");
                continue;
            }

            clean.Append(c);
            i++;
        }

        string code = clean.ToString();
        var stack = new Stack<Tuple<string, int>>();
        int curLine = 1;
        int len = code.Length;
        int idx = 0;
        string prevWord = "";
        char prevNonSpace = '\0';

        while (idx < len)
        {
            char ch = code[idx];
            if (ch == '\n') { curLine++; idx++; continue; }
            if (char.IsWhiteSpace(ch)) { idx++; continue; }

            if (char.IsLetter(ch) || ch == '_')
            {
                int start = idx;
                while (idx < len && (char.IsLetterOrDigit(code[idx]) || code[idx] == '_')) idx++;
                string w = code.Substring(start, idx - start);

                bool isField = (prevNonSpace == '.' || prevNonSpace == ':');
                int nextIdx = idx;
                while (nextIdx < len && char.IsWhiteSpace(code[nextIdx]) && code[nextIdx] != '\n') nextIdx++;
                bool nextIsAssign = (nextIdx < len && code[nextIdx] == '=' && (nextIdx + 1 >= len || code[nextIdx + 1] != '='));

                if (!isField && !nextIsAssign)
                {
                    if (w == "function" || w == "if" || w == "repeat")
                    {
                        if (w == "if")
                        {
                            bool isExprIf = (prevNonSpace == '=' || prevNonSpace == '(' || prevNonSpace == ',' || prevNonSpace == '{' || prevNonSpace == '[' ||
                                prevNonSpace == '+' || prevNonSpace == '-' || prevNonSpace == '*' || prevNonSpace == '/' || prevNonSpace == '%' ||
                                prevWord == "return" || prevWord == "and" || prevWord == "or" || prevWord == "not");
                            if (!isExprIf) stack.Push(Tuple.Create("if", curLine));
                        }
                        else stack.Push(Tuple.Create(w, curLine));
                    }
                    else if (w == "do") stack.Push(Tuple.Create("do", curLine));
                    else if (w == "end")
                    {
                        if (stack.Count == 0) return string.Format("Unexpected 'end' at line {0} (stack empty)", curLine);
                        var top = stack.Pop();
                        if (top.Item1 == "repeat") return string.Format("'repeat' at line {0} closed by 'end' at line {1}", top.Item2, curLine);
                    }
                    else if (w == "until")
                    {
                        if (stack.Count == 0) return string.Format("Unexpected 'until' at line {0} (stack empty)", curLine);
                        var top = stack.Pop();
                        if (top.Item1 != "repeat") return string.Format("'{0}' at line {1} closed by 'until' at line {2}", top.Item1, top.Item2, curLine);
                    }
                }

                prevWord = w;
                prevNonSpace = ch;
                continue;
            }

            if (char.IsDigit(ch))
            {
                while (idx < len && (char.IsLetterOrDigit(code[idx]) || code[idx] == '.' || code[idx] == '_')) idx++;
                prevWord = "";
                prevNonSpace = '0';
                continue;
            }

            prevWord = "";
            prevNonSpace = ch;
            idx++;
        }

        if (stack.Count > 0)
        {
            var top = stack.Peek();
            return string.Format("Unclosed '{0}' opened at line {1} ({2} unclosed)", top.Item1, top.Item2, stack.Count);
        }
        return "OK";
    }
}
'@

Add-Type -TypeDefinition $CSharpSource -Language CSharp -ErrorAction SilentlyContinue | Out-Null

foreach ($File in $Files) {
    $SrcText = [System.IO.File]::ReadAllText($File.FullName, $Utf8NoBom)
    $Res = [RcBlockVerifier]::Check($SrcText)
    if ($Res -ne "OK") { throw "Syntax/block error in $($File.Name): $Res" }
}

$BundleRes = [RcBlockVerifier]::Check($Bundle)
if ($BundleRes -ne "OK") { throw "Syntax/block error in bundled main.lua: $BundleRes" }

$UiPath = Join-Path $SrcDir "05_ui_builder.lua"
$TabCount = 0; $ToggleCount = 0; $DepBoxCount = 0; $ModuleCount = 0
if (Test-Path $UiPath) {
    $UiText = [System.IO.File]::ReadAllText($UiPath, $Utf8NoBom)
    $ModuleCount = ([regex]::Matches($UiText, 'Window:AddTab\(|AddHomeTemplate')).Count
    $TabCount = ([regex]::Matches($UiText, ':AddSubTab\(|:AddSidebarTab\(')).Count
    $ToggleCount = ([regex]::Matches($UiText, ':AddToggle\(|:AddCheckbox\(')).Count
    $DepBoxCount = ([regex]::Matches($UiText, ':AddDependencyBox\(')).Count
}

$TempPath = Join-Path $Root (".main-" + [guid]::NewGuid().ToString("N") + ".tmp")
try {
    [System.IO.File]::WriteAllText($TempPath, $Bundle, $Utf8NoBom)
    if ([System.IO.File]::Exists($OutPath)) {
        [System.IO.File]::Replace($TempPath, $OutPath, [NullString]::Value)
    } else {
        [System.IO.File]::Move($TempPath, $OutPath)
    }
} finally {
    if ([System.IO.File]::Exists($TempPath)) { [System.IO.File]::Delete($TempPath) }
}

if (-not $Quiet) {
    $TotalLines = ($Bundle -split "`n").Count
    $Kb = [Math]::Round($Bundle.Length / 1024.0, 1)
    Write-Host "[Fluffy RoChess] Built main.lua: $TotalLines lines ($Kb KB) | Block check: OK"
    Write-Host "[Fluffy RoChess] UI metrics: $ModuleCount modules | $TabCount sub-tabs | $ToggleCount toggles/checkboxes | $DepBoxCount dependency boxes"
}
