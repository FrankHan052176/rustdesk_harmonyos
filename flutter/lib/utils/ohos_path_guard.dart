import 'package:path/path.dart' as path;

/// Returns whether [candidate] equals [root] or lies strictly inside [root]
/// using POSIX normalization (rejecting `..` escapes and sibling prefix tricks).
bool isOhosPathWithinRoot(String root, String candidate) {
  if (root.isEmpty || candidate.isEmpty) return false;
  final normalizedRoot = path.posix.normalize(root);
  final normalizedCandidate = path.posix.normalize(candidate);
  return normalizedCandidate == normalizedRoot ||
      path.posix.isWithin(normalizedRoot, normalizedCandidate);
}
