// @license
// Copyright (c) ggsuite
//
// Use of this source code is governed by terms that can be
// found in the LICENSE file in the root of this package.

/// A pull request that does not merge on its own: it stays open until
/// somebody merges it by hand.
///
/// [url] is the web page of the pull request, null when the provider did not
/// report it. [reason] says why the pull request does not merge on its own.
typedef ManualMerge = ({String? url, String reason});

/// Learns about every pull request that waits for a manual merge — as an
/// alternative to reading the log, whose wording is made for people.
typedef OnManualMerge = void Function(ManualMerge merge);
