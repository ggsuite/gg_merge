<!--
@license
Copyright (c) ggsuite

Use of this source code is governed by terms that can be
found in the LICENSE file in the root of this package.
-->

# Tell the caller about pull requests that need a manual merge

## Motivation

- `MergeGit` creates a pull request and asks the provider to merge it on
  its own: `gh pr merge --auto` on GitHub, `az repos pr update
  --auto-complete` on Azure DevOps. When the provider rejects this, the
  pull request stays open until a person merges it
- So far only the log said so. A program that runs merges had to read log
  lines to learn about such a pull request — but their wording is made for
  people and may change at any time
- On Azure DevOps a rejected auto-complete was even silent: `WaitForMerge`
  named the pull request and waited, without a time limit and without a
  reason
- A program should learn about every pull request that needs a human,
  with its url and the reason, through the API

## Strategy

- One small type for such a pull request, one type for the callback
- An optional callback on every command that can meet such a pull request
- Call it where the log asks for the manual merge, so log and callback
  always tell the same
- Log a rejected auto-complete on Azure DevOps like on GitHub
- Nothing changes for a caller without callback

## ManualMerge and OnManualMerge

- New in `lib/src/util/manual_merge.dart`, exported by the package:
  `typedef ManualMerge = ({String? url, String reason});`
- `url` is the web page of the pull request, null when the provider did
  not report one; `reason` says why it does not merge on its own
- `typedef OnManualMerge = void Function(ManualMerge merge);`
- `MergeGit`, `DoMerge` and `WaitForMerge` take an optional
  `onManualMerge`. `DoMerge` hands it to the `MergeGit` it creates; a
  `MergeGit` passed in keeps its own

## MergeGit

- GitHub: when `gh pr merge --auto` fails, the warning is logged as before
  and the callback gets the pull request
- The url is the last non-empty line `gh pr create` prints; lines before
  it are notices. A reused pull request brings its url along
- Azure DevOps: when `az repos pr update --auto-complete` fails, or the id
  of a new pull request cannot be read, it now logs
  `Auto-complete is not available: <reason>` and
  `Complete the pull request manually once its policies pass.`
- Then the callback gets the web page of the pull request
- The reason is the first `ERROR:` line of stderr — `az` writes `WARNING`
  lines before it — else the first line, else `it ended with <code>`.
  GitHub uses the same rule

## WaitForMerge

- Without auto-merge, the wait asks in the log to open and merge the pull
  request. Now it also calls the callback, with the reason
  `the pull request has no auto-merge`
- It does so once per wait, not on every poll
- A pull request with auto-merge completes on its own; the callback is
  not called

## Tests and docs

- New getter `DoMerge.mergeGit`, public fields `MergeGit.onManualMerge`
  and `WaitForMerge.onManualMerge`: a test can check that a callback
  arrived where it belongs
- Tests for a rejected auto-merge and auto-complete, for a new and a
  reused pull request, for the url from the last line, for a missing url,
  for the `ERROR:` line after warnings and for the exit code as reason
- No call while auto-merge works or is not asked for
- The README has a section with an example; `CLAUDE.md` and `index.jsonc`
  name the callback

## Open Points

- The callback is not told when the pull request was merged later; the
  wait simply completes
- Only a rejection while the merge is set up is reported. A pull request
  whose auto-merge was accepted but then waits for something else, like a
  missing review, is not
- The merge itself stays a human decision; the package never merges such
  a pull request
