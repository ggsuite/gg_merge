// @license
// Copyright (c) ggsuite
//
// Use of this source code is governed by terms that can be
// found in the LICENSE file in the root of this package.

import 'package:gg_merge/gg_merge.dart';
import 'package:test/test.dart';

void main() {
  group('ManualMerge', () {
    test('names the pull request and why it needs a manual merge', () {
      final merges = <ManualMerge>[];
      final OnManualMerge onManualMerge = merges.add;
      onManualMerge((url: 'https://github.com/o/r/pull/1', reason: 'no rules'));
      onManualMerge((url: null, reason: 'no url'));
      expect(merges.map((m) => m.url), ['https://github.com/o/r/pull/1', null]);
      expect(merges.map((m) => m.reason), ['no rules', 'no url']);
    });
  });
}
