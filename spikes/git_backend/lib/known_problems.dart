// M5 slice 2: candidate defects found by the matrix, pinned exactly so a
// change in either direction (fixed, or failing differently) is noticed.

/// git_dart 0.4.0's defects in the matrix, recorded in
/// docs/spikes/M5-git-backend.md and isolated in git_dart_findings_test.dart.
const Map<String, Map<String, List<String>>> knownProblems =
    <String, Map<String, List<String>>>{
      'git_dart': <String, List<String>>{
        // core.ignorecase is not read.
        'case-only rename on a case-insensitive file system': <String>[
          'status check 1: expected [], got [?? note.md]',
        ],
        // An empty index is taken to mean nothing is staged.
        'status through add, commit, and later changes': <String>[
          'Commit threw: Bad state: nothing is staged',
        ],
      },
    };
