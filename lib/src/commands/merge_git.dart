// @license
// Copyright (c) ggsuite
//
// Use of this source code is governed by terms that can be
// found in the LICENSE file in the root of this package.

import 'dart:convert';
import 'dart:io';

import 'package:gg_args/gg_args.dart';
import 'package:gg_console_colors/gg_console_colors.dart';
import 'package:gg_git/gg_git.dart' show GitRetry;
import 'package:gg_log/gg_log.dart';
import 'package:gg_process/gg_process.dart';
import 'package:gg_status_printer/gg_status_printer.dart';

import '../util/azure_urls.dart';
import '../util/command_helpers.dart';
import '../util/manual_merge.dart';
import '../util/request_limit.dart';

/// Performs a merge/pull-request on GitHub or Azure DevOps.
class MergeGit extends DirCommand<bool> {
  /// Creates a [MergeGit] command
  MergeGit({
    required super.ggLog,
    this._processWrapper = const GgProcessWrapper(),
    this._gitRetry = const GitRetry(),
    RequestLimit? pullRequestLimit,
    this.onManualMerge,
    super.name = 'merge-git',
    super.description = 'Create a pull request, optionally automerged',
  }) : _pullRequestLimit = pullRequestLimit ?? RequestLimit.pullRequests {
    _addArgs();
  }

  final GgProcessWrapper _processWrapper;

  /// Learns about a pull request whose auto-merge the provider rejected —
  /// the same pull request the warning in the log names.
  final OnManualMerge? onManualMerge;

  /// Lets a pull request be created only when the provider takes one more:
  /// it counts the new pull requests of a client per minute and per hour.
  /// One limit for the whole process unless a caller brings its own —
  /// however many pull requests are created at the same time, no more of
  /// them start than the provider takes.
  final RequestLimit _pullRequestLimit;

  /// Repeats the requests that create or change a pull request when the
  /// provider drops the connection or turns the request away with a rate
  /// limit. A provider counts such requests per client and locks a client
  /// out for a while when it sends too many; waiting is all that helps.
  final GitRetry _gitRetry;

  /// How the message of [_pullRequestLimit] calls what it counts.
  static const String _newPullRequests = 'new pull requests';

  /// If --automerge is passed
  bool get _automergeOption => argResults?['automerge'] as bool? ?? false;

  /// If --delete-source-branch is passed (default true)
  bool get _deleteSourceBranchOption =>
      argResults?['delete-source-branch'] as bool? ?? true;

  /// The --message option
  String? get _messageOption => argResults?['message'] as String?;

  /// The --body option
  String? get _bodyOption => argResults?['body'] as String?;

  @override
  Future<bool> exec({
    required Directory directory,
    required GgLog ggLog,
    bool? automerge,
    bool? deleteSourceBranch,
    String? message,
    String? body,
    Map<String, dynamic> options = const {},
  }) async {
    return await GgStatusPrinter<bool>(
      message: 'Create merge request.',
      ggLog: ggLog,
      dark: true,
    ).logTask(
      task: () => get(
        directory: directory,
        ggLog: ggLog,
        automerge: automerge,
        deleteSourceBranch: deleteSourceBranch,
        message: message,
        body: body,
      ),
      success: (b) => b,
    );
  }

