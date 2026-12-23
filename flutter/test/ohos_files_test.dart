import 'package:flutter_hbb/utils/ohos_path_guard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('isOhosPathWithinRoot', () {
    const root = '/storage/Users/currentUser/Download/com.carriez.flutter_hbb';

    test('allows root directory and nested descendants', () {
      expect(isOhosPathWithinRoot(root, root), isTrue);
      expect(isOhosPathWithinRoot(root, '$root/'), isTrue);
      expect(isOhosPathWithinRoot(root, '$root/docs/report.pdf'), isTrue);
    });

    test('rejects parent traversal, sibling prefixes, and empty paths', () {
      expect(isOhosPathWithinRoot(root, '/'), isFalse);
      expect(isOhosPathWithinRoot(root, '$root/..'), isFalse);
      expect(isOhosPathWithinRoot(root, '$root/../other'), isFalse);
      expect(isOhosPathWithinRoot(root, '${root}_other/file.txt'), isFalse);
      expect(isOhosPathWithinRoot('', root), isFalse);
      expect(isOhosPathWithinRoot(root, ''), isFalse);
    });
  });
}
