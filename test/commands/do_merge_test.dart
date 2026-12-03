// @license
// Copyright (c) ggsuite
//
// Use of this source code is governed by terms that can be
// found in the LICENSE file in the root of this package.

import 'dart:io';

import 'package:gg_merge/src/commands/do_merge.dart';
import 'package:gg_merge/src/commands/can_merge.dart';
import 'package:gg_merge/src/commands/merge_git.dart';
import 'package:gg_merge/src/commands/local_merge.dart';
import 'package:gg_merge/src/util/manual_merge.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import '../helpers.dart';

class _MockCanMerge extends Mock implements CanMerge {}

class _MockMergeGit extends Mock implements MergeGit {}

class _MockLocalMerge extends Mock implements LocalMerge {}

void main() {
  setUpAll(() {
    registerTestFallbacks();
  });

  group('DoMerge', () {
    late Directory d;
    final messages = <String>[];
    final ggLog = messages.add;
    setUp(() async {
      d = await Directory.systemTemp.createTemp('ggmerge_test_');
      messages.clear();
    });
    tearDown(() async => d.delete(recursive: true));

    test('hands onManualMerge to the MergeGit it creates', () {
      void onManualMerge(ManualMerge merge) {}
      final doMerge = DoMerge(ggLog: ggLog, onManualMerge: onManualMerge);
      expect(doMerge.mergeGit.onManualMerge, same(onManualMerge));

      final given = _MockMergeGit();
      expect(
        DoMerge(
          ggLog: ggLog,
          mergeGit: given,
          onManualMerge: onManualMerge,
        ).mergeGit,
        same(given),
      );
    });

    test('calls CanMerge then MergeGit with automerge', () async {
      final canMerge = _MockCanMerge();
      final mergeGit = _MockMergeGit();
      when(
        () => canMerge.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
        ),
      ).thenAnswer((_) async => true);
      when(
        () => mergeGit.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
          automerge: any(named: 'automerge'),
          deleteSourceBranch: any(named: 'deleteSourceBranch'),
        ),
      ).thenAnswer((_) async => true);
      final doMerge = DoMerge(
        ggLog: ggLog,
        canMerge: canMerge,
        mergeGit: mergeGit,
      );
      final result = await doMerge.exec(
        directory: d,
        ggLog: ggLog,
        automerge: true,
      );
      expect(result, isTrue);
      verify(() => canMerge.get(directory: d, ggLog: ggLog)).called(1);
      verify(
        () => mergeGit.get(
          directory: d,
          ggLog: ggLog,
          automerge: true,
          deleteSourceBranch: true,
        ),
      ).called(1);
      expect(messages.last, contains('Performing final merge'));
    });
    test('throws if CanMerge fails, MergeGit not called', () async {
      final canMerge = _MockCanMerge();
      final mergeGit = _MockMergeGit();
      when(
        () => canMerge.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
        ),
      ).thenAnswer((_) async => false);
      final doMerge = DoMerge(
        ggLog: ggLog,
        canMerge: canMerge,
        mergeGit: mergeGit,
      );
      expect(
        () => doMerge.exec(directory: d, ggLog: ggLog),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'msg',
            contains('Not allowed to merge'),
          ),
        ),
      );
      verify(() => canMerge.get(directory: d, ggLog: ggLog)).called(1);
      verifyNever(
        () => mergeGit.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
          automerge: any(named: 'automerge'),
          deleteSourceBranch: any(named: 'deleteSourceBranch'),
        ),
      );
    });
    test('passes automerge param correctly', () async {
      final canMerge = _MockCanMerge();
      final mergeGit = _MockMergeGit();
      when(
        () => canMerge.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
        ),
      ).thenAnswer((_) async => true);
      bool paramReceived = false;
      when(
        () => mergeGit.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
          automerge: any(named: 'automerge'),
          deleteSourceBranch: any(named: 'deleteSourceBranch'),
        ),
      ).thenAnswer((invocation) async {
        paramReceived = invocation.namedArguments[#automerge] == true;
        return true;
      });
      final doMerge = DoMerge(
        ggLog: ggLog,
        canMerge: canMerge,
        mergeGit: mergeGit,
      );
      await doMerge.exec(directory: d, ggLog: ggLog, automerge: true);
      expect(paramReceived, isTrue);
    });

    test('passes deleteSourceBranch param through to MergeGit', () async {
      final canMerge = _MockCanMerge();
      final mergeGit = _MockMergeGit();
      when(
        () => canMerge.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
        ),
      ).thenAnswer((_) async => true);
      bool? receivedDelete;
      when(
        () => mergeGit.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
          automerge: any(named: 'automerge'),
          deleteSourceBranch: any(named: 'deleteSourceBranch'),
        ),
      ).thenAnswer((invocation) async {
        receivedDelete =
            invocation.namedArguments[#deleteSourceBranch] as bool?;
        return true;
      });
      final doMerge = DoMerge(
        ggLog: ggLog,
        canMerge: canMerge,
        mergeGit: mergeGit,
      );
      await doMerge.exec(
        directory: d,
        ggLog: ggLog,
        automerge: true,
        deleteSourceBranch: false,
      );
      expect(receivedDelete, isFalse);
    });

    test('calls LocalMerge when --local is true', () async {
      final canMerge = _MockCanMerge();
      final mergeGit = _MockMergeGit();
      final localMerge = _MockLocalMerge();
      when(
        () => canMerge.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
        ),
      ).thenAnswer((_) async => true);
      when(
        () => localMerge.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
          message: any(named: 'message'),
          verbose: any(named: 'verbose'),
        ),
      ).thenAnswer((_) async => true);
      final doMerge = DoMerge(
        ggLog: ggLog,
        canMerge: canMerge,
        mergeGit: mergeGit,
        localMerge: localMerge,
      );
      final result = await doMerge.exec(
        directory: d,
        ggLog: ggLog,
        local: true,
      );
      expect(result, isTrue);
      verify(() => canMerge.get(directory: d, ggLog: ggLog)).called(1);
      verify(
        () => localMerge.get(
          directory: d,
          ggLog: ggLog,
          message: null,
          verbose: false,
        ),
      ).called(1);
      verifyNever(
        () => mergeGit.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
          automerge: any(named: 'automerge'),
          deleteSourceBranch: any(named: 'deleteSourceBranch'),
        ),
      );
      expect(messages.last, contains('Performing final merge'));
    });

    test('throws if --local and --automerge are both true', () async {
      final canMerge = _MockCanMerge();
      final mergeGit = _MockMergeGit();
      final localMerge = _MockLocalMerge();
      final doMerge = DoMerge(
        ggLog: ggLog,
        canMerge: canMerge,
        mergeGit: mergeGit,
        localMerge: localMerge,
      );
      expect(
        () => doMerge.exec(
          directory: d,
          ggLog: ggLog,
          local: true,
          automerge: true,
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'msg',
            contains('Automerge not supported for local merges.'),
          ),
        ),
      );
    });

    test('does not call LocalMerge if CanMerge fails', () async {
      final canMerge = _MockCanMerge();
      final mergeGit = _MockMergeGit();
      final localMerge = _MockLocalMerge();
      when(
        () => canMerge.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
        ),
      ).thenAnswer((_) async => false);
      final doMerge = DoMerge(
        ggLog: ggLog,
        canMerge: canMerge,
        mergeGit: mergeGit,
        localMerge: localMerge,
      );
      expect(
        () => doMerge.exec(directory: d, ggLog: ggLog, local: true),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'msg',
            contains('Not allowed to merge'),
          ),
        ),
      );
      verifyNever(
        () => localMerge.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
          message: any(named: 'message'),
        ),
      );
    });

    test('calls LocalMerge with custom message when --local '
        'and --message are provided', () async {
      final canMerge = _MockCanMerge();
      final mergeGit = _MockMergeGit();
      final localMerge = _MockLocalMerge();
      when(
        () => canMerge.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
        ),
      ).thenAnswer((_) async => true);
      String? receivedMessage;
      when(
        () => localMerge.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
          message: any(named: 'message'),
          verbose: any(named: 'verbose'),
        ),
      ).thenAnswer((invocation) async {
        receivedMessage = invocation.namedArguments[#message] as String?;
        return true;
      });
      final doMerge = DoMerge(
        ggLog: ggLog,
        canMerge: canMerge,
        mergeGit: mergeGit,
        localMerge: localMerge,
      );
      final result = await doMerge.exec(
        directory: d,
        ggLog: ggLog,
        local: true,
        message: 'Custom test message',
      );
      expect(result, isTrue);
      expect(receivedMessage, 'Custom test message');
    });

    test('passes --message through to MergeGit for remote merges', () async {
      final canMerge = _MockCanMerge();
      final mergeGit = _MockMergeGit();
      final localMerge = _MockLocalMerge();
      when(
        () => canMerge.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
        ),
      ).thenAnswer((_) async => true);
      when(
        () => mergeGit.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
          automerge: any(named: 'automerge'),
          deleteSourceBranch: any(named: 'deleteSourceBranch'),
          message: any(named: 'message'),
        ),
      ).thenAnswer((_) async => true);
      final doMerge = DoMerge(
        ggLog: ggLog,
        canMerge: canMerge,
        mergeGit: mergeGit,
        localMerge: localMerge,
      );
      await doMerge.exec(
        directory: d,
        ggLog: ggLog,
        message: 'The merge message',
      );
      verify(
        () => mergeGit.get(
          directory: d,
          ggLog: ggLog,
          automerge: false,
          deleteSourceBranch: true,
          message: 'The merge message',
        ),
      ).called(1);
      verifyNever(
        () => localMerge.get(
          directory: any(named: 'directory'),
          ggLog: any(named: 'ggLog'),
        ),
      );
    });

    test('throws if --automerge and --local with --message', () async {
      final canMerge = _MockCanMerge();
      final mergeGit = _MockMergeGit();
      final localMerge = _MockLocalMerge();
      final doMerge = DoMerge(
        ggLog: ggLog,
        canMerge: canMerge,
        mergeGit: mergeGit,
        localMerge: localMerge,
      );
      expect(
        () => doMerge.exec(
          directory: d,
          ggLog: ggLog,
          local: true,
          automerge: true,
          message: 'Some message',
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'msg',
            contains('Automerge not supported for local merges.'),
          ),
        ),
      );
    });
  });
}