  /// Tries to create a PR/MR on supported git providers.
  ///
  /// Re-running is safe: when an open pull request already exists for the
  /// current branch it is reused instead of creating a duplicate. This keeps
  /// `gg do publish` resumable when a previous run was interrupted while
  /// waiting for the PR to be merged.
  ///
  /// [deleteSourceBranch] controls whether the provider deletes the source
  /// branch when it completes the pull request (default true).
  ///
  /// [message] becomes the pull-request title and the squash merge commit
  /// message. The merge always uses the squash strategy.
  ///
  /// [body] becomes the pull-request description. When it is null the title
  /// is used for the description as well — the historic behavior, kept so a
  /// caller that has nothing more to say does not end up with an empty
  /// description.
  ///
  /// Enabling automerge is best-effort: when the provider rejects it (e.g.
  /// GitHub's "Allow auto-merge" is off or `main` has no branch protection,
  /// or an Azure policy forbids the squash strategy) the PR stays open
  /// instead of failing — [WaitForMerge] still completes once the PR is
  /// merged manually. The reason is logged together with the request to
  /// merge the PR manually, and handed to the `onManualMerge` callback.
  @override
  Future<bool> get({
    required Directory directory,
    required GgLog ggLog,
    bool? automerge,
    bool? deleteSourceBranch,
    String? message,
    String? body,
  }) async {
    automerge ??= _automergeOption;
    deleteSourceBranch ??= _deleteSourceBranchOption;
    message ??= _messageOption;
    body ??= _bodyOption;
    final remoteUrl = await readOriginUrl(
      directory: directory,
      processWrapper: _processWrapper,
    );
    if (remoteUrl == null) {
      throw Exception('git config failed: could not read remote.origin.url');
    }
    final provider = providerFromRemoteUrl(remoteUrl);
    switch (provider) {
      case GitProvider.github:
        await _createGitHubPR(
          directory,
          ggLog,
          automerge: automerge,
          deleteSourceBranch: deleteSourceBranch,
          message: message,
          body: body,
        );
        break;
      case GitProvider.azure:
        await _createAzureDevOpsPR(
          directory,
          ggLog,
          automerge: automerge,
          deleteSourceBranch: deleteSourceBranch,
          message: message,
          body: body,
        );
        break;
      case null:
        throw UnimplementedError('Unsupported git provider url: $remoteUrl');
    }
    return true;
  }

  /// Runs `az` with [args] in [directory], forcing UTF-8 output.
  Future<ProcessResult> _runAz(Directory directory, List<String> args) =>
      _processWrapper.run(
        'az',
        args,
        runInShell: true,
        workingDirectory: directory.path,
        environment: azCliEnvironment,
      );

  Future<String> _currentBranch(Directory directory) async {
    final result = await _processWrapper.run(
      'git',
      ['rev-parse', '--abbrev-ref', 'HEAD'],
      runInShell: true,
      workingDirectory: directory.path,
    );
    if (result.exitCode != 0) {
      throw Exception('git rev-parse failed: ${result.stderr}');
    }
    return result.stdout.toString().trim();
  }

  Future<void> _createGitHubPR(
    Directory directory,
    GgLog ggLog, {
    required bool automerge,
    required bool deleteSourceBranch,
    required String? message,
    required String? body,
  }) async {
    // Reuse an existing OPEN PR for the current branch to stay idempotent.
    // Merged/closed PRs of the same branch (an earlier release of a reused
    // ticket branch) must not be reused: the wait-for-merge step would see
    // »merged« immediately although the new release content never made it
    // to main.
    final branch = await _currentBranch(directory);
    final existingUrl = await _gitHubOpenPrUrl(directory, branch);
    var url = existingUrl ?? '';
    if (existingUrl != null) {
      // Surface the PR page so its status can be monitored directly.
      final urlHint = existingUrl.isEmpty ? '' : ' ${blue(existingUrl)}';
      ggLog('${cDetail('✓ Reusing existing pull request:')}$urlHint');
    } else {
      final result = await _gitRetry.run(
        () async {
          // Every attempt is a request the provider counts.
          await _pullRequestLimit.start(ggLog: ggLog, what: _newPullRequests);
          return _processWrapper.run(
            'gh',
            [
              'pr',
              'create',
              // The merge message becomes the title; the body defaults to
              // it when the caller has nothing more to say. Without a
              // message gh derives both from the commits (--fill).
              if (message != null) ...[
                '--title',
                message,
                '--body',
                body ?? message,
              ],
              if (message == null) '--fill',
              '--web=false',
            ],
            runInShell: true,
            workingDirectory: directory.path,
          );
        },
        ggLog: ggLog,
        description: 'gh pr create',
      );
      if (result.exitCode != 0) {
        throw Exception('gh pr create failed: ${result.stderr}');
      }
      // gh prints the PR url — surface it so its status can be monitored
      // directly and a manual merge is one click away. The url comes last;
      // anything before it is a notice.
      url = _lastLine(result.stdout.toString());
      if (url.isNotEmpty) {
        ggLog('${cDetail('Created pull request:')} ${blue(url)}');
      }
    }

    // Merge if automerge
    if (automerge) {
      final result = await _gitRetry.run(
        () => _processWrapper.run(
          'gh',
          [
            'pr',
            'merge',
            '--auto',
            '--squash',
            if (message != null) ...['--subject', message],
            if (deleteSourceBranch) '--delete-branch',
          ],
          runInShell: true,
          workingDirectory: directory.path,
        ),
        ggLog: ggLog,
        description: 'gh pr merge',
      );
      // A failing `gh pr merge --auto` is not an error: auto-merge can be
      // unavailable (repo setting "Allow auto-merge" off, no branch
      // protection on main, squash merges disabled). gg never merges such a
      // pull request on its own — the merge stays an explicit human
      // decision. The PR is left open and [WaitForMerge] blocks until it is
      // merged manually. Without the warning the publish would seem to wait
      // for an auto-merge that never comes.
      if (result.exitCode != 0) {
        final reason = _reason(result);
        ggLog(
          cWarn(
            'Auto-merge is not available: $reason\n'
            'Merge the pull request manually once its checks pass.',
          ),
        );
        onManualMerge?.call((
          url: url.isEmpty ? null : url,
          reason: 'auto-merge is not available: $reason',
        ));
      }
    }
  }

