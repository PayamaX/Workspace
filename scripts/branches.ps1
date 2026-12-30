<#
.SYNOPSIS
Lists every local branch except main in all submodules. With -Delete, removes them.

.DESCRIPTION
-Delete asks before each branch, and -WhatIf only shows what it would do. A branch counts as merged
when its last commit is part of a merged pull request on GitHub. For any other branch it says how many
commits are nowhere else, and it always asks, even after "Yes to All" or with -Confirm:$false.

.EXAMPLE
./scripts/branches.ps1 | Format-Table

.EXAMPLE
./scripts/branches.ps1 -Delete
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param([switch] $Delete)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

$paths = git -C $root config --file .gitmodules --get-regexp '^submodule\..*\.path$' |
	ForEach-Object { ($_ -split ' ', 2)[1] }

$branches = foreach ($path in $paths) {
	$format = '%(refname:short)|%(HEAD)|%(upstream:short)|%(upstream:track)|%(committerdate:short)|%(objectname)'
	git -C (Join-Path $root $path) for-each-ref refs/heads --format=$format | ForEach-Object {
		$name, $head, $upstream, $track, $date, $commit = $_ -split '\|'
		if ($name -ne 'main') {
			[pscustomobject]@{
				Submodule  = $path
				Branch     = $name
				Current    = $head -eq '*'
				Upstream   = $upstream
				Status     = $track
				LastCommit = $date
				Commit     = $commit
			}
		}
	}
}

if (-not $Delete) {
	return $branches | Select-Object -ExcludeProperty Commit
}

# Pull requests are squashed, so git itself cannot tell that a branch is merged.
function Test-Merged($Folder, $Branch) {
	$remote = git -C $Folder remote | Select-Object -First 1
	$repo = (git -C $Folder remote get-url $remote) -replace '^.*[:/]([^/]+/[^/]+?)(\.git)?$', '$1'
	$json = gh pr list --repo $repo --state merged --head $Branch.Branch --json headRefOid
	if ($LASTEXITCODE -ne 0) { throw "Could not read the pull requests of $repo." }
	foreach ($merged in ($json | ConvertFrom-Json).headRefOid) {
		if ($merged -eq $Branch.Commit) { return $true }
		git -C $Folder merge-base --is-ancestor $Branch.Commit $merged 2>$null
		if ($LASTEXITCODE -eq 0) { return $true }
	}
	$false
}

foreach ($branch in $branches) {
	$folder = Join-Path $root $branch.Submodule
	$label = "$($branch.Submodule) $($branch.Branch)"
	if ($branch.Current) {
		Write-Host "Skipped $label, because it is checked out"
		continue
	}
	if (Test-Merged $folder $branch) {
		$confirmed = $PSCmdlet.ShouldProcess($label, 'Delete local branch')
	} else {
		$lost = [int](git -C $folder rev-list --count $branch.Commit --not main --remotes)
		$detail = if ($lost) { "$lost commit(s) exist only in this branch" } else { 'every commit is also in main or on GitHub' }
		if ($WhatIfPreference) {
			Write-Host "What if: Asking to delete unmerged $label, $detail"
			continue
		}
		# ShouldContinue would take Enter as yes. Here the default is no.
		$confirmed = $Host.UI.PromptForChoice('Unmerged branch', "Delete ${label}? It is not merged, and $detail.", @('&Yes', '&No'), 1) -eq 0
	}
	if ($confirmed) {
		# Prints the commit, so the branch can be made again with: git branch <name> <commit>
		git -C $folder branch -D $branch.Branch
	}
}
