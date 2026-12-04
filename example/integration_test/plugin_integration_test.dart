import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pagebind/pagebind.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('createSession and dispose lifecycle', (WidgetTester tester) async {
    final session = await PageBind.createSession();
    expect(session.items, isEmpty);
    await session.dispose();
    expect(session.isDisposed, isTrue);
  });
}