  /// Returns the web url of an OPEN pull request for [branch], or null when
  /// no open PR exists (a new one must be created then). An unreadable
  /// `gh pr list` output is treated as "no open PR" — creating the PR then
  /// surfaces the actual problem with a precise error.
  Future<String?> _gitHubOpenPrUrl(Directory directory, String branch) async {
    final result = await _processWrapper.run(
      'gh',
      [
        'pr',
        'list',
        '--head',
        branch,
        '--state',
        'open',
        '--json',
        'url',
        '--limit',
        '1',
      ],
      runInShell: true,
      workingDirectory: directory.path,
    );
    if (result.exitCode != 0) {
      return null;
    }
    try {
      final decoded = jsonDecode(result.stdout.toString().trim());
      if (decoded is List && decoded.isNotEmpty && decoded.first is Map) {
        return (decoded.first as Map)['url']?.toString() ?? '';
      }
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<void> _createAzureDevOpsPR(
    Directory directory,
    GgLog ggLog, {
    required bool automerge,
    required bool deleteSourceBranch,
    required String? message,
    required String? body,
  }) async {
    // The az cli must be installed.
    final branch = await _currentBranch(directory);
    var pr = await _existingAzurePr(directory, branch);
    var prId = pr?['pullRequestId']?.toString();

    if (prId != null) {
      ggLog(cDetail('✓ Reusing existing pull request !$prId for $branch.'));
    } else {
      // Create the PR plain and set auto-complete separately: completion
      // options on `az repos pr create` fail as a whole when the policy
      // rejects the merge strategy, which would leave no PR at all.
      final result = await _gitRetry.run(
        () async {
          // Every attempt is a request the provider counts.
          await _pullRequestLimit.start(ggLog: ggLog, what: _newPullRequests);
          return _runAz(directory, [
            'repos',
            'pr',
            'create',
            '--source-branch',
            'refs/heads/$branch',
            if (message != null) ...['--title', message],
            if (body != null) ...['--description', body],
          ]);
        },
        ggLog: ggLog,
        description: 'az repos pr create',
      );
      if (result.exitCode != 0) {
        throw Exception('az repos pr create failed: ${result.stderr}');
      }
      pr = _prFromCreateOutput(result.stdout.toString());
      prId = pr?['pullRequestId']?.toString();
      if (prId != null) {
        ggLog(cDetail('✓ Created pull request !$prId for $branch.'));
      }
    }

    if (automerge) {
      // Like a failing auto-merge on GitHub, a pull request without
      // auto-complete is not an error: it stays open for a manual merge.
      // Without the pull request id auto-complete cannot even be set.
      final reason = prId == null
          ? 'the id of the new pull request could not be read'
          : await _setAzureAutoComplete(
              directory,
              prId,
              deleteSourceBranch: deleteSourceBranch,
              message: message,
            );
      if (reason == null) {
        return;
      }
      ggLog(
        cWarn(
          'Auto-complete is not available: $reason\n'
          'Complete the pull request manually once its policies pass.',
        ),
      );
      onManualMerge?.call((
        url: pr == null ? null : azurePullRequestWebUrl(pr),
        reason: 'auto-complete is not available: $reason',
      ));
    }
  }

  /// The pull request `az repos pr create` printed, or null when its output
  /// holds none. An empty stdout throws the same [FormatException] as
  /// malformed JSON.
  Map<dynamic, dynamic>? _prFromCreateOutput(String stdout) {
    try {
      final decoded = jsonDecode(stdout.trim());
      return decoded is Map ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  /// Returns the active Azure DevOps PR for [branch], or null.
  Future<Map<dynamic, dynamic>?> _existingAzurePr(
    Directory directory,
    String branch,
  ) async {
    final result = await _runAz(directory, [
      'repos',
      'pr',
      'list',
      '--source-branch',
      'refs/heads/$branch',
      '--status',
      'active',
      '--output',
      'json',
    ]);
    // A failing lookup must not block PR creation; fall through to create.
    if (result.exitCode != 0) {
      return null;
    }
    final out = result.stdout.toString().trim();
    if (out.isEmpty) {
      return null;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(out);
    } on FormatException {
      return null;
    }
    if (decoded is List && decoded.isNotEmpty) {
      final first = decoded.first;
      if (first is Map && first['pullRequestId'] != null) {
        return first;
      }
    }
    return null;
  }

  /// Sets auto-complete on PR [id], always with the squash strategy and
  /// [message] as the merge commit message. Returns why the provider
  /// rejected it (e.g. the policy forbids squash), or null when it is set.
  Future<String?> _setAzureAutoComplete(
    Directory directory,
    String id, {
    required bool deleteSourceBranch,
    required String? message,
  }) async {
    final result = await _runAz(directory, [
      'repos',
      'pr',
      'update',
      '--id',
      id,
      '--auto-complete',
      'true',
      '--squash',
      'true',
      if (deleteSourceBranch) ...['--delete-source-branch', 'true'],
      if (message != null) ...['--merge-commit-message', message],
    ]);
    return result.exitCode == 0 ? null : _reason(result);
  }

  /// The last non-empty line of [output], or an empty string.
  static String _lastLine(String output) => output
      .split('\n')
      .map((line) => line.trim())
      .lastWhere((line) => line.isNotEmpty, orElse: () => '');

  /// Why the failed [result] failed: the first `ERROR:` line of its stderr —
  /// `az` writes warnings before it — else its first line, else its exit
  /// code.
  static String _reason(ProcessResult result) {
    final lines = result.stderr
        .toString()
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty);
    return lines.firstWhere(
      (line) => line.startsWith('ERROR:'),
      orElse: () => lines.firstOrNull ?? 'it ended with ${result.exitCode}',
    );
  }

  void _addArgs() {
    argParser.addFlag(
      'automerge',
      abbr: 'a',
      help: 'Set PR/MR to automerge after CI.',
      negatable: true,
      defaultsTo: false,
    );
    argParser.addFlag(
      'delete-source-branch',
      help: 'Let the provider delete the source branch after the merge.',
      negatable: true,
      defaultsTo: true,
    );
    argParser.addOption(
      'message',
      abbr: 'm',
      help: 'The pull-request title and squash merge commit message.',
    );
    argParser.addOption(
      'body',
      abbr: 'b',
      help: 'The pull-request description. Defaults to the message.',
    );
  }
}

/// Mock for unit tests
class MockMergeGit extends MockDirCommand<bool> implements MergeGit {}
